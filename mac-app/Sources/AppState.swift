import AppKit
import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var statusMessage = "Idle"
    @Published var currentIPv4 = "Unknown"
    @Published var isProcessRunning = false
    @Published var dryRun = true
    @Published var topCandidates = 3
    @Published var preferTCP443 = false
    @Published var preferUDP = false
    @Published var connectedCountryCode: String?
    @Published var connectedCountryName: String?

    private var currentProcess: Process?
    private var currentLogFileURL: URL?
    private var baselineIPv4: String?
    private var pendingCountryCode: String?
    private var pendingCountryName: String?
    private var monitorTimer: DispatchSourceTimer?
    private var didNotifyConnected = false
    private var isCheckingIPv4 = false

    private let sourceFileURL = URL(fileURLWithPath: #filePath)

    private var repoRootURL: URL {
        sourceFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private var logsDirectoryURL: URL {
        repoRootURL.appendingPathComponent("logs", isDirectory: true)
    }

    private var runtimeBaseURL: URL {
        URL(fileURLWithPath: "/tmp/vpngate-oneclick-runtime", isDirectory: true)
    }

    private var runtimeGeneratedURL: URL {
        runtimeBaseURL.appendingPathComponent("generated", isDirectory: true)
    }

    private var runtimeLogsURL: URL {
        runtimeBaseURL.appendingPathComponent("logs", isDirectory: true)
    }

    private var launcherLogURL: URL {
        logsDirectoryURL.appendingPathComponent("swift_app_launcher.log")
    }

    private var bundledResourcesURL: URL? {
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("Resources", isDirectory: true),
            Bundle.main.resourceURL,
            Bundle.module.resourceURL?.appendingPathComponent("Resources", isDirectory: true),
            Bundle.module.resourceURL,
        ]

        for candidate in candidates.compactMap({ $0 }) {
            let scriptURL = candidate.appendingPathComponent("vpngate_connect.py")
            if FileManager.default.fileExists(atPath: scriptURL.path) {
                return candidate
            }
        }
        return nil
    }

    private var bundledPythonScriptURL: URL? {
        bundledResourcesURL?.appendingPathComponent("vpngate_connect.py")
    }

    func logAppStarted() {
        ensureLogsDirectory()
        appendText("App started\n", to: launcherLogURL)
    }

    func disconnectIfNeededBeforeQuit() {
        currentProcess?.terminate()
        stopConnectionMonitor()
    }

    func connect(countryCode: String, countryName: String) {
        appendText("Connect requested country=\(countryCode)\n", to: launcherLogURL)

        guard currentProcess == nil else {
            updateStatus("Failed")
            showAlert(title: "Connection failed", message: "A process is already running.")
            return
        }
        guard let scriptURL = bundledPythonScriptURL else {
            updateStatus("Failed")
            showAlert(title: "Connection failed", message: "Bundled Python script is missing.")
            return
        }

        ensureLogsDirectory()
        currentLogFileURL = makeAppLogFileURL(countryCode: countryCode)
        didNotifyConnected = false
        pendingCountryCode = countryCode
        pendingCountryName = countryName
        baselineIPv4 = currentIPv4 == "Unknown" ? nil : currentIPv4

        if !dryRun {
            prepareRuntimeDirectories()
        }

        let process = Process()
        process.currentDirectoryURL = repoRootURL
        configureProcess(process, scriptURL: scriptURL, countryCode: countryCode)

        currentProcess = process
        isProcessRunning = true
        updateStatus(dryRun ? "Generating config..." : "Connecting to \(countryName)...")

        if !dryRun {
            startConnectionMonitor()
        }

        let launchWork = {
            do {
                if !self.dryRun {
                    self.appendText("Admin osascript started\n", to: self.launcherLogURL)
                }
                try process.run()
                if !self.dryRun {
                    self.appendText("Admin osascript returned\n", to: self.launcherLogURL)
                }
            } catch {
                Task { @MainActor in
                    self.appendText("Error if any: \(error.localizedDescription)\n", to: self.launcherLogURL)
                    self.currentProcess = nil
                    self.isProcessRunning = false
                    self.stopConnectionMonitor()
                    self.updateStatus("Failed")
                    self.showAlert(title: "Connection failed", message: "Open Latest Log for details.")
                }
            }
        }

        if dryRun {
            launchWork()
        } else {
            DispatchQueue.global(qos: .userInitiated).async(execute: launchWork)
        }
    }

    func disconnect(
        nextCountryCode: String? = nil,
        nextCountryName: String? = nil,
        suppressAlert: Bool = false
    ) {
        appendText("Disconnect clicked\n", to: launcherLogURL)
        updateStatus("Disconnecting...")

        if let process = currentProcess {
            process.terminate()
            currentProcess = nil
            isProcessRunning = false
        }
        stopConnectionMonitor()

        appendText("Attempting to stop openvpn\n", to: launcherLogURL)
        runStopOpenVPNCommand(
            logURL: launcherLogURL,
            nextCountryCode: nextCountryCode,
            nextCountryName: nextCountryName,
            suppressAlert: suppressAlert
        )
    }

    func checkIPv4() {
        fetchCurrentIPv4 { [weak self] ip in
            guard let self, let ip else { return }
            self.currentIPv4 = ip
        } onFailure: { [weak self] in
            self?.updateStatus("Failed")
        }
    }

    func openLogsFolder() {
        ensureLogsDirectory()
        NSWorkspace.shared.open(logsDirectoryURL)
    }

    func openLatestLog() {
        let candidates = [
            currentLogFileURL,
            latestLog(in: runtimeLogsURL),
            latestLog(in: logsDirectoryURL),
        ].compactMap { $0 }

        guard let target = candidates.first else {
            showAlert(title: "No Log Found", message: "No log file is available yet.")
            return
        }
        NSWorkspace.shared.open(target)
    }

    func setPreferTCP443(_ enabled: Bool) {
        preferTCP443 = enabled
        if enabled {
            preferUDP = false
        }
    }

    func setPreferUDP(_ enabled: Bool) {
        preferUDP = enabled
        if enabled {
            preferTCP443 = false
        }
    }

    private func ensureLogsDirectory() {
        try? FileManager.default.createDirectory(
            at: logsDirectoryURL,
            withIntermediateDirectories: true
        )
    }

    private func findOpenVPNBinary() -> URL? {
        let candidates = [
            bundledResourcesURL?.appendingPathComponent("openvpn/openvpn"),
            URL(fileURLWithPath: "/opt/homebrew/sbin/openvpn"),
            URL(fileURLWithPath: "/opt/homebrew/opt/openvpn/sbin/openvpn"),
            URL(fileURLWithPath: "/usr/local/sbin/openvpn"),
            URL(fileURLWithPath: "/usr/local/opt/openvpn/sbin/openvpn"),
        ]

        for candidate in candidates.compactMap({ $0 }) {
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private func configureProcess(_ process: Process, scriptURL: URL, countryCode: String) {
        if dryRun {
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = buildPythonArguments(
                scriptURL: scriptURL,
                countryCode: countryCode,
                includeConnect: false,
                outputBaseDir: nil
            )
            process.environment = buildEnvironment(outputBaseDir: repoRootURL.path)
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            stdoutPipe.fileHandleForReading.readabilityHandler = makePipeHandler()
            stderrPipe.fileHandleForReading.readabilityHandler = makePipeHandler()
            process.terminationHandler = { [weak self] process in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                Task { @MainActor in
                    self?.handleProcessTermination(process)
                }
            }
            return
        }

        let command = buildAppleScriptCommand(scriptURL: scriptURL, countryCode: countryCode)
        appendText("Real connect command prepared\n", to: launcherLogURL)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", command]
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        if let stdoutPipe = process.standardOutput as? Pipe {
            stdoutPipe.fileHandleForReading.readabilityHandler = makePipeHandler()
        }
        if let stderrPipe = process.standardError as? Pipe {
            stderrPipe.fileHandleForReading.readabilityHandler = makePipeHandler()
        }

        process.terminationHandler = { [weak self] process in
            if let stdoutPipe = process.standardOutput as? Pipe {
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
            }
            if let stderrPipe = process.standardError as? Pipe {
                stderrPipe.fileHandleForReading.readabilityHandler = nil
            }
            Task { @MainActor in
                self?.handleProcessTermination(process)
            }
        }
    }

    private func buildPythonArguments(
        scriptURL: URL,
        countryCode: String,
        includeConnect: Bool,
        outputBaseDir: String?
    ) -> [String] {
        var arguments = [
            "python3",
            scriptURL.path,
            "--country",
            countryCode,
            "--top",
            String(topCandidates),
        ]
        if includeConnect {
            arguments.append("--connect")
        }
        if preferTCP443 {
            arguments.append("--prefer-tcp-443")
        }
        if preferUDP {
            arguments.append("--prefer-udp")
        }
        if let openvpnURL = findOpenVPNBinary() {
            arguments.append(contentsOf: ["--openvpn-path", openvpnURL.path])
        }
        if let outputBaseDir {
            arguments.append(contentsOf: ["--output-base-dir", outputBaseDir])
        }
        return arguments
    }

    private func buildRealConnectShellCommand(scriptURL: URL, countryCode: String) -> String {
        let openvpnPath = findOpenVPNBinary()?.path ?? "/opt/homebrew/sbin/openvpn"
        let logPath = currentLogFileURL?.path ?? logsDirectoryURL.appendingPathComponent("swift-app.log").path
        let command = buildPythonArguments(
            scriptURL: scriptURL,
            countryCode: countryCode,
            includeConnect: true,
            outputBaseDir: runtimeBaseURL.path
        ).map(shellQuote).joined(separator: " ")

        return "cd \(shellQuote(repoRootURL.path)) && VPNGATE_OUTPUT_BASE_DIR=\(shellQuote(runtimeBaseURL.path)) VPNGATE_OPENVPN_PATH=\(shellQuote(openvpnPath)) PYTHONUNBUFFERED=1 \(command) >> \(shellQuote(logPath)) 2>&1"
    }

    private func buildAppleScriptCommand(scriptURL: URL, countryCode: String) -> String {
        let shellCommand = buildRealConnectShellCommand(scriptURL: scriptURL, countryCode: countryCode)
        return "do shell script \(appleScriptStringLiteral(shellCommand)) with administrator privileges"
    }

    private func runStopOpenVPNCommand(
        logURL: URL,
        nextCountryCode: String?,
        nextCountryName: String?,
        suppressAlert: Bool
    ) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "do shell script \"pkill openvpn\" with administrator privileges"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try process.run()
                process.waitUntilExit()
                Task { @MainActor in
                    self.appendText("Admin osascript returned\n", to: logURL)
                    if process.terminationStatus == 0 {
                        self.appendText("Stop command finished\n", to: logURL)
                        self.finalizeDisconnect(
                            nextCountryCode: nextCountryCode,
                            nextCountryName: nextCountryName,
                            suppressAlert: suppressAlert
                        )
                    } else {
                        self.appendText("Stop command failed\n", to: logURL)
                        self.updateStatus("Failed")
                        self.showAlert(title: "Disconnect Failed", message: "Failed to stop openvpn")
                    }
                }
            } catch {
                Task { @MainActor in
                    self.appendText("Error if any: \(error.localizedDescription)\n", to: logURL)
                    self.appendText("Stop command failed\n", to: logURL)
                    self.updateStatus("Failed")
                    self.showAlert(title: "Disconnect Failed", message: "Failed to stop openvpn")
                }
            }
        }
    }

    private func finalizeDisconnect(
        nextCountryCode: String?,
        nextCountryName: String?,
        suppressAlert: Bool
    ) {
        fetchCurrentIPv4 { [weak self] ip in
            guard let self else { return }
            if let ip {
                self.currentIPv4 = ip
            }
            self.connectedCountryCode = nil
            self.connectedCountryName = nil
            self.pendingCountryCode = nil
            self.pendingCountryName = nil
            self.didNotifyConnected = false
            self.updateStatus("Disconnected")

            if !suppressAlert {
                self.showAlert(title: "Disconnected", message: "Stop command sent")
            }
            if let nextCountryCode, let nextCountryName {
                self.connect(countryCode: nextCountryCode, countryName: nextCountryName)
            }
        } onFailure: { [weak self] in
            guard let self else { return }
            self.connectedCountryCode = nil
            self.connectedCountryName = nil
            self.updateStatus("Disconnected")
            if !suppressAlert {
                self.showAlert(title: "Disconnected", message: "Stop command sent")
            }
            if let nextCountryCode, let nextCountryName {
                self.connect(countryCode: nextCountryCode, countryName: nextCountryName)
            }
        }
    }

    private func buildEnvironment(outputBaseDir: String) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONUNBUFFERED"] = "1"
        environment["VPNGATE_OUTPUT_BASE_DIR"] = outputBaseDir
        if let openvpnURL = findOpenVPNBinary() {
            environment["VPNGATE_OPENVPN_PATH"] = openvpnURL.path
        }
        return environment
    }

    private func prepareRuntimeDirectories() {
        try? FileManager.default.createDirectory(
            at: runtimeGeneratedURL,
            withIntermediateDirectories: true
        )
        try? FileManager.default.createDirectory(
            at: runtimeLogsURL,
            withIntermediateDirectories: true
        )
        appendText("Prepared runtime directory: \(runtimeBaseURL.path)\n", to: launcherLogURL)
    }

    private func makePipeHandler() -> @Sendable (FileHandle) -> Void {
        { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in
                guard let self else { return }
                if let logURL = self.currentLogFileURL {
                    self.appendText(text, to: logURL)
                }
                self.detectStatusSignals(in: text)
            }
        }
    }

    private func startConnectionMonitor() {
        stopConnectionMonitor()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 1, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                self.pollConnectionState()
            }
        }
        monitorTimer = timer
        timer.resume()
    }

    private func stopConnectionMonitor() {
        monitorTimer?.cancel()
        monitorTimer = nil
        isCheckingIPv4 = false
    }

    private func pollConnectionState() {
        if let logURL = currentLogFileURL,
           let text = try? String(contentsOf: logURL, encoding: .utf8) {
            detectStatusSignals(in: text)
        }

        guard pendingCountryCode != nil, !isCheckingIPv4 else { return }
        isCheckingIPv4 = true
        fetchCurrentIPv4 { [weak self] ip in
            guard let self else { return }
            self.isCheckingIPv4 = false
            guard let ip else { return }
            let previous = self.currentIPv4
            self.currentIPv4 = ip
            if self.statusMessage.hasPrefix("Connecting"),
               let baseline = self.baselineIPv4,
               ip != baseline,
               ip != previous {
                self.markConnected()
            }
        } onFailure: { [weak self] in
            self?.isCheckingIPv4 = false
        }
    }

    private func fetchCurrentIPv4(
        onSuccess: @escaping @MainActor (String?) -> Void,
        onFailure: @escaping @MainActor () -> Void
    ) {
        let process = Process()
        let outputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-4", "https://ifconfig.me"]
        process.standardOutput = outputPipe
        process.standardError = Pipe()

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try process.run()
                process.waitUntilExit()
                let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
                let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                Task { @MainActor in
                    if process.terminationStatus == 0, !text.isEmpty {
                        onSuccess(text)
                    } else {
                        onFailure()
                    }
                }
            } catch {
                Task { @MainActor in
                    onFailure()
                }
            }
        }
    }

    private func detectStatusSignals(in text: String) {
        if text.contains("Initialization Sequence Completed") {
            markConnected()
            return
        }
        if text.contains("SIGTERM received") {
            updateStatus("Disconnected")
            return
        }
        if text.localizedCaseInsensitiveContains("error") || text.localizedCaseInsensitiveContains("failed") {
            updateStatus("Failed")
        }
    }

    private func markConnected() {
        guard let countryCode = pendingCountryCode, let countryName = pendingCountryName else { return }
        connectedCountryCode = countryCode
        connectedCountryName = countryName
        pendingCountryCode = nil
        pendingCountryName = nil
        updateStatus("Connected to \(countryName)")
        if !didNotifyConnected {
            didNotifyConnected = true
            showAlert(title: "Connected", message: "Connected. Check IPv4 with curl -4 if needed.")
        }
    }

    private func handleProcessTermination(_ process: Process) {
        currentProcess = nil
        isProcessRunning = false

        if process.terminationReason == .exit, process.terminationStatus == 0 {
            if dryRun {
                updateStatus("Idle")
            } else if statusMessage != "Disconnected", !statusMessage.hasPrefix("Connected to ") {
                updateStatus("Idle")
            }
        } else if process.terminationReason == .uncaughtSignal {
            updateStatus("Disconnected")
        } else {
            updateStatus("Failed")
            showAlert(title: "Connection failed", message: "Open Latest Log for details.")
        }
    }

    private func makeAppLogFileURL(countryCode: String) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let timestamp = formatter.string(from: Date())
        return logsDirectoryURL.appendingPathComponent("swift_app_\(countryCode)_\(timestamp).log")
    }

    private func appendText(_ text: String, to logURL: URL) {
        let data = Data(text.utf8)
        if FileManager.default.fileExists(atPath: logURL.path) {
            guard let handle = try? FileHandle(forWritingTo: logURL) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            return
        }
        try? data.write(to: logURL)
    }

    private func latestLog(in directory: URL) -> URL? {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        return urls
            .filter { $0.pathExtension == "log" }
            .sorted {
                let lhs = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rhs = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lhs > rhs
            }
            .first
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.runModal()
    }

    private func updateStatus(_ newStatus: String) {
        appendText("Status update requested: \(newStatus)\n", to: launcherLogURL)
        statusMessage = newStatus
        appendText("Status update applied: \(newStatus)\n", to: launcherLogURL)
    }

    private func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    private func appleScriptStringLiteral(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

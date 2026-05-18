import AppKit
import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var statusMessage = "Idle"
    @Published var lastIPv4: String?
    @Published var isProcessRunning = false
    @Published var dryRun = true

    private var currentProcess: Process?
    private var recentOutput = ""
    private var currentLogFileURL: URL?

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
        try? FileManager.default.createDirectory(
            at: logsDirectoryURL,
            withIntermediateDirectories: true
        )
        let logURL = logsDirectoryURL.appendingPathComponent("swift_app_launcher.log")
        appendText("VPNGateOneClick app started\n", to: logURL)
    }

    func disconnectIfNeededBeforeQuit() {
        currentProcess?.terminate()
    }

    func connect(countryCode: String) {
        guard currentProcess == nil else {
            statusMessage = "Failed"
            showAlert(title: "Connection failed", message: "A process is already running.")
            return
        }
        guard let scriptURL = bundledPythonScriptURL else {
            statusMessage = "Failed"
            showAlert(title: "Connection failed", message: "Bundled Python script is missing.")
            return
        }

        try? FileManager.default.createDirectory(
            at: logsDirectoryURL,
            withIntermediateDirectories: true
        )
        currentLogFileURL = makeAppLogFileURL(countryCode: countryCode)
        recentOutput = ""

        let process = Process()
        process.currentDirectoryURL = repoRootURL
        if !dryRun {
            prepareRuntimeDirectories()
        }
        configureProcess(
            process,
            scriptURL: scriptURL,
            countryCode: countryCode
        )

        do {
            try process.run()
            currentProcess = process
            isProcessRunning = true
            statusMessage = dryRun ? "Generating config..." : "Connecting..."
        } catch {
            statusMessage = "Failed"
            showAlert(title: "Connection failed", message: "Open Latest Log for details.")
        }
    }

    func disconnect() {
        let launcherLogURL = logsDirectoryURL.appendingPathComponent("swift_app_launcher.log")
        appendText("Disconnect clicked\n", to: launcherLogURL)
        statusMessage = "Disconnecting..."

        if let process = currentProcess {
            process.terminate()
            currentProcess = nil
            isProcessRunning = false
        }

        appendText("Attempting to stop openvpn\n", to: launcherLogURL)
        runStopOpenVPNCommand(logURL: launcherLogURL)
    }

    func checkIPv4() {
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
                        self.lastIPv4 = text
                        self.statusMessage = "IPv4 checked."
                    } else {
                        self.statusMessage = "IPv4 check failed."
                    }
                }
            } catch {
                Task { @MainActor in
                    self.statusMessage = "curl failed: \(error.localizedDescription)"
                }
            }
        }
    }

    func openLogsFolder() {
        try? FileManager.default.createDirectory(
            at: logsDirectoryURL,
            withIntermediateDirectories: true
        )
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

    func findOpenVPNBinary() -> URL? {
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
            process.arguments = buildDryRunArguments(scriptURL: scriptURL, countryCode: countryCode)
            process.environment = buildEnvironment()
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

        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", buildAppleScriptCommand(scriptURL: scriptURL, countryCode: countryCode)]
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

    private func buildDryRunArguments(scriptURL: URL, countryCode: String) -> [String] {
        var arguments = [
            "python3",
            scriptURL.path,
            "--country",
            countryCode,
            "--top",
            "3",
        ]

        if let openvpnURL = findOpenVPNBinary() {
            arguments.append(contentsOf: ["--openvpn-path", openvpnURL.path])
        }

        return arguments
    }

    private func buildRealConnectShellCommand(scriptURL: URL, countryCode: String) -> String {
        let openvpnPath = findOpenVPNBinary()?.path ?? "/opt/homebrew/sbin/openvpn"
        let logPath = currentLogFileURL?.path ?? logsDirectoryURL.appendingPathComponent("swift-app.log").path
        let arguments = [
            "python3",
            scriptURL.path,
            "--country",
            countryCode,
            "--top",
            "3",
            "--connect",
            "--openvpn-path",
            openvpnPath,
            "--output-base-dir",
            runtimeBaseURL.path,
        ]
        let command = arguments.map(shellQuote).joined(separator: " ")
        return "cd \(shellQuote(repoRootURL.path)) && VPNGATE_OUTPUT_BASE_DIR=\(shellQuote(runtimeBaseURL.path)) VPNGATE_OPENVPN_PATH=\(shellQuote(openvpnPath)) PYTHONUNBUFFERED=1 \(command) >> \(shellQuote(logPath)) 2>&1"
    }

    private func buildAppleScriptCommand(scriptURL: URL, countryCode: String) -> String {
        let shellCommand = buildRealConnectShellCommand(scriptURL: scriptURL, countryCode: countryCode)
        return "do shell script \(appleScriptStringLiteral(shellCommand)) with administrator privileges"
    }

    private func runStopOpenVPNCommand(logURL: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e",
            "do shell script \"pkill openvpn\" with administrator privileges",
        ]
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try process.run()
                process.waitUntilExit()
                Task { @MainActor in
                    if process.terminationStatus == 0 {
                        self.appendText("Stop command finished\n", to: logURL)
                        self.statusMessage = "Disconnected"
                        self.showAlert(
                            title: "Disconnected",
                            message: "Stop command sent"
                        )
                    } else {
                        self.appendText("Stop command failed\n", to: logURL)
                        self.statusMessage = "Failed"
                        self.showAlert(
                            title: "Disconnect Failed",
                            message: "Failed to stop openvpn"
                        )
                    }
                }
            } catch {
                Task { @MainActor in
                    self.appendText("Stop command failed\n", to: logURL)
                    self.statusMessage = "Failed"
                    self.showAlert(
                        title: "Disconnect Failed",
                        message: "Failed to stop openvpn"
                    )
                }
            }
        }
    }

    private func buildEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONUNBUFFERED"] = "1"
        environment["VPNGATE_OUTPUT_BASE_DIR"] = repoRootURL.path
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
        appendText(
            "Prepared runtime directory: \(runtimeBaseURL.path)\n",
            to: logsDirectoryURL.appendingPathComponent("swift_app_launcher.log")
        )
    }

    private func makePipeHandler() -> @Sendable (FileHandle) -> Void {
        { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                return
            }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in
                self?.appendToCurrentLog(text)
                self?.appendRecentOutput(text)
            }
        }
    }

    private func appendRecentOutput(_ text: String) {
        recentOutput += text
        let lines = recentOutput.split(separator: "\n", omittingEmptySubsequences: false)
        recentOutput = lines.suffix(12).joined(separator: "\n")
        detectStatusSignals(in: text)
    }

    private func handleProcessTermination(_ process: Process) {
        currentProcess = nil
        isProcessRunning = false

        if process.terminationReason == .exit, process.terminationStatus == 0 {
            if dryRun {
                statusMessage = "Idle"
            } else {
                if statusMessage != "Connected" && statusMessage != "Disconnected" {
                    statusMessage = "Idle"
                }
            }
        } else if process.terminationReason == .uncaughtSignal {
            statusMessage = "Disconnected"
        } else {
            statusMessage = "Failed"
            showAlert(title: "Connection failed", message: "Open Latest Log for details.")
        }
    }

    private func makeAppLogFileURL(countryCode: String) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let timestamp = formatter.string(from: Date())
        return logsDirectoryURL.appendingPathComponent(
            "swift_app_\(countryCode)_\(timestamp).log"
        )
    }

    private func appendToCurrentLog(_ text: String) {
        guard let logURL = currentLogFileURL else {
            return
        }
        appendText(text, to: logURL)
    }

    private func appendText(_ text: String, to logURL: URL) {
        let data = Data(text.utf8)
        if FileManager.default.fileExists(atPath: logURL.path) {
            guard let handle = try? FileHandle(forWritingTo: logURL) else {
                return
            }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            return
        }
        try? data.write(to: logURL)
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.runModal()
    }

    private func detectStatusSignals(in text: String) {
        if text.contains("Initialization Sequence Completed") {
            statusMessage = "Connected"
            showAlert(
                title: "Connected",
                message: "Connected. Check IPv4 with curl -4 if needed."
            )
            return
        }

        if text.contains("SIGTERM received") {
            statusMessage = "Disconnected"
            return
        }

        if text.localizedCaseInsensitiveContains("error")
            || text.localizedCaseInsensitiveContains("failed") {
            statusMessage = "Failed"
        }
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

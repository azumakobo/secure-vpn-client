import AppKit
import Foundation
import SwiftUI

enum AdminMode: String, CaseIterable {
    case askEveryTime
    case passwordlessSudo
    case developerManual

    var menuTitle: String {
        switch self {
        case .askEveryTime:
            return "Ask Every Time"
        case .passwordlessSudo:
            return "Use Passwordless Sudo if Configured"
        case .developerManual:
            return "Developer Manual Mode"
        }
    }
}

struct RealConnectContext: Sendable {
    let countryCode: String
    let countryName: String
    let scriptPath: String
    let repoRootPath: String
    let runtimeBasePath: String
    let runtimeGeneratedPath: String
    let openvpnPath: String
    let topCandidates: Int
    let candidateTimeout: Int
    let preferTCP443: Bool
    let preferUDP: Bool
    let strictExitCountryMode: Bool
    let adminMode: AdminMode
    let launcherLogPath: String
}

struct CountryAvailability: Equatable {
    let countryCode: String
    let countryName: String
    let totalCount: Int
    let tcpCount: Int
    let udpCount: Int
    let bestScore: Int
    let bestPing: Int
    let bestSpeed: Int
}

enum ConnectionState {
    case idle
    case preparing(requestedCountryCode: String, requestedCountryName: String)
    case connecting(requestedCountryCode: String, requestedCountryName: String)
    case connected(
        requestedCountryCode: String,
        requestedCountryName: String,
        exitIPv4: String,
        verifiedCountryCode: String?,
        openvpnPID: Int?
    )
    case disconnecting(openvpnPID: Int?)
    case disconnected
    case failed(message: String)
}

@MainActor
final class AppState: ObservableObject {
    @Published var statusMessage = "Idle"
    @Published var currentIPv4 = "Unknown"
    @Published var isProcessRunning = false
    @Published var dryRun = true
    @Published var topCandidates = 10
    @Published var candidateTimeout = 20
    @Published var preferTCP443 = false
    @Published var preferUDP = false
    @Published var strictExitCountryMode = true
    @Published var adminMode: AdminMode = .askEveryTime
    @Published var showUnavailableCountries = false
    @Published var requestedCountryCode: String?
    @Published var requestedCountryName: String?
    @Published var connectedCountryCode: String?
    @Published var connectedCountryName: String?
    @Published var verifiedExitCountryCode: String?
    @Published var openvpnPID: Int?
    @Published var countryAvailability: [String: CountryAvailability] = [:]
    @Published var availableCountries: [CountryAvailability] = []

    private var currentProcess: Process?
    private var currentLogFileURL: URL?
    private var currentOpenVPNLogURL: URL?
    private var baselineIPv4: String?
    private var pendingCountryCode: String?
    private var pendingCountryName: String?
    private var didNotifyConnected = false
    private var monitorConsumerTask: Task<Void, Never>?
    private var connectionState: ConnectionState = .idle
    private var failedRuntimeLogPath: String?
    private var acceptedConnectedRuntimeLogPath: String?

    private let sourceFileURL = URL(fileURLWithPath: #filePath)
    private let runtimeService = VPNRuntimeService()
    private let connectionMonitor = VPNConnectionMonitor()

    private var repoRootURL: URL {
        sourceFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private var logsDirectoryURL: URL {
        repoRootURL.appendingPathComponent("logs", isDirectory: true)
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
        runtimeService.removeRuntimePIDFiles()
        appendText("App started\n", to: launcherLogURL)
        appendText("Startup cleanup removed stale runtime pid files if present\n", to: launcherLogURL)
    }

    func logApplicationWillTerminate() {
        appendText("applicationWillTerminate\n", to: launcherLogURL)
    }

    func disconnectIfNeededBeforeQuit() {
        currentProcess?.terminate()
        stopConnectionMonitor()
    }

    func connect(countryCode: String, countryName: String) {
        appendText("Connect action received country=\(countryCode)\n", to: launcherLogURL)
        appendText(
            "connect requested countryName=\(countryName) countryCode=\(countryCode)\n",
            to: launcherLogURL
        )

        guard !isProcessRunning else {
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
        currentOpenVPNLogURL = nil
        didNotifyConnected = false
        pendingCountryCode = countryCode
        pendingCountryName = countryName
        requestedCountryCode = countryCode
        requestedCountryName = countryName
        connectedCountryCode = nil
        connectedCountryName = nil
        verifiedExitCountryCode = nil
        openvpnPID = nil
        baselineIPv4 = currentIPv4 == "Unknown" ? nil : currentIPv4

        if dryRun {
            startDryRun(scriptURL: scriptURL, countryCode: countryCode)
            return
        }

        connectionState = .preparing(requestedCountryCode: countryCode, requestedCountryName: countryName)
        updateStatus("Cleaning previous VPN...")
        startRealConnect(scriptURL: scriptURL, countryCode: countryCode, countryName: countryName)
    }

    func disconnect(
        nextCountryCode: String? = nil,
        nextCountryName: String? = nil,
        suppressAlert: Bool = false
    ) {
        appendText("Disconnect clicked\n", to: launcherLogURL)
        connectionState = .disconnecting(openvpnPID: openvpnPID)
        updateStatus("Disconnecting...")

        if let process = currentProcess {
            process.terminate()
            currentProcess = nil
        }
        isProcessRunning = false
        stopConnectionMonitor()

        let launcherLogPath = launcherLogURL.path
        let scriptPaths = runtimeCleanupScriptPaths(primaryScriptPath: bundledPythonScriptURL?.path)
        let adminMode = self.adminMode
        appendText("Attempting runtime-scoped cleanup for disconnect\n", to: launcherLogURL)

        DispatchQueue.global(qos: .utility).async {
            let report = self.runtimeService.performRuntimeCleanup(
                scriptPaths: scriptPaths,
                launcherLogPath: launcherLogPath,
                adminMode: adminMode
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .failed = report.result {
                    self.updateStatus("Disconnect Failed")
                    self.showAlert(title: "Disconnect Failed", message: "Failed to stop runtime VPN process")
                    return
                }
                self.finalizeDisconnect(
                    nextCountryCode: nextCountryCode,
                    nextCountryName: nextCountryName,
                    suppressAlert: suppressAlert
                )
            }
        }
    }

    func checkIPv4() {
        refreshExitVerification(showAlertOnSuccess: true)
    }

    func performForceCleanup() {
        appendText("Force cleanup requested\n", to: launcherLogURL)
        stopConnectionMonitor()
        currentProcess?.terminate()
        currentProcess = nil
        updateStatus("Cleaning previous VPN...")
        let launcherLogPath = launcherLogURL.path
        let scriptPaths = runtimeCleanupScriptPaths(primaryScriptPath: bundledPythonScriptURL?.path)
        let adminMode = self.adminMode

        DispatchQueue.global(qos: .utility).async {
            let report = self.runtimeService.performRuntimeCleanup(
                scriptPaths: scriptPaths,
                launcherLogPath: launcherLogPath,
                adminMode: adminMode
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.appendText(
                    "cleanup verification remainingOpenVPN=\(report.remainingOpenVPN) remainingWrapper=\(report.remainingWrapper)\n",
                    to: self.launcherLogURL
                )
                let resultLabel: String
                switch report.result {
                case .success:
                    resultLabel = "success"
                case .warning:
                    resultLabel = "warning"
                case .failed:
                    resultLabel = "failed"
                }
                self.appendText("pre-connect cleanup result=\(resultLabel)\n", to: self.launcherLogURL)
                self.resetRuntimeConnectionState()
                switch report.result {
                case .success:
                    self.updateStatus("Cleanup completed")
                case .warning:
                    self.updateStatus("Cleanup completed with warnings")
                case .failed:
                    self.updateStatus("Cleanup failed: remaining runtime process found")
                }
            }
        }
    }

    private func refreshExitVerification(showAlertOnSuccess: Bool = false) {
        fetchCurrentIPv4 { [weak self] ip in
            guard let self, let ip else { return }
            self.currentIPv4 = ip
            self.fetchExitCountryCode { countryCode in
                self.verifiedExitCountryCode = countryCode
                if showAlertOnSuccess {
                    let suffix = countryCode.map { "\nExit Country: \($0)" } ?? ""
                    self.showAlert(title: "Current IPv4", message: "\(ip)\(suffix)")
                }
            }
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
            runtimeService.latestLog(in: runtimeService.logsURL),
            currentOpenVPNLogURL,
            latestLog(in: logsDirectoryURL),
            currentLogFileURL,
            launcherLogURL,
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

    func setStrictExitCountryMode(_ enabled: Bool) {
        strictExitCountryMode = enabled
    }

    func setAdminMode(_ mode: AdminMode) {
        adminMode = mode
    }

    func setTopCandidates(_ value: Int) {
        topCandidates = value
    }

    func setCandidateTimeout(_ value: Int) {
        candidateTimeout = value
    }

    func refreshServerList() {
        guard let scriptURL = bundledPythonScriptURL else {
            updateStatus("Failed")
            showAlert(title: "Refresh Failed", message: "Bundled Python script is missing.")
            return
        }
        let preservedStatus = statusMessage
        updateStatus("Refreshing server list...")
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.currentDirectoryURL = repoRootURL
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = buildCountryStatsArguments(scriptURL: scriptURL)
        process.environment = buildEnvironment(outputBaseDir: repoRootURL.path)
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try process.run()
                process.waitUntilExit()
                let stdout = String(
                    decoding: outputPipe.fileHandleForReading.readDataToEndOfFile(),
                    as: UTF8.self
                )
                let stderr = String(
                    decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(),
                    as: UTF8.self
                )
                Task { @MainActor in
                    if process.terminationStatus == 0 {
                        let parsedCountries = self.parseCountryStats(stdout)
                        self.availableCountries = parsedCountries
                        self.countryAvailability = Dictionary(
                            uniqueKeysWithValues: parsedCountries.map { ($0.countryCode, $0) }
                        )
                        self.updateStatus(preservedStatus == "Refreshing server list..." ? "Idle" : preservedStatus)
                    } else {
                        self.appendText(stderr, to: self.launcherLogURL)
                        self.updateStatus("Failed")
                        self.showAlert(
                            title: "Refresh Failed",
                            message: "Could not refresh server list from VPN Gate."
                        )
                    }
                }
            } catch {
                Task { @MainActor in
                    self.appendText("Error if any: \(error.localizedDescription)\n", to: self.launcherLogURL)
                    self.updateStatus("Failed")
                    self.showAlert(title: "Refresh Failed", message: "Could not refresh server list.")
                }
            }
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

    private func startDryRun(scriptURL: URL, countryCode: String) {
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        process.currentDirectoryURL = repoRootURL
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
                self?.handleDryRunTermination(process)
            }
        }

        currentProcess = process
        isProcessRunning = true
        updateStatus("Generating config...")

        do {
            try process.run()
        } catch {
            appendText("Error if any: \(error.localizedDescription)\n", to: launcherLogURL)
            currentProcess = nil
            isProcessRunning = false
            updateStatus("Failed")
            showAlert(title: "Connection failed", message: "Open Latest Log for details.")
        }
    }

    private func startRealConnect(scriptURL: URL, countryCode: String, countryName: String) {
        currentProcess = nil
        isProcessRunning = true

        let context = buildRealConnectContext(
            scriptURL: scriptURL,
            countryCode: countryCode,
            countryName: countryName
        )
        let runtimeService = self.runtimeService
        let listedCount = countryAvailability[countryCode]?.totalCount ?? 0
        let triedCount = min(listedCount > 0 ? listedCount : context.topCandidates, context.topCandidates)
        let pythonArgsDescription = describePythonConnectArguments(context: context)
        let baselineIPv4 = self.baselineIPv4
        let scriptPaths = runtimeCleanupScriptPaths(primaryScriptPath: context.scriptPath)

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                VPNRuntimeService.appendText("Background real connect started\n", toPath: context.launcherLogPath)
                VPNRuntimeService.appendText("pre-connect cleanup started\n", toPath: context.launcherLogPath)
                let cleanupReport = runtimeService.performRuntimeCleanup(
                    scriptPaths: scriptPaths,
                    launcherLogPath: context.launcherLogPath,
                    adminMode: context.adminMode
                )
                VPNRuntimeService.appendText(
                    "cleanup verification remainingOpenVPN=\(cleanupReport.remainingOpenVPN) remainingWrapper=\(cleanupReport.remainingWrapper)\n",
                    toPath: context.launcherLogPath
                )
                switch cleanupReport.result {
                case .success:
                    VPNRuntimeService.appendText("pre-connect cleanup result=success\n", toPath: context.launcherLogPath)
                    VPNRuntimeService.appendText("cleanup did not block connection\n", toPath: context.launcherLogPath)
                case .warning:
                    VPNRuntimeService.appendText("pre-connect cleanup result=warning\n", toPath: context.launcherLogPath)
                    VPNRuntimeService.appendText("proceeding with connection despite cleanup verification warning\n", toPath: context.launcherLogPath)
                    VPNRuntimeService.appendText("cleanup did not block connection\n", toPath: context.launcherLogPath)
                case .failed:
                    VPNRuntimeService.appendText("pre-connect cleanup result=failed\n", toPath: context.launcherLogPath)
                    VPNRuntimeService.appendText("cleanup blocked connection because remaining process exists\n", toPath: context.launcherLogPath)
                    Task { @MainActor in
                        self.resetRuntimeConnectionState(clearRequest: false)
                        self.connectionState = .failed(message: "Runtime cleanup failed")
                        self.updateStatus("Failed: runtime cleanup did not complete. Use Force Cleanup and open the latest log.")
                    }
                    return
                }
                Task { @MainActor in
                    self.updateStatus("Cleanup completed")
                }
                if context.adminMode == .developerManual {
                    try runtimeService.prepareRuntimeDirectories()
                    let runtimeLogURL = runtimeService.makeRuntimeProcessLogURL(countryCode: countryCode)
                    let ovpnPath = try Self.generateDeveloperManualArtifacts(
                        context: context,
                        runtimeLogURL: runtimeLogURL
                    )
                    let manualCommand = "\(context.openvpnPath) --config \(ovpnPath)"
                    Task { @MainActor in
                        self.currentOpenVPNLogURL = runtimeLogURL
                        self.isProcessRunning = false
                        self.connectionState = .idle
                        self.updateStatus("Manual mode ready for \(countryName)")
                        self.showAlert(
                            title: "Developer Manual Mode",
                            message: "Generated .ovpn and command:\n\(manualCommand)"
                        )
                    }
                    return
                }
                try runtimeService.prepareRuntimeDirectories()
                let runtimeLogURL = runtimeService.makeRuntimeProcessLogURL(countryCode: countryCode)
                VPNRuntimeService.appendText(
                    "country=\(countryCode) listedCandidates=\(listedCount)\n",
                    toPath: context.launcherLogPath
                )
                VPNRuntimeService.appendText(
                    "topCandidates=\(context.topCandidates)\n",
                    toPath: context.launcherLogPath
                )
                VPNRuntimeService.appendText(
                    "triedCandidates=\(triedCount)\n",
                    toPath: context.launcherLogPath
                )
                VPNRuntimeService.appendText(
                    "python args: \(pythonArgsDescription)\n",
                    toPath: context.launcherLogPath
                )
                VPNRuntimeService.appendText(
                    "openvpnPath=\(context.openvpnPath)\n",
                    toPath: context.launcherLogPath
                )
                VPNRuntimeService.appendText(
                    "environment VPNGATE_OPENVPN_PATH=\(context.openvpnPath)\n",
                    toPath: context.launcherLogPath
                )
                try runtimeService.writePythonConnectRunScript(
                    scriptPath: context.scriptPath,
                    countryCode: countryCode,
                    topCandidates: context.topCandidates,
                    candidateTimeout: context.candidateTimeout,
                    preferTCP443: context.preferTCP443,
                    preferUDP: context.preferUDP,
                    strictExitCountry: context.strictExitCountryMode,
                    openvpnPath: context.openvpnPath,
                    outputBaseDir: context.runtimeBasePath,
                    logPath: runtimeLogURL.path
                )
                VPNRuntimeService.appendText("Runtime script written\n", toPath: context.launcherLogPath)
                VPNRuntimeService.appendText("pid file path: \(runtimeService.pidURL.path)\n", toPath: context.launcherLogPath)
                VPNRuntimeService.appendText("wrapper pid file path: \(runtimeService.wrapperPIDURL.path)\n", toPath: context.launcherLogPath)

                let launchResult = VPNRuntimeService.runPrivilegedShellCommandSync(
                    shellCommand: VPNRuntimeService.shellQuote(runtimeService.runScriptURL.path),
                    launcherLogPath: context.launcherLogPath,
                    adminMode: context.adminMode,
                    successLog: "Admin osascript returned\n",
                    failureLog: "Error if any: failed to start admin script\n"
                )
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if launchResult.succeeded {
                        self.currentOpenVPNLogURL = runtimeLogURL
                        self.pendingCountryCode = countryCode
                        self.pendingCountryName = countryName
                        self.connectionState = .connecting(
                            requestedCountryCode: countryCode,
                            requestedCountryName: countryName
                        )
                        self.updateStatus("Connecting to \(countryName)...")
                        self.startConnectionMonitor(
                            countryCode: countryCode,
                            countryName: countryName,
                            preConnectIPv4: baselineIPv4,
                            openvpnLogPath: runtimeLogURL.path
                        )
                    } else {
                        self.resetRuntimeConnectionState(clearRequest: false)
                        self.connectedCountryCode = nil
                        self.connectedCountryName = nil
                        self.connectionState = .failed(message: "Failed to start admin script")
                        self.updateStatus("Failed")
                        self.showAlert(
                            title: "Connection failed",
                            message: launchResult.message ?? "Open Latest Log for details."
                        )
                    }
                }
            } catch {
                VPNRuntimeService.appendText(
                    "Background real connect error: \(error.localizedDescription)\n",
                    toPath: context.launcherLogPath
                )
                Task { @MainActor in
                    self.resetRuntimeConnectionState(clearRequest: false)
                    self.connectionState = .failed(message: "Background real connect failed")
                    self.updateStatus("Failed")
                    self.showAlert(title: "Connection failed", message: "Open Latest Log for details.")
                }
            }
        }
    }

    private func buildRealConnectContext(
        scriptURL: URL,
        countryCode: String,
        countryName: String
    ) -> RealConnectContext {
        let context = RealConnectContext(
            countryCode: countryCode,
            countryName: countryName,
            scriptPath: scriptURL.path,
            repoRootPath: repoRootURL.path,
            runtimeBasePath: runtimeService.baseURL.path,
            runtimeGeneratedPath: runtimeService.generatedURL.path,
            openvpnPath: findOpenVPNBinary()?.path ?? "/opt/homebrew/sbin/openvpn",
            topCandidates: topCandidates,
            candidateTimeout: candidateTimeout,
            preferTCP443: preferTCP443,
            preferUDP: preferUDP,
            strictExitCountryMode: strictExitCountryMode,
            adminMode: adminMode,
            launcherLogPath: launcherLogURL.path
        )
        appendText("RealConnectContext built on main actor\n", to: launcherLogURL)
        return context
    }

    private nonisolated static func generateRuntimeOVPN(context: RealConnectContext) throws {
        let process = Process()
        process.currentDirectoryURL = URL(fileURLWithPath: context.repoRootPath, isDirectory: true)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = buildPythonArguments(context: context, includeConnect: false)
        process.environment = buildEnvironment(context: context)
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        VPNRuntimeService.appendText("before starting real connect\n", toPath: context.launcherLogPath)
        try process.run()
        process.waitUntilExit()
        VPNRuntimeService.appendText("after starting real connect scaffold\n", toPath: context.launcherLogPath)

        if process.terminationStatus != 0 {
            throw NSError(domain: "VPNGateOneClick", code: Int(process.terminationStatus), userInfo: nil)
        }
    }

    private func startConnectionMonitor(
        countryCode: String,
        countryName: String,
        preConnectIPv4: String?,
        openvpnLogPath: String
    ) {
        stopConnectionMonitor()
        failedRuntimeLogPath = nil
        acceptedConnectedRuntimeLogPath = nil
        let context = ConnectionMonitorContext(
            countryCode: countryCode,
            countryName: countryName,
            preConnectIPv4: preConnectIPv4,
            openvpnLogPath: openvpnLogPath,
            pidPath: runtimeService.pidURL.path,
            wrapperPIDPath: runtimeService.wrapperPIDURL.path,
            launcherLogPath: launcherLogURL.path,
            topCandidates: topCandidates,
            pollIntervalSeconds: 2,
            startedAt: Date()
        )
        appendText("monitor context created\n", to: launcherLogURL)
        let stream = connectionMonitor.start(context: context)
        monitorConsumerTask = Task { [weak self] in
            for await event in stream {
                await MainActor.run {
                    self?.applyMonitorEvent(event)
                }
            }
        }
    }

    private func stopConnectionMonitor() {
        monitorConsumerTask?.cancel()
        monitorConsumerTask = nil
        connectionMonitor.stop(launcherLogPath: launcherLogURL.path)
    }

    private func applyMonitorEvent(_ event: MonitorEvent) {
        switch event {
        case .connected(let requestedCountryCode, let requestedCountryName, let exitIPv4, let verifiedCountryCode, let openvpnPID, let sourceLogPath):
            guard currentOpenVPNLogURL?.path == sourceLogPath else {
                appendText("monitor event ignored because log path is stale\n", to: launcherLogURL)
                return
            }
            guard failedRuntimeLogPath != sourceLogPath else {
                appendText("monitor event: connected ignored after failed result\n", to: launcherLogURL)
                return
            }
            appendText("monitor connected accepted from current log\n", to: launcherLogURL)
            let resolvedIPv4 = exitIPv4 ?? currentIPv4
            currentIPv4 = resolvedIPv4
            self.verifiedExitCountryCode = verifiedCountryCode
            self.openvpnPID = openvpnPID
            self.connectedCountryCode = requestedCountryCode
            self.connectedCountryName = requestedCountryName
            self.requestedCountryCode = requestedCountryCode
            self.requestedCountryName = requestedCountryName
            pendingCountryCode = nil
            pendingCountryName = nil
            isProcessRunning = false
            acceptedConnectedRuntimeLogPath = sourceLogPath
            connectionState = .connected(
                requestedCountryCode: requestedCountryCode,
                requestedCountryName: requestedCountryName,
                exitIPv4: resolvedIPv4,
                verifiedCountryCode: verifiedCountryCode,
                openvpnPID: openvpnPID
            )
            if let verifiedCountryCode, verifiedCountryCode != requestedCountryCode {
                updateStatus("Connected, requested \(requestedCountryName), exit appears \(verifiedCountryCode)")
            } else {
                updateStatus("Connected to \(requestedCountryName)")
            }
            refreshExitVerification()
            stopConnectionMonitor()
            if !didNotifyConnected {
                didNotifyConnected = true
                showAlert(title: "Connected", message: "Connected. Check IPv4 with curl -4 if needed.")
            }
        case .disconnected(let ip):
            appendText("monitor event: disconnected\n", to: launcherLogURL)
            if let ip {
                currentIPv4 = ip
            }
            connectedCountryCode = nil
            connectedCountryName = nil
            requestedCountryCode = nil
            requestedCountryName = nil
            verifiedExitCountryCode = nil
            openvpnPID = nil
            pendingCountryCode = nil
            pendingCountryName = nil
            isProcessRunning = false
            connectionState = .disconnected
            updateStatus("Disconnected")
            stopConnectionMonitor()
        case .failed(let message, let sourceLogPath, let isExplicitResult):
            guard currentOpenVPNLogURL?.path == sourceLogPath else {
                appendText("monitor event ignored because log path is stale\n", to: launcherLogURL)
                return
            }
            guard acceptedConnectedRuntimeLogPath != sourceLogPath else {
                appendText("monitor failed ignored because connected already accepted\n", to: launcherLogURL)
                return
            }
            if !isExplicitResult, let pid = readOpenVPNPID(), confirmPIDAlive(pid) {
                appendText("monitor failed ignored because openvpn pid is still alive\n", to: launcherLogURL)
                return
            }
            if runtimeLogShowsConnectionSuccess(atPath: sourceLogPath) {
                appendText("monitor failed ignored because runtime log shows connection success\n", to: launcherLogURL)
                return
            }
            appendText("monitor failed accepted from current log\n", to: launcherLogURL)
            failedRuntimeLogPath = sourceLogPath
            connectedCountryCode = nil
            connectedCountryName = nil
            verifiedExitCountryCode = nil
            openvpnPID = nil
            pendingCountryCode = nil
            pendingCountryName = nil
            isProcessRunning = false
            didNotifyConnected = false
            connectionState = .failed(message: message)
            updateStatus(message.hasPrefix("Failed") ? message : "Failed: \(message)")
            stopConnectionMonitor()
            refreshExitVerificationAfterFailure()
            showAlert(title: "Connection failed", message: message)
        case .logUpdated:
            break
        case .timeout:
            appendText("monitor event: failed\n", to: launcherLogURL)
            updateStatus("Failed")
            showAlert(title: "Connection failed", message: "Connection monitoring timed out.")
            stopConnectionMonitor()
        case .stillConnecting(let ip):
            if let ip {
                currentIPv4 = ip
            }
            if let countryName = pendingCountryName ?? connectedCountryName {
                connectionState = .connecting(
                    requestedCountryCode: pendingCountryCode ?? requestedCountryCode ?? "",
                    requestedCountryName: countryName
                )
                updateStatus("Connecting to \(countryName)...")
            }
        }
    }

    private func finalizeDisconnect(
        nextCountryCode: String?,
        nextCountryName: String?,
        suppressAlert: Bool
    ) {
        let pidToConfirm = openvpnPID ?? readOpenVPNPID()
        confirmProcessStopped(pidToConfirm) { [weak self] stopped in
            guard let self else { return }
            self.appendText("Disconnect process check pid=\(pidToConfirm.map(String.init) ?? "none") stopped=\(stopped)\n", to: self.launcherLogURL)
            self.runtimeService.removePIDFile()
            self.connectedCountryCode = nil
            self.connectedCountryName = nil
            self.requestedCountryCode = nil
            self.requestedCountryName = nil
            self.verifiedExitCountryCode = nil
            self.openvpnPID = nil
            self.pendingCountryCode = nil
            self.pendingCountryName = nil
            self.didNotifyConnected = false
            self.connectionState = .disconnected
            self.fetchCurrentIPv4 { [weak self] ip in
                guard let self else { return }
                if let ip {
                    self.currentIPv4 = ip
                }
                self.fetchExitCountryCode { [weak self] countryCode in
                    guard let self else { return }
                    self.verifiedExitCountryCode = countryCode
                    self.isProcessRunning = false
                    self.updateStatus("Disconnected")
                    if !suppressAlert {
                        self.showAlert(title: "Disconnected", message: "Stop command sent")
                    }
                    if let nextCountryCode, let nextCountryName {
                        self.connect(countryCode: nextCountryCode, countryName: nextCountryName)
                    }
                }
            } onFailure: { [weak self] in
                guard let self else { return }
                self.isProcessRunning = false
                self.updateStatus("Disconnected")
                if !suppressAlert {
                    self.showAlert(title: "Disconnected", message: "Stop command sent")
                }
                if let nextCountryCode, let nextCountryName {
                    self.connect(countryCode: nextCountryCode, countryName: nextCountryName)
                }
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

    private nonisolated static func buildPythonArguments(context: RealConnectContext, includeConnect: Bool) -> [String] {
        var arguments = [
            "python3",
            context.scriptPath,
            "--country",
            context.countryCode,
            "--top",
            String(context.topCandidates),
            "--candidate-timeout",
            String(context.candidateTimeout),
        ]
        if includeConnect {
            arguments.append("--connect")
        }
        if context.preferTCP443 {
            arguments.append("--prefer-tcp-443")
        }
        if context.preferUDP {
            arguments.append("--prefer-udp")
        }
        if context.strictExitCountryMode {
            arguments.append("--strict-exit-country")
        }
        arguments.append(contentsOf: ["--openvpn-path", context.openvpnPath])
        arguments.append(contentsOf: ["--pid-file", "/tmp/vpngate-oneclick-runtime/openvpn.pid"])
        arguments.append(contentsOf: ["--wrapper-pid-file", "/tmp/vpngate-oneclick-runtime/wrapper.pid"])
        arguments.append(contentsOf: ["--output-base-dir", context.runtimeBasePath])
        return arguments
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

    private nonisolated static func buildEnvironment(context: RealConnectContext) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONUNBUFFERED"] = "1"
        environment["VPNGATE_OUTPUT_BASE_DIR"] = context.runtimeBasePath
        environment["VPNGATE_OPENVPN_PATH"] = context.openvpnPath
        return environment
    }

    private func buildCountryStatsArguments(scriptURL: URL) -> [String] {
        var arguments = ["python3", scriptURL.path, "--list-country-stats"]
        if preferTCP443 {
            arguments.append("--prefer-tcp-443")
        }
        if preferUDP {
            arguments.append("--prefer-udp")
        }
        return arguments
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
            }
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

    private func fetchExitCountryCode(onSuccess: @escaping @MainActor (String?) -> Void) {
        let process = Process()
        let outputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-4", "https://ipinfo.io/country"]
        process.standardOutput = outputPipe
        process.standardError = Pipe()

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try process.run()
                process.waitUntilExit()
                let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
                let text = String(decoding: data, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased()
                Task { @MainActor in
                    onSuccess(text.isEmpty ? nil : text)
                }
            } catch {
                Task { @MainActor in
                    onSuccess(nil)
                }
            }
        }
    }

    private func confirmProcessStopped(
        _ pid: Int?,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        guard let pid else {
            completion(true)
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-p", String(pid)]
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try process.run()
                process.waitUntilExit()
                Task { @MainActor in
                    completion(process.terminationStatus != 0)
                }
            } catch {
                Task { @MainActor in
                    completion(true)
                }
            }
        }
    }

    private func readOpenVPNPID() -> Int? {
        guard let text = try? String(contentsOf: runtimeService.pidURL, encoding: .utf8) else {
            return nil
        }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func runtimeCleanupScriptPaths(primaryScriptPath: String?) -> [String] {
        var scriptPaths: [String] = []
        if let primaryScriptPath {
            scriptPaths.append(primaryScriptPath)
        }
        scriptPaths.append(repoRootURL.appendingPathComponent("vpngate_connect.py").path)
        return Array(Set(scriptPaths))
    }

    private nonisolated static func generateDeveloperManualArtifacts(
        context: RealConnectContext,
        runtimeLogURL: URL
    ) throws -> String {
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.currentDirectoryURL = URL(fileURLWithPath: context.repoRootPath, isDirectory: true)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = AppState.buildPythonArguments(context: context, includeConnect: false)
        process.environment = AppState.buildEnvironment(context: context)
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()
        let stdout = String(decoding: outputPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderr = String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        VPNRuntimeService.appendText(stdout, toPath: runtimeLogURL.path)
        VPNRuntimeService.appendText(stderr, toPath: runtimeLogURL.path)
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "VPNGateOneClick", code: Int(process.terminationStatus), userInfo: nil)
        }
        let generatedURL = URL(fileURLWithPath: context.runtimeGeneratedPath, isDirectory: true)
        guard let ovpnURL = VPNRuntimeService().latestFile(in: generatedURL, pathExtension: "ovpn") else {
            throw NSError(domain: "VPNGateOneClick", code: 1, userInfo: nil)
        }
        return ovpnURL.path
    }

    private func resetRuntimeConnectionState(clearRequest: Bool = true) {
        runtimeService.removeRuntimePIDFiles()
        currentProcess = nil
        currentOpenVPNLogURL = nil
        failedRuntimeLogPath = nil
        acceptedConnectedRuntimeLogPath = nil
        connectedCountryCode = nil
        connectedCountryName = nil
        if clearRequest {
            requestedCountryCode = nil
            requestedCountryName = nil
        }
        verifiedExitCountryCode = nil
        openvpnPID = nil
        pendingCountryCode = nil
        pendingCountryName = nil
        didNotifyConnected = false
        isProcessRunning = false
        stopConnectionMonitor()
        connectionState = .idle
    }

    private func refreshExitVerificationAfterFailure() {
        fetchCurrentIPv4 { [weak self] ip in
            guard let self else { return }
            if let ip {
                self.currentIPv4 = ip
            }
            self.fetchExitCountryCode { [weak self] countryCode in
                guard let self else { return }
                self.verifiedExitCountryCode = countryCode
            }
        } onFailure: { }
    }

    private func confirmPIDAlive(_ pid: Int) -> Bool {
        kill(pid_t(pid), 0) == 0
    }

    private func runtimeLogShowsConnectionSuccess(atPath path: String) -> Bool {
        guard let logText = try? String(contentsOfFile: path, encoding: .utf8) else {
            return false
        }
        return logText.contains("VPNGATE_RESULT status=connected")
            || logText.contains("Initialization Sequence Completed")
    }

    private func handleDryRunTermination(_ process: Process) {
        currentProcess = nil
        isProcessRunning = false
        if process.terminationReason == .exit, process.terminationStatus == 0 {
            updateStatus("Idle")
        } else {
            updateStatus("Failed")
            showAlert(title: "Connection failed", message: "Open Latest Log for details.")
        }
    }

    private func appendText(_ text: String, to logURL: URL) {
        VPNRuntimeService.appendText(text, toPath: logURL.path)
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

    private func makeAppLogFileURL(countryCode: String) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let timestamp = formatter.string(from: Date())
        return logsDirectoryURL.appendingPathComponent("swift_app_\(countryCode)_\(timestamp).log")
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

    private func describePythonConnectArguments(context: RealConnectContext) -> String {
        AppState.buildPythonArguments(context: context, includeConnect: true).joined(separator: " ")
    }

    private func parseCountryStats(_ output: String) -> [CountryAvailability] {
        var items: [CountryAvailability] = []
        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("ログ:") {
                continue
            }
            let fields = line.split(separator: "\t").map(String.init)
            guard fields.count >= 5 else { continue }
            let item = CountryAvailability(
                countryCode: fields[0],
                countryName: fields[1],
                totalCount: Int(fields[2]) ?? 0,
                tcpCount: Int(fields[3]) ?? 0,
                udpCount: Int(fields[4]) ?? 0,
                bestScore: fields.count > 5 ? (Int(fields[5]) ?? 0) : 0,
                bestPing: fields.count > 6 ? (Int(fields[6]) ?? 0) : 0,
                bestSpeed: fields.count > 7 ? (Int(fields[7]) ?? 0) : 0
            )
            items.append(item)
        }
        return items
    }
}

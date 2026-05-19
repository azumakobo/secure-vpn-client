import Foundation
import Darwin

struct ConnectionMonitorContext: Sendable {
    let countryCode: String
    let countryName: String
    let preConnectIPv4: String?
    let openvpnLogPath: String
    let pidPath: String
    let wrapperPIDPath: String
    let launcherLogPath: String
    let topCandidates: Int
    let pollIntervalSeconds: UInt64
    let startedAt: Date
}

enum MonitorEvent: Sendable {
    case connected(
        requestedCountryCode: String,
        requestedCountryName: String,
        exitIPv4: String?,
        verifiedCountryCode: String?,
        openvpnPID: Int?,
        sourceLogPath: String
    )
    case disconnected(ip: String?)
    case failed(message: String, sourceLogPath: String, isExplicitResult: Bool)
    case logUpdated
    case timeout
    case stillConnecting(ip: String?)
}

final class VPNConnectionMonitor {
    private static let heuristicFailureDelaySeconds: TimeInterval = 25
    private var task: Task<Void, Never>?

    func start(context: ConnectionMonitorContext) -> AsyncStream<MonitorEvent> {
        stop(launcherLogPath: context.launcherLogPath)

        return AsyncStream { continuation in
            VPNRuntimeService.appendText("monitor started\n", toPath: context.launcherLogPath)
            let workerTask = Task.detached(priority: .utility) {
                var pollCount = 0
                while !Task.isCancelled {
                    do {
                        let event = try Self.poll(context: context, pollCount: pollCount)
                        continuation.yield(event)
                        switch event {
                        case .failed, .disconnected, .timeout:
                            continuation.finish()
                            return
                        default:
                            break
                        }
                    } catch {
                        VPNRuntimeService.appendText("monitor error: \(error.localizedDescription)\n", toPath: context.launcherLogPath)
                        continuation.yield(.failed(message: "Connection monitor error", sourceLogPath: context.openvpnLogPath, isExplicitResult: false))
                        break
                    }
                    pollCount += 1
                    if pollCount > 300 {
                        continuation.yield(.timeout)
                        break
                    }
                    try? await Task.sleep(nanoseconds: context.pollIntervalSeconds * 1_000_000_000)
                }
                continuation.finish()
            }
            self.task = workerTask

            continuation.onTermination = { _ in
                workerTask.cancel()
                VPNRuntimeService.appendText("monitor stopped\n", toPath: context.launcherLogPath)
            }
        }
    }

    func stop(launcherLogPath: String) {
        task?.cancel()
        task = nil
        VPNRuntimeService.appendText("monitor stopped\n", toPath: launcherLogPath)
    }

    private static func poll(context: ConnectionMonitorContext, pollCount: Int) throws -> MonitorEvent {
        let logText = (try? String(contentsOfFile: context.openvpnLogPath, encoding: .utf8)) ?? ""
        let currentIPv4 = currentIPv4Address()
        let pidExists = FileManager.default.fileExists(atPath: context.pidPath)
        let wrapperPIDExists = FileManager.default.fileExists(atPath: context.wrapperPIDPath)
        let openvpnPID = currentPID(from: context.pidPath)
        let wrapperPID = currentPID(from: context.wrapperPIDPath)
        let openvpnPIDAlive = openvpnPID.map(isPIDAlive)
        let wrapperPIDAlive = wrapperPID.map(isPIDAlive)
        let hasInitializationCompleted = logText.contains("Initialization Sequence Completed")
        let explicitResult = parseResultLine(from: logText)
        let hasExplicitConnectedResult = explicitResult?.status == "connected"
        let hasExplicitFailedResult = explicitResult?.status == "failed"
        let runtimeAgeSeconds = Date().timeIntervalSince(context.startedAt)

        if let result = explicitResult {
            if result.status == "connected" {
                return .connected(
                    requestedCountryCode: result.countryCode ?? context.countryCode,
                    requestedCountryName: context.countryName,
                    exitIPv4: result.exitIPv4 ?? currentIPv4,
                    verifiedCountryCode: result.verifiedCountryCode,
                    openvpnPID: result.openvpnPID,
                    sourceLogPath: context.openvpnLogPath
                )
            }
            if result.status == "failed" {
                return .failed(
                    message: failureMessage(from: result, context: context),
                    sourceLogPath: context.openvpnLogPath,
                    isExplicitResult: true
                )
            }
        }

        if let baseline = context.preConnectIPv4,
           let currentIPv4,
           currentIPv4 != baseline {
            VPNRuntimeService.appendText(
                "monitor observed IPv4 change before VPNGATE_RESULT; keeping state as still-connecting\n",
                toPath: context.launcherLogPath
            )
            return .stillConnecting(ip: currentIPv4)
        }

        if logText.localizedCaseInsensitiveContains("no server")
            || logText.localizedCaseInsensitiveContains("見つかりませんでした") {
            if shouldAcceptHeuristicFailure(
                hasInitializationCompleted: hasInitializationCompleted,
                hasExplicitConnectedResult: hasExplicitConnectedResult,
                hasExplicitFailedResult: hasExplicitFailedResult,
                runtimeAgeSeconds: runtimeAgeSeconds,
                openvpnPIDAlive: openvpnPIDAlive,
                wrapperPIDAlive: wrapperPIDAlive,
                launcherLogPath: context.launcherLogPath
            ) {
                return .failed(
                    message: "Failed: all \(context.topCandidates) \(context.countryName) candidates failed. Try Refresh Server List or increase Top Candidates.",
                    sourceLogPath: context.openvpnLogPath,
                    isExplicitResult: false
                )
            }
            return .logUpdated
        }

        if logText.localizedCaseInsensitiveContains("all ")
            && logText.localizedCaseInsensitiveContains(" candidates failed") {
            if shouldAcceptHeuristicFailure(
                hasInitializationCompleted: hasInitializationCompleted,
                hasExplicitConnectedResult: hasExplicitConnectedResult,
                hasExplicitFailedResult: hasExplicitFailedResult,
                runtimeAgeSeconds: runtimeAgeSeconds,
                openvpnPIDAlive: openvpnPIDAlive,
                wrapperPIDAlive: wrapperPIDAlive,
                launcherLogPath: context.launcherLogPath
            ) {
                return .failed(
                    message: "Failed: all \(context.topCandidates) \(context.countryName) candidates failed. Try Refresh Server List or increase Top Candidates.",
                    sourceLogPath: context.openvpnLogPath,
                    isExplicitResult: false
                )
            }
            return .logUpdated
        }

        if logText.localizedCaseInsensitiveContains("options error")
            || logText.localizedCaseInsensitiveContains("error:")
            || logText.localizedCaseInsensitiveContains("エラー:")
            || logText.localizedCaseInsensitiveContains("authentication failed")
            || logText.localizedCaseInsensitiveContains("tls error")
            || logText.localizedCaseInsensitiveContains("failed") {
            if shouldAcceptHeuristicFailure(
                hasInitializationCompleted: hasInitializationCompleted,
                hasExplicitConnectedResult: hasExplicitConnectedResult,
                hasExplicitFailedResult: hasExplicitFailedResult,
                runtimeAgeSeconds: runtimeAgeSeconds,
                openvpnPIDAlive: openvpnPIDAlive,
                wrapperPIDAlive: wrapperPIDAlive,
                launcherLogPath: context.launcherLogPath
            ) {
                return .failed(
                    message: "Failed: all \(context.topCandidates) \(context.countryName) candidates failed. Try Refresh Server List or increase Top Candidates.",
                    sourceLogPath: context.openvpnLogPath,
                    isExplicitResult: false
                )
            }
            return .logUpdated
        }

        if !pidExists && !wrapperPIDExists && pollCount > 1 {
            return .disconnected(ip: currentIPv4)
        }

        if !logText.isEmpty {
            return .logUpdated
        }

        return .stillConnecting(ip: currentIPv4)
    }

    private static func parseResultLine(from logText: String) -> (
        status: String,
        countryCode: String?,
        exitIPv4: String?,
        verifiedCountryCode: String?,
        openvpnPID: Int?,
        reason: String?,
        tried: Int?
    )? {
        let lines = logText.split(separator: "\n").reversed()
        for rawLine in lines {
            let line = String(rawLine)
            guard line.hasPrefix("VPNGATE_RESULT ") else { continue }
            let payload = String(line.dropFirst("VPNGATE_RESULT ".count))
            let mapping = parseKeyValuePayload(payload)
            guard let status = mapping["status"] else { continue }
            return (
                status: status,
                countryCode: mapping["country"],
                exitIPv4: mapping["ip"],
                verifiedCountryCode: mapping["verified_country"],
                openvpnPID: (mapping["openvpn_pid"] ?? mapping["pid"]).flatMap(Int.init),
                reason: mapping["reason"],
                tried: mapping["tried"].flatMap(Int.init)
            )
        }
        return nil
    }

    private static func failureMessage(
        from result: (
            status: String,
            countryCode: String?,
            exitIPv4: String?,
            verifiedCountryCode: String?,
            openvpnPID: Int?,
            reason: String?,
            tried: Int?
        ),
        context: ConnectionMonitorContext
    ) -> String {
        if let reason = result.reason,
           let countryCode = result.countryCode,
           reason == "no verified \(countryCode) exit found" {
            let tried = result.tried ?? context.topCandidates
            let lastExit = result.verifiedCountryCode ?? "Unknown"
            return "Failed: no verified \(countryCode) exit found. Tried \(tried) candidates. Last exit country: \(lastExit). Try disabling Strict Exit Country Mode or choose another country."
        }
        if let reason = result.reason,
           reason.hasPrefix("all ") {
            return "Failed: \(reason). Try Refresh Server List."
        }
        return result.reason ?? "Connection failed"
    }

    private static func parseKeyValuePayload(_ payload: String) -> [String: String] {
        let pattern = #"(\w+)=(".*?"|\S+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [:] }
        let nsrange = NSRange(payload.startIndex..<payload.endIndex, in: payload)
        var mapping: [String: String] = [:]
        for match in regex.matches(in: payload, range: nsrange) {
            guard match.numberOfRanges == 3,
                  let keyRange = Range(match.range(at: 1), in: payload),
                  let valueRange = Range(match.range(at: 2), in: payload) else {
                continue
            }
            let key = String(payload[keyRange])
            let value = String(payload[valueRange]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            mapping[key] = value
        }
        return mapping
    }

    private static func currentPID(from pidPath: String) -> Int? {
        guard let text = try? String(contentsOfFile: pidPath, encoding: .utf8) else { return nil }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func isPIDAlive(_ pid: Int) -> Bool {
        Darwin.kill(pid_t(pid), 0) == 0
    }

    private static func shouldAcceptHeuristicFailure(
        hasInitializationCompleted: Bool,
        hasExplicitConnectedResult: Bool,
        hasExplicitFailedResult: Bool,
        runtimeAgeSeconds: TimeInterval,
        openvpnPIDAlive: Bool?,
        wrapperPIDAlive: Bool?,
        launcherLogPath: String
    ) -> Bool {
        let openvpnAliveText = openvpnPIDAlive.map { $0 ? "true" : "false" } ?? "unknown"
        let wrapperAliveText = wrapperPIDAlive.map { $0 ? "true" : "false" } ?? "unknown"
        VPNRuntimeService.appendText(
            """
            heuristic failure check hasInitializationCompleted=\(hasInitializationCompleted) hasExplicitConnectedResult=\(hasExplicitConnectedResult) hasExplicitFailedResult=\(hasExplicitFailedResult) runtimeAgeSeconds=\(Int(runtimeAgeSeconds)) openvpnPIDAlive=\(openvpnAliveText) wrapperPIDAlive=\(wrapperAliveText)
            """,
            toPath: launcherLogPath
        )
        guard !hasExplicitConnectedResult else { return false }
        guard !hasInitializationCompleted else { return false }
        if hasExplicitFailedResult {
            return true
        }
        guard runtimeAgeSeconds >= heuristicFailureDelaySeconds else { return false }
        let openvpnStopped = openvpnPIDAlive != true
        let wrapperStopped = wrapperPIDAlive != true
        return openvpnStopped && wrapperStopped
    }

    private static func currentCountryCode() -> String? {
        let process = Process()
        let outputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-4", "https://ipinfo.io/country"]
        process.standardOutput = outputPipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text.uppercased()
        } catch {
            return nil
        }
    }

    private static func currentIPv4Address() -> String? {
        let process = Process()
        let outputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-4", "https://ifconfig.me"]
        process.standardOutput = outputPipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        } catch {
            return nil
        }
    }
}

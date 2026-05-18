import Foundation

struct ConnectionMonitorContext: Sendable {
    let countryCode: String
    let countryName: String
    let preConnectIPv4: String?
    let openvpnLogPath: String
    let pidPath: String
    let launcherLogPath: String
    let topCandidates: Int
    let pollIntervalSeconds: UInt64
}

enum MonitorEvent: Sendable {
    case connected(ip: String?)
    case disconnected(ip: String?)
    case failed(message: String)
    case logUpdated
    case timeout
    case stillConnecting(ip: String?)
}

final class VPNConnectionMonitor {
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
                    } catch {
                        VPNRuntimeService.appendText("monitor error: \(error.localizedDescription)\n", toPath: context.launcherLogPath)
                        continuation.yield(.failed(message: "Connection monitor error"))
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

        if logText.contains("Initialization Sequence Completed") {
            return .connected(ip: currentIPv4)
        }

        if let baseline = context.preConnectIPv4,
           let currentIPv4,
           currentIPv4 != baseline {
            return .connected(ip: currentIPv4)
        }

        if logText.localizedCaseInsensitiveContains("no server")
            || logText.localizedCaseInsensitiveContains("見つかりませんでした") {
            return .failed(message: "Failed: no OpenVPN server available for \(context.countryName)")
        }

        if logText.localizedCaseInsensitiveContains("all ")
            && logText.localizedCaseInsensitiveContains(" candidates failed") {
            return .failed(
                message: "Failed: all \(context.topCandidates) \(context.countryName) candidates failed. Try Refresh Server List or increase Top Candidates."
            )
        }

        if logText.localizedCaseInsensitiveContains("options error")
            || logText.localizedCaseInsensitiveContains("authentication failed")
            || logText.localizedCaseInsensitiveContains("tls error")
            || logText.localizedCaseInsensitiveContains("failed") {
            return .failed(
                message: "Failed: all \(context.topCandidates) \(context.countryName) candidates failed. Try Refresh Server List or increase Top Candidates."
            )
        }

        if !pidExists && pollCount > 1 {
            return .disconnected(ip: currentIPv4)
        }

        if !logText.isEmpty {
            return .logUpdated
        }

        return .stillConnecting(ip: currentIPv4)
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

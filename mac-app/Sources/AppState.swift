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

    private var bundledResourcesURL: URL? {
        Bundle.module.resourceURL?.appendingPathComponent("Resources", isDirectory: true)
    }

    private var bundledPythonScriptURL: URL? {
        bundledResourcesURL?.appendingPathComponent("vpngate_connect.py")
    }

    func connect(countryCode: String) {
        guard currentProcess == nil else {
            statusMessage = "A process is already running."
            return
        }
        guard let scriptURL = bundledPythonScriptURL else {
            statusMessage = "Bundled Python script is missing."
            return
        }

        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = buildPythonArguments(scriptURL: scriptURL, countryCode: countryCode)
        process.environment = buildEnvironment()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.currentDirectoryURL = repoRootURL

        stdoutPipe.fileHandleForReading.readabilityHandler = makePipeHandler()
        stderrPipe.fileHandleForReading.readabilityHandler = makePipeHandler()

        process.terminationHandler = { [weak self] process in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                self?.handleProcessTermination(process)
            }
        }

        do {
            try process.run()
            currentProcess = process
            isProcessRunning = true
            statusMessage = dryRun
                ? "Started dry-run for \(countryCode)"
                : "Started connect for \(countryCode)"
        } catch {
            statusMessage = "Failed to start Python engine: \(error.localizedDescription)"
        }
    }

    func disconnect() {
        guard let process = currentProcess else {
            statusMessage = "No running process."
            return
        }
        process.terminate()
        statusMessage = "Stopping process..."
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

    private func buildPythonArguments(scriptURL: URL, countryCode: String) -> [String] {
        var arguments = [
            "python3",
            scriptURL.path,
            "--country",
            countryCode,
            "--top",
            "3",
        ]

        if !dryRun {
            arguments.append("--connect")
        }

        if let openvpnURL = findOpenVPNBinary() {
            arguments.append(contentsOf: ["--openvpn-path", openvpnURL.path])
        }

        return arguments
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

    private func makePipeHandler() -> @Sendable (FileHandle) -> Void {
        { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                return
            }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in
                self?.appendRecentOutput(text)
            }
        }
    }

    private func appendRecentOutput(_ text: String) {
        recentOutput += text
        let lines = recentOutput.split(separator: "\n", omittingEmptySubsequences: false)
        recentOutput = lines.suffix(12).joined(separator: "\n")
        if let lastLine = recentOutput
            .split(separator: "\n", omittingEmptySubsequences: true)
            .last?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !lastLine.isEmpty {
            statusMessage = lastLine
        }
    }

    private func handleProcessTermination(_ process: Process) {
        currentProcess = nil
        isProcessRunning = false

        if process.terminationReason == .exit, process.terminationStatus == 0 {
            statusMessage = dryRun ? "Dry-run completed." : "Process exited normally."
        } else if process.terminationReason == .uncaughtSignal {
            statusMessage = "Process terminated by signal."
        } else {
            statusMessage = "Process exited with code \(process.terminationStatus)."
        }
    }
}

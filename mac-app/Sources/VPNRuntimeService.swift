import Foundation

struct VPNRuntimeService {
    let baseURL = URL(fileURLWithPath: "/tmp/vpngate-oneclick-runtime", isDirectory: true)

    var generatedURL: URL {
        baseURL.appendingPathComponent("generated", isDirectory: true)
    }

    var logsURL: URL {
        baseURL.appendingPathComponent("logs", isDirectory: true)
    }

    var runScriptURL: URL {
        baseURL.appendingPathComponent("run_openvpn.sh")
    }

    var pidURL: URL {
        baseURL.appendingPathComponent("openvpn.pid")
    }

    var wrapperPIDURL: URL {
        baseURL.appendingPathComponent("wrapper.pid")
    }

    func prepareRuntimeDirectories() throws {
        try FileManager.default.createDirectory(at: generatedURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: logsURL, withIntermediateDirectories: true)
    }

    func makeRuntimeProcessLogURL(countryCode: String) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let timestamp = formatter.string(from: Date())
        return logsURL.appendingPathComponent("connect_\(countryCode)_\(timestamp).log")
    }

    func writePythonConnectRunScript(
        scriptPath: String,
        countryCode: String,
        topCandidates: Int,
        candidateTimeout: Int,
        preferTCP443: Bool,
        preferUDP: Bool,
        openvpnPath: String,
        outputBaseDir: String,
        logPath: String
    ) throws {
        var commandParts = [
            "python3",
            Self.shellQuote(scriptPath),
            "--country",
            Self.shellQuote(countryCode),
            "--top",
            String(topCandidates),
            "--candidate-timeout",
            String(candidateTimeout),
            "--connect",
            "--openvpn-path",
            Self.shellQuote(openvpnPath),
            "--pid-file",
            Self.shellQuote(pidURL.path),
            "--output-base-dir",
            Self.shellQuote(outputBaseDir),
        ]
        if preferTCP443 {
            commandParts.append("--prefer-tcp-443")
        }
        if preferUDP {
            commandParts.append("--prefer-udp")
        }
        let command = commandParts.joined(separator: " ")
        let script = """
        #!/bin/zsh
        set -euo pipefail
        cd \(Self.shellQuote(baseURL.path))
        mkdir -p generated logs
        \(command) >> \(Self.shellQuote(logPath)) 2>&1 &
        echo $! > \(Self.shellQuote(pidURL.path))
        exit 0
        """
        try script.write(to: runScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: runScriptURL.path)
    }

    func disconnectCommand() -> String {
        if FileManager.default.fileExists(atPath: pidURL.path) {
            return "if [ -f \(Self.shellQuote(pidURL.path)) ]; then pid=$(cat \(Self.shellQuote(pidURL.path))); kill -TERM \"$pid\" 2>/dev/null || true; sleep 2; kill -0 \"$pid\" 2>/dev/null && kill -KILL \"$pid\" 2>/dev/null || true; rm -f \(Self.shellQuote(pidURL.path)); else pkill openvpn; fi"
        }
        return "pkill openvpn"
    }

    func removePIDFile() {
        try? FileManager.default.removeItem(at: pidURL)
    }

    func removeRuntimePIDFiles() {
        try? FileManager.default.removeItem(at: pidURL)
        try? FileManager.default.removeItem(at: wrapperPIDURL)
    }

    func latestLog(in directory: URL) -> URL? {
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

    static func runAdminShellCommand(
        shellCommand: String,
        launcherLogPath: String,
        successLog: String,
        failureLog: String,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "do shell script \(appleScriptStringLiteral(shellCommand)) with administrator privileges"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        appendText("osascript started\n", toPath: launcherLogPath)

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try process.run()
                process.waitUntilExit()
                Task { @MainActor in
                    if process.terminationStatus == 0 {
                        appendText(successLog, toPath: launcherLogPath)
                        completion(true)
                    } else {
                        appendText(failureLog, toPath: launcherLogPath)
                        completion(false)
                    }
                }
            } catch {
                Task { @MainActor in
                    appendText("Error if any: \(error.localizedDescription)\n", toPath: launcherLogPath)
                    appendText(failureLog, toPath: launcherLogPath)
                    completion(false)
                }
            }
        }
    }

    static func appendText(_ text: String, toPath logPath: String) {
        let data = Data(text.utf8)
        let url = URL(fileURLWithPath: logPath)
        if FileManager.default.fileExists(atPath: logPath),
           let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url)
    }

    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    static func appleScriptStringLiteral(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

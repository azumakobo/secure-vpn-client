import Foundation
import Darwin

enum CleanupResult {
    case success
    case warning(String)
    case failed(String)
}

struct CleanupReport {
    let result: CleanupResult
    let commandSucceeded: Bool
    let commandMessage: String?
    let remainingOpenVPN: Int
    let remainingWrapper: Int
}

struct AdminCommandResult {
    let succeeded: Bool
    let message: String?
}

struct VerificationReport {
    let remainingOpenVPN: Int
    let remainingWrapper: Int
    let isInconclusive: Bool
    let message: String?
}

struct VPNRuntimeService {
    private static let verificationTimeoutSeconds: TimeInterval = 3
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
        strictExitCountry: Bool,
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
            "--wrapper-pid-file",
            Self.shellQuote(wrapperPIDURL.path),
            "--output-base-dir",
            Self.shellQuote(outputBaseDir),
        ]
        if preferTCP443 {
            commandParts.append("--prefer-tcp-443")
        }
        if preferUDP {
            commandParts.append("--prefer-udp")
        }
        if strictExitCountry {
            commandParts.append("--strict-exit-country")
        }
        let command = commandParts.joined(separator: " ")
        let script = """
        #!/bin/zsh
        set -euo pipefail
        cd \(Self.shellQuote(baseURL.path))
        mkdir -p generated logs
        \(command) >> \(Self.shellQuote(logPath)) 2>&1 &
        exit 0
        """
        try script.write(to: runScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: runScriptURL.path)
    }

    func disconnectCommand() -> String {
        runtimeCleanupCommand(
            scriptPaths: [],
            launcherLogPath: nil
        )
    }

    func runtimeCleanupCommand(
        scriptPaths: [String],
        launcherLogPath: String?
    ) -> String {
        let openvpnPIDPath = Self.shellQuote(pidURL.path)
        let wrapperPIDPath = Self.shellQuote(wrapperPIDURL.path)
        let generatedPattern = Self.shellQuote(generatedURL.path)
        let logPath = launcherLogPath.map(Self.shellQuote)
        let scriptPatterns = scriptPaths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map(Self.shellQuote)

        let scriptPatternLines = scriptPatterns.isEmpty
            ? "        :\n"
            : scriptPatterns.map { "        cleanup_wrapper_pattern \($0)\n" }.joined()
        let scriptCountLines = scriptPatterns.isEmpty
            ? "        :\n"
            : scriptPatterns.map { "        collect_wrapper_count \($0)\n" }.joined()

        let logFunction: String
        if let logPath {
            logFunction = """
            log_line() {
              printf '%s\\n' "$1" >> \(logPath)
            }
            """
        } else {
            logFunction = """
            log_line() {
              :
            }
            """
        }

        return """
        \(logFunction)
        stop_pid_file() {
          pid_file="$1"
          label="$2"
          if [ -f "$pid_file" ]; then
            pid=$(cat "$pid_file" 2>/dev/null || true)
            if [ -n "$pid" ]; then
              log_line "stopping $label pid=$pid"
              kill -TERM "$pid" 2>/dev/null || true
              sleep 2
              kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null || true
            fi
          fi
        }
        cleanup_openvpn_pattern() {
          pattern="$1"
          if pgrep -f "$pattern" >/dev/null 2>&1; then
            log_line "runtime openvpn cleanup by path pattern"
            pkill -TERM -f "$pattern" || true
            sleep 2
            pgrep -f "$pattern" >/dev/null 2>&1 && pkill -KILL -f "$pattern" || true
          fi
        }
        cleanup_wrapper_pattern() {
          pattern="$1"
          if pgrep -f "$pattern" >/dev/null 2>&1; then
            log_line "runtime wrapper cleanup by path pattern"
            pkill -TERM -f "$pattern" || true
            sleep 2
            pgrep -f "$pattern" >/dev/null 2>&1 && pkill -KILL -f "$pattern" || true
          fi
        }
        collect_openvpn_count() {
          pattern="$1"
          pgrep -f "$pattern" 2>/dev/null || true
        }
        collect_wrapper_count() {
          pattern="$1"
          pgrep -f "$pattern" 2>/dev/null || true
        }
        log_line "pre-connect cleanup started"
        stop_pid_file \(openvpnPIDPath) "openvpn"
        stop_pid_file \(wrapperPIDPath) "wrapper"
        cleanup_openvpn_pattern \(generatedPattern)
        """ + scriptPatternLines + """
        rm -f \(openvpnPIDPath) \(wrapperPIDPath)
        log_line "removed pid files"
        remaining_openvpn_count=$(collect_openvpn_count \(generatedPattern) | sort -u | wc -l | tr -d ' ')
        remaining_wrapper_count=$(
          {
        """ + scriptCountLines + """
          } | sort -u | wc -l | tr -d ' '
        )
        log_line "remaining openvpn count ${remaining_openvpn_count}"
        log_line "remaining wrapper count ${remaining_wrapper_count}"
        log_line "pre-connect cleanup finished"
        exit 0
        """
    }

    func removePIDFile() {
        try? FileManager.default.removeItem(at: pidURL)
    }

    func removeRuntimePIDFiles() {
        try? FileManager.default.removeItem(at: pidURL)
        try? FileManager.default.removeItem(at: wrapperPIDURL)
    }

    func readPID(from url: URL) -> Int? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func runProcess(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: TimeInterval = Self.verificationTimeoutSeconds
    ) -> (terminationStatus: Int32, stdout: String, stderr: String)? {
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        let group = DispatchGroup()

        do {
            group.enter()
            try process.run()
            DispatchQueue.global(qos: .utility).async {
                process.waitUntilExit()
                group.leave()
            }
            let waitResult = group.wait(timeout: .now() + timeoutSeconds)
            if waitResult == .timedOut {
                process.terminate()
                Thread.sleep(forTimeInterval: 0.2)
                if process.isRunning {
                    _ = Darwin.kill(process.processIdentifier, SIGKILL)
                }
                return nil
            }
            let stdout = String(
                decoding: stdoutPipe.fileHandleForReading.readDataToEndOfFile(),
                as: UTF8.self
            )
            let stderr = String(
                decoding: stderrPipe.fileHandleForReading.readDataToEndOfFile(),
                as: UTF8.self
            )
            return (process.terminationStatus, stdout, stderr)
        } catch {
            return nil
        }
    }

    func isPIDAlive(_ pid: Int) -> Bool? {
        guard let result = runProcess(executablePath: "/bin/ps", arguments: ["-p", String(pid)]) else {
            return nil
        }
        return result.terminationStatus == 0
    }

    func verifyRuntimeCleanup(scriptPaths: [String], launcherLogPath: String) -> VerificationReport {
        Self.appendText("cleanup verification command started\n", toPath: launcherLogPath)
        let openvpnPID = readPID(from: pidURL)
        let wrapperPID = readPID(from: wrapperPIDURL)
        let liveOpenVPNPID = openvpnPID.flatMap(isPIDAlive)
        let liveWrapperPID = wrapperPID.flatMap(isPIDAlive)
        let pidCheckInconclusive =
            (openvpnPID != nil && liveOpenVPNPID == nil) ||
            (wrapperPID != nil && liveWrapperPID == nil)

        guard let result = runProcess(executablePath: "/bin/ps", arguments: ["-axo", "pid=,command="]) else {
            Self.appendText("cleanup verification timed out\n", toPath: launcherLogPath)
            let remainingOpenVPN = (liveOpenVPNPID == true) ? 1 : 0
            let remainingWrapper = (liveWrapperPID == true) ? 1 : 0
            return VerificationReport(
                remainingOpenVPN: remainingOpenVPN,
                remainingWrapper: remainingWrapper,
                isInconclusive: pidCheckInconclusive || (remainingOpenVPN == 0 && remainingWrapper == 0),
                message: "verification timed out"
            )
        }

        if result.terminationStatus != 0 {
            let errorText = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            Self.appendText(
                "cleanup verification error: \(errorText.isEmpty ? "ps returned non-zero" : errorText)\n",
                toPath: launcherLogPath
            )
            let remainingOpenVPN = (liveOpenVPNPID == true) ? 1 : 0
            let remainingWrapper = (liveWrapperPID == true) ? 1 : 0
            return VerificationReport(
                remainingOpenVPN: remainingOpenVPN,
                remainingWrapper: remainingWrapper,
                isInconclusive: pidCheckInconclusive || (remainingOpenVPN == 0 && remainingWrapper == 0),
                message: errorText.isEmpty ? "ps returned non-zero" : errorText
            )
        }

        Self.appendText("cleanup verification command finished\n", toPath: launcherLogPath)
        let text = result.stdout
        let lines = text.split(separator: "\n").map(String.init)

        let matchingOpenVPN = lines.filter { line in
            line.contains("openvpn") && line.contains(generatedURL.path)
        }.count
        let matchingWrapper = lines.filter { line in
            scriptPaths.contains(where: { line.contains($0) })
        }.count

        let remainingOpenVPN = matchingOpenVPN + ((liveOpenVPNPID == true) ? 1 : 0)
        let remainingWrapper = matchingWrapper + ((liveWrapperPID == true) ? 1 : 0)
        let isInconclusive = pidCheckInconclusive

        if isInconclusive {
            Self.appendText("cleanup verification error: pid liveness check timed out\n", toPath: launcherLogPath)
        }

        return VerificationReport(
            remainingOpenVPN: remainingOpenVPN,
            remainingWrapper: remainingWrapper,
            isInconclusive: isInconclusive,
            message: isInconclusive ? "pid liveness check timed out" : nil
        )
    }

    func performRuntimeCleanup(
        scriptPaths: [String],
        launcherLogPath: String,
        adminMode: AdminMode
    ) -> CleanupReport {
        Self.appendText("cleanup command started\n", toPath: launcherLogPath)
        let commandResult = Self.runPrivilegedShellCommandDetailed(
            shellCommand: runtimeCleanupCommand(scriptPaths: scriptPaths, launcherLogPath: launcherLogPath),
            launcherLogPath: launcherLogPath,
            adminMode: adminMode
        )
        if commandResult.succeeded {
            Self.appendText("cleanup command finished\n", toPath: launcherLogPath)
        } else {
            Self.appendText(
                "cleanup command warning: \(commandResult.message ?? "non-zero exit")\n",
                toPath: launcherLogPath
            )
            Self.appendText("cleanup command nonzero but continuing to verification\n", toPath: launcherLogPath)
        }
        Self.appendText("cleanup verification started\n", toPath: launcherLogPath)
        let verification = verifyRuntimeCleanup(scriptPaths: scriptPaths, launcherLogPath: launcherLogPath)
        let hasRemaining = verification.remainingOpenVPN > 0 || verification.remainingWrapper > 0
        let result: CleanupResult
        if hasRemaining {
            result = .failed("remaining runtime process found")
        } else if verification.isInconclusive {
            Self.appendText("cleanup verification inconclusive; treating as warning\n", toPath: launcherLogPath)
            result = .warning(verification.message ?? "cleanup verification inconclusive")
        } else if commandResult.succeeded {
            result = .success
        } else {
            result = .warning(commandResult.message ?? "cleanup command returned non-zero")
        }
        return CleanupReport(
            result: result,
            commandSucceeded: commandResult.succeeded,
            commandMessage: commandResult.message,
            remainingOpenVPN: verification.remainingOpenVPN,
            remainingWrapper: verification.remainingWrapper
        )
    }

    func latestLog(in directory: URL) -> URL? {
        latestFile(in: directory, pathExtension: "log")
    }

    func latestFile(in directory: URL, pathExtension: String) -> URL? {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        return urls
            .filter { $0.pathExtension == pathExtension }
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
        adminMode: AdminMode,
        successLog: String,
        failureLog: String,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let success = runPrivilegedShellCommandSync(
                shellCommand: shellCommand,
                launcherLogPath: launcherLogPath,
                adminMode: adminMode,
                successLog: successLog,
                failureLog: failureLog
            )
            Task { @MainActor in
                completion(success.succeeded)
            }
        }
    }

    static func runPrivilegedShellCommandSync(
        shellCommand: String,
        launcherLogPath: String,
        adminMode: AdminMode,
        successLog: String,
        failureLog: String
    ) -> AdminCommandResult {
        let result = runPrivilegedShellCommandDetailed(
            shellCommand: shellCommand,
            launcherLogPath: launcherLogPath,
            adminMode: adminMode
        )
        if result.succeeded {
            appendText(successLog, toPath: launcherLogPath)
        } else {
            appendText(failureLog, toPath: launcherLogPath)
        }
        return result
    }

    static func runPrivilegedShellCommandDetailed(
        shellCommand: String,
        launcherLogPath: String,
        adminMode: AdminMode
    ) -> AdminCommandResult {
        switch adminMode {
        case .askEveryTime:
            return runAppleScriptCommandDetailed(
                shellCommand: shellCommand,
                launcherLogPath: launcherLogPath
            )
        case .passwordlessSudo:
            return runPasswordlessSudoCommandDetailed(
                shellCommand: shellCommand,
                launcherLogPath: launcherLogPath
            )
        case .developerManual:
            return AdminCommandResult(
                succeeded: false,
                message: "Developer Manual Mode does not run privileged commands automatically."
            )
        }
    }

    private static func runAppleScriptCommandDetailed(
        shellCommand: String,
        launcherLogPath: String
    ) -> AdminCommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "do shell script \(appleScriptStringLiteral(shellCommand)) with administrator privileges"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        appendText("osascript started\n", toPath: launcherLogPath)

        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus == 0 {
                return AdminCommandResult(succeeded: true, message: nil)
            }
            return AdminCommandResult(succeeded: false, message: "non-zero exit")
        } catch {
            appendText("Error if any: \(error.localizedDescription)\n", toPath: launcherLogPath)
            return AdminCommandResult(succeeded: false, message: error.localizedDescription)
        }
    }

    private static func runPasswordlessSudoCommandDetailed(
        shellCommand: String,
        launcherLogPath: String
    ) -> AdminCommandResult {
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-n", "/bin/zsh", "-lc", shellCommand]
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        appendText("passwordless sudo started\n", toPath: launcherLogPath)

        do {
            try process.run()
            process.waitUntilExit()
            let stdout = String(
                decoding: stdoutPipe.fileHandleForReading.readDataToEndOfFile(),
                as: UTF8.self
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            let stderr = String(
                decoding: stderrPipe.fileHandleForReading.readDataToEndOfFile(),
                as: UTF8.self
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            let message = [stdout, stderr]
                .filter { !$0.isEmpty }
                .joined(separator: " | ")
            let normalizedMessage: String?
            if process.terminationStatus != 0 {
                normalizedMessage = "Passwordless sudo is not configured. Use Ask Every Time or see README_APP.md."
            } else {
                normalizedMessage = message.isEmpty ? nil : message
            }
            return AdminCommandResult(
                succeeded: process.terminationStatus == 0,
                message: normalizedMessage
            )
        } catch {
            appendText("Error if any: \(error.localizedDescription)\n", toPath: launcherLogPath)
            return AdminCommandResult(
                succeeded: false,
                message: error.localizedDescription
            )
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

import SwiftUI

@main
struct VPNGateOneClickApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        MenuBarExtra("VPNGateOneClick", systemImage: "lock.shield") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Mode: \(appState.dryRun ? "Dry Run" : "Connect")")
                Text("Status: \(appState.statusMessage)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                if let lastIPv4 = appState.lastIPv4 {
                    Text("IPv4: \(lastIPv4)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 4)

            Divider()

            Button("Connect Japan") {
                appState.connect(countryCode: "JP")
            }
            .disabled(appState.isProcessRunning)

            Button("Connect United States") {
                appState.connect(countryCode: "US")
            }
            .disabled(appState.isProcessRunning)

            Button("Disconnect") {
                appState.disconnect()
            }
            .disabled(!appState.isProcessRunning)

            Button("Check IPv4") {
                appState.checkIPv4()
            }

            Button("Open Logs Folder") {
                appState.openLogsFolder()
            }

            Toggle("Dry Run Mode", isOn: $appState.dryRun)
                .disabled(appState.isProcessRunning)

            Divider()

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
        }
        .menuBarExtraStyle(.window)
    }
}

import AppKit
import Combine
import SwiftUI

struct CountryOption {
    let name: String
    let code: String
}

@main
struct VPNGateOneClickApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let appState = AppState()
    private var statusItem: NSStatusItem?
    private var observer: AnyCancellable?

    private let countries = [
        CountryOption(name: "Japan", code: "JP"),
        CountryOption(name: "United States", code: "US"),
        CountryOption(name: "Korea", code: "KR"),
        CountryOption(name: "Taiwan", code: "TW"),
        CountryOption(name: "Singapore", code: "SG"),
        CountryOption(name: "Thailand", code: "TH"),
        CountryOption(name: "Viet Nam", code: "VN"),
        CountryOption(name: "Germany", code: "DE"),
        CountryOption(name: "United Kingdom", code: "GB"),
        CountryOption(name: "Canada", code: "CA"),
        CountryOption(name: "Australia", code: "AU"),
        CountryOption(name: "France", code: "FR"),
        CountryOption(name: "Netherlands", code: "NL"),
        CountryOption(name: "Romania", code: "RO"),
        CountryOption(name: "India", code: "IN"),
    ]

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        appState.logAppStarted()
        setupStatusItem()
        observer = appState.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async {
                self?.rebuildMenu()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.disconnectIfNeededBeforeQuit()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "VPN"
        item.button?.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
        statusItem = item
        rebuildMenu()
    }

    private func rebuildMenu() {
        statusItem?.menu = makeMenu()
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()

        let titleItem = NSMenuItem(title: "VPNGate OneClick", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        let statusLine = NSMenuItem(title: "Status: \(appState.statusMessage)", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)

        let ipLine = NSMenuItem(title: "Current IPv4: \(appState.currentIPv4)", action: nil, keyEquivalent: "")
        ipLine.isEnabled = false
        menu.addItem(ipLine)

        menu.addItem(.separator())

        for country in countries {
            let isConnected = appState.connectedCountryCode == country.code
            let title = isConnected
                ? "\(country.name) — Disconnect"
                : "\(country.name) — Connect"
            let item = NSMenuItem(
                title: title,
                action: #selector(handleCountrySelection(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = country
            item.state = isConnected ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        menu.addItem(
            withTitle: "Check IPv4",
            action: #selector(checkIPv4),
            keyEquivalent: ""
        ).target = self

        menu.addItem(
            withTitle: "Open Latest Log",
            action: #selector(openLatestLog),
            keyEquivalent: ""
        ).target = self

        menu.addItem(
            withTitle: "Open Logs Folder",
            action: #selector(openLogsFolder),
            keyEquivalent: ""
        ).target = self

        let settingsItem = NSMenuItem(title: "Settings...", action: nil, keyEquivalent: "")
        settingsItem.submenu = makeSettingsMenu()
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        menu.addItem(
            withTitle: "Quit",
            action: #selector(quitApp),
            keyEquivalent: "q"
        ).target = self

        return menu
    }

    private func makeSettingsMenu() -> NSMenu {
        let menu = NSMenu()

        let dryRunItem = NSMenuItem(
            title: "Dry Run Mode",
            action: #selector(toggleDryRunMode(_:)),
            keyEquivalent: ""
        )
        dryRunItem.target = self
        dryRunItem.state = appState.dryRun ? .on : .off
        menu.addItem(dryRunItem)

        let topCandidatesItem = NSMenuItem(title: "Top Candidates: \(appState.topCandidates)", action: nil, keyEquivalent: "")
        topCandidatesItem.isEnabled = false
        menu.addItem(topCandidatesItem)

        let preferTCPItem = NSMenuItem(
            title: "Prefer TCP 443",
            action: #selector(togglePreferTCP443(_:)),
            keyEquivalent: ""
        )
        preferTCPItem.target = self
        preferTCPItem.state = appState.preferTCP443 ? .on : .off
        menu.addItem(preferTCPItem)

        let preferUDPItem = NSMenuItem(
            title: "Prefer UDP",
            action: #selector(togglePreferUDP(_:)),
            keyEquivalent: ""
        )
        preferUDPItem.target = self
        preferUDPItem.state = appState.preferUDP ? .on : .off
        menu.addItem(preferUDPItem)

        return menu
    }

    @objc
    private func handleCountrySelection(_ sender: NSMenuItem) {
        guard let country = sender.representedObject as? CountryOption else {
            return
        }

        if appState.connectedCountryCode == country.code {
            appState.disconnect()
            return
        }

        if let currentCode = appState.connectedCountryCode,
           let currentName = appState.connectedCountryName,
           currentCode != country.code {
            let alert = NSAlert()
            alert.messageText = "Switch Connection"
            alert.informativeText = "You are currently connected to \(currentName). Disconnect and connect to \(country.name)?"
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                appState.disconnect(
                    nextCountryCode: country.code,
                    nextCountryName: country.name,
                    suppressAlert: true
                )
            }
            return
        }

        appState.connect(countryCode: country.code, countryName: country.name)
    }

    @objc
    private func checkIPv4() {
        appState.checkIPv4()
    }

    @objc
    private func openLatestLog() {
        appState.openLatestLog()
    }

    @objc
    private func openLogsFolder() {
        appState.openLogsFolder()
    }

    @objc
    private func toggleDryRunMode(_ sender: NSMenuItem) {
        appState.dryRun.toggle()
        sender.state = appState.dryRun ? .on : .off
    }

    @objc
    private func togglePreferTCP443(_ sender: NSMenuItem) {
        appState.setPreferTCP443(!appState.preferTCP443)
        sender.state = appState.preferTCP443 ? .on : .off
    }

    @objc
    private func togglePreferUDP(_ sender: NSMenuItem) {
        appState.setPreferUDP(!appState.preferUDP)
        sender.state = appState.preferUDP ? .on : .off
    }

    @objc
    private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

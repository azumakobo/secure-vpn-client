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
    private var cancellables = Set<AnyCancellable>()

    private var menu: NSMenu?
    private var statusMenuItem: NSMenuItem?
    private var ipv4MenuItem: NSMenuItem?
    private var countryMenuItems: [String: NSMenuItem] = [:]
    private var dryRunItem: NSMenuItem?
    private var topCandidatesItem: NSMenuItem?
    private var preferTCPItem: NSMenuItem?
    private var preferUDPItem: NSMenuItem?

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
        bindState()
        applyMenuState()
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.logApplicationWillTerminate()
        appState.disconnectIfNeededBeforeQuit()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "VPN"
        item.button?.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
        statusItem = item
        menu = buildMenu()
        statusItem?.menu = menu
        logMenuRebuilt()
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()

        let titleItem = NSMenuItem(title: "VPNGate OneClick", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        let statusItem = NSMenuItem(title: "Status: \(appState.statusMessage)", action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)
        statusMenuItem = statusItem

        let ipv4Item = NSMenuItem(title: "Current IPv4: \(appState.currentIPv4)", action: nil, keyEquivalent: "")
        ipv4Item.isEnabled = false
        menu.addItem(ipv4Item)
        ipv4MenuItem = ipv4Item

        menu.addItem(.separator())

        for country in countries {
            let item = NSMenuItem(
                title: country.name,
                action: #selector(handleCountrySelection(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = country
            countryMenuItems[country.code] = item
            menu.addItem(item)
        }

        menu.addItem(.separator())

        menu.addItem(withTitle: "Check IPv4", action: #selector(checkIPv4), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open Latest Log", action: #selector(openLatestLog), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open Logs Folder", action: #selector(openLogsFolder), keyEquivalent: "").target = self

        let settingsItem = NSMenuItem(title: "Settings...", action: nil, keyEquivalent: "")
        settingsItem.submenu = buildSettingsMenu()
        menu.addItem(settingsItem)

        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(quitApp), keyEquivalent: "q").target = self

        return menu
    }

    private func buildSettingsMenu() -> NSMenu {
        let menu = NSMenu()

        let dryRun = NSMenuItem(title: "Dry Run Mode", action: #selector(toggleDryRunMode(_:)), keyEquivalent: "")
        dryRun.target = self
        dryRunItem = dryRun
        menu.addItem(dryRun)

        let topCandidates = NSMenuItem(title: "Top Candidates: \(appState.topCandidates)", action: nil, keyEquivalent: "")
        topCandidates.isEnabled = false
        topCandidatesItem = topCandidates
        menu.addItem(topCandidates)

        let tcp = NSMenuItem(title: "Prefer TCP 443", action: #selector(togglePreferTCP443(_:)), keyEquivalent: "")
        tcp.target = self
        preferTCPItem = tcp
        menu.addItem(tcp)

        let udp = NSMenuItem(title: "Prefer UDP", action: #selector(togglePreferUDP(_:)), keyEquivalent: "")
        udp.target = self
        preferUDPItem = udp
        menu.addItem(udp)

        return menu
    }

    private func bindState() {
        appState.$statusMessage
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
        appState.$currentIPv4
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
        appState.$connectedCountryCode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
        appState.$dryRun
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
        appState.$topCandidates
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
        appState.$preferTCP443
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
        appState.$preferUDP
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
    }

    private func applyMenuState() {
        statusMenuItem?.title = "Status: \(appState.statusMessage)"
        ipv4MenuItem?.title = "Current IPv4: \(appState.currentIPv4)"
        dryRunItem?.state = appState.dryRun ? .on : .off
        topCandidatesItem?.title = "Top Candidates: \(appState.topCandidates)"
        preferTCPItem?.state = appState.preferTCP443 ? .on : .off
        preferUDPItem?.state = appState.preferUDP ? .on : .off

        for country in countries {
            guard let item = countryMenuItems[country.code] else { continue }
            let isConnected = appState.connectedCountryCode == country.code
            item.title = isConnected ? "\(country.name) — Disconnect" : "\(country.name) — Connect"
            item.state = isConnected ? .on : .off
        }
        logMenuRebuilt()
    }

    private func logMenuRebuilt() {
        let logLine = "Menu rebuilt\n"
        let logURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("logs/swift_app_launcher.log")
        let data = Data(logLine.utf8)
        if FileManager.default.fileExists(atPath: logURL.path),
           let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            return
        }
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: logURL)
    }

    @objc
    private func handleCountrySelection(_ sender: NSMenuItem) {
        guard let country = sender.representedObject as? CountryOption else { return }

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

    @objc private func checkIPv4() { appState.checkIPv4() }
    @objc private func openLatestLog() { appState.openLatestLog() }
    @objc private func openLogsFolder() { appState.openLogsFolder() }

    @objc
    private func toggleDryRunMode(_ sender: NSMenuItem) {
        appState.dryRun.toggle()
        applyMenuState()
    }

    @objc
    private func togglePreferTCP443(_ sender: NSMenuItem) {
        appState.setPreferTCP443(!appState.preferTCP443)
        applyMenuState()
    }

    @objc
    private func togglePreferUDP(_ sender: NSMenuItem) {
        appState.setPreferUDP(!appState.preferUDP)
        applyMenuState()
    }

    @objc
    private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

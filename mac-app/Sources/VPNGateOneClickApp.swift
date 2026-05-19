import AppKit
import Combine
import SwiftUI

struct CountryOption {
    let name: String
    let code: String
    let totalCount: Int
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
    private var requestedMenuItem: NSMenuItem?
    private var ipv4MenuItem: NSMenuItem?
    private var exitCountryMenuItem: NSMenuItem?
    private var refreshServersItem: NSMenuItem?
    private var countryMenuItems: [String: NSMenuItem] = [:]
    private var forceCleanupMenuItem: NSMenuItem?
    private var dryRunItem: NSMenuItem?
    private var topCandidateChoiceItems: [Int: NSMenuItem] = [:]
    private var candidateTimeoutChoiceItems: [Int: NSMenuItem] = [:]
    private var preferTCPItem: NSMenuItem?
    private var preferUDPItem: NSMenuItem?
    private var strictExitCountryItem: NSMenuItem?
    private var adminModeChoiceItems: [AdminMode: NSMenuItem] = [:]
    private var showUnavailableItem: NSMenuItem?
    private var countrySectionStartItem: NSMenuItem?
    private var countrySectionEndItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        appState.logAppStarted()
        setupStatusItem()
        bindState()
        applyMenuState()
        appState.refreshServerList()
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

        let requestedItem = NSMenuItem(
            title: "Requested: \(appState.requestedCountryName ?? "None")",
            action: nil,
            keyEquivalent: ""
        )
        requestedItem.isEnabled = false
        menu.addItem(requestedItem)
        requestedMenuItem = requestedItem

        let ipv4Item = NSMenuItem(title: "Current IPv4: \(appState.currentIPv4)", action: nil, keyEquivalent: "")
        ipv4Item.isEnabled = false
        menu.addItem(ipv4Item)
        ipv4MenuItem = ipv4Item

        let exitCountryItem = NSMenuItem(
            title: "Exit Country: \(appState.verifiedExitCountryCode ?? "Unknown")",
            action: nil,
            keyEquivalent: ""
        )
        exitCountryItem.isEnabled = false
        menu.addItem(exitCountryItem)
        exitCountryMenuItem = exitCountryItem

        menu.addItem(.separator())

        let refreshItem = NSMenuItem(
            title: "Refresh Server List",
            action: #selector(refreshServerList),
            keyEquivalent: ""
        )
        refreshItem.target = self
        refreshServersItem = refreshItem
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let countryStartItem = NSMenuItem.separator()
        menu.addItem(countryStartItem)
        countrySectionStartItem = countryStartItem

        let countryEndItem = NSMenuItem.separator()
        menu.addItem(countryEndItem)
        countrySectionEndItem = countryEndItem

        menu.addItem(.separator())

        menu.addItem(withTitle: "Check IPv4", action: #selector(checkIPv4), keyEquivalent: "").target = self
        let forceCleanupItem = NSMenuItem(title: "Force Cleanup", action: #selector(forceCleanup), keyEquivalent: "")
        forceCleanupItem.target = self
        forceCleanupMenuItem = forceCleanupItem
        menu.addItem(forceCleanupItem)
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

        let topCandidates = NSMenuItem(title: "Top Candidates", action: nil, keyEquivalent: "")
        topCandidates.submenu = buildTopCandidatesMenu()
        menu.addItem(topCandidates)

        let candidateTimeout = NSMenuItem(title: "Candidate Timeout", action: nil, keyEquivalent: "")
        candidateTimeout.submenu = buildCandidateTimeoutMenu()
        menu.addItem(candidateTimeout)

        let tcp = NSMenuItem(title: "Prefer TCP 443 when available", action: #selector(togglePreferTCP443(_:)), keyEquivalent: "")
        tcp.target = self
        preferTCPItem = tcp
        menu.addItem(tcp)

        let udp = NSMenuItem(title: "Prefer UDP", action: #selector(togglePreferUDP(_:)), keyEquivalent: "")
        udp.target = self
        preferUDPItem = udp
        menu.addItem(udp)

        let strictExitCountry = NSMenuItem(
            title: "Strict Exit Country Mode",
            action: #selector(toggleStrictExitCountryMode(_:)),
            keyEquivalent: ""
        )
        strictExitCountry.target = self
        strictExitCountryItem = strictExitCountry
        menu.addItem(strictExitCountry)

        let adminModeItem = NSMenuItem(title: "Admin Mode", action: nil, keyEquivalent: "")
        adminModeItem.submenu = buildAdminModeMenu()
        menu.addItem(adminModeItem)

        let showUnavailable = NSMenuItem(
            title: "Show unavailable countries",
            action: #selector(toggleShowUnavailableCountries(_:)),
            keyEquivalent: ""
        )
        showUnavailable.target = self
        showUnavailableItem = showUnavailable
        menu.addItem(showUnavailable)

        return menu
    }

    private func buildTopCandidatesMenu() -> NSMenu {
        let menu = NSMenu()
        for value in [3, 5, 10, 20] {
            let item = NSMenuItem(
                title: String(value),
                action: #selector(selectTopCandidates(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = value
            topCandidateChoiceItems[value] = item
            menu.addItem(item)
        }
        return menu
    }

    private func buildCandidateTimeoutMenu() -> NSMenu {
        let menu = NSMenu()
        for value in [10, 20, 30] {
            let item = NSMenuItem(
                title: "\(value) sec",
                action: #selector(selectCandidateTimeout(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = value
            candidateTimeoutChoiceItems[value] = item
            menu.addItem(item)
        }
        return menu
    }

    private func buildAdminModeMenu() -> NSMenu {
        let menu = NSMenu()
        for mode in AdminMode.allCases {
            let item = NSMenuItem(title: mode.menuTitle, action: #selector(selectAdminMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            adminModeChoiceItems[mode] = item
            menu.addItem(item)
        }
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
        appState.$requestedCountryName
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
        appState.$connectedCountryCode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
        appState.$verifiedExitCountryCode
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
        appState.$candidateTimeout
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
        appState.$strictExitCountryMode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
        appState.$adminMode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
        appState.$showUnavailableCountries
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
        appState.$countryAvailability
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
        appState.$availableCountries
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
        appState.$isProcessRunning
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMenuState() }
            .store(in: &cancellables)
    }

    private func applyMenuState() {
        rebuildCountryMenuItems()
        statusMenuItem?.title = "Status: \(appState.statusMessage)"
        requestedMenuItem?.title = "Requested: \(appState.requestedCountryName ?? "None")"
        ipv4MenuItem?.title = "Current IPv4: \(appState.currentIPv4)"
        exitCountryMenuItem?.title = "Exit Country: \(appState.verifiedExitCountryCode ?? "Unknown")"
        dryRunItem?.state = appState.dryRun ? .on : .off
        for (value, item) in topCandidateChoiceItems {
            item.state = appState.topCandidates == value ? .on : .off
        }
        for (value, item) in candidateTimeoutChoiceItems {
            item.state = appState.candidateTimeout == value ? .on : .off
        }
        preferTCPItem?.state = appState.preferTCP443 ? .on : .off
        preferUDPItem?.state = appState.preferUDP ? .on : .off
        strictExitCountryItem?.state = appState.strictExitCountryMode ? .on : .off
        for (mode, item) in adminModeChoiceItems {
            item.state = appState.adminMode == mode ? .on : .off
        }
        showUnavailableItem?.state = appState.showUnavailableCountries ? .on : .off

        for (countryCode, item) in countryMenuItems {
            let isConnected = appState.connectedCountryCode == countryCode
            let availability = appState.countryAvailability[countryCode]
            let countryName = (item.representedObject as? CountryOption)?.name ?? availability?.countryName ?? countryCode
            let countSuffix = availability.map { " (\($0.totalCount))" } ?? ""
            let verifiedExitSuffix: String
            if isConnected,
               let verifiedExit = appState.verifiedExitCountryCode,
               verifiedExit != countryCode {
                verifiedExitSuffix = " (Exit: \(verifiedExit))"
            } else {
                verifiedExitSuffix = ""
            }
            if isConnected {
                item.title = "\(countryName) — Disconnect\(countSuffix)\(verifiedExitSuffix)"
            } else if let availability, availability.totalCount == 0 {
                item.title = "\(countryName) — No server"
            } else if let availability {
                item.title = "\(countryName) — Connect (\(availability.totalCount))"
            } else {
                item.title = "\(countryName) — Connect"
            }
            item.state = isConnected ? .on : .off
            let isUnavailable = availability?.totalCount == 0
            let canUseCountry = isConnected || availability == nil || !isUnavailable
            item.isEnabled = canUseCountry && !appState.isProcessRunning
            item.isHidden = !appState.showUnavailableCountries && isUnavailable && !isConnected
        }
        logMenuRebuilt()
    }

    private func rebuildCountryMenuItems() {
        guard let menu,
              let countrySectionStartItem,
              let countrySectionEndItem else { return }
        let startIndex = menu.index(of: countrySectionStartItem)
        let endIndex = menu.index(of: countrySectionEndItem)
        guard startIndex >= 0, endIndex >= 0 else { return }

        if endIndex > startIndex + 1 {
            for index in stride(from: endIndex - 1, through: startIndex + 1, by: -1) {
                menu.removeItem(at: index)
            }
        }
        countryMenuItems.removeAll()

        var countryOptions = appState.availableCountries
        if let connectedCode = appState.connectedCountryCode,
           !countryOptions.contains(where: { $0.countryCode == connectedCode }) {
            countryOptions.append(
                CountryAvailability(
                    countryCode: connectedCode,
                    countryName: appState.connectedCountryName ?? connectedCode,
                    totalCount: 0,
                    tcpCount: 0,
                    udpCount: 0,
                    bestScore: 0,
                    bestPing: 0,
                    bestSpeed: 0
                )
            )
        }

        let visibleCountries = countryOptions.filter {
            appState.showUnavailableCountries || $0.totalCount > 0 || $0.countryCode == appState.connectedCountryCode
        }
        var insertIndex = startIndex + 1
        for availability in visibleCountries {
            let option = CountryOption(
                name: availability.countryName,
                code: availability.countryCode,
                totalCount: availability.totalCount
            )
            let item = NSMenuItem(
                title: availability.countryName,
                action: #selector(handleCountrySelection(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = option
            countryMenuItems[availability.countryCode] = item
            menu.insertItem(item, at: insertIndex)
            insertIndex += 1
        }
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
                appState.connect(countryCode: country.code, countryName: country.name)
            }
            return
        }

        appState.connect(countryCode: country.code, countryName: country.name)
    }

    @objc private func checkIPv4() { appState.checkIPv4() }
    @objc private func forceCleanup() { appState.performForceCleanup() }
    @objc private func openLatestLog() { appState.openLatestLog() }
    @objc private func openLogsFolder() { appState.openLogsFolder() }
    @objc private func refreshServerList() { appState.refreshServerList() }

    @objc
    private func toggleDryRunMode(_ sender: NSMenuItem) {
        appState.dryRun.toggle()
        applyMenuState()
    }

    @objc
    private func togglePreferTCP443(_ sender: NSMenuItem) {
        appState.setPreferTCP443(!appState.preferTCP443)
        applyMenuState()
        appState.refreshServerList()
    }

    @objc
    private func togglePreferUDP(_ sender: NSMenuItem) {
        appState.setPreferUDP(!appState.preferUDP)
        applyMenuState()
        appState.refreshServerList()
    }

    @objc
    private func toggleStrictExitCountryMode(_ sender: NSMenuItem) {
        appState.setStrictExitCountryMode(!appState.strictExitCountryMode)
        applyMenuState()
    }

    @objc
    private func selectAdminMode(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let mode = AdminMode(rawValue: rawValue) else { return }
        appState.setAdminMode(mode)
        applyMenuState()
    }

    @objc
    private func selectTopCandidates(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Int else { return }
        appState.setTopCandidates(value)
        applyMenuState()
    }

    @objc
    private func selectCandidateTimeout(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Int else { return }
        appState.setCandidateTimeout(value)
        applyMenuState()
    }

    @objc
    private func toggleShowUnavailableCountries(_ sender: NSMenuItem) {
        appState.showUnavailableCountries.toggle()
        applyMenuState()
    }

    @objc
    private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

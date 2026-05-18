import AppKit
import Combine
import SwiftUI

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
    private var statusMenuItem: NSMenuItem?
    private var statusObserver: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        appState.logAppStarted()
        setupStatusItem()
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.disconnectIfNeededBeforeQuit()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "VPN"
        item.button?.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
        item.menu = makeMenu()
        statusItem = item
        statusObserver = appState.$statusMessage.sink { [weak self] message in
            self?.statusMenuItem?.title = "Status: \(message)"
        }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()

        let titleItem = NSMenuItem(title: "VPNGate OneClick", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        let statusItem = NSMenuItem(title: "Status: \(appState.statusMessage)", action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)
        self.statusMenuItem = statusItem

        menu.addItem(.separator())

        menu.addItem(
            withTitle: "Connect Japan",
            action: #selector(connectJapan),
            keyEquivalent: ""
        ).target = self

        menu.addItem(
            withTitle: "Connect United States",
            action: #selector(connectUnitedStates),
            keyEquivalent: ""
        ).target = self

        menu.addItem(
            withTitle: "Disconnect",
            action: #selector(disconnect),
            keyEquivalent: ""
        ).target = self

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

        let dryRunItem = NSMenuItem(
            title: "Dry Run Mode",
            action: #selector(toggleDryRunMode),
            keyEquivalent: ""
        )
        dryRunItem.target = self
        dryRunItem.state = appState.dryRun ? .on : .off
        menu.addItem(dryRunItem)

        menu.addItem(.separator())

        menu.addItem(
            withTitle: "Quit",
            action: #selector(quitApp),
            keyEquivalent: "q"
        ).target = self

        return menu
    }

    @objc
    private func connectJapan() {
        appState.connect(countryCode: "JP")
    }

    @objc
    private func connectUnitedStates() {
        appState.connect(countryCode: "US")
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
    private func disconnect() {
        appState.disconnect()
    }

    @objc
    private func toggleDryRunMode(_ sender: NSMenuItem) {
        appState.dryRun.toggle()
        sender.state = appState.dryRun ? .on : .off
    }

    @objc
    private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

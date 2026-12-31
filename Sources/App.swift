import AppKit
import SwiftUI

@MainActor
final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var monitor: Monitor!
    private var menuBar: MenuBar!
    private var main: NSWindow?
    private var settings: NSWindow?

    func applicationDidFinishLaunching(_: Notification) {
        NSApp.mainMenu = makeMainMenu()
        do {
            monitor = try Monitor(folder: .applicationSupportDirectory.appending(path: "Core 300S"), terminal: Self.terminal())
        } catch {
            let alert = NSAlert()
            alert.messageText = "Core 300S can't open its data"
            alert.informativeText = "Check that your disk isn't full, then open the app again."
            alert.runModal()
            return NSApp.terminate(nil)
        }
        menuBar = MenuBar(monitor, openWindow: { [weak self] in self?.showMain() }, openSettings: { [weak self] in self?.showSettings() })
        // Open at login by default, once: after that it's the user's choice, in Settings.
        if !UserDefaults.standard.bool(forKey: "loginItemOffered") {
            UserDefaults.standard.set(true, forKey: "loginItemOffered")
            LoginItem.set(true)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
        monitor.start()
        if monitor.phase != .signedIn { showMain() }
    }

    /// Opening the app again from Applications, Spotlight or the Dock.
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        showMain()
        return false
    }

    func applicationSupportsSecureRestorableState(_: NSApplication) -> Bool { true }

    @objc private func woke() { monitor.start() }

    // MARK: windows

    @objc func showMain() {
        if main == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 800),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Core 300S"
            window.contentMinSize = NSSize(width: 760, height: 520)
            window.contentView = NSHostingView(rootView: MainView(monitor: monitor))
            window.center()
            window.setFrameAutosaveName("main")
            main = window
        }
        present(main!)
    }

    @objc func showSettings() {
        if settings == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(monitor: monitor)))
            window.styleMask = [.titled, .closable]
            window.title = "Settings"
            window.center()
            settings = window
        }
        present(settings!)
    }

    /// The app has a Dock icon and menus only while a window is open.
    private func present(_ window: NSWindow) {
        window.delegate = self
        window.isReleasedWhenClosed = false
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ note: Notification) {
        guard let window = note.object as? NSWindow else { return }
        if window === main {
            main = nil
            monitor.setWatching("window", false)
        } else {
            settings = nil
        }
        window.contentView = nil // frees the charts
        if main == nil, settings == nil { NSApp.setActivationPolicy(.accessory) }
    }

    /// Live updates only while the window can actually be seen.
    func windowDidChangeOcclusionState(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === main else { return }
        monitor.setWatching("window", window.occlusionState.contains(.visible))
    }

    // MARK: setup

    /// VeSync wants a steady ID for each device that signs in. This one is random and says nothing about the Mac.
    private static func terminal() -> String {
        let key = "terminalID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = "2" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    private func makeMainMenu() -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem()
            holder.submenu = NSMenu(title: title)
            items.forEach(holder.submenu!.addItem)
            bar.addItem(holder)
        }
        func item(_ title: String, _ action: Selector, _ key: String = "", target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            return item
        }
        menu("Core 300S", [
            item("About Core 300S", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), .separator(),
            item("Settings…", #selector(showSettings), ",", target: self), .separator(),
            item("Hide Core 300S", #selector(NSApplication.hide(_:)), "h"), .separator(),
            item("Quit Core 300S", #selector(NSApplication.terminate(_:)), "q"),
        ])
        menu("Edit", [
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        menu("Window", [
            item("Core 300S", #selector(showMain), "0", target: self), .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"), item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        return bar
    }
}

import AppKit
import ServiceManagement
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    static let shared = AppDelegate()  // NSApplication only keeps a weak reference to its delegate
    let model = Model()
    lazy var window: NSWindow = {
        let window = makeWindow(model)
        window.center()
        window.setFrameAutosaveName("main")
        return window
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // No window when macOS starts the app at login, the widget just gets its data.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !atLogin { showWindow() }
        Task {
            await model.refresh()
            while true {
                try? await Task.sleep(for: .seconds(300))
                await model.refresh(quiet: true)
            }
        }
    }

    func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { showWindow(); return true }

    // A click on the widget. "cleanup" only opens the question, nothing is removed without an answer.
    func application(_ application: NSApplication, open urls: [URL]) {
        showWindow()
        if urls.contains(where: { $0.host() == "help" }) { model.showsHelp = true }
        guard urls.contains(where: { $0.host() == "cleanup" }) else { return }
        Task {
            while model.busy != nil { try? await Task.sleep(for: .seconds(0.2)) }
            if !model.status.safe.isEmpty, NSApp.modalWindow == nil { model.confirmAndRemoveSafe() }
        }
    }
}

/// An app without a Dock icon never shows its menu, but ⌘W, ⌘C and the like only work if there is one.
@MainActor func shortcuts() -> NSMenu {
    let menu = NSMenu(), items = NSMenu()
    menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = items
    for (title, action, key) in [
        ("Close", #selector(NSWindow.performClose(_:)), "w"), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ("Copy", #selector(NSText.copy(_:)), "c"), ("Select All", #selector(NSText.selectAll(_:)), "a"),
        ("Hide", #selector(NSApplication.hide(_:)), "h"), ("Quit", #selector(NSApplication.terminate(_:)), "q"),
    ] { items.addItem(withTitle: title, action: action, keyEquivalent: key) }
    return menu
}

let arguments = CommandLine.arguments
if arguments.contains("--self-test") {
    do { try selfTest(); exit(0) } catch { print("FAIL", error.localizedDescription); exit(1) }
}
if let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count {
    try MainActor.assumeIsolated { try snapshot(to: arguments[i + 1]) }
    exit(0)
}
// Only the app itself can add itself to the login items.
if arguments.contains("--enable-login-item") {
    do { try SMAppService.mainApp.register() } catch { print("FAIL", error.localizedDescription); exit(1) }
    exit(SMAppService.mainApp.status == .enabled ? 0 : 1)
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.mainMenu = shortcuts()
    app.delegate = AppDelegate.shared
    app.setActivationPolicy(.accessory)
    app.run()
}

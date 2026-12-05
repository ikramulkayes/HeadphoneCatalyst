// Opens a regular window (with a Dock icon) when the app is opened from Finder,
// Launchpad or Spotlight. When started at login it stays quietly in the menu bar.

import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ note: Notification) {
        if !launchedAsLoginItem() { showWindow() }
    }

    // Clicking the app in Finder/Dock while it's already running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return false
    }

    func showWindow() {
        if window == nil {
            // A hosting controller that reports its preferred size makes the window grow and shrink
            // with the panel (e.g. when the Headphones list opens).
            let host = NSHostingController(rootView: PanelView()
                .environmentObject(HeadphoneModel.shared)
                .padding(.top, 6))
            host.sizingOptions = [.preferredContentSize]
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 460),
                             styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Headphone Catalyst"
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.contentViewController = host
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        NSApp.setActivationPolicy(.regular)   // show in Dock / Cmd-Tab while the window is open
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory) // back to menu-bar only
    }

    private func launchedAsLoginItem() -> Bool {
        guard let ev = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return ev.eventID == kAEOpenApplication &&
            ev.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

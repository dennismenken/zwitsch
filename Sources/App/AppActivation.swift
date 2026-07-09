import AppKit

/// Couples the app's activation policy to its open windows.
///
/// Zwitsch runs as an `LSUIElement` accessory without a Dock icon, which is
/// right for the menu bar popover. Once a real window (editor, settings,
/// version history) opens, the app switches to the regular policy so it shows
/// up in the Dock and the Cmd-Tab switcher and a window that ended up behind
/// other applications can always be recovered. When the last tracked window
/// closes, the app returns to its accessory role.
@MainActor
enum AppActivation {
    private static var trackedWindows = Set<ObjectIdentifier>()

    /// Registers `window` and brings it to the front. While at least one window
    /// is registered the app presents itself as a regular Dock application.
    static func present(_ window: NSWindow) {
        trackedWindows.insert(ObjectIdentifier(window))
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // Cooperative activation may be denied while another app is frontmost.
        // Raising the window regardless guarantees it becomes visible instead
        // of staying buried behind other applications' windows.
        window.orderFrontRegardless()
    }

    /// Stops tracking `window`; call it when the window is about to close. Once
    /// no tracked window remains the app drops back to its accessory role.
    static func windowWillClose(_ window: NSWindow) {
        trackedWindows.remove(ObjectIdentifier(window))
        if trackedWindows.isEmpty {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

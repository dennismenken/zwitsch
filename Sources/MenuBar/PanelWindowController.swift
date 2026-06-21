import AppKit
import SwiftUI

/// Hosts a SwiftUI view in a standalone AppKit window.
///
/// Settings and version history are presented this way instead of as SwiftUI
/// sheets, because a sheet attached to the `MenuBarExtra` popover does not
/// present reliably (the popover closes when the sheet would take focus). A real
/// window is robust and behaves like the rest of the system. Windows are tracked
/// by a string id so a second request focuses the existing window rather than
/// opening a duplicate, and the controller retains itself until the window
/// closes.
@MainActor
final class PanelWindowController: NSObject, NSWindowDelegate {
    private static var open: [String: PanelWindowController] = [:]

    private let id: String
    let window: NSWindow

    /// Presents `content` in a window, or focuses the existing one for `id`.
    static func show(
        id: String,
        title: String,
        size: NSSize,
        minSize: NSSize,
        content: () -> AnyView
    ) {
        if let existing = open[id] {
            existing.window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let controller = PanelWindowController(
            id: id, title: title, size: size, minSize: minSize, content: content()
        )
        open[id] = controller
        controller.window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Closes the window for `id`, if open.
    static func close(id: String) {
        open[id]?.window.close()
    }

    private init(id: String, title: String, size: NSSize, minSize: NSSize, content: AnyView) {
        self.id = id
        let hosting = NSHostingController(rootView: content)
        let window = NSWindow(contentViewController: hosting)
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(size)
        window.minSize = minSize
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        super.init()
        window.delegate = self
    }

    func windowWillClose(_ notification: Notification) {
        PanelWindowController.open[id] = nil
    }
}

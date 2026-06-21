import SwiftUI

/// Application entry point.
///
/// The app is a menu bar utility (`LSUIElement`) and presents its UI through a
/// `MenuBarExtra` rendered in the `.window` style so it can host a rich SwiftUI
/// popover. The shared `ProfileLibrary` and `Settings` live on the
/// `AppDelegate`, which also enforces the accessory activation policy and runs
/// the drift watcher.
@main
struct ZwitschApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(
                library: appDelegate.library,
                settings: appDelegate.settings
            )
        } label: {
            // The Zwitsch logo as a template image: a rounded white tile with the
            // arrows punched out. As a template asset it follows the system tint,
            // so it renders white on the dark menu bar and dark on a light one.
            Image("ZwitschTray")
                .renderingMode(.template)
                .accessibilityLabel("Zwitsch")
        }
        .menuBarExtraStyle(.window)
    }
}

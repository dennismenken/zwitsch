import Foundation
import SwiftUI

/// User-facing application settings backed by `UserDefaults` via `@AppStorage`.
///
/// `Settings` is the observable owner of preferences that influence runtime
/// behavior (launch at login, drift handling, editor layout). The login item
/// toggle is mirrored to `SMAppService` through `LoginItem` so the stored flag
/// and the actual system registration stay in agreement.
@MainActor
final class Settings: ObservableObject {
    /// Defaults keys, kept in one place to avoid string drift.
    enum Key {
        static let launchAtLogin = "settings.launchAtLogin"
        static let watchForDrift = "settings.watchForDrift"
        static let editorSplitRatio = "settings.editorSplitRatio"
        static let editorFontSize = "settings.editorFontSize"
        static let confirmActivation = "settings.confirmActivation"
    }

    /// Inclusive bounds for the editor font size, in points.
    static let minimumFontSize: Double = 10
    static let maximumFontSize: Double = 24
    static let defaultFontSize: Double = 13

    @AppStorage(Key.launchAtLogin) var launchAtLogin: Bool = false {
        didSet { syncLoginItem() }
    }

    @AppStorage(Key.watchForDrift) var watchForDrift: Bool = true
    @AppStorage(Key.editorSplitRatio) var editorSplitRatio: Double = 0.5
    @AppStorage(Key.editorFontSize) var editorFontSize: Double = Settings.defaultFontSize
    @AppStorage(Key.confirmActivation) var confirmActivation: Bool = true

    init() {
        // Reconcile the stored launch-at-login flag with the real system state
        // so an externally changed registration is reflected on launch.
        let actual = LoginItem.isEnabled
        if launchAtLogin != actual {
            launchAtLogin = actual
        }
    }

    private func syncLoginItem() {
        do {
            try LoginItem.setEnabled(launchAtLogin)
        } catch {
            // Reflect the real state if the system rejected the change.
            let actual = LoginItem.isEnabled
            if launchAtLogin != actual {
                launchAtLogin = actual
            }
        }
    }
}

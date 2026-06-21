import Foundation
import ServiceManagement

/// Controls whether the app launches at login via `SMAppService.mainApp`.
///
/// Registration adds the main application as a login item managed by the
/// system; deregistration removes it. The current state is read back from the
/// service's `status`.
enum LoginItem {
    /// Whether the app is currently registered to launch at login.
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Registers or unregisters the app as a login item.
    static func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        if enabled {
            if service.status != .enabled {
                try service.register()
            }
        } else {
            if service.status == .enabled {
                try service.unregister()
            }
        }
    }
}

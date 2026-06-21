import SwiftUI

/// A modal sheet for renaming a profile.
///
/// The sheet edits a local name buffer seeded from the current name and reports
/// the trimmed result through `onCommit`. An empty name is rejected so a profile
/// can never lose its label.
struct RenameProfileSheet: View {
    let initialName: String
    let onCommit: (String) -> Void
    let onCancel: () -> Void

    @State private var name: String = ""

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Profil umbenennen")
                .font(.headline)

            TextField("Name des Profils", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commit)

            HStack {
                Spacer()
                Button("Abbrechen", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Speichern", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 320)
        .onAppear { name = initialName }
    }

    private func commit() {
        let value = trimmedName
        guard !value.isEmpty else { return }
        onCommit(value)
    }
}

/// A modal wrapper that presents the version history of a profile with a close
/// control. The history content itself lives in `VersionHistoryView`.
struct VersionHistorySheet: View {
    let profileID: UUID
    @ObservedObject var library: ProfileLibrary
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VersionHistoryView(profileID: profileID, library: library)

            Divider()

            HStack {
                Spacer()
                Button("Schließen", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(minWidth: 700, idealWidth: 760, minHeight: 460, idealHeight: 480)
    }
}

/// The settings sheet: launch at login, drift watching, activation
/// confirmation, and editor font size.
struct SettingsSheet: View {
    @ObservedObject var settings: Settings
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Einstellungen")
                .font(.headline)

            VStack(alignment: .leading, spacing: 10) {
                Toggle("Bei Anmeldung starten", isOn: $settings.launchAtLogin)
                Toggle("Externe Änderungen überwachen", isOn: $settings.watchForDrift)
                Toggle("Vor Aktivierung bestätigen", isOn: $settings.confirmActivation)
            }
            .toggleStyle(.checkbox)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Schriftgröße im Editor")
                    Spacer()
                    Text("\(Int(settings.editorFontSize.rounded())) pt")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(
                    value: $settings.editorFontSize,
                    in: Settings.minimumFontSize...Settings.maximumFontSize,
                    step: 1
                ) {
                    Text("Schriftgröße")
                } minimumValueLabel: {
                    Text("\(Int(Settings.minimumFontSize))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } maximumValueLabel: {
                    Text("\(Int(Settings.maximumFontSize))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Spacer()
                Button("Fertig", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}

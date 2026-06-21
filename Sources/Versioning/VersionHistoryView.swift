import SwiftUI

/// Version history shown from the menu bar for a profile.
///
/// Restoring a version writes its literal content back into the profile through
/// `library.updateContent`, which itself captures a fresh snapshot of the prior
/// state, so a restore is fully reversible. The current content used for the
/// diff and for new named snapshots is the profile's persisted content.
struct VersionHistoryView: View {
    let profileID: UUID
    @ObservedObject var library: ProfileLibrary

    var body: some View {
        VersionHistoryContent(
            profileID: profileID,
            library: library,
            currentContentProvider: { library.content(of: profileID) },
            restoreBehavior: VersionRestoreBehavior(
                restoreLabel: "Wiederherstellen",
                restoreHelp: "Diesen Stand als aktuellen Profilinhalt setzen",
                restore: { content in
                    try library.updateContent(of: profileID, to: content)
                }
            )
        )
    }
}

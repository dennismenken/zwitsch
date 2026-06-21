import SwiftUI

/// Version history shown inside the editor window.
///
/// Unlike `VersionHistoryView`, which writes a restored version straight back
/// into the library, this variant reports the restored literal content through
/// `onRestore` so the editor can load it as a pending edit. The user then
/// reviews the restored source and saves it explicitly, keeping the canonical
/// string under deliberate control.
///
/// The diff and new named snapshots compare against `currentSourceProvider`,
/// which returns the live editor source so a comparison reflects unsaved edits
/// rather than the last persisted content.
struct EditorVersionHistoryView: View {
    let profileID: UUID
    @ObservedObject var library: ProfileLibrary

    /// Returns the live editor source so the diff and named snapshots reflect
    /// the current, possibly unsaved, editor state.
    let currentSourceProvider: () -> String

    /// Reports the restored snapshot content back to the editor.
    let onRestore: (String) -> Void

    var body: some View {
        VersionHistoryContent(
            profileID: profileID,
            library: library,
            currentContentProvider: currentSourceProvider,
            restoreBehavior: VersionRestoreBehavior(
                restoreLabel: "In Editor laden",
                restoreHelp: "Diesen Stand als Quelltext in den Editor laden",
                restore: { content in
                    onRestore(content)
                }
            )
        )
    }
}

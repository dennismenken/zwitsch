import SwiftUI

/// A single row in the menu bar profile list.
///
/// Clicking the row activates the profile; the active profile is marked with a
/// checkmark and a bolder name. Secondary actions (edit, rename, versions,
/// delete) are reachable both through a trailing actions menu and a context
/// menu, so the row stays compact while keeping every action discoverable.
/// Actions are delivered through closures so the row carries no model wiring.
struct ProfileRowView: View {
    let profile: Profile
    let isActive: Bool
    let onActivate: () -> Void
    let onEdit: () -> Void
    let onRename: () -> Void
    let onShowVersions: () -> Void
    let onDelete: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isActive ? "checkmark" : "circle.dotted")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                .frame(width: 16)
                .accessibilityLabel(isActive ? "Aktiv" : "Inaktiv")

            VStack(alignment: .leading, spacing: 1) {
                Text(profile.name)
                    .font(.system(size: 13, weight: isActive ? .semibold : .regular))
                    .lineLimit(1)
                Text("Geändert \(profile.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            actionsMenu
                .opacity(isHovering ? 1 : 0.35)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 10)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHovering ? Color.primary.opacity(0.06) : Color.clear)
        )
        .onTapGesture {
            if !isActive { onActivate() }
        }
        .onHover { isHovering = $0 }
        .contextMenu { menuItems }
    }

    private var actionsMenu: some View {
        Menu {
            menuItems
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 13))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Aktionen")
    }

    @ViewBuilder
    private var menuItems: some View {
        if !isActive {
            Button {
                onActivate()
            } label: {
                Label("Aktivieren", systemImage: "bolt.fill")
            }
            Divider()
        }
        Button {
            onEdit()
        } label: {
            Label("Bearbeiten", systemImage: "square.and.pencil")
        }
        Button {
            onRename()
        } label: {
            Label("Umbenennen", systemImage: "pencil")
        }
        Button {
            onShowVersions()
        } label: {
            Label("Versionen", systemImage: "clock.arrow.circlepath")
        }
        Divider()
        Button(role: .destructive) {
            onDelete()
        } label: {
            Label("Löschen", systemImage: "trash")
        }
    }
}

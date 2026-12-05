import SwiftUI

extension Resolution {
    var title: String {
        switch self { case .local: "Use this Mac"; case .remote: "Use GitHub"; case .edited: "Use edited contents"; case .deferItem: "Deferred"; case .delete: "Deletion confirmed" }
    }
}

struct ChangeStatusLabel: View {
    let action: SyncAction
    let resolution: Resolution?
    var isSelected = false
    var body: some View {
        if action == .conflict, let resolution {
            if resolution == .deferItem {
                Label("Deferred", systemImage: "pause.circle").foregroundStyle(isSelected ? AppTheme.selectedInk : AppTheme.muted)
            } else {
                Label("Ready to apply", systemImage: "checkmark.circle").foregroundStyle(isSelected ? AppTheme.selectedInk : AppTheme.success)
            }
        } else {
            Label(action == .conflict ? "Needs resolution" : action.title, systemImage: action.symbol).foregroundStyle(isSelected ? AppTheme.selectedInk : action.color)
        }
    }
}

struct ConflictView: View {
    @Bindable var model: AppModel
    let change: PlannedChange
    @Binding var editing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("This Mac and GitHub differ. Choose the contents to keep on both sides, edit a merged version, or defer.")
                .font(AppTheme.body).foregroundStyle(AppTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack { choices }
                VStack(alignment: .leading, spacing: 8) { choices }
            }
            if let resolution = model.resolutions[change.id] {
                Text(resolution == .deferItem ? "Deferred. Both sides will be preserved." : "\(resolution.title) selected. Pending until you apply changes.")
                    .font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("conflict-resolution-summary")
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.surface, in: .rect(cornerRadius: AppTheme.panelRadius))
    }
    @ViewBuilder private var choices: some View {
        Button { model.choose(.local, for: change.id) } label: {
            choiceLabel("Use this Mac", selected: model.resolutions[change.id] == .local)
        }.disabled(change.local == nil).accessibilityIdentifier("resolve-local")
        Button { model.choose(.remote, for: change.id) } label: {
            choiceLabel("Use GitHub", selected: model.resolutions[change.id] == .remote)
        }.disabled(change.remote == nil).accessibilityIdentifier("resolve-remote")
        if change.local == nil || change.remote == nil {
            Button(actionTitle: "Delete item", role: .destructive) { model.choose(.delete, for: change.id) }.accessibilityIdentifier("resolve-delete")
        }
        Button(actionTitle: "Edit…") { editing = true }.accessibilityIdentifier("resolve-edit")
        Button { model.choose(.deferItem, for: change.id) } label: {
            choiceLabel("Defer", selected: model.resolutions[change.id] == .deferItem)
        }.accessibilityIdentifier("resolve-defer")
    }

    private func choiceLabel(_ title: String, selected: Bool) -> some View {
        HStack(spacing: 5) {
            if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            Text(title).font(AppTheme.body)
        }.foregroundStyle(selected ? AppTheme.accent : AppTheme.ink)
    }
}

import SwiftUI

struct ChangeReviewView: View {
    @Bindable var model: AppModel
    let change: PlannedChange
    @State private var editing = false
    @State private var editedText = ""
    var body: some View {
        let comparison = ChangeComparison(local: change.local.map { String(decoding: $0.content, as: UTF8.self) }, remote: change.remote.map { String(decoding: $0.content, as: UTF8.self) })
        let lineNumberSample = String(max(100, comparison.local.count, comparison.remote.count))
        GeometryReader { geometry in
            let stacked = geometry.size.width < 460
            let columns = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            let header = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            let columnHeight = stacked ? min(220, max(180, geometry.size.height / 2)) : max(100, geometry.size.height - (change.action == .conflict ? 300 : 210))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        header {
                            Text(change.id.path).font(AppTheme.sectionTitle).textSelection(.enabled)
                                .foregroundStyle(AppTheme.ink).fixedSize(horizontal: false, vertical: true)
                                .layoutPriority(1)
                            if !stacked { Spacer(minLength: 0) }
                            ChangeStatusLabel(action: change.action, resolution: model.resolutions[change.id])
                                .font(AppTheme.caption).fixedSize()
                                .accessibilityIdentifier("change-review-status")
                        }
                        HStack(spacing: 10) {
                            ProviderLabel(provider: change.id.provider)
                            Divider().frame(height: 12)
                            Text(change.id.kind.rawValue.capitalized).foregroundStyle(AppTheme.muted)
                        }.font(AppTheme.caption)
                    }
                    Text("Changed lines: − on this Mac, + on GitHub.")
                        .font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    columns {
                        contentColumn("This Mac", symbol: "desktopcomputer", entry: change.local, lines: comparison.local, lineNumberSample: lineNumberSample, marker: "−", color: AppTheme.danger, fill: AppTheme.removed)
                            .frame(height: columnHeight)
                        contentColumn("GitHub", symbol: "externaldrive.connected.to.line.below", entry: change.remote, lines: comparison.remote, lineNumberSample: lineNumberSample, marker: "+", color: AppTheme.success, fill: AppTheme.added)
                            .frame(height: columnHeight)
                    }
                    if change.action == .conflict {
                        ConflictView(model: model, change: change, editing: $editing)
                        if case .edited(let entry) = model.resolutions[change.id] {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Edited contents to apply to both sides").font(AppTheme.caption.weight(.semibold))
                                    .fixedSize(horizontal: false, vertical: true)
                                ScrollView {
                                    Text(String(decoding: entry.content, as: UTF8.self)).font(AppTheme.code).textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                                        .accessibilityIdentifier("edited-resolution-preview")
                                }.frame(height: 90).background(AppTheme.field, in: .rect(cornerRadius: AppTheme.controlRadius))
                            }
                        }
                    } else if [.deleteLocal, .deleteRemote].contains(change.action) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("This is a deletion detected against the last verified baseline. Choose Delete to remove the item, Keep to restore it, or Defer.").font(AppTheme.body)
                                .fixedSize(horizontal: false, vertical: true)
                            ViewThatFits(in: .horizontal) {
                                HStack { deletionChoices }
                                VStack(alignment: .leading, spacing: 8) { deletionChoices }
                            }
                        }
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.surface, in: .rect(cornerRadius: AppTheme.panelRadius))
                    } else if change.action == .unavailable || change.action == .unmanage {
                        Text("This item is preserved. Fix the scan notice or leave it deferred; unavailable scopes never imply deletion.").font(AppTheme.body).foregroundStyle(AppTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        if change.action == .unavailable { Button(actionTitle: "Defer item") { model.choose(.deferItem, for: change.id) } }
                    }
                    Divider()
                    Label("Review files for private information before publishing.", systemImage: "info.circle")
                        .font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }.accessibilityElement(children: .contain)
                .accessibilityIdentifier("change-review-scroll")
                .id(change.id)
        }.background(AppTheme.canvas)
        .sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Edit resolution: \(change.id.path)").font(AppTheme.sectionTitle)
                Text("The edited contents will be applied to both this Mac and GitHub.").font(AppTheme.body).foregroundStyle(AppTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $editedText).font(AppTheme.code)
                    .scrollContentBackground(.hidden).padding(8).background(AppTheme.field)
                    .clipShape(.rect(cornerRadius: AppTheme.controlRadius))
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.controlRadius).stroke(AppTheme.separator))
                    .accessibilityIdentifier("resolution-editor")
                Divider()
                HStack {
                    Button(actionTitle: "Cancel") { editing = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(actionTitle: "Use edited contents") {
                        guard let original = change.local ?? change.remote ?? change.base else { return }
                        model.choose(.edited(SyncEntry(id: original.id, relativePath: original.relativePath, content: Data(editedText.utf8), isExecutable: original.isExecutable)), for: change.id)
                        editing = false
                    }.buttonStyle(.borderedProminent).accessibilityIdentifier("use-edited-contents")
                }
            }.padding(AppTheme.pagePadding).frame(width: 620, height: 470)
                .foregroundStyle(AppTheme.ink).background(AppTheme.canvas).tint(AppTheme.accent)
                .onAppear {
                    let entry: SyncEntry?
                    if case .edited(let edited) = model.resolutions[change.id] { entry = edited }
                    else { entry = change.local ?? change.remote ?? change.base }
                    editedText = String(decoding: entry?.content ?? Data(), as: UTF8.self)
                }
        }
    }
    @ViewBuilder private var deletionChoices: some View {
        Button(actionTitle: "Delete item", role: .destructive) { model.choose(.delete, for: change.id) }.accessibilityIdentifier("resolve-delete")
        Button(actionTitle: "Keep item") { model.choose(change.local == nil ? .remote : .local, for: change.id) }
        Button(actionTitle: "Defer") { model.choose(.deferItem, for: change.id) }
    }

    private func contentColumn(_ title: String, symbol: String, entry: SyncEntry?, lines: [ChangeComparison.Line], lineNumberSample: String, marker: String, color: Color, fill: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Label(title, systemImage: symbol).font(AppTheme.body.weight(.semibold))
                if let entry, change.local?.isExecutable != change.remote?.isExecutable {
                    Text(entry.isExecutable ? "Executable" : "Not executable").font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(AppTheme.surface)
            Divider()
            ScrollView([.horizontal, .vertical]) {
                if entry != nil {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(lines) { line in
                            HStack(alignment: .top, spacing: 8) {
                                Text(lineNumberSample).hidden()
                                    .overlay(alignment: .trailing) { Text("\(line.number)").foregroundStyle(AppTheme.muted) }
                                    .textSelection(.disabled)
                                Text(marker).hidden()
                                    .overlay { if line.isChanged { Text(marker).foregroundStyle(color) } }
                                    .accessibilityHidden(true)
                                Text(line.text.isEmpty ? " " : line.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                    .accessibilityValue(line.isChanged ? "Changed line \(line.number)" : "")
                            }.padding(.horizontal, 8).padding(.vertical, 4)
                                .background(line.isChanged ? fill : AppTheme.field)
                        }
                    }.font(AppTheme.code).padding(.vertical, 8)
                } else { Text("Not present").font(AppTheme.body).foregroundStyle(AppTheme.muted).padding(12) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(AppTheme.field)
        }.frame(minWidth: 0, maxWidth: .infinity)
            .clipShape(.rect(cornerRadius: AppTheme.panelRadius))
    }
}

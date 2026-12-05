import SwiftUI

extension ProviderID {
    var title: String { self == .codex ? "Codex" : "Claude Code" }
}
extension CheckProgress {
    var title: String {
        switch self {
        case .inspectingLocalFiles: "Inspecting local settings…"
        case .readingPlugins(let provider): "Checking \(provider.title) plugins…"
        case .readingSettings(let provider): "Reading \(provider.title) settings…"
        case .verifyingLocalFiles: "Verifying local settings…"
        case .fetchingRepository: "Reading GitHub repository…"
        case .fetchingManifest: "Reading the GitHub file list…"
        case .fetchingFile(_, let index, let total): "Loading GitHub file \(index) of \(total)…"
        case .verifyingRepository: "Verifying GitHub files…"
        case .comparing: "Comparing this Mac with GitHub…"
        }
    }
    var detail: String {
        switch self {
        case .inspectingLocalFiles: "Inspecting selected provider files on this Mac."
        case .readingPlugins: "Reading the installed plugin inventory."
        case .readingSettings: "Reading user rules, skills, MCP servers, and local plugin sources."
        case .verifyingLocalFiles: "Checking that local settings have not changed during the scan."
        case .fetchingRepository: "Reading repository details, the current branch, and file metadata."
        case .fetchingManifest: "Finding the settings files managed in this repository."
        case .fetchingFile(let path, _, _): path
        case .verifyingRepository: "Checking that the GitHub branch has not changed during loading."
        case .comparing: "Preparing changes for your review."
        }
    }
}
extension ItemKind {
    var title: String {
        switch self {
        case .instructions: "User rules"
        case .skill: "Skills"
        case .mcp: "MCP servers"
        case .plugin: "Installed plugins"
        case .localPlugin: "Local plugin sources"
        }
    }
    var symbol: String {
        switch self {
        case .instructions: "doc.text"
        case .skill: "folder"
        case .mcp: "server.rack"
        case .plugin: "puzzlepiece.extension"
        case .localPlugin: "folder.badge.gearshape"
        }
    }
}
extension SyncAction {
    var title: String {
        switch self {
        case .unchanged: "Unchanged"
        case .upload: "Upload"
        case .download: "Download"
        case .deleteLocal: "Delete on Mac"
        case .deleteRemote: "Delete on GitHub"
        case .conflict: "Conflict"
        case .unavailable: "Unavailable"
        case .unmanage: "Unmanaged"
        }
    }
    var symbol: String {
        switch self {
        case .upload: "arrow.up"
        case .download: "arrow.down"
        case .conflict, .unavailable: "exclamationmark.circle"
        case .deleteLocal, .deleteRemote: "trash"
        case .unmanage: "minus.circle"
        case .unchanged: "checkmark"
        }
    }
    var color: Color {
        switch self {
        case .conflict, .deleteLocal, .deleteRemote: AppTheme.danger
        case .unavailable, .unmanage: AppTheme.warning
        default: AppTheme.accent
        }
    }
}

struct SyncView: View {
    @Bindable var model: AppModel
    @State private var expandedCategories: Set<ItemKind> = [.instructions]
    @State private var expandedSkills: Set<ItemID> = []
    @FocusState private var changeListFocused: Bool
    @Environment(\.controlActiveState) private var controlActiveState
    var body: some View {
        let selectableIDs = model.selectableChangeIDs
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                PageHeading(title: "Review changes", subtitle: "Choose what to sync between this Mac and GitHub.")
                Spacer(minLength: 16)
                Button { model.checkForChanges() } label: {
                    Label("Check for changes", systemImage: "arrow.clockwise").font(AppTheme.body)
                }
                    .buttonStyle(.bordered).controlSize(.large)
                    .disabled(model.busy || !model.connectionReady || model.recovery != nil)
                    .accessibilityIdentifier("check-changes")
            }.padding(AppTheme.pagePadding).fixedSize(horizontal: false, vertical: true)
            Divider()
            if !model.isCheckingForChanges, model.recovery == nil, let plan = model.plan {
                ScanCoverageView(scan: plan.local, preferences: model.preferences, activeCodexInstructionFile: model.activeCodexInstructionFile) { model.page = .settings }
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
            }
            if model.isCheckingForChanges {
                VStack(spacing: 16) {
                    ProgressView().controlSize(.large).accessibilityHidden(true)
                    VStack(spacing: 8) {
                        Text(model.checkProgress?.title ?? "Checking for changes…").font(AppTheme.sectionTitle)
                            .accessibilityIdentifier("checking-changes-title")
                        Text(model.checkProgress?.detail ?? "Reading selected provider settings and comparing them with GitHub.")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(model.checkProgress?.detail ?? "Reading selected provider settings and comparing them with GitHub.")
                            .accessibilityIdentifier("checking-changes-detail")
                    }.multilineTextAlignment(.center).frame(maxWidth: 380)
                }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("checking-changes")
            } else if let recovery = model.recovery {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Synchronization needs recovery", systemImage: "arrow.trianglehead.clockwise")
                            .font(AppTheme.sectionTitle)
                            .accessibilityAddTraits(.isHeader)
                        Text("Remote state: \(recovery.remoteOutcome.rawValue). \(recovery.lastError ?? "The previous operation stopped before every item was verified.")")
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { recoveryActions }
                            VStack(alignment: .leading, spacing: 8) { recoveryActions }
                        }
                        .controlSize(.large)
                        .disabled(model.busy || model.account == nil)
                        Text("Resume checks remote identity and files before continuing. Existing backups remain in AISync Application Support.")
                            .foregroundStyle(AppTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: 520, alignment: .leading)
                    .padding(AppTheme.pagePadding)
                    .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("recovery-state")
            } else if model.plan != nil, !model.visibleChanges.isEmpty {
                HSplitView {
                    VStack(spacing: 0) {
                        HStack {
                            Button("Select all") { model.selectAllVisibleChanges() }
                                .disabled(!model.canChangeSelection || selectableIDs.isSubset(of: model.selected))
                                .accessibilityIdentifier("select-all-changes")
                            Button("Deselect all") { model.deselectAllVisibleChanges() }
                                .disabled(!model.canChangeSelection || selectableIDs.isDisjoint(with: model.selected))
                                .accessibilityIdentifier("deselect-all-changes")
                            Spacer(minLength: 0)
                        }.buttonStyle(.borderless).controlSize(.regular)
                            .font(AppTheme.caption).padding(.horizontal, 16).padding(.vertical, 12)
                        Divider()
                        List(selection: $model.selectedItem) {
                            ForEach(ItemKind.allCases, id: \.self) { kind in
                                let changes = model.visibleChanges.filter { $0.id.kind == kind }
                                if !changes.isEmpty {
                                    Button {
                                        if expandedCategories.contains(kind) { expandedCategories.remove(kind) }
                                        else { expandedCategories.insert(kind) }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: expandedCategories.contains(kind) ? "chevron.down" : "chevron.right").font(AppTheme.caption).foregroundStyle(.secondary).frame(width: 14)
                                            Image(systemName: kind.symbol).foregroundStyle(AppTheme.muted)
                                            Text(kind == .instructions ? "Global instructions" : kind.title).font(AppTheme.body.weight(.semibold))
                                            Spacer(minLength: 4)
                                            Text("\(changes.count)").font(AppTheme.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        }.padding(.vertical, 8).contentShape(.rect)
                                    }.buttonStyle(.plain).accessibilityValue(expandedCategories.contains(kind) ? "Expanded" : "Collapsed")
                                    if expandedCategories.contains(kind) {
                                        if kind == .skill {
                                            ForEach(skillGroups(changes)) { group in
                                                if group.id.path.hasSuffix("/") {
                                                    Button {
                                                        if expandedSkills.contains(group.id) { expandedSkills.remove(group.id) }
                                                        else { expandedSkills.insert(group.id) }
                                                    } label: {
                                                        HStack(spacing: 6) {
                                                            Image(systemName: expandedSkills.contains(group.id) ? "chevron.down" : "chevron.right").font(AppTheme.caption).foregroundStyle(.secondary).frame(width: 14)
                                                            Image(systemName: "folder").foregroundStyle(.secondary)
                                                            VStack(alignment: .leading, spacing: 3) {
                                                                Text(String(group.id.path.dropLast())).lineLimit(1)
                                                                Text(group.id.provider.title).font(AppTheme.caption).foregroundStyle(.secondary)
                                                            }
                                                            Spacer(minLength: 4)
                                                            Text("\(group.changes.count)").font(AppTheme.caption.monospacedDigit()).foregroundStyle(.secondary)
                                                        }.padding(.vertical, 4).padding(.leading, 14).contentShape(.rect)
                                                    }.buttonStyle(.plain).accessibilityValue(expandedSkills.contains(group.id) ? "Expanded" : "Collapsed")
                                                    if expandedSkills.contains(group.id) {
                                                        ForEach(group.changes, id: \.id) { change in changeRow(change, skillRoot: group.id.path).padding(.leading, 28) }
                                                    }
                                                } else {
                                                    ForEach(group.changes, id: \.id) { change in changeRow(change).padding(.leading, 14) }
                                                }
                                            }
                                        } else {
                                            ForEach(changes, id: \.id) { change in changeRow(change).padding(.leading, 14) }
                                        }
                                    }
                                }
                            }
                        }.listStyle(.inset).scrollContentBackground(.hidden).listItemTint(AppTheme.accent)
                            .focused($changeListFocused)
                            .onChange(of: model.selectedItem, initial: true) { _, id in
                                guard let id else { return }
                                expandedCategories.insert(id.kind)
                                if id.kind == .skill, id.path.contains("/") { expandedSkills.insert(skillGroupID(id)) }
                            }
                    }.frame(minWidth: 230, idealWidth: 250, maxWidth: 280)
                        .background(AppTheme.surface)
                    ZStack {
                        if let change = model.currentChange { ChangeReviewView(model: model, change: change) }
                        else { ContentUnavailableView("Select a change", systemImage: "doc.text.magnifyingglass", description: Text("Compare this Mac and GitHub before applying.")) }
                    }.frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                }.frame(minHeight: 0, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label(model.plan == nil ? "Ready when you are" : (model.plan?.local.hasUnavailableItems == false ? "Comparable settings match" : "Some settings were not checked"), systemImage: model.plan == nil ? "arrow.left.arrow.right" : (model.plan?.local.hasUnavailableItems == false ? "checkmark.circle" : "exclamationmark.triangle"))
                } description: {
                    Text(model.repository == nil ? "Connect GitHub and choose a repository first." : (model.plan == nil ? "Check for changes to read selected provider settings and compare them with GitHub." : "Review scan coverage above. Items that were not checked are preserved on this Mac and GitHub."))
                } actions: {
                    if model.repository == nil { Button(actionTitle: "Open connection") { model.page = .connection } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if !model.isCheckingForChanges, model.recovery == nil, let diagnostics = model.plan?.local.diagnostics, !diagnostics.isEmpty {
                DisclosureGroup("\(diagnostics.count) scan notices — unavailable files are preserved") {
                    ScrollView { VStack(alignment: .leading, spacing: 8) { ForEach(Array(diagnostics.enumerated()), id: \.offset) { _, diagnostic in Text("\(diagnostic.path): \(diagnostic.message)").font(AppTheme.caption).frame(maxWidth: .infinity, alignment: .leading) } }.padding(.top, 6) }.frame(maxHeight: 100)
                }.padding(.horizontal, 20).padding(.vertical, 10)
            }
            if model.recovery == nil { applyBar }
        }
    }

    @ViewBuilder private var recoveryActions: some View {
        Button(actionTitle: "Review and resume recovery") { model.reviewApply() }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("resume-recovery")
        Button(actionTitle: "Restore local backup…", role: .destructive) {
            model.restoreIdleConfirmed = false
            model.restoreSheet = true
        }
        .accessibilityIdentifier("restore-local-backup")
    }

    private var applyBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    if model.isCheckingForChanges {
                        Text("Waiting for comparison results")
                            .font(AppTheme.body.weight(.semibold))
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 16) { applyStatus }
                            VStack(alignment: .leading, spacing: 4) { applyStatus }
                        }
                    }
                    Text(model.isCheckingForChanges ? "You can review and apply changes when the check finishes." : "Unchecked items are deferred. Deletions need an explicit choice.")
                        .font(AppTheme.caption)
                        .foregroundStyle(AppTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(actionTitle: "Apply changes…") { model.reviewApply() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .fixedSize()
                    .disabled(!model.readyToApply || model.busy)
                    .accessibilityIdentifier("apply-changes")
            }.padding(.horizontal, 24).padding(.vertical, 16).background(AppTheme.surface)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var applyStatus: some View {
        Text("\(model.selected.count) selected")
            .font(AppTheme.body.weight(.semibold)).monospacedDigit()
        Label("\(model.selectedUnresolvedConflictCount) unresolved conflicts", systemImage: model.selectedUnresolvedConflictCount == 0 ? "checkmark.circle" : "exclamationmark.circle")
            .font(AppTheme.caption).monospacedDigit()
            .foregroundStyle(model.selectedUnresolvedConflictCount == 0 ? AppTheme.muted : AppTheme.danger)
    }
    private func changeRow(_ change: PlannedChange, skillRoot: String? = nil) -> some View {
        let isSelected = model.selectedItem == change.id && changeListFocused && controlActiveState != .inactive
        let foreground = isSelected ? AppTheme.selectedInk : AppTheme.ink
        return HStack(alignment: .top, spacing: 10) {
            Toggle("Include \(change.id.path)", isOn: Binding(get: { model.selected.contains(change.id) }, set: { if $0 { model.selected.insert(change.id) } else { model.selected.remove(change.id) } }))
                .labelsHidden().toggleStyle(.checkbox).disabled(!model.selectableChangeIDs.contains(change.id))
            VStack(alignment: .leading, spacing: 5) {
                Text(skillRoot.map { String(change.id.path.dropFirst($0.count)) } ?? change.id.path)
                    .font(AppTheme.body.weight(.medium)).foregroundStyle(foreground).lineLimit(2)
                if skillRoot == nil { Text(change.id.provider.title).font(AppTheme.caption).foregroundStyle(isSelected ? AppTheme.selectedInk : AppTheme.muted) }
                if change.id.provider == .codex, change.id.kind == .instructions {
                    if change.id.path == "AGENTS.override.md" { Text("Overrides AGENTS.md when not blank").font(AppTheme.caption).foregroundStyle(isSelected ? AppTheme.selectedInk : AppTheme.muted) }
                    else if model.activeCodexInstructionFile == "AGENTS.override.md" { Text("Shadowed by AGENTS.override.md in this user folder").font(AppTheme.caption).foregroundStyle(isSelected ? AppTheme.selectedInk : AppTheme.muted) }
                }
                ChangeStatusLabel(action: change.action, resolution: model.resolutions[change.id], isSelected: isSelected).font(AppTheme.caption)
                if let resolution = model.resolutions[change.id], change.action != .conflict || resolution != .deferItem { Text(resolution.title).font(AppTheme.caption).foregroundStyle(isSelected ? AppTheme.selectedInk : AppTheme.muted) }
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 8).tag(change.id)
    }
    private func skillGroupID(_ id: ItemID) -> ItemID {
        let root = String(id.path.split(separator: "/").first ?? "")
        return ItemID(provider: id.provider, kind: .skill, path: root + (id.path.contains("/") ? "/" : ""))
    }
    private func skillGroups(_ changes: [PlannedChange]) -> [SkillChangeGroup] {
        Dictionary(grouping: changes, by: { skillGroupID($0.id) }).map { SkillChangeGroup(id: $0.key, changes: $0.value) }.sorted {
            if $0.id.provider != $1.id.provider { return $0.id.provider == .codex }
            return $0.id.path.localizedStandardCompare($1.id.path) == .orderedAscending
        }
    }
}

private struct SkillChangeGroup: Identifiable {
    let id: ItemID
    let changes: [PlannedChange]
}

private struct ScanCoverageView: View {
    let scan: ScanResult
    let preferences: AppPreferences
    let activeCodexInstructionFile: String?
    let openSettings: () -> Void
    @State private var showsDetails = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text("Scan coverage").font(AppTheme.body.weight(.semibold))
                    Spacer(minLength: 0)
                    coverageActions
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Scan coverage").font(AppTheme.body.weight(.semibold))
                    coverageActions
                }
            }
            HStack(alignment: .top, spacing: 24) {
                ForEach(ProviderID.allCases, id: \.self) { provider in
                    let skipped = ItemKind.allCases.filter { scan.unavailableScopes.contains(ItemScope(provider: provider, kind: $0)) && ($0 != .localPlugin || !preferences.sources(provider).isEmpty) }
                    let unmanaged = scan.unmanagedItems.filter { $0.provider == provider }.count
                    let unavailableSkills = (scan.unavailableSkills ?? []).filter { $0.provider == provider }.count
                    let checked = scan.snapshot.entries.keys.filter { $0.provider == provider }.count
                    VStack(alignment: .leading, spacing: 6) {
                        let status = Label("\(checked) items checked", systemImage: skipped.isEmpty && unmanaged == 0 && unavailableSkills == 0 ? "checkmark.circle" : "exclamationmark.circle")
                            .font(AppTheme.caption).foregroundStyle(skipped.isEmpty && unmanaged == 0 && unavailableSkills == 0 ? AppTheme.muted : AppTheme.warning)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                ProviderLabel(provider: provider).font(AppTheme.body.weight(.medium))
                                status
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                ProviderLabel(provider: provider).font(AppTheme.body.weight(.medium))
                                status
                            }
                        }
                        if !skipped.isEmpty {
                            Text("Not checked: " + skipped.map(\.title).joined(separator: ", "))
                                .font(AppTheme.caption).foregroundStyle(AppTheme.warning)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if unmanaged > 0 { Text("\(unmanaged) unmanaged").font(AppTheme.caption).foregroundStyle(AppTheme.warning) }
                        if unavailableSkills > 0 { Text("\(unavailableSkills) skills not checked; review scan notices.").font(AppTheme.caption).foregroundStyle(AppTheme.warning) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.frame(maxWidth: 760, alignment: .leading)
            if let activeCodexInstructionFile {
                Text("Codex user rules folder: \(activeCodexInstructionFile) takes priority.")
                    .font(AppTheme.caption).foregroundStyle(AppTheme.muted).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("codex-instruction-priority")
            }
        }.padding(.horizontal, AppTheme.pagePadding).padding(.vertical, 12)
            .popover(isPresented: $showsDetails) {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Scan coverage").font(AppTheme.sectionTitle)
                    coverageDetails
                    Text("Not checked and unmanaged items are excluded from this comparison and preserved on this Mac and GitHub.").font(AppTheme.caption).foregroundStyle(AppTheme.muted).fixedSize(horizontal: false, vertical: true)
                    HStack { Spacer(); Button(actionTitle: "Done") { showsDetails = false }.keyboardShortcut(.cancelAction) }
                }.padding(20).frame(width: 520).background(AppTheme.canvas)
            }
    }

    private var coverageActions: some View {
        HStack(spacing: 12) {
            Button("All categories…") { showsDetails = true }
            Button("Review provider settings", action: openSettings)
                .accessibilityIdentifier("review-provider-settings")
        }
        .buttonStyle(.borderless)
        .controlSize(.regular)
        .font(AppTheme.body)
    }

    private var coverageDetails: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
            GridRow {
                Text("Settings").foregroundStyle(.secondary)
                ForEach(ProviderID.allCases, id: \.self) { Text($0.title).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading) }
            }
            ForEach(ItemKind.allCases, id: \.self) { kind in
                GridRow {
                    Text(kind.title)
                    ForEach(ProviderID.allCases, id: \.self) { provider in
                        status(provider, kind: kind).accessibilityHint("Scan coverage for \(provider.title), \(kind.title)")
                            .accessibilityIdentifier("coverage-\(provider.rawValue)-\(kind.rawValue)")
                    }
                }
            }
        }.font(AppTheme.caption).fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder private func status(_ provider: ProviderID, kind: ItemKind) -> some View {
        let scope = ItemScope(provider: provider, kind: kind)
        if scan.unavailableScopes.contains(scope) {
            if kind == .localPlugin, preferences.sources(provider).isEmpty {
                Label("Not selected", systemImage: "minus.circle").foregroundStyle(.secondary)
            } else if kind == .plugin, preferences.installer(provider) == nil {
                Label("Choose executable", systemImage: "exclamationmark.circle").foregroundStyle(AppTheme.warning)
            } else {
                Label("Not checked", systemImage: "exclamationmark.circle").foregroundStyle(AppTheme.warning)
            }
        } else {
            let count = scan.snapshot.entries.keys.filter { $0.provider == provider && $0.kind == kind }.count
            let unmanaged = scan.unmanagedItems.filter { $0.provider == provider && $0.kind == kind }.count
            let unavailable = (scan.unavailableSkills ?? []).filter { $0.provider == provider && $0.kind == kind }.count
            if unavailable > 0 {
                Label("\(count) checked, \(unavailable) skills not checked", systemImage: "exclamationmark.circle").foregroundStyle(AppTheme.warning)
            } else if unmanaged > 0 {
                Label("\(count) checked, \(unmanaged) unmanaged", systemImage: "exclamationmark.circle").foregroundStyle(AppTheme.warning)
            } else {
                Label(count == 0 ? "No items found" : "\(count) checked", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
        }
    }
}

struct ApplyReviewView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(model.recovery == nil ? "Confirm synchronization" : "Resume synchronization").font(AppTheme.pageTitle)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let repository = model.repository {
                        HStack {
                            Text("\(repository.owner)/\(repository.name)").font(AppTheme.sectionTitle)
                            Spacer()
                            Label(repository.isPrivate ? "Private" : "Public", systemImage: repository.isPrivate ? "lock" : "globe")
                                .font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                        }
                    }
                    if model.fixture { Label("Synthetic preview: writes only isolated temporary files", systemImage: "testtube.2").foregroundStyle(AppTheme.warning) }
                    Text("Uploads publish the reviewed contents. Downloads update provider files on this Mac. Backups are captured before local writes.")
                    let overrideID = ItemID(provider: .codex, kind: .instructions, path: "AGENTS.override.md")
                    if model.selected.contains(overrideID) || model.recovery?.mutations.contains(where: { $0.relativePath == "codex/instructions/AGENTS.override.md" }) == true {
                        Label("In the Codex user folder, AGENTS.override.md takes priority over AGENTS.md when it is not blank. Writing, emptying, or deleting the override can change which file is used. Other Macs need an AISync version that supports override files.", systemImage: "info.circle")
                            .foregroundStyle(AppTheme.muted).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("codex-override-review-warning")
                    }
                    if model.visibleChanges.contains(where: { model.selected.contains($0.id) && $0.id.provider == .codex && [.mcp, .plugin].contains($0.id.kind) }) {
                        Label("Codex config.toml comments, formatting, and key order will be rewritten if MCP or plugin fields change. Original bytes are retained in the protected backup.", systemImage: "doc.badge.gearshape")
                            .foregroundStyle(AppTheme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    let deletions = model.visibleChanges.filter { model.selected.contains($0.id) && model.resolutions[$0.id] == .delete }
                    if !deletions.isEmpty {
                        Label("\(deletions.count) explicit deletions", systemImage: "trash").foregroundStyle(AppTheme.danger)
                        ForEach(deletions, id: \.id) { Text($0.id.path).font(AppTheme.code) }
                    }
                    if !model.sharedFileChanges.isEmpty {
                        GroupBox("Skill files on this Mac") {
                            VStack(alignment: .leading, spacing: 16) {
                                Text("Review the original file for each change. Skills that share a file are updated together.").foregroundStyle(AppTheme.muted)
                                ForEach(model.sharedFileChanges, id: \.target) { mutation in
                                    let items = (mutation.relatedItems ?? []).sorted { "\($0.provider.rawValue)/\($0.path)" < "\($1.provider.rawValue)/\($1.path)" }
                                    VStack(alignment: .leading, spacing: 6) {
                                        if items.count > 1 { Label("\(items.count) skill paths share this file", systemImage: "link").font(AppTheme.body.weight(.semibold)) }
                                        ForEach(items, id: \.self) { item in
                                            Text("\(item.provider.title) · \(item.path)").font(AppTheme.caption).textSelection(.enabled)
                                        }
                                        Text(mutation.content == nil ? "Delete original file:" : "Write original file:").foregroundStyle(AppTheme.muted)
                                        Text(mutation.target.path).font(AppTheme.code).textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .accessibilityIdentifier("skill-file-target")
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.accessibilityIdentifier("skill-file-review")
                    }
                    Toggle("I reviewed the selected files for private information", isOn: $model.privateReviewConfirmed).accessibilityIdentifier("confirm-private-review")
                    if model.requiresProviderIdleConfirmation {
                        Toggle("Codex and Claude Code are idle and closed", isOn: $model.providerIdleConfirmed).accessibilityIdentifier("confirm-idle")
                    } else {
                        Text("Provider files and plugins on this Mac will not change.").foregroundStyle(AppTheme.muted)
                    }
                    if !model.pluginPlans.isEmpty {
                        Divider()
                        Text("Plugin installation approval").font(AppTheme.sectionTitle)
                        Text("These commands run only after this exact source and command plan is approved. Scope: user.")
                        ForEach(model.pluginPlans, id: \.id) { plan in
                            Text(plan.provider.title).font(AppTheme.body.weight(.semibold))
                            ForEach(plan.removals, id: \.self) { id in Label("Remove \(id), user scope", systemImage: "trash").foregroundStyle(AppTheme.danger) }
                            ForEach(plan.desired, id: \.id) { intent in Text("\(intent.id) — \(intent.source)\(intent.ref.map { " @ " + $0 } ?? "")").font(AppTheme.caption).textSelection(.enabled) }
                            ForEach(Array(plan.commands.enumerated()), id: \.offset) { _, command in
                                let environment: String = command.environment.sorted(by: { $0.key < $1.key }).map { $0.key + "=" + "'" + $0.value.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
                                let arguments: String = ([command.executable.path] + command.arguments).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
                                Text(environment + (command.environment.isEmpty ? "" : " ") + arguments).font(AppTheme.code).textSelection(.enabled)
                            }
                        }
                        Toggle("Approve these plugin sources and exact commands", isOn: $model.pluginApprovalConfirmed)
                    }
                }
            }
            Divider()
            HStack {
                Button(actionTitle: "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(actionTitle: model.recovery == nil ? "Apply reviewed changes" : "Resume recovery") { model.apply() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!model.privateReviewConfirmed || (model.requiresProviderIdleConfirmation && !model.providerIdleConfirmed) || (!model.pluginPlans.isEmpty && !model.pluginApprovalConfirmed))
                    .accessibilityIdentifier("confirm-apply")
            }
        }.padding(AppTheme.pagePadding).font(AppTheme.body).foregroundStyle(AppTheme.ink)
            .background(AppTheme.canvas).tint(AppTheme.accent)
    }
}

struct RestoreReviewView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Restore local backup?").font(AppTheme.pageTitle)
            Text("This restores files captured before the pending synchronization. GitHub commits and plugin CLI effects remain. AISync checks the current files before replacing them; edited files block restoration.")
            Toggle("Codex and Claude Code are idle and closed", isOn: $model.restoreIdleConfirmed)
            Spacer()
            HStack {
                Button(actionTitle: "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(actionTitle: "Restore local files", role: .destructive) { model.restoreLocalBackup() }.disabled(!model.restoreIdleConfirmed)
            }
        }.padding(AppTheme.pagePadding).font(AppTheme.body).foregroundStyle(AppTheme.ink)
            .background(AppTheme.canvas).tint(AppTheme.accent)
    }
}

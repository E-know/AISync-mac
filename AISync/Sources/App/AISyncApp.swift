import SwiftUI

@main
struct AISyncApp: App {
    @State private var model: AppModel
    init() {
        #if DEBUG
        let fixture = ProcessInfo.processInfo.arguments.contains("--ui-testing")
        #else
        let fixture = false
        #endif
        let directory = fixture ? FileManager.default.temporaryDirectory.appendingPathComponent("AISync-UI-\(UUID().uuidString)") : nil
        _model = State(initialValue: AppModel(directory: directory, fixture: fixture))
    }
    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .preferredColorScheme(model.fixture && ProcessInfo.processInfo.arguments.contains("--fixture-dark") ? .dark : nil)
                .frame(minWidth: 820, minHeight: 600)
                .task {
                    #if DEBUG
                    if model.fixture, (ProcessInfo.processInfo.arguments.contains("--fixture-review") || ProcessInfo.processInfo.arguments.contains("--fixture-recovery")) {
                        do { try await model.prepareFixture() } catch { model.error = error.localizedDescription }
                    }
                    #endif
                }
        }
        .defaultSize(width: 1100, height: 760)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Check for Changes") { model.checkForChanges() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(!model.connectionReady || model.busy || model.recovery != nil)
            }
        }
        Settings {
            SettingsView(model: model)
                .font(AppTheme.body).foregroundStyle(AppTheme.ink).tint(AppTheme.accent)
                .frame(width: 640, height: 620)
        }
    }
}

struct RootView: View {
    @Bindable var model: AppModel

    private var showsActivityBanner: Bool {
        if model.isCheckingForChanges { return model.page != .changes }
        return model.busy && !model.repositorySheet && !model.authenticationSheet && !model.applySheet && !model.restoreSheet
    }

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.left.arrow.right.square.fill")
                        .font(AppTheme.brandSymbol).foregroundStyle(AppTheme.accent)
                        .accessibilityHidden(true)
                    Text("AISync").font(AppTheme.brandTitle)
                }
                .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 28)
                List(selection: $model.page) {
                    ForEach(AppPage.allCases) { page in
                        Label(page.rawValue, systemImage: page.symbol)
                            .font(AppTheme.body)
                            .padding(.vertical, 6).tag(page)
                    }
                }
                .listStyle(.sidebar).scrollContentBackground(.hidden)
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Works with").font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                        ProviderLabel(provider: .codex)
                        ProviderLabel(provider: .claude)
                    }
                    .font(AppTheme.body)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Works with Codex and Claude Code")
                    .accessibilityAddTraits(.isStaticText)
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Label(model.account?.login ?? "Not connected", systemImage: "person.crop.circle")
                            .font(AppTheme.body.weight(.medium))
                        if let repository = model.repository {
                            Text(repository.name).lineLimit(1).truncationMode(.middle)
                            Label(repository.isPrivate ? "Private" : "Public", systemImage: repository.isPrivate ? "lock" : "globe")
                        }
                    }
                    .font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                    if model.fixture {
                        Label("Synthetic preview", systemImage: "testtube.2")
                            .font(AppTheme.caption).foregroundStyle(AppTheme.warning)
                            .accessibilityIdentifier("fixture-label")
                    }
                }.padding(20)
            }
            .background(AppTheme.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 250)
        } detail: {
            VStack(spacing: 0) {
                if showsActivityBanner {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.checkProgress?.title ?? (model.isCheckingForChanges ? "Checking for changes…" : "Working…"))
                                .font(AppTheme.body)
                            if let progress = model.checkProgress {
                                Text(progress.detail).font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                                    .lineLimit(2).truncationMode(.middle).help(progress.detail)
                            }
                        }
                        Spacer()
                    }.padding(12).background(AppTheme.surface)
                }
                if let error = model.error, model.page != .changes || error != model.recovery?.lastError {
                    HStack(alignment: .top) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AppTheme.warning)
                        let details = Text(error)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        ViewThatFits(in: .vertical) {
                            details.fixedSize(horizontal: false, vertical: true)
                            ScrollView { details }
                        }
                        .frame(maxHeight: 80)
                        .fixedSize(horizontal: false, vertical: true)
                        Button("Dismiss", systemImage: "xmark") { model.error = nil }.labelStyle(.iconOnly)
                    }.padding(16).background(AppTheme.warning.opacity(0.12)).accessibilityIdentifier("error-banner")
                }
                if let message = model.message {
                    Label(message, systemImage: "checkmark.circle")
                        .font(AppTheme.body).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16).background(AppTheme.surface)
                }
                switch model.page {
                case .changes: SyncView(model: model)
                case .connection: ConnectionView(model: model)
                case .settings: SettingsView(model: model)
                }
            }
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .background(AppTheme.canvas)
        }
        .font(AppTheme.body).tint(AppTheme.accent)
        .sheet(isPresented: $model.authenticationSheet, onDismiss: { if model.account == nil { model.cancelLogin() } }) { GitHubAuthenticationView(model: model) }
        .sheet(isPresented: $model.repositorySheet) { RepositoryView(model: model).frame(width: 610, height: 540) }
        .sheet(isPresented: $model.applySheet) { ApplyReviewView(model: model).frame(width: 650, height: 590) }
        .sheet(isPresented: $model.restoreSheet) { RestoreReviewView(model: model).frame(width: 520, height: 320) }
    }
}

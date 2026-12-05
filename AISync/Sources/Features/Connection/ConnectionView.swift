import SwiftUI

struct ConnectionView: View {
    @Bindable var model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                PageHeading(title: "Connection", subtitle: "Connect this Mac to your GitHub settings repository.")
                if let account = model.account {
                    SettingsSection(title: "GitHub account", systemImage: "person.crop.circle") {
                        VStack(alignment: .leading, spacing: 18) {
                            Text(account.login).font(AppTheme.sectionTitle)
                                .fixedSize(horizontal: false, vertical: true)
                            if let repository = model.repository {
                                VStack(alignment: .leading, spacing: 8) {
                                    Label("\(repository.owner)/\(repository.name)", systemImage: "externaldrive.connected.to.line.below")
                                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                    ViewThatFits(in: .horizontal) {
                                        HStack(spacing: 16) { repositoryMetadata(repository) }
                                        VStack(alignment: .leading, spacing: 4) { repositoryMetadata(repository) }
                                    }.font(AppTheme.caption).foregroundStyle(AppTheme.muted).textSelection(.enabled)
                                }
                            }
                            Divider().overlay(AppTheme.separator)
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 10) { accountActions }
                                VStack(alignment: .leading, spacing: 10) { accountActions }
                            }.disabled(model.busy)
                        }
                    }
                } else {
                    SettingsSection(title: "GitHub authorization", systemImage: "key.horizontal") {
                        VStack(alignment: .leading, spacing: 20) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Connect your GitHub account with a one-time code.")
                                    .font(AppTheme.sectionTitle).fixedSize(horizontal: false, vertical: true)
                                Text("Copy the code, paste it into GitHub's sign-in window, and approve repository access. AISync will continue automatically.")
                                    .foregroundStyle(AppTheme.muted).fixedSize(horizontal: false, vertical: true)
                            }
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 12) { signInActions }
                                VStack(alignment: .leading, spacing: 10) { signInActions }
                            }.disabled(model.busy || model.authenticationSheet)
                        }
                    }
                }
                Label {
                    Text("Repository creation and initialization require separate confirmation. Connecting never uploads provider settings automatically.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "lock.shield")
                }.font(AppTheme.body).foregroundStyle(AppTheme.muted)
            }.padding(AppTheme.pagePadding).frame(maxWidth: 800, alignment: .leading).frame(maxWidth: .infinity, alignment: .center)
        }
        .font(AppTheme.body).foregroundStyle(AppTheme.ink).tint(AppTheme.accent)
        .controlSize(.large).background(AppTheme.canvas)
    }
    @ViewBuilder private var accountActions: some View {
        Button(actionTitle: "Continue connection") { model.continueSession() }.buttonStyle(.borderedProminent)
        Button(actionTitle: "Choose repository…") { model.repositorySheet = true }
        Button(actionTitle: "Sign out", role: .destructive) { model.signOut() }
    }
    @ViewBuilder private var signInActions: some View {
        Button(actionTitle: "Sign in with GitHub") { model.beginLogin() }.buttonStyle(.borderedProminent).accessibilityIdentifier("sign-in")
        Button(actionTitle: "Continue saved session") { model.continueSession() }
    }
    @ViewBuilder private func repositoryMetadata(_ repository: RepositoryIdentity) -> some View {
        Text(repository.isPrivate ? "Private" : "Public")
        Text("owner ID \(repository.ownerID)")
        Text("repository ID \(repository.repositoryID)")
    }
}

struct GitHubAuthenticationView: View {
    @Bindable var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Sign in with GitHub").font(AppTheme.pageTitle).accessibilityAddTraits(.isHeader)
            if model.fixture { Label("Synthetic preview — no GitHub connection", systemImage: "testtube.2").font(AppTheme.caption).foregroundStyle(AppTheme.warning) }
            ViewThatFits(in: .vertical) {
                authenticationDetails.fixedSize(horizontal: false, vertical: true)
                ScrollView { authenticationDetails }
            }.frame(maxHeight: 340)
            Divider().overlay(AppTheme.separator)
            HStack {
                Button(actionTitle: "Cancel") { model.cancelLogin() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("cancel-github-login")
                Spacer()
                if model.challenge != nil {
                    Button { model.copyAuthorizationCodeAndOpenGitHub() } label: {
                        Label(model.browserFallbackAvailable ? "Copy code and open browser" : "Copy code and open GitHub", systemImage: "arrow.up.forward.app")
                            .font(AppTheme.body)
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).accessibilityIdentifier("copy-and-open-github")
                } else if model.authenticationError != nil, !model.preferences.clientID.isEmpty || model.fixture {
                    Button(actionTitle: "Try again") { model.beginLogin() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).accessibilityIdentifier("retry-github-login")
                }
            }
        }.padding(AppTheme.pagePadding).frame(width: 540).fixedSize(horizontal: false, vertical: true)
        .font(AppTheme.body).foregroundStyle(AppTheme.ink).tint(AppTheme.accent)
        .controlSize(.large).background(AppTheme.canvas)
        .interactiveDismissDisabled()
    }

    private var authenticationDetails: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let error = model.authenticationError {
                VStack(alignment: .leading, spacing: 10) {
                    Label("GitHub sign-in unavailable", systemImage: "exclamationmark.triangle").font(AppTheme.sectionTitle).foregroundStyle(AppTheme.danger)
                    Text(error).textSelection(.enabled).accessibilityIdentifier("authentication-error")
                }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppTheme.surface, in: .rect(cornerRadius: AppTheme.panelRadius))
            } else if let challenge = model.challenge {
                Text("Copy this one-time code, paste it into GitHub, then approve AISync's repository access.")
                    .foregroundStyle(AppTheme.muted).fixedSize(horizontal: false, vertical: true)
                Text(challenge.userCode).font(AppTheme.pageTitle.monospaced()).textSelection(.enabled)
                    .foregroundStyle(AppTheme.accent)
                    .accessibilityLabel("One-time code: \(challenge.userCode)").accessibilityIdentifier("authorization-code")
                    .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 24)
                    .background(AppTheme.surface, in: .rect(cornerRadius: AppTheme.panelRadius))
                if model.authorizationOpened {
                    Label("Code copied. Paste it into GitHub to continue.", systemImage: "checkmark.circle").foregroundStyle(AppTheme.success).accessibilityIdentifier("authorization-copy-status")
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text("Waiting for GitHub approval…").foregroundStyle(AppTheme.muted).accessibilityIdentifier("github-approval-status")
                    }
                } else {
                    Text("After approval, AISync will continue automatically.").foregroundStyle(AppTheme.muted)
                }
                if model.browserFallbackAvailable {
                    Text("The system sign-in window could not open. Use the button below to continue in your browser.").foregroundStyle(AppTheme.muted)
                }
                if let error = model.authorizationActionError { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(AppTheme.warning) }
                Text("Code expires \(challenge.expiresAt.formatted(date: .omitted, time: .shortened)). Credentials are entered only on github.com.").font(AppTheme.caption).foregroundStyle(AppTheme.muted)
            } else {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text("Preparing GitHub sign-in…")
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct RepositoryView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Choose a repository").font(AppTheme.pageTitle).accessibilityAddTraits(.isHeader)
            if model.fixture { Label("Synthetic preview — no GitHub requests", systemImage: "testtube.2").font(AppTheme.caption).foregroundStyle(AppTheme.warning) }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Repositories belong to \(model.account?.login ?? "your GitHub account"). Existing compatible settings can be selected before creating a new repository.")
                        .foregroundStyle(AppTheme.muted).fixedSize(horizontal: false, vertical: true)
                    if !model.candidates.isEmpty {
                        Menu("Existing repositories") {
                            ForEach(model.candidates, id: \.repositoryID) { repository in
                                Button(repository.name) { model.repositoryName = repository.name; model.inspectRepository() }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Repository name").font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                        HStack(spacing: 10) {
                            TextField("Repository name", text: $model.repositoryName).textFieldStyle(.roundedBorder).accessibilityIdentifier("repository-name")
                                .onChange(of: model.repositoryName) { _, _ in model.repositoryState = nil; model.creationConfirmed = false; model.initializationConfirmed = false }
                            Button(actionTitle: "Inspect repository") { model.inspectRepository() }.accessibilityIdentifier("inspect-repository")
                        }
                    }
                    if model.isInspectingRepository {
                        HStack(alignment: .top, spacing: 8) {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Inspecting repository…")
                                    .accessibilityIdentifier("repository-inspection-status")
                                Text("Checking access and reading settings from GitHub.").font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                            }
                        }.disabled(false)
                    } else if let state = model.repositoryState {
                        VStack(alignment: .leading, spacing: 14) { stateView(state) }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(18)
                            .background(AppTheme.surface, in: .rect(cornerRadius: AppTheme.panelRadius))
                    }
                    if let error = model.error { Text(error).foregroundStyle(AppTheme.danger).textSelection(.enabled) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider().overlay(AppTheme.separator)
            HStack(spacing: 8) {
                if model.busy && !model.isInspectingRepository {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text("Working…").foregroundStyle(AppTheme.muted)
                }
                Spacer()
                Button(actionTitle: "Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(AppTheme.pagePadding).disabled(model.busy)
        .font(AppTheme.body).foregroundStyle(AppTheme.ink).tint(AppTheme.accent)
        .controlSize(.large).background(AppTheme.canvas)
    }
    @ViewBuilder private func stateView(_ state: RepositoryState) -> some View {
        switch state {
        case .missingOrInaccessible:
            Text("No accessible repository found with this name. A 404 can also mean insufficient access; verify the name and account before creating.")
            if model.unknownCreation { Text("The submitted creation outcome is unknown. Inspect this exact name before another action; do not submit a duplicate creation.").foregroundStyle(AppTheme.warning) }
            Picker("Visibility", selection: $model.repositoryPrivate) {
                Text("Public").tag(false)
                Text("Private").tag(true)
            }.pickerStyle(.segmented).accessibilityIdentifier("repository-visibility")
                .onChange(of: model.repositoryPrivate) { _, _ in model.creationConfirmed = false }
            Text(model.repositoryPrivate ? "Only people with repository access can read synced files." : "Anyone can read files you publish to this repository. Review every file for private information.").foregroundStyle(AppTheme.muted)
            Toggle("Create \(model.repositoryName) as \(model.repositoryPrivate ? "Private" : "Public")", isOn: $model.creationConfirmed).accessibilityIdentifier("confirm-create")
            Button(actionTitle: "Create repository") { model.createRepository() }.buttonStyle(.borderedProminent).disabled(!model.creationConfirmed || model.unknownCreation).accessibilityIdentifier("create-repository")
        case .compatible(let remote):
            Label("Compatible repository connected", systemImage: "checkmark.circle.fill").foregroundStyle(AppTheme.success)
            Text("\(remote.repository.owner)/\(remote.repository.name)").textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Button(actionTitle: "Connect inspected repository") { model.connectInspectedRepository() }.buttonStyle(.borderedProminent)
        case .initializationRequired(let repository):
            Text("\(repository.name) needs an AISync manifest. Existing README files will be preserved. No provider settings are uploaded during initialization.")
            Toggle("Initialize this inspected repository for AISync", isOn: $model.initializationConfirmed).accessibilityIdentifier("confirm-initialize")
            Button(actionTitle: "Initialize repository") { model.initializeRepository() }.disabled(!model.initializationConfirmed).accessibilityIdentifier("initialize-repository")
        case .unrelated(_, let suggestion):
            Label("This name belongs to an unrelated repository", systemImage: "exclamationmark.triangle").foregroundStyle(AppTheme.warning)
            Text("Its files will remain untouched. Use an editable new name and inspect it before confirming creation.")
            Button(actionTitle: "Use suggested name: \(suggestion)") { model.useSuggestion(suggestion) }.accessibilityIdentifier("use-suggested-name")
        case .blocked(_, let reason):
            Label("Repository cannot be written", systemImage: "lock.fill").foregroundStyle(AppTheme.warning)
            Text(reason)
        case .corrupt(_, let unsupported):
            Label(unsupported ? "Unsupported AISync manifest" : "Corrupt AISync manifest", systemImage: "exclamationmark.octagon").foregroundStyle(AppTheme.danger)
            Text("Choose a different compatible repository or repair this manifest outside AISync. Reinitialization is blocked.")
        }
    }
}

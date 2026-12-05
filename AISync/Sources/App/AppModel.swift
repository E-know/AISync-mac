import AppKit
import Darwin
import Foundation
import Observation

enum AppPage: String, CaseIterable, Identifiable {
    case changes = "Changes", connection = "Connection", settings = "Settings"
    var id: Self { self }
    var symbol: String { switch self { case .changes: "doc.text"; case .connection: "powerplug"; case .settings: "gearshape" } }
}

@MainActor @Observable
final class AppModel {
    var page: AppPage = .connection
    var preferences: AppPreferences
    var account: GitHubAccount?
    var challenge: DeviceChallenge?
    var authenticationSheet = false
    var authenticationError: String?
    var requestingChallenge = false
    var browserFallbackAvailable = false
    var authorizationOpened = false
    var authorizationActionError: String?
    var repositoryState: RepositoryState?
    var candidates: [RepositoryIdentity] = []
    var repositoryName = "SyncMyAgentRules"
    var repositoryPrivate = false
    var creationConfirmed = false
    var initializationConfirmed = false
    var repositorySheet = false
    var unknownCreation = false
    var busy = false
    private(set) var isInspectingRepository = false
    private(set) var isCheckingForChanges = false
    private(set) var checkProgress: CheckProgress?
    var message: String?
    var error: String?
    var plan: SyncPlan? { didSet { invalidateApplyReview() } }
    var selectedItem: ItemID?
    var selected: Set<ItemID> = [] { didSet { invalidateApplyReview() } }
    var resolutions: [ItemID: Resolution] = [:] { didSet { invalidateApplyReview() } }
    var bindingInputs: [String: String] = [:]
    var applySheet = false
    var restoreSheet = false
    var restoreIdleConfirmed = false
    var privateReviewConfirmed = false
    var providerIdleConfirmed = false
    private(set) var requiresProviderIdleConfirmation = true
    var pluginApprovalConfirmed = false
    var pluginPlans: [PluginInstallPlan] = []
    private(set) var sharedFileChanges: [FileMutation] = []
    var recovery: SyncJournal.Record? { didSet { invalidateApplyReview() } }
    var outcome: SyncOutcome?
    let directory: URL
    let fixture: Bool
    @ObservationIgnored private var auth: GitHubAuth?
    @ObservationIgnored private let loginService: (any GitHubLoginHandling)?
    @ObservationIgnored private var client: GitHubClient?
    @ObservationIgnored private var onboarding: RepositoryOnboarding?
    @ObservationIgnored private var runtime: ProviderRuntime?
    private var coordinator: SyncCoordinator?
    #if DEBUG
    @ObservationIgnored private var fixtureDependencies: SyncDependencies?
    #endif
    @ObservationIgnored private var loginTask: Task<Void, Never>?
    @ObservationIgnored private var loginGeneration = 0
    @ObservationIgnored private var applyReviewGeneration = 0
    @ObservationIgnored private let authorizationWindow: any GitHubAuthorizationPresenting
    @ObservationIgnored private let copyCode: (String) -> Bool
    @ObservationIgnored private let openBrowser: (URL) -> Bool
    @ObservationIgnored private var bindings = LocalBindings()
    @ObservationIgnored private var savedPreferences = AppPreferences()

    init(directory: URL? = nil, fixture: Bool = false, loginService: (any GitHubLoginHandling)? = nil, clientID: String? = nil,
         authorizationWindow: any GitHubAuthorizationPresenting = GitHubAuthorizationWindow(),
         copyCode: @escaping (String) -> Bool = { code in
             NSPasteboard.general.clearContents()
             return NSPasteboard.general.setString(code, forType: .string)
         }, openBrowser: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.fixture = fixture
        self.authorizationWindow = authorizationWindow; self.copyCode = copyCode; self.openBrowser = openBrowser
        #if DEBUG
        self.loginService = loginService ?? (fixture ? FixtureGitHubLogin() : nil)
        #else
        self.loginService = loginService
        #endif
        self.directory = Self.canonicalDirectory(directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AISync", isDirectory: true))
        if fixture { preferences = AppPreferences() }
        else {
            do {
                preferences = try ProtectedFiles.load(AppPreferences.self, from: self.directory.appendingPathComponent("preferences.json")) ?? AppPreferences()
                bindings.values = try ProtectedFiles.load([String: ConfigurationValue].self, from: self.directory.appendingPathComponent("local-bindings.json")) ?? [:]
                recovery = try SyncJournal(directory: self.directory.appendingPathComponent("sync")).load()
            } catch { preferences = AppPreferences(); self.error = error.localizedDescription }
            savedPreferences = preferences

        }
        // This public identifier is supplied by the app developer, never by the end user.
        let configured = clientID ?? Bundle.main.object(forInfoDictionaryKey: "GitHubOAuthClientID") as? String ?? ""
        preferences.clientID = configured.hasPrefix("$(") ? "" : configured.trimmingCharacters(in: .whitespacesAndNewlines)
        savedPreferences.clientID = preferences.clientID
    }
    private static func canonicalDirectory(_ url: URL) -> URL {
        var ancestor = url.standardizedFileURL
        var missing: [String] = []
        while !FileManager.default.fileExists(atPath: ancestor.path), ancestor.path != "/" {
            missing.append(ancestor.lastPathComponent); ancestor.deleteLastPathComponent()
        }
        let resolved: URL
        if let path = realpath(ancestor.path, nil) {
            resolved = URL(fileURLWithPath: String(cString: path)); free(path)
        } else { resolved = ancestor }
        return missing.reversed().reduce(resolved) { $0.appendingPathComponent($1) }
    }
    var repository: RepositoryIdentity? { preferences.repository }
    var connectionReady: Bool { account != nil && repository != nil && coordinator != nil }
    var visibleChanges: [PlannedChange] { plan?.changes.filter { $0.action != .unchanged } ?? [] }
    var activeCodexInstructionFile: String? {
        for name in ["AGENTS.override.md", "AGENTS.md"] {
            let id = ItemID(provider: .codex, kind: .instructions, path: name)
            if let entry = plan?.local.snapshot.entries[id], !String(decoding: entry.content, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
        }
        return nil
    }
    var selectableChangeIDs: Set<ItemID> { Set(visibleChanges.filter { ![.unchanged, .unavailable, .unmanage].contains($0.action) }.map(\.id)) }
    var canChangeSelection: Bool { !busy && recovery == nil && !selectableChangeIDs.isEmpty }
    var selectedUnresolvedConflictCount: Int { visibleChanges.filter { selected.contains($0.id) && $0.action == .conflict && resolutions[$0.id] == nil }.count }
    func selectAllVisibleChanges() {
        guard canChangeSelection else { return }
        selected.formUnion(selectableChangeIDs)
    }
    func deselectAllVisibleChanges() {
        guard canChangeSelection else { return }
        selected.subtract(selectableChangeIDs)
    }
    var currentChange: PlannedChange? { visibleChanges.first { $0.id == selectedItem } }
    var requiredBindingNames: [String] {
        let entries = (plan?.remote.snapshot.entries.values.map { $0 } ?? []) + (recovery?.desiredLocal.entries.values.map { $0 } ?? [])
        return Array(Set(entries.filter { $0.id.kind == .mcp }.flatMap { (try? JSONDecoder().decode(PortableMCP.self, from: $0.content).bindingNames) ?? [] })).sorted()
    }
    var readyToApply: Bool { Self.canApply(changes: visibleChanges, selected: selected, resolutions: resolutions) }
    static func canApply(changes: [PlannedChange], selected: Set<ItemID>, resolutions: [ItemID: Resolution]) -> Bool {
        guard !selected.isEmpty else { return false }
        return changes.filter { selected.contains($0.id) }.allSatisfy { change in
            if resolutions[change.id] == .deferItem { return true }
            switch change.action {
            case .conflict, .deleteLocal, .deleteRemote: return resolutions[change.id] != nil
            case .unavailable: return false
            default: return true
            }
        }
    }
    private func services() {
        guard auth == nil else { return }
        let auth = GitHubAuth(clientID: preferences.clientID, store: KeychainStore(account: preferences.clientID))
        let client = GitHubClient(token: { try await auth.accessToken() }, refresh: { try await auth.accessToken(forceRefresh: true) })
        self.auth = auth; self.client = client
        onboarding = RepositoryOnboarding(client: client, journalURL: directory.appendingPathComponent("repository-creation.json"))
    }
    func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; error = nil; message = nil
        Task {
            defer { busy = false }
            do { try await operation() }
            catch is CancellationError { message = "Operation cancelled. Inspect the repository before retrying any submitted creation." }
            catch { self.error = error.localizedDescription }
        }
    }
    func beginLogin() {
        guard !requestingChallenge, challenge == nil else { return }
        cancelLogin()
        authenticationSheet = true; authenticationError = nil; error = nil; message = nil
        guard !preferences.clientID.isEmpty || loginService != nil else {
            authenticationError = "GitHub sign-in is not configured in this developer build. The app developer must include AISync's registered GitHub client ID. You do not need to enter an OAuth ID or secret."
            return
        }
        if !fixture { services() }
        guard let service = loginService ?? auth else { return }
        requestingChallenge = true
        let generation = loginGeneration
        loginTask = Task { [weak self] in
            guard let self else { return }
            do {
                let challenge = try await service.beginDeviceLogin()
                try Task.checkCancellation()
                guard self.loginGeneration == generation else { return }
                self.challenge = challenge; self.requestingChallenge = false
                let account = try await service.completeDeviceLogin(challenge)
                try Task.checkCancellation()
                guard self.loginGeneration == generation else { return }
                self.authorizationWindow.cancel()
                self.account = account; self.challenge = nil; self.authenticationSheet = false
                self.authorizationOpened = false; self.authorizationActionError = nil; self.browserFallbackAvailable = false
                try self.validateAccountBinding(); try await self.loadRepositories()
                try Task.checkCancellation()
                guard self.loginGeneration == generation else { return }
                if self.repository != nil { try await self.connectCoordinator() }
                else { self.repositorySheet = true }
            } catch is CancellationError { }
            catch {
                guard self.loginGeneration == generation else { return }
                self.authorizationWindow.cancel()
                self.challenge = nil; self.requestingChallenge = false
                self.authorizationOpened = false; self.authorizationActionError = nil; self.browserFallbackAvailable = false
                if self.authenticationSheet { self.authenticationError = error.localizedDescription }
                else { self.error = error.localizedDescription }
            }
        }
    }
    func copyAuthorizationCodeAndOpenGitHub() {
        guard let challenge else { return }
        guard challenge.expiresAt > Date() else {
            cancelLogin(); authenticationSheet = true
            authenticationError = GitHubError.deviceCodeExpired.localizedDescription
            return
        }
        guard copyCode(challenge.userCode) else {
            authorizationActionError = "The code could not be copied. Try again."
            return
        }
        authorizationActionError = nil
        openAuthorization()
    }
    private func openAuthorization() {
        #if DEBUG
        if fixture, let service = loginService as? FixtureGitHubLogin {
            authorizationOpened = true
            if ProcessInfo.processInfo.arguments.contains("--fixture-auth-pending") { return }
            let approved = !ProcessInfo.processInfo.arguments.contains("--fixture-auth-denied")
            Task { await service.decide(approved: approved) }
            return
        }
        #endif
        guard let url = challenge?.verificationURI else { return }
        if browserFallbackAvailable {
            authorizationWindow.cancel()
            authorizationOpened = openBrowser(url)
            if !authorizationOpened { authorizationActionError = "Your browser could not open GitHub. Try again." }
            return
        }
        let generation = loginGeneration
        browserFallbackAvailable = !authorizationWindow.open(url) { [weak self] in
            guard let self, self.loginGeneration == generation, self.account == nil else { return }
            self.cancelLogin()
            self.message = "GitHub sign-in was cancelled."
        }
        authorizationOpened = !browserFallbackAvailable
    }
    func cancelLogin() {
        loginGeneration += 1; loginTask?.cancel(); loginTask = nil
        authorizationWindow.cancel(); browserFallbackAvailable = false
        authorizationOpened = false; authorizationActionError = nil
        challenge = nil; requestingChallenge = false; authenticationSheet = false; authenticationError = nil
    }
    func continueSession() {
        if fixture { fixtureSignIn(); return }
        guard !preferences.clientID.isEmpty else { beginLogin(); return }
        services()
        perform { [self] in
            guard let client else { return }
            account = try await client.decode(GitHubAccount.self, path: "/user")
            try validateAccountBinding()
            try await loadRepositories()
            if repository != nil { try await connectCoordinator() }
        }
    }
    private func loadRepositories() async throws {
        guard let account, let onboarding else { return }
        let candidates = try await onboarding.candidates(owner: account)
        try Task.checkCancellation()
        guard self.account?.id == account.id else { return }
        self.candidates = candidates
    }
    func inspectRepository() {
        guard !busy else { return }
        creationConfirmed = false; initializationConfirmed = false
        isInspectingRepository = true
        perform { [self] in
            defer { isInspectingRepository = false }
            if fixture {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--fixture-slow-inspect") { try await Task.sleep(for: .seconds(3)) }
                #endif
                if ProcessInfo.processInfo.arguments.contains("--fixture-collision"), repositoryName == "SyncMyAgentRules" { repositoryState = .unrelated(Self.fixtureIdentity(name: repositoryName), suggestedName: "SyncMyAgentRules-2") }
                else { repositoryState = .missingOrInaccessible }
                return
            }
            guard let account, let onboarding else { throw GitHubError.loginRequired }
            repositoryState = try await onboarding.inspect(owner: account, name: repositoryName)
            if repositoryState != .missingOrInaccessible { unknownCreation = false }

        }
    }
    func connectInspectedRepository() {
        guard case .compatible(let remote) = repositoryState else { return }
        perform { [self] in try await bind(remote.repository); repositorySheet = false }
    }
    func useSuggestion(_ name: String) { repositoryName = name; repositoryState = nil; creationConfirmed = false }
    func createRepository() {
        guard creationConfirmed else { return }
        perform { [self] in
            if fixture { repositoryState = .initializationRequired(Self.fixtureIdentity(name: repositoryName, isPrivate: repositoryPrivate)); return }
            guard let account, let onboarding else { return }
            do {
                let created = try await onboarding.create(RepositoryCreationRequest(owner: account, name: repositoryName, isPrivate: repositoryPrivate, confirmed: true))
                repositoryState = try await onboarding.inspect(owner: account, name: created.name)
                creationConfirmed = false
            } catch {
                if let failure = error as? GitHubError, failure == .creationOutcomeUnknown { unknownCreation = true }
                throw error
            }
        }
    }
    func initializeRepository() {
        guard initializationConfirmed, case .initializationRequired(let identity) = repositoryState else { return }
        perform { [self] in
            if fixture { try await prepareFixture(); repositorySheet = false; return }
            guard let onboarding else { return }
            let remote = try await onboarding.initialize(identity, confirmed: true)
            repositoryState = .compatible(remote)
            try await bind(remote.repository)
            repositorySheet = false
        }
    }
    private func bind(_ repository: RepositoryIdentity) async throws {
        if let pending = recovery, pending.plan.remote.repository.repositoryID != repository.repositoryID || pending.plan.remote.repository.ownerID != repository.ownerID { throw SyncCoordinator.Failure.recoveryRequired }
        preferences.repository = repository
        try persistPreferences()
        invalidatePlan()
        try await connectCoordinator()
        message = "Connected. Check for changes when you are ready; connecting does not upload files."
        page = .changes
    }
    private func connectCoordinator() async throws {
        coordinator = nil; runtime = nil
        try validateAccountBinding()
        #if DEBUG
        if fixture {
            guard let fixtureDependencies else { throw GitHubError.loginRequired }
            let coordinator = SyncCoordinator(dependencies: fixtureDependencies, directory: directory.appendingPathComponent("sync"))
            let recovery = try await coordinator.pendingRecovery()
            try Task.checkCancellation()
            self.coordinator = coordinator; self.recovery = recovery
            return
        }
        #endif
        guard account != nil, let client, let repository else { return }
        let progress: CheckProgressHandler = { [weak self] in await self?.reportCheckProgress($0) }
        let runtime = ProviderRuntime(preferences: preferences, bindings: bindings, progress: progress)
        let store = GitHubRepositoryStore(client: client, repository: repository, progress: progress)
        let coordinator = SyncCoordinator(dependencies: SyncDependencies(scan: { try await runtime.scan() }, observations: { try await runtime.observations() }, prepare: { try await runtime.prepare($0) }, fetch: { try await store.fetch() }, commit: { try await store.commit($0, parent: $1) }, installPlugins: { try await runtime.install($0) }, verifyPlugins: { try await runtime.verify($0) }, removePlugins: { try await runtime.remove($0) }, prepareScoped: { try await runtime.prepare($0, scopes: $1) }, progress: progress), directory: directory.appendingPathComponent("sync"))
        let recovery = try await coordinator.pendingRecovery()
        try Task.checkCancellation()
        self.runtime = runtime; self.coordinator = coordinator; self.recovery = recovery
    }
    func checkForChanges() {
        guard !busy else { return }
        isCheckingForChanges = true
        checkProgress = .inspectingLocalFiles
        invalidateApplyReview()
        perform { [self] in
            defer { isCheckingForChanges = false; checkProgress = nil }
            guard connectionReady, let coordinator else { throw GitHubError.loginRequired }
            let next = try await coordinator.preview()
            plan = next; resolutions = [:]; outcome = nil
            selected = selectableChangeIDs.filter { !($0.provider == .codex && $0.kind == .instructions && $0.path == "AGENTS.override.md") }
            selectedItem = visibleChanges.first?.id
            message = visibleChanges.isEmpty ? (!next.local.hasUnavailableItems ? "All comparable settings match." : "No comparable changes. Some settings need attention; unreadable settings were preserved.") : nil
        }
    }
    private func reportCheckProgress(_ progress: CheckProgress) async {
        guard isCheckingForChanges else { return }
        checkProgress = progress
        #if DEBUG
        if fixture, ProcessInfo.processInfo.arguments.contains("--fixture-slow-check") {
            try? await Task.sleep(for: .seconds(2))
        }
        #endif
    }
    func choose(_ resolution: Resolution, for id: ItemID) { resolutions[id] = resolution }
    func effectiveResolutions() -> [ItemID: Resolution] {
        var result = resolutions
        for change in visibleChanges where !selected.contains(change.id) { result[change.id] = .deferItem }
        return result
    }
    private func incomingPlugins() -> [SyncEntry] {
        if let recovery { return recovery.plugins }
        guard let plan else { return [] }
        return plan.changes.compactMap { change in
            guard selected.contains(change.id), change.id.kind == .plugin else { return nil }
            let entry: SyncEntry?
            switch resolutions[change.id] {
            case .remote: entry = change.remote
            case .edited(let value): entry = value
            case .local, .delete, .deferItem: entry = nil
            case nil: entry = change.action == .download ? change.remote : nil
            }
            return entry != change.local ? entry : nil
        }
    }
    private func removingPluginIDs() -> Set<ItemID> {
        if let recovery { return recovery.removedPlugins }
        return Set(visibleChanges.filter { selected.contains($0.id) && $0.id.kind == .plugin && $0.local != nil && resolutions[$0.id] == .delete }.map(\.id))
    }
    func reviewApply() {
        guard !busy else { return }
        invalidateApplyReview()
        let generation = applyReviewGeneration
        perform { [self] in
            let mutations: [FileMutation]
            if let recovery { mutations = recovery.mutations }
            else {
                guard let coordinator, let plan else { throw GitHubError.loginRequired }
                mutations = try await coordinator.reviewMutations(plan, resolutions: effectiveResolutions())
            }
            let pluginPlans = try await runtime?.pluginPlans(incomingPlugins(), removing: removingPluginIDs()) ?? []
            guard applyReviewGeneration == generation else { return }
            requiresProviderIdleConfirmation = !mutations.isEmpty || !incomingPlugins().isEmpty || !removingPluginIDs().isEmpty
            sharedFileChanges = mutations.filter { $0.relatedItems?.contains(where: { $0.kind == .skill }) == true }
            self.pluginPlans = pluginPlans
            applySheet = true
        }
    }
    func apply() {
        guard !busy, privateReviewConfirmed, !requiresProviderIdleConfirmation || providerIdleConfirmed, pluginPlans.isEmpty || pluginApprovalConfirmed else { return }
        let confirmedPlan = plan
        let confirmedResolutions = effectiveResolutions()
        let resumingRecovery = recovery != nil
        let confirmedPluginPlans = pluginPlans
        let approvedPluginIDs = Set(incomingPlugins().map(\.id)).union(removingPluginIDs())
        let confirmedCoordinator = coordinator
        let confirmedRuntime = runtime
        let confirmedProviderIdle = providerIdleConfirmed
        applySheet = false
        perform { [self] in
            guard let coordinator = confirmedCoordinator else { throw GitHubError.loginRequired }
            await confirmedRuntime?.approve(confirmedPluginPlans)
            do {
                let result: SyncOutcome
                if resumingRecovery { result = try await coordinator.recover(providerIdleConfirmed: confirmedProviderIdle, approvedPluginIDs: approvedPluginIDs) }
                else if let confirmedPlan { result = try await coordinator.apply(confirmedPlan, resolutions: confirmedResolutions, providerIdleConfirmed: confirmedProviderIdle, approvedPluginIDs: approvedPluginIDs) }
                else { return }
                outcome = result; recovery = try await coordinator.pendingRecovery()
                message = result.needsRecovery ? "Some items need recovery. Verified items were recorded; failed items remain pending." : "Verified \(result.verified.count) items. Deferred \(result.deferred.count) items."
                plan = nil; selected = []; selectedItem = nil
            } catch { recovery = try? await coordinator.pendingRecovery(); throw error }
        }
    }
    func restoreLocalBackup() {
        guard restoreIdleConfirmed else { return }
        restoreSheet = false
        perform { [self] in
            guard let coordinator else { throw GitHubError.loginRequired }
            try await coordinator.restoreBackup(providerIdleConfirmed: true)
            recovery = try await coordinator.pendingRecovery(); invalidatePlan()
            message = "Local backup restored. Remote commits and external plugin changes remain. Check for changes before applying again."
        }
    }
    func saveSettings() {
        guard !busy else { return }
        error = nil; message = nil
        do {
            if recovery != nil, !Self.recoveryLocationsMatch(preferences, savedPreferences) {
                preferences = savedPreferences
                throw AppFailure.recoverySettingsLocked
            }
            cancelLogin()
            for (name, value) in bindingInputs where !value.isEmpty { bindings.values[name] = .string(value) }
            if !fixture {
                try ProtectedFiles.save(bindings.values, to: directory.appendingPathComponent("local-bindings.json"))
                try persistPreferences()
            }
            let clientIDChanged = preferences.clientID != savedPreferences.clientID
            savedPreferences = preferences
            bindingInputs = [:]
            invalidatePlan(); coordinator = nil; runtime = nil
            if clientIDChanged {
                account = nil; auth = nil; client = nil; onboarding = nil; page = .connection
                message = "Local settings saved. Sign in to GitHub again to continue."
            } else if account != nil, repository != nil {
                if !fixture { services() }
                perform { [self] in
                    try await connectCoordinator()
                    message = "Local settings saved. Check for changes to review the updated settings."
                }
            } else {
                message = account == nil ? "Local settings saved. Sign in to GitHub to continue." : "Local settings saved. Choose a repository to continue."
            }
        } catch { self.error = error.localizedDescription }
    }
    static func recoveryLocationsMatch(_ lhs: AppPreferences, _ rhs: AppPreferences) -> Bool {
        lhs.codexRoot == rhs.codexRoot && lhs.codexSkillsRoot == rhs.codexSkillsRoot && lhs.claudeRoot == rhs.claudeRoot && lhs.claudeConfiguration == rhs.claudeConfiguration && lhs.codexSources == rhs.codexSources && lhs.claudeSources == rhs.claudeSources && Set(lhs.codexSharedSkillRoots ?? []) == Set(rhs.codexSharedSkillRoots ?? []) && Set(lhs.claudeSharedSkillRoots ?? []) == Set(rhs.claudeSharedSkillRoots ?? [])
    }
    func validateAccountBinding() throws {
        guard let account, let repository else { return }
        guard account.id == repository.ownerID else {
            coordinator = nil; runtime = nil; invalidatePlan()
            if recovery == nil { preferences.repository = nil; try persistPreferences() }
            throw AppFailure.accountMismatch
        }
    }
    private func persistPreferences() throws { if !fixture { try ProtectedFiles.save(preferences, to: directory.appendingPathComponent("preferences.json")) } }
    private func invalidateApplyReview() {
        applyReviewGeneration += 1
        sharedFileChanges = []; pluginPlans = []; applySheet = false
        requiresProviderIdleConfirmation = true
        privateReviewConfirmed = false; providerIdleConfirmed = false; pluginApprovalConfirmed = false
    }
    private func invalidatePlan() { plan = nil; selected = []; selectedItem = nil; resolutions = [:]; pluginPlans = [] }
    func signOut() {
        cancelLogin()
        perform { [self] in
            if !fixture { services(); try await auth?.logout() }
            account = nil; auth = nil; client = nil; onboarding = nil; coordinator = nil; runtime = nil
            invalidatePlan(); page = .connection
        }
    }
    private func fixtureSignIn() { account = GitHubAccount(id: 1, login: "synthetic-preview"); repositorySheet = true }
    static func fixtureIdentity(name: String = "SyncMyAgentRules", isPrivate: Bool = false) -> RepositoryIdentity { RepositoryIdentity(ownerID: 1, repositoryID: 101, owner: "synthetic-preview", name: name, isPrivate: isPrivate, defaultBranch: "main") }
    func prepareFixture() async throws {
        #if DEBUG
        guard fixture else { return }
        let home = directory.appendingPathComponent("fixture-home")
        let sharedFixture = ProcessInfo.processInfo.arguments.contains("--fixture-shared-skills")
        let sharedRoot = home.appendingPathComponent("shared", isDirectory: true)
        let paths = ProviderPaths(home: home, codexSharedSkillRoots: sharedFixture ? [sharedRoot] : [], claudeSharedSkillRoots: sharedFixture ? [sharedRoot] : [])
        let repository = Self.fixtureIdentity(name: repositoryName, isPrivate: repositoryPrivate)
        let set = UUID()
        func entry(_ provider: ProviderID, _ kind: ItemKind, _ path: String, _ content: String) -> SyncEntry {
            SyncEntry(id: ItemID(provider: provider, kind: kind, path: path), relativePath: "\(provider.rawValue)/\(kind == .instructions ? "instructions" : "skills")/\(path)", content: Data(content.utf8))
        }
        let rules = "# Agent rules\n\nUse small, focused changes.\nRun relevant tests.\n"
        let old = entry(.codex, .instructions, "AGENTS.md", rules)
        let local = entry(.codex, .instructions, "AGENTS.md", rules + "Keep outcomes user-focused.\n")
        let baseClaude = entry(.claude, .instructions, "CLAUDE.md", "# Project guidance\nRun tests.\n")
        let localClaude = entry(.claude, .instructions, "CLAUDE.md", "# Project guidance\nRun focused tests.\n")
        let remoteClaude = entry(.claude, .instructions, "CLAUDE.md", "# Project guidance\nRun the full test suite.\n")
        let download = entry(.codex, .skill, "design/SKILL.md", "# Design review\nUse native controls and accessible labels.\n")
        let deleted = entry(.codex, .skill, "obsolete/SKILL.md", "# Old skill\n")
        try FileManager.default.createDirectory(at: paths.codexRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.claudeRoot, withIntermediateDirectories: true)
        try local.content.write(to: paths.instructionFile(for: .codex))
        try localClaude.content.write(to: paths.instructionFile(for: .claude))
        if sharedFixture {
            let original = sharedRoot.appendingPathComponent("design", isDirectory: true)
            try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
            for provider in ProviderID.allCases {
                let root = paths.skillsRoot(for: provider)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(provider == .codex ? "design" : "review"), withDestinationURL: original)
            }
        }
        let base = Snapshot(entries: [old.id: old, baseClaude.id: baseClaude, deleted.id: deleted], syncSetID: set)
        var remoteEntries = [old.id: old, remoteClaude.id: remoteClaude, download.id: download, deleted.id: deleted]
        if sharedFixture {
            let shared = entry(.claude, .skill, "review/SKILL.md", String(decoding: download.content, as: UTF8.self))
            remoteEntries[shared.id] = shared
        }
        let remote = FixtureRemote(RemoteSnapshot(snapshot: Snapshot(entries: remoteEntries, syncSetID: set), repository: repository, branch: "main", commitSHA: "fixture-head"))
        let syncDirectory = directory.appendingPathComponent("sync")
        try BaselineStore(directory: syncDirectory).save(base, repository: repository)
        let roots = paths.fileRoots
        let failWrites = ProcessInfo.processInfo.arguments.contains("--fixture-recovery")
        let progress: CheckProgressHandler = { [weak self] in await self?.reportCheckProgress($0) }
        let dependencies = SyncDependencies(scan: { try SafeFileStore(roots: roots).scan() }, observations: { [] }, prepare: { desired in
            let mutations = try ProviderFiles(provider: .codex, paths: paths).prepare(desired: desired) + ProviderFiles(provider: .claude, paths: paths).prepare(desired: desired)
            return try ProviderFiles.coalesceSkillMutations(mutations, desired: desired, paths: paths)
        }, fetch: { await remote.fetch(progress: progress) }, commit: { try await remote.commit($0, $1) }, write: { mutation in if failWrites { throw CocoaError(.fileWriteNoPermission) }; try BackupStore.applyMutation(mutation) }, progress: progress)
        fixtureDependencies = dependencies
        coordinator = SyncCoordinator(dependencies: dependencies, directory: syncDirectory)
        preferences.repository = repository; account = GitHubAccount(id: 1, login: "synthetic-preview"); page = .changes
        let next = try await coordinator!.preview()
        plan = next; selected = Set(visibleChanges.map(\.id)); selectedItem = local.id
        if failWrites {
            outcome = try await coordinator!.apply(next, resolutions: [localClaude.id: .local, deleted.id: .delete], providerIdleConfirmed: true)
            recovery = try await coordinator!.pendingRecovery()
            plan = nil; selected = []; selectedItem = nil
            message = "Synthetic partial operation: an injected local write failure requires recovery."
        }
        #endif
    }
}

private enum AppFailure: Error, LocalizedError {
    case accountMismatch, recoverySettingsLocked
    var errorDescription: String? {
        switch self {
        case .accountMismatch: "This GitHub account does not own the saved repository. Sign in as its owner, or choose a repository owned by the current account."
        case .recoverySettingsLocked: "Provider locations cannot change while recovery is pending. Resume or restore the pending operation using its original locations first."
        }
    }
}

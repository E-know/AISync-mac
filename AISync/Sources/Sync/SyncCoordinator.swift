import Foundation

struct SyncDependencies: Sendable {
    var scan: @Sendable () async throws -> ScanResult
    var observations: @Sendable () async throws -> [FileObservation]
    var prepare: @Sendable (Snapshot) async throws -> [FileMutation]
    var fetch: @Sendable () async throws -> RemoteSnapshot
    var commit: @Sendable (Snapshot, RemoteSnapshot) async throws -> RemoteSnapshot
    var installPlugins: @Sendable ([SyncEntry]) async throws -> Void = { entries in if !entries.isEmpty { throw PluginFailure.unsupportedSource } }
    var verifyPlugins: @Sendable ([SyncEntry]) async throws -> Set<ItemID> = { _ in [] }
    var write: @Sendable (FileMutation) async throws -> Void = { try BackupStore.applyMutation($0) }
    var removePlugins: (@Sendable ([ItemID]) async throws -> Void)? = nil
    var prepareScoped: (@Sendable (Snapshot, Set<ItemScope>) async throws -> [FileMutation])? = nil
    var progress: CheckProgressHandler = { _ in }
}
struct SyncOutcome: Sendable {
    let verified: Set<ItemID>
    let deferred: Set<ItemID>
    let failed: Set<ItemID>
    let remote: RemoteSnapshot
    let needsRecovery: Bool
}
actor SyncCoordinator {
    enum Failure: Error, LocalizedError {
        case busy, recoveryRequired, noRecovery, stalePlan, idleConfirmationRequired, unresolved(ItemID), unavailable, pluginApprovalRequired, remoteUnknown
        var errorDescription: String? {
            switch self {
            case .busy: "A synchronization operation is already running."
            case .recoveryRequired: "Resume the pending operation before creating another plan."
            case .noRecovery: "There is no pending synchronization operation."
            case .stalePlan: "Files, provider settings, or the repository changed. Review a fresh comparison."
            case .idleConfirmationRequired: "Confirm both providers are idle and closed before applying."
            case .unresolved(let id): "Choose how to resolve \(id.path), or defer it. Deletion requires an explicit delete choice."
            case .unavailable: "An unreadable or unsupported provider scope blocks this apply."
            case .pluginApprovalRequired: "Approve the selected plugin installation before applying."
            case .remoteUnknown: "The remote commit outcome is unknown. Recovery will reconcile before any further commit."
            }
        }
    }
    let dependencies: SyncDependencies
    let directory: URL
    private var busy = false
    private var previews: [UUID: (SyncPlan, [FileObservation])] = [:]
    private var journal: SyncJournal { SyncJournal(directory: directory) }
    private var baseline: BaselineStore { BaselineStore(directory: directory) }
    private var backups: BackupStore { BackupStore(directory: directory.appendingPathComponent("backups")) }
    init(dependencies: SyncDependencies, directory: URL) { self.dependencies = dependencies; self.directory = directory }

    func preview() async throws -> SyncPlan {
        guard !busy else { throw Failure.busy }; busy = true; defer { busy = false }
        guard try journal.load() == nil else { throw Failure.recoveryRequired }
        previews = [:]
        await dependencies.progress(.inspectingLocalFiles)
        let before = try await dependencies.observations()
        let local = try await dependencies.scan()
        await dependencies.progress(.verifyingLocalFiles)
        let after = try await dependencies.observations()
        guard before == after else { throw Failure.stalePlan }
        await dependencies.progress(.fetchingRepository)
        let remote = try await dependencies.fetch()
        await dependencies.progress(.comparing)
        let base = try baseline.load(repository: remote.repository, syncSetID: remote.snapshot.syncSetID)
        var plan = SyncPlanner.plan(base: base, local: local, remote: remote)
        let equal = plan.changes.filter { $0.action == .unchanged && $0.local != $0.base }
        if !equal.isEmpty {
            // Establish history for verified equal items even when review has no selectable changes.
            // No provider writes or remote mutations are performed by this comparison.
            await dependencies.progress(.verifyingLocalFiles)
            let verifiedLocal = try await dependencies.scan()
            await dependencies.progress(.fetchingRepository)
            let verifiedRemote = try await dependencies.fetch()
            await dependencies.progress(.verifyingLocalFiles)
            guard sameScan(local, verifiedLocal), verifiedRemote == remote, try await dependencies.observations() == after else { throw Failure.stalePlan }
            await dependencies.progress(.comparing)
            let entries = Dictionary(uniqueKeysWithValues: equal.compactMap { change in change.local.map { (change.id, $0) } })
            let deleted = Set(equal.filter { $0.local == nil }.map(\.id))
            let verifiedBase = SyncPlanner.advancingBaseline(base: base, resolved: entries, deleted: deleted, syncSetID: remote.snapshot.syncSetID)
            try baseline.save(verifiedBase, repository: remote.repository)
            plan = SyncPlanner.plan(base: verifiedBase, local: local, remote: remote)
        }
        previews = [plan.id: (plan, after)]
        return plan
    }
    /// Restores local files only. Remote commits and external plugin effects remain and are compared again.
    func restoreBackup(providerIdleConfirmed: Bool) async throws {
        guard !busy else { throw Failure.busy }; busy = true; defer { busy = false }
        guard providerIdleConfirmed else { throw Failure.idleConfirmationRequired }
        guard let record = try journal.load() else { throw Failure.noRecovery }
        try validateSources(record)
        guard sameIdentity(try await dependencies.fetch(), record.plan.remote) else { throw Failure.stalePlan }
        let originals = try backups.load(id: record.plan.id)
        guard Set(originals.map(\.target)) == Set(record.mutations.map(\.target)) else { throw Failure.stalePlan }
        // Check every file before beginning a restore, then check each again before replacing it.
        func validate(_ original: BackupStore.Original) throws {
            try validateSources(record)
            try ProtectedFiles.validate(original.target)
            guard let mutation = record.mutations.first(where: { $0.target == original.target }) else { throw Failure.stalePlan }
            try SourceBinding.validate(mutation.sourceBindings)
            let current = try SafeFileStore.fingerprint(of: original.target)
            let old = original.content.map { SyncEntry.fingerprint(content: $0, isExecutable: (original.mode ?? 0) & 0o111 != 0) }
            let applied = mutation.content.map { SyncEntry.fingerprint(content: $0, isExecutable: mutation.isExecutable) }
            guard current == old || current == applied else { throw Failure.stalePlan }
        }
        for original in originals { try validate(original) }
        for original in originals {
            try validate(original)
            if let content = original.content {
                try ProtectedFiles.write(content, to: original.target, mode: original.mode ?? 0o600, privateParent: false)
            } else if try ProtectedFiles.attributes(original.target) != nil { try FileManager.default.removeItem(at: original.target) }
            if let content = original.content {
                guard try Data(contentsOf: original.target) == content, try ProtectedFiles.attributes(original.target)?[.posixPermissions] as? Int == original.mode else { throw Failure.stalePlan }
            } else { guard try ProtectedFiles.attributes(original.target) == nil else { throw Failure.stalePlan } }
        }
        var previous = try baseline.load(repository: record.plan.remote.repository, syncSetID: record.plan.remote.snapshot.syncSetID) ?? Snapshot(syncSetID: record.plan.remote.snapshot.syncSetID)
        for change in record.plan.changes where change.id.kind != .plugin && record.desiredLocal.entries[change.id] != record.plan.local.snapshot.entries[change.id] {
            previous.entries[change.id] = record.plan.base?.entries[change.id]
        }
        try baseline.save(previous, repository: record.plan.remote.repository)
        try journal.clear()
        previews = [:]
    }

    func pendingRecovery() throws -> SyncJournal.Record? { try journal.load() }

    private typealias ResolvedState = (local: Snapshot, remote: Snapshot, deferred: Set<ItemID>, plugins: [SyncEntry], removals: Set<ItemID>)

    func reviewMutations(_ plan: SyncPlan, resolutions: [ItemID: Resolution] = [:]) async throws -> [FileMutation] {
        guard !busy else { throw Failure.busy }; busy = true; defer { busy = false }
        return try await preparePlan(plan, resolutions: resolutions).mutations
    }

    private func preparePlan(_ plan: SyncPlan, resolutions: [ItemID: Resolution]) async throws -> (resolved: ResolvedState, fresh: ScanResult, observations: [FileObservation], mutations: [FileMutation]) {
        guard try journal.load() == nil else { throw Failure.recoveryRequired }
        guard let (originalPlan, observations) = previews[plan.id], originalPlan == plan else { throw Failure.stalePlan }
        let fresh: ScanResult
        do {
            fresh = try await dependencies.scan()
            guard sameScan(plan.local, fresh), try await dependencies.observations() == observations, try await dependencies.fetch() == plan.remote else { throw Failure.stalePlan }
        } catch {
            previews = [:]
            throw error
        }
        let resolved = try resolve(plan, resolutions: resolutions)
        let localChanges = Set(plan.changes.filter { resolved.local.entries[$0.id] != plan.local.snapshot.entries[$0.id] && !resolved.deferred.contains($0.id) }.map { ItemScope(provider: $0.id.provider, kind: $0.id.kind) })
        let mutations: [FileMutation]
        if localChanges.isEmpty { mutations = [] }
        else if let prepare = dependencies.prepareScoped { mutations = try await prepare(resolved.local, localChanges) }
        else { mutations = try await dependencies.prepare(resolved.local) }
        try SafeFileStore.validateRelativePaths(mutations.map(\.relativePath))
        guard Set(mutations.map(\.target)).count == mutations.count else { throw ProviderFailure.unsafeDestination }
        for mutation in mutations { try check(mutation) }
        do {
            guard sameScan(fresh, try await dependencies.scan()), try await dependencies.observations() == observations, try await dependencies.fetch() == plan.remote else { throw Failure.stalePlan }
        } catch { previews = [:]; throw error }
        return (resolved, fresh, observations, mutations)
    }

    func apply(_ plan: SyncPlan, resolutions: [ItemID: Resolution] = [:], providerIdleConfirmed: Bool, approvedPluginIDs: Set<ItemID> = []) async throws -> SyncOutcome {
        guard !busy else { throw Failure.busy }; busy = true; defer { busy = false }
        let (resolved, fresh, observations, mutations) = try await preparePlan(plan, resolutions: resolutions)
        guard providerIdleConfirmed || (mutations.isEmpty && resolved.plugins.isEmpty && resolved.removals.isEmpty) else { throw Failure.idleConfirmationRequired }
        let pluginIDs = Set(resolved.plugins.map(\.id)).union(resolved.removals)
        guard resolved.removals.isEmpty || dependencies.removePlugins != nil else { throw PluginFailure.unsupportedSource }
        guard pluginIDs.isSubset(of: approvedPluginIDs) else { throw Failure.pluginApprovalRequired }
        let stage = try SafeFileStore(stagingDirectory: directory.appendingPathComponent("staging")).stage(mutations)
        defer { try? FileManager.default.removeItem(at: stage) }
        try backups.capture(mutations, id: plan.id)
        guard try await dependencies.observations() == observations, sameScan(fresh, try await dependencies.scan()) else { throw Failure.stalePlan }
        var record = SyncJournal.Record(plan: plan, resolutions: resolutions, desiredRemote: resolved.remote, desiredLocal: resolved.local, observations: observations, mutations: mutations, deferred: resolved.deferred, plugins: resolved.plugins, removedPlugins: resolved.removals, remoteOutcome: .prepared)
        try journal.save(record)
        previews = [:]
        try await commit(&record)
        return try await finish(&record, approvedPluginIDs: approvedPluginIDs)
    }

    func recover(providerIdleConfirmed: Bool, approvedPluginIDs: Set<ItemID> = []) async throws -> SyncOutcome {
        guard !busy else { throw Failure.busy }; busy = true; defer { busy = false }
        guard var record = try journal.load() else { throw Failure.noRecovery }
        guard providerIdleConfirmed || (record.mutations.isEmpty && record.plugins.isEmpty && record.removedPlugins.isEmpty) else { throw Failure.idleConfirmationRequired }
        try validateSources(record)
        let current = try await dependencies.fetch()
        guard sameIdentity(current, record.plan.remote) else { throw Failure.stalePlan }
        switch record.remoteOutcome {
        case .attempting, .unknown:
            guard current.snapshot == record.desiredRemote else { throw Failure.remoteUnknown }
            record.committedRemote = current; record.remoteOutcome = .committed; try journal.save(record)
        case .prepared:
            guard current == record.plan.remote else { throw Failure.stalePlan }
            guard sameScan(record.plan.local, try await dependencies.scan()), try await dependencies.observations() == record.observations else { throw Failure.stalePlan }
            try await commit(&record)
        case .committed:
            guard current == record.committedRemote else { throw Failure.stalePlan }
        }
        return try await finish(&record, approvedPluginIDs: approvedPluginIDs)
    }

    private func commit(_ record: inout SyncJournal.Record) async throws {
        try validateSources(record)
        if record.desiredRemote == record.plan.remote.snapshot {
            record.committedRemote = record.plan.remote; record.remoteOutcome = .committed; try journal.save(record); return
        }
        record.remoteOutcome = .attempting; try journal.save(record)
        do {
            let remote = try await dependencies.commit(record.desiredRemote, record.plan.remote)
            guard sameIdentity(remote, record.plan.remote), remote.snapshot == record.desiredRemote else { throw Failure.remoteUnknown }
            record.committedRemote = remote; record.remoteOutcome = .committed; try journal.save(record)
        } catch {
            if let fetched = try? await dependencies.fetch(), sameIdentity(fetched, record.plan.remote), fetched.snapshot == record.desiredRemote {
                record.committedRemote = fetched; record.remoteOutcome = .committed; try journal.save(record)
            } else {
                record.remoteOutcome = .unknown; record.lastError = error.localizedDescription; try journal.save(record); throw Failure.remoteUnknown
            }
        }
    }

    private func finish(_ record: inout SyncJournal.Record, approvedPluginIDs: Set<ItemID>) async throws -> SyncOutcome {
        guard let remote = record.committedRemote else { throw Failure.remoteUnknown }
        try validateSources(record)
        var operationFailed = false
        do {
            // Raw config observations also protect uploads whose portable redaction did not change.
            for observation in record.observations where !record.writtenTargets.contains(observation.url) {
                if let mutation = record.mutations.first(where: { $0.target == observation.url }), try isApplied(mutation) { continue }
                guard try SafeFileStore.fingerprint(of: observation.url) == observation.fingerprint else { throw Failure.stalePlan }
            }
            for mutation in record.mutations {
                try validateSources(record)
                if try isApplied(mutation) { record.writtenTargets.insert(mutation.target); try journal.save(record); continue }
                try check(mutation)
                try await dependencies.write(mutation)
                guard try isApplied(mutation) else { throw Failure.stalePlan }
                record.writtenTargets.insert(mutation.target); try journal.save(record)
            }
            if !record.removedPlugins.isEmpty {
                guard record.removedPlugins.isSubset(of: approvedPluginIDs) else { throw Failure.pluginApprovalRequired }
                let inventory = try await dependencies.scan()
                for id in record.removedPlugins {
                    guard !inventory.unavailableScopes.contains(ItemScope(provider: id.provider, kind: .plugin)), !inventory.unmanagedItems.contains(id) else { throw Failure.unavailable }
                }
                let installed = record.removedPlugins.filter { inventory.snapshot.entries[$0] != nil }
                if !installed.isEmpty {
                    guard let remove = dependencies.removePlugins else { throw PluginFailure.unsupportedSource }
                    try await remove(installed.sorted { "\($0.provider.rawValue)/\($0.path)" < "\($1.provider.rawValue)/\($1.path)" })
                }
            }
            if !record.plugins.isEmpty {
                guard Set(record.plugins.map(\.id)).isSubset(of: approvedPluginIDs) else { throw Failure.pluginApprovalRequired }
                let inventory = try await dependencies.scan()
                for entry in record.plugins {
                    guard !inventory.unavailableScopes.contains(ItemScope(provider: entry.id.provider, kind: .plugin)), !inventory.unmanagedItems.contains(entry.id) else { throw Failure.unavailable }
                }
                let already = try await dependencies.verifyPlugins(record.plugins)
                let needed = record.plugins.filter { !already.contains($0.id) }
                if !needed.isEmpty { try await dependencies.installPlugins(needed) }
            }
        } catch { operationFailed = true; record.lastError = error.localizedDescription }
        let current: ScanResult
        do { current = try await dependencies.scan() }
        catch {
            record.lastError = error.localizedDescription
            let failed = Set(record.plan.changes.map(\.id)).subtracting(record.deferred)
            for id in failed { record.itemStatus[id] = .failed }
            try journal.save(record)
            return SyncOutcome(verified: [], deferred: record.deferred, failed: failed, remote: remote, needsRecovery: true)
        }
        var pluginVerified: Set<ItemID> = []
        do { try validateSources(record) }
        catch { record.lastError = error.localizedDescription; try journal.save(record); throw error }
        if !record.plugins.isEmpty {
            do { pluginVerified = try await dependencies.verifyPlugins(record.plugins) }
            catch { operationFailed = true; record.lastError = error.localizedDescription }
        }
        let rawOK: Bool
        do {
            rawOK = try record.observations.allSatisfy { observation in
                if record.writtenTargets.contains(observation.url) { return true }
                return try SafeFileStore.fingerprint(of: observation.url) == observation.fingerprint
            }
        } catch { rawOK = false; operationFailed = true; record.lastError = error.localizedDescription }
        var verified: Set<ItemID> = []; var failed: Set<ItemID> = []; var entries: [ItemID: SyncEntry] = [:]; var deleted: Set<ItemID> = []
        for change in record.plan.changes {
            let id = change.id
            if record.deferred.contains(id) { record.itemStatus[id] = .deferred; continue }
            if change.action == .unmanage { deleted.insert(id); record.itemStatus[id] = .verified; verified.insert(id); continue }
            let desired = record.desiredLocal.entries[id]
            let pluginOK = !record.plugins.contains(where: { $0.id == id }) || pluginVerified.contains(id)
            if !current.isUnavailable(id), !current.unmanagedItems.contains(id), current.snapshot.entries[id] == desired, remote.snapshot.entries[id] == desired, pluginOK, rawOK {
                verified.insert(id); record.itemStatus[id] = .verified
                if let desired { entries[id] = desired } else { deleted.insert(id) }
            } else { failed.insert(id); record.itemStatus[id] = .failed }
        }
        let previous = try baseline.load(repository: remote.repository, syncSetID: remote.snapshot.syncSetID)
        do { try validateSources(record) }
        catch { record.lastError = error.localizedDescription; try journal.save(record); throw error }
        let next = SyncPlanner.advancingBaseline(base: previous, resolved: entries, deleted: deleted, syncSetID: remote.snapshot.syncSetID)
        try baseline.save(next, repository: remote.repository)
        let needsRecovery = operationFailed || !failed.isEmpty
        if needsRecovery { try journal.save(record) } else { try journal.clear() }
        return SyncOutcome(verified: verified, deferred: record.deferred, failed: failed, remote: remote, needsRecovery: needsRecovery)
    }

    private func resolve(_ plan: SyncPlan, resolutions: [ItemID: Resolution]) throws -> ResolvedState {
        var local = plan.local.snapshot.entries; var remote = plan.remote.snapshot.entries
        var deferred: Set<ItemID> = []; var plugins: [SyncEntry] = []; var removals: Set<ItemID> = []
        for change in plan.changes {
            let id = change.id
            if change.action == .unmanage { continue }
            let resolution = resolutions[id]
            if resolution == .deferItem { deferred.insert(id); continue }
            guard change.action != .unavailable else { throw Failure.unavailable }
            let entry: SyncEntry?
            switch resolution {
            case .local: guard let value = change.local else { throw Failure.unresolved(id) }; entry = value
            case .remote: guard let value = change.remote else { throw Failure.unresolved(id) }; entry = value
            case .edited(let value):
                guard value.id == id, value.relativePath == (change.local ?? change.remote ?? change.base)?.relativePath else { throw ProviderFailure.unsafeDestination }; entry = value
            case .delete: entry = nil
            case .deferItem: continue
            case nil:
                switch change.action {
                case .upload: entry = change.local
                case .download, .unchanged: entry = change.remote
                default: throw Failure.unresolved(id)
                }
            }
            if id.kind == .plugin, entry == nil, change.local != nil { removals.insert(id) }
            local[id] = entry; remote[id] = entry
            if let entry, id.kind == .plugin, entry != change.local { plugins.append(entry) }
        }
        let set = plan.remote.snapshot.syncSetID
        return (Snapshot(entries: local, syncSetID: set), Snapshot(entries: remote, syncSetID: set), deferred, plugins, removals)
    }
    private func sameScan(_ lhs: ScanResult, _ rhs: ScanResult) -> Bool {
        lhs.snapshot.entries == rhs.snapshot.entries && lhs.fingerprints == rhs.fingerprints && lhs.unavailableScopes == rhs.unavailableScopes && (lhs.unavailableSkills ?? []) == (rhs.unavailableSkills ?? []) && lhs.unmanagedItems == rhs.unmanagedItems && Set(lhs.sourceBindings ?? []) == Set(rhs.sourceBindings ?? []) && (lhs.fileTargets ?? [:]) == (rhs.fileTargets ?? [:])
    }
    private func sameIdentity(_ lhs: RemoteSnapshot, _ rhs: RemoteSnapshot) -> Bool {
        lhs.repository.ownerID == rhs.repository.ownerID && lhs.repository.repositoryID == rhs.repository.repositoryID && lhs.branch == rhs.branch && lhs.snapshot.syncSetID == rhs.snapshot.syncSetID
    }
    private func check(_ mutation: FileMutation) throws {
        try SourceBinding.validate(mutation.sourceBindings)
        try ProtectedFiles.validate(mutation.target)
        guard try SafeFileStore.fingerprint(of: mutation.target) == mutation.expectedFingerprint else { throw Failure.stalePlan }
    }
    private func isApplied(_ mutation: FileMutation) throws -> Bool {
        try SourceBinding.validate(mutation.sourceBindings)
        try ProtectedFiles.validate(mutation.target)
        let desired = mutation.content.map { SyncEntry.fingerprint(content: $0, isExecutable: mutation.isExecutable) }
        return try SafeFileStore.fingerprint(of: mutation.target) == desired
    }

    private func validateSources(_ record: SyncJournal.Record) throws {
        try SourceBinding.validate(record.plan.local.sourceBindings)
        for mutation in record.mutations { try SourceBinding.validate(mutation.sourceBindings) }
    }
}

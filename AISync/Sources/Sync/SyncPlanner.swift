import Foundation

enum SyncPlanner {
    static func plan(base: Snapshot?, local: ScanResult, remote: RemoteSnapshot) -> SyncPlan {
        let ids = Set(base?.entries.keys.map { $0 } ?? [])
            .union(local.snapshot.entries.keys).union(remote.snapshot.entries.keys).union(local.unmanagedItems)
        let changes = ids.sorted { "\($0.provider.rawValue)/\($0.kind.rawValue)/\($0.path)" < "\($1.provider.rawValue)/\($1.kind.rawValue)/\($1.path)" }.map { id in
            let b = base?.entries[id], l = local.snapshot.entries[id], r = remote.snapshot.entries[id]
            let action: SyncAction
            if local.unmanagedItems.contains(id) { action = .unmanage }
            else if local.isUnavailable(id) || (base != nil && base?.syncSetID != remote.snapshot.syncSetID) { action = .unavailable }
            else if l == r { action = .unchanged }
            else if b == nil {
                if l == nil { action = .download }
                else if r == nil { action = .upload }
                else { action = .conflict }
            } else if r == b { action = l == nil ? .deleteRemote : .upload }
            else if l == b { action = r == nil ? .deleteLocal : .download }
            else { action = .conflict }
            return PlannedChange(id: id, base: b, local: l, remote: r, action: action)
        }
        return SyncPlan(base: base, local: local, remote: remote, changes: changes)
    }

    /// Call only with items verified on both sides. Deferred and failed items retain their old baseline.
    static func advancingBaseline(base: Snapshot?, resolved: [ItemID: SyncEntry], deleted: Set<ItemID>, syncSetID: UUID) -> Snapshot {
        var entries = base?.syncSetID == syncSetID ? base?.entries ?? [:] : [:]
        for (id, entry) in resolved { entries[id] = entry }
        for id in deleted { entries.removeValue(forKey: id) }
        return Snapshot(entries: entries, syncSetID: syncSetID)
    }
}

import Foundation
import Testing
@testable import AISync

struct TwoClientSyncTests {
    @Test
    func testTwoIndependentClientsPublishDownloadRewriteAndConflict() async throws {
        let server = FixtureRemote()
        let a = try CoordinatorFixture(server: server), b = try CoordinatorFixture(server: server)
        defer { a.remove(); b.remove() }
        try a.write("A initial")
        let ca = a.coordinator(), cb = b.coordinator()
        let first = try await ca.apply(ca.preview(), providerIdleConfirmed: true)
        #expect(!(first.needsRecovery))
        let downloaded = try await cb.apply(cb.preview(), providerIdleConfirmed: true)
        #expect(!(downloaded.needsRecovery))
        #expect((try Data(contentsOf: a.file)) == (try Data(contentsOf: b.file)))
        try b.write("B rewrite")
        _ = try await cb.apply(cb.preview(), providerIdleConfirmed: true)
        _ = try await ca.apply(ca.preview(), providerIdleConfirmed: true)
        #expect(try String(contentsOf: a.file, encoding: .utf8) == "B rewrite")
        let count = await server.commits
        _ = try await ca.apply(ca.preview(), providerIdleConfirmed: true)
        let noOpCount = await server.commits
        #expect(count == noOpCount)
        try a.write("A divergent")
        try b.write("B divergent")
        _ = try await cb.apply(cb.preview(), providerIdleConfirmed: true)
        let conflict = try await ca.preview()
        #expect(conflict.changes.first?.action == .conflict)
        let deferred = try await ca.apply(conflict, resolutions: [a.id: .deferItem], providerIdleConfirmed: true)
        #expect(deferred.deferred == [a.id])
        #expect(try String(contentsOf: a.file, encoding: .utf8) == "A divergent")
        let latest = await server.fetch()
        #expect(latest.snapshot.entries[a.id]?.content == Data("B divergent".utf8))
    }

    @Test
    func testCrashAfterAtomicWriteRecoversWithoutDuplicateRemoteCommit() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("old")
        await fixture.server.set(fixture.entry("other"))
        var dependencies = fixture.dependencies()
        dependencies.write = { mutation in
            try BackupStore.applyMutation(mutation)
            throw CocoaError(.fileWriteUnknown) // Simulates loss of progress after durable replacement.
        }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        let partial = try await coordinator.apply(plan, resolutions: [fixture.id: .edited(fixture.entry("merged"))], providerIdleConfirmed: true)
        #expect(partial.needsRecovery)
        #expect(try String(contentsOf: fixture.file, encoding: .utf8) == "merged")
        let recovered = try await fixture.coordinator().recover(providerIdleConfirmed: true)
        #expect(!(recovered.needsRecovery))
        let count = await fixture.server.commits
        #expect(count == 1)
    }
}

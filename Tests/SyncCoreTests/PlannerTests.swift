import Testing
@testable import SyncCore

private func f(_ h: String) -> FileState { FileState(hash: h, size: 1) }

@Suite struct PlannerTests {
    @Test func newLocalUploads() {
        #expect(SyncPlanner.plan(local: ["a": f("1")], remote: [:], base: [:], mode: .twoWay) == [.upload("a")])
    }
    @Test func newRemoteDownloads() {
        #expect(SyncPlanner.plan(local: [:], remote: ["a": f("1")], base: [:], mode: .twoWay) == [.download("a")])
    }
    @Test func bothChangedIsConflict() {
        let a = SyncPlanner.plan(local: ["a": f("2")], remote: ["a": f("3")], base: ["a": f("1")], mode: .twoWay)
        #expect(a == [.conflict("a")])
    }
    @Test func localDeleteDeletesRemote() {
        let a = SyncPlanner.plan(local: [:], remote: ["a": f("1")], base: ["a": f("1")], mode: .twoWay)
        #expect(a == [.deleteRemote("a")])
    }
    @Test func deleteVersusChangeKeepsFile() {
        let a = SyncPlanner.plan(local: [:], remote: ["a": f("2")], base: ["a": f("1")], mode: .twoWay)
        #expect(a == [.download("a")])
    }
    @Test func uploadOnlyNeverDownloadsOrDeletesLocal() {
        let a = SyncPlanner.plan(local: ["a": f("1")], remote: ["b": f("1")], base: ["a": f("1")], mode: .uploadOnly)
        #expect(a.isEmpty)
    }
    @Test func downloadOnlyIgnoresLocalChanges() {
        let a = SyncPlanner.plan(local: ["a": f("2")], remote: ["a": f("1")], base: ["a": f("1")], mode: .downloadOnly)
        #expect(a.isEmpty)
    }
    @Test func goneEverywhereForgets() {
        #expect(SyncPlanner.plan(local: [:], remote: [:], base: ["a": f("1")], mode: .twoWay) == [.forget("a")])
    }
}

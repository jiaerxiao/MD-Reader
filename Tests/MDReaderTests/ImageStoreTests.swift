import Testing
import Foundation
@testable import MDReader

@MainActor
struct ImageStoreTests {
    @Test func testCacheLifecycleAndOriginalFiles() async throws {
        guard let address = ProcessInfo.processInfo.environment["IMAGE_TEST_SERVER"], let base = URL(string: address) else {
            Issue.record("Run python3 scripts/test-images.py for the local HTTP fixture"); return
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ImageStore(directory: root.appendingPathComponent("cache"))
        func url(_ route: String) -> URL { base.appendingPathComponent(route) }
        func counts() async throws -> [String: Int] {
            let (data, _) = try await URLSession.shared.data(from: url("stats"))
            return try JSONDecoder().decode([String: Int].self, from: data)
        }
        let original = try await store.load(url("fresh"))
        checkEqual(original.width, 1)
        _ = try original.thumbnail()
        _ = try await store.load(url("fresh"))
        let firstCounts = try await counts()
        checkEqual(firstCounts["/fresh"], 1, "Fresh cache should avoid a second download")
        _ = try await store.load(url("etag"))
        _ = try await store.load(url("etag"))
        let etagCounts = try await counts()
        checkEqual(etagCounts["conditional"], 1, "Stale entries must revalidate using ETag")
        _ = try await store.load(url("offline"))
        let offline = try await store.load(url("offline"))
        #expect(offline.stale)
        _ = try await store.load(url("strict"))
        do { _ = try await store.load(url("strict")); Issue.record("must-revalidate must not serve stale bytes") }
        catch { #expect(error is URLError) }
        let before = try await store.size()
        _ = try await store.load(url("no-store"))
        _ = try await store.load(url("private?token=secret"))
        let after = try await store.size()
        checkEqual(before, after, "Private and no-store responses must not persist")
        for route in ["invalid", "large", "missing"] {
            do { _ = try await store.load(url(route)); Issue.record(Comment(rawValue: "Expected rejection for \(route)")) }
            catch { #expect(error is ImageFailure) }
        }
        let local = root.appendingPathComponent("原图.png")
        let saved = root.appendingPathComponent("另存.png")
        try original.data.write(to: local)
        let localAsset = try await store.load(local)
        try localAsset.data.write(to: saved, options: .atomic)
        checkEqual(localAsset.data, original.data)
        let pending = Task { try await store.load(url("slow")) }
        // Wait until the server has accepted the request before clearing.
        for _ in 0..<100 {
            if try await counts()["/slow"] != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await store.clear()
        _ = try await pending.value
        let clearedSize = try await store.size()
        checkEqual(clearedSize, 0, "An in-flight request must not undo clear")
        checkEqual(try Data(contentsOf: local), original.data)
        checkEqual(try Data(contentsOf: saved), original.data)
        let tiny = ImageStore(directory: root.appendingPathComponent("tiny"), capacity: 1)
        _ = try await tiny.load(url("fresh"))
        let tinySize = try await tiny.size()
        checkEqual(tinySize, 0, "Cache must respect its capacity")
    }
}

private func checkEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ message: String = "") {
    #expect(lhs == rhs, Comment(rawValue: message))
}

import Foundation
import RuntimeKit
import Testing
@testable import PierCore

@Suite("サンドボックスの有効期限")
struct SandboxExpiryTests {
    final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 1_000_000)
        func now() -> Date { lock.withLock { current } }
        func advance(_ duration: Duration) { lock.withLock { current += TimeInterval(duration.components.seconds) } }
    }

    @Test("作成時に期限を決め、指定がなければ既定、上限を超えれば上限に丸める")
    func setsExpiryAtCreation() async throws {
        let clock = TestClock()
        let manager = SandboxManager(runtime: InMemoryContainerRuntime(), now: clock.now)

        let byDefault = try await manager.create()
        let short = try await manager.create(ttl: .seconds(5 * 60))
        let tooLong = try await manager.create(ttl: .seconds(7 * 24 * 3600))

        #expect(byDefault.expiresAt == clock.now() + TimeInterval(SandboxManager.defaultTTL.components.seconds))
        #expect(short.expiresAt == clock.now() + 300)
        #expect(tooLong.expiresAt == clock.now() + TimeInterval(SandboxManager.maxTTL.components.seconds))
        #expect(try await manager.list().allSatisfy { $0.expiresAt != nil })
    }

    @Test("期限切れのサンドボックスだけを消し、期限のないものやサンドボックス以外には触れない")
    func reapsOnlyExpiredSandboxes() async throws {
        let clock = TestClock()
        let runtime = InMemoryContainerRuntime()
        try await runtime.create(ContainerSpec(id: "shop-db", image: "postgres"))
        try await runtime.create(ContainerSpec(id: "sandbox-legacy", image: "alpine", labels: [SandboxLabel.sandbox: "true"]))
        let manager = SandboxManager(runtime: runtime, now: clock.now)
        let soon = try await manager.create(ttl: .seconds(60))
        let later = try await manager.create(ttl: .seconds(3600))

        clock.advance(.seconds(120))
        let reaped = try await manager.reapExpired()

        #expect(reaped == [soon.id])
        #expect(Set(try await runtime.list().map(\.id)) == ["shop-db", "sandbox-legacy", later.id])
    }

    @Test("期限は1分未満にできない")
    func clampsToMinimum() async throws {
        let clock = TestClock()
        let sandbox = try await SandboxManager(runtime: InMemoryContainerRuntime(), now: clock.now).create(ttl: .seconds(1))

        #expect(sandbox.expiresAt == clock.now() + 60)
    }
}

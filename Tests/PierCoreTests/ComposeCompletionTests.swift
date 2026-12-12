import ComposeKit
import Foundation
import RuntimeKit
import Testing
@testable import PierCore

@Suite("ComposeOrchestrator: service_completed_successfully")
struct ComposeCompletionTests {
    actor EventRecorder {
        private(set) var events: [ComposeEvent] = []
        func record(_ event: ComposeEvent) { events.append(event) }
    }

    private var migrationProject: ComposeProject {
        var app = ComposeService(image: "app", dependsOn: ["migrate"])
        app.completedDependencies = ["migrate"]
        return ComposeProject(services: ["migrate": ComposeService(image: "migrator"), "app": app])
    }

    @Test("依存先が終了コード 0 で終わるのを待ってから次を起動する")
    func startsDependentAfterSuccessfulCompletion() async throws {
        let runtime = InMemoryContainerRuntime()
        await runtime.setExitCode(0, for: "shop-migrate")
        let recorder = EventRecorder()

        try await ComposeOrchestrator(runtime: runtime).up(migrationProject, projectName: "shop") { await recorder.record($0) }

        let statuses = Dictionary(uniqueKeysWithValues: try await runtime.list().map { ($0.id, $0.status) })
        #expect(statuses == ["shop-migrate": .stopped, "shop-app": .running])
        let events = await recorder.events
        let completedIndex = try #require(events.firstIndex(of: .completed(service: "migrate")))
        let appStartedIndex = try #require(events.firstIndex(of: .started(service: "app", containerID: "shop-app")))
        #expect(events.contains(.waitingUntilCompleted(service: "migrate")))
        #expect(completedIndex < appStartedIndex)
    }

    @Test("依存先が 0 以外で終わったら up を失敗させ、依存する側は作らない")
    func failsWhenDependencyExitsWithError() async throws {
        let runtime = InMemoryContainerRuntime()
        await runtime.setExitCode(3, for: "shop-migrate")

        await #expect(throws: ComposeError.failedToComplete(service: "migrate", exitCode: 3)) {
            try await ComposeOrchestrator(runtime: runtime).up(migrationProject, projectName: "shop")
        }
        #expect(try await runtime.list().map(\.id) == ["shop-migrate"])
    }

    @Test("上限まで待っても終わらなければ up を失敗させ、依存先は動かしたままにする", .timeLimit(.minutes(1)))
    func failsWhenDependencyDoesNotFinishInTime() async throws {
        let runtime = InMemoryContainerRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime, completionTimeout: .milliseconds(50))

        await #expect(throws: ComposeError.completionTimedOut(service: "migrate")) {
            try await orchestrator.up(migrationProject, projectName: "shop")
        }
        #expect(try await runtime.list().map { "\($0.id):\($0.status)" } == ["shop-migrate:running"])
    }

    @Test("もう一度 up すると、終わっていた依存先を起動し直して待つ")
    func rerunsCompletedDependencyOnNextUp() async throws {
        let runtime = InMemoryContainerRuntime()
        await runtime.setExitCode(0, for: "shop-migrate")
        let orchestrator = ComposeOrchestrator(runtime: runtime)
        try await orchestrator.up(migrationProject, projectName: "shop")
        await runtime.setExitCode(5, for: "shop-migrate")

        await #expect(throws: ComposeError.failedToComplete(service: "migrate", exitCode: 5)) {
            try await orchestrator.up(migrationProject, projectName: "shop")
        }
    }

    @Test("up の時点で動いている依存先は、起動し直さずに終わるのを待つ")
    func waitsForRunningDependency() async throws {
        let runtime = InMemoryContainerRuntime()
        let orchestrator = ComposeOrchestrator(runtime: runtime, completionTimeout: .milliseconds(50))
        await #expect(throws: ComposeError.completionTimedOut(service: "migrate")) {
            try await orchestrator.up(migrationProject, projectName: "shop")
        }
        await runtime.setExitCode(0, for: "shop-migrate")

        try await orchestrator.up(migrationProject, projectName: "shop")

        #expect(try await runtime.list().first { $0.id == "shop-app" }?.status == .running)
    }
}

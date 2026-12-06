import ComposeKit
import Foundation
import RuntimeKit
import Testing
@testable import PierCore

@Suite("ComposeOrchestrator: healthcheck と build")
struct ComposeHealthAndBuildOrchestratorTests {
    actor RecordingBuilder: ImageBuilder {
        private(set) var builds: [(build: ComposeBuild, tag: String)] = []
        func build(_ build: ComposeBuild, tag: String) async throws {
            builds.append((build, tag))
        }
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() -> Int { lock.withLock { count += 1; return count } }
    }

    private func healthyProject(retries: Int = 3) -> ComposeProject {
        var db = ComposeService(image: "postgres")
        db.healthcheck = ComposeHealthcheck(command: ["pg_isready"], retries: retries)
        var app = ComposeService(image: "app", dependsOn: ["db"])
        app.healthyDependencies = ["db"]
        return ComposeProject(services: ["db": db, "app": app])
    }

    @Test("service_healthyの依存先が健康になるまで待ってから次を起動する")
    func waitsForHealthyDependency() async throws {
        let runtime = InMemoryContainerRuntime()
        let attempts = Counter()
        await runtime.setExecHandler { _, _ in
            let attempt = attempts.increment()
            return ExecResult(exitCode: attempt < 3 ? 1 : 0)
        }
        let orchestrator = ComposeOrchestrator(runtime: runtime, sleep: { _ in })

        try await orchestrator.up(healthyProject(), projectName: "shop")

        #expect(attempts.value == 3)
        #expect(try await runtime.list().filter { $0.status == .running }.count == 2)
    }

    @Test("リトライを使い切ったらエラーにし、依存する側は起動しない")
    func failsWhenDependencyStaysUnhealthy() async throws {
        let runtime = InMemoryContainerRuntime()
        await runtime.setExecHandler { _, _ in ExecResult(exitCode: 1) }
        let orchestrator = ComposeOrchestrator(runtime: runtime, sleep: { _ in })

        await #expect(throws: ComposeError.unhealthy(service: "db")) {
            try await orchestrator.up(healthyProject(retries: 2), projectName: "shop")
        }
        #expect(try await runtime.list().map(\.id) == ["shop-db"])
    }

    @Test("待ち全体の締め切りを過ぎたら、リトライが残っていてもエラーにする")
    func stopsAtOverallDeadline() async throws {
        let runtime = InMemoryContainerRuntime()
        await runtime.setExecHandler { _, _ in ExecResult(exitCode: 1) }
        var project = healthyProject(retries: 100)
        project.services["db"]?.healthcheck?.interval = .seconds(60)
        project.services["db"]?.healthcheck?.startPeriod = .seconds(24 * 3600)

        await #expect(throws: ComposeError.unhealthy(service: "db")) {
            try await ComposeOrchestrator(runtime: runtime, sleep: { _ in }).up(project, projectName: "shop")
        }
    }

    @Test("intervalとtimeoutが0でも待ちは必ず終わる", .timeLimit(.minutes(1)))
    func terminatesWithZeroIntervals() async throws {
        let runtime = InMemoryContainerRuntime()
        await runtime.setExecHandler { _, _ in ExecResult(exitCode: 1) }
        var project = healthyProject(retries: 100)
        project.services["db"]?.healthcheck?.interval = .zero
        project.services["db"]?.healthcheck?.timeout = .zero
        project.services["db"]?.healthcheck?.startPeriod = .seconds(3600)

        await #expect(throws: ComposeError.unhealthy(service: "db")) {
            try await ComposeOrchestrator(runtime: runtime, sleep: { _ in }).up(project, projectName: "shop")
        }
    }

    @Test("healthcheckのない依存先にservice_healthyを付けるとエラーにする")
    func rejectsHealthyConditionWithoutHealthcheck() async throws {
        var project = healthyProject()
        project.services["db"]?.healthcheck = nil

        await #expect(throws: ComposeError.missingHealthcheck(service: "db", dependent: "app")) {
            try await ComposeOrchestrator(runtime: InMemoryContainerRuntime()).up(project, projectName: "shop")
        }
    }

    @Test("buildのあるサービスは作成前にビルドし、imageがなければプロジェクト名とサービス名でタグを付ける")
    func buildsBeforeCreating() async throws {
        let runtime = InMemoryContainerRuntime()
        let builder = RecordingBuilder()
        var app = ComposeService()
        app.build = ComposeBuild(context: "/work/app", dockerfile: "Containerfile", target: "dev")
        var tagged = ComposeService(image: "me/api:dev")
        tagged.build = ComposeBuild(context: "/work/api")

        try await ComposeOrchestrator(runtime: runtime, builder: builder)
            .up(ComposeProject(services: ["app": app, "api": tagged]), projectName: "shop")

        let builds = await builder.builds.sorted { $0.tag < $1.tag }
        #expect(builds.map(\.tag) == ["me/api:dev", "shop-app:latest"])
        #expect(builds.last?.build == ComposeBuild(context: "/work/app", dockerfile: "Containerfile", target: "dev"))
        #expect(await runtime.spec(for: "shop-app")?.image == "shop-app:latest")
    }

    @Test("ビルドの手段がないとき（MCP）はbuildのあるサービスを拒否する")
    func rejectsBuildWithoutBuilder() async throws {
        var app = ComposeService()
        app.build = ComposeBuild(context: "/work/app")
        let runtime = InMemoryContainerRuntime()

        await #expect(throws: ComposeError.buildNotAllowed(service: "app")) {
            try await ComposeOrchestrator(runtime: runtime).up(ComposeProject(services: ["app": app]), projectName: "shop")
        }
        #expect(try await runtime.list().isEmpty)
    }

    @Test("既にあるコンテナは作り直さないのでビルドもしない")
    func skipsBuildForExistingContainer() async throws {
        let runtime = InMemoryContainerRuntime()
        let builder = RecordingBuilder()
        var app = ComposeService()
        app.build = ComposeBuild(context: "/work/app")
        let project = ComposeProject(services: ["app": app])
        let orchestrator = ComposeOrchestrator(runtime: runtime, builder: builder)

        try await orchestrator.up(project, projectName: "shop")
        try await orchestrator.up(project, projectName: "shop")

        #expect(await builder.builds.count == 1)
    }
}

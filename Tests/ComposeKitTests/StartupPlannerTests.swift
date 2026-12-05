import Testing
@testable import ComposeKit

@Suite("StartupPlanner")
struct StartupPlannerTests {
    private func makeProject(_ dependencies: [String: Set<String>]) -> ComposeProject {
        ComposeProject(services: dependencies.mapValues { ComposeService(image: "img", dependsOn: $0) })
    }

    @Test("依存がなければ全サービスが1段目に名前順で並ぶ")
    func placesIndependentServicesInFirstStage() throws {
        let project = makeProject(["web": [], "db": [], "cache": []])

        let stages = try StartupPlanner.plan(project)

        #expect(stages == [["cache", "db", "web"]])
    }

    @Test("直列の依存は1サービスずつの段になる")
    func ordersChainedDependencies() throws {
        let project = makeProject(["web": ["api"], "api": ["db"], "db": []])

        let stages = try StartupPlanner.plan(project)

        #expect(stages == [["db"], ["api"], ["web"]])
    }

    @Test("ひし形の依存では中間のサービスが同じ段に並ぶ")
    func groupsParallelizableServices() throws {
        let project = makeProject([
            "web": ["api", "worker"],
            "api": ["db"],
            "worker": ["db"],
            "db": [],
        ])

        let stages = try StartupPlanner.plan(project)

        #expect(stages == [["db"], ["api", "worker"], ["web"]])
    }

    @Test("存在しないサービスへの依存はエラーになる")
    func rejectsUnknownDependency() {
        let project = makeProject(["web": ["ghost"]])

        #expect(throws: StartupPlanError.unknownDependency(service: "web", dependency: "ghost")) {
            try StartupPlanner.plan(project)
        }
    }

    @Test("循環依存は関係するサービス名つきのエラーになる")
    func rejectsCyclicDependency() {
        let project = makeProject(["a": ["b"], "b": ["a"], "c": []])

        #expect(throws: StartupPlanError.cyclicDependency(services: ["a", "b"])) {
            try StartupPlanner.plan(project)
        }
    }
}

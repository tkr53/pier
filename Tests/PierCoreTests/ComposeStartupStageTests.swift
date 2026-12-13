import PierCore
import RuntimeKit
import Testing

@Suite("起動の段階分け")
struct ComposeStartupStageTests {
    private func service(_ name: String, project: String = "shop", dependsOn: [String] = []) -> ContainerSummary {
        var labels = [ComposeLabel.project: project, ComposeLabel.service: name]
        if !dependsOn.isEmpty { labels[ComposeLabel.dependsOn] = dependsOn.joined(separator: ",") }
        return ContainerSummary(id: "\(project)-\(name)", image: "nginx", status: .stopped, labels: labels)
    }

    @Test("依存されるものから順に段階を分ける")
    func startsDependenciesFirst() {
        let stages = ComposeOrchestrator.startupStages([
            service("web", dependsOn: ["api"]),
            service("api", dependsOn: ["db", "cache"]),
            service("db"),
            service("cache"),
        ])

        #expect(stages.map { Set($0.map(\.id)) } == [["shop-db", "shop-cache"], ["shop-api"], ["shop-web"]])
    }

    @Test("一緒に起動しない依存先（動いているものなど）は待たない")
    func ignoresDependenciesOutsideTheSet() {
        let stages = ComposeOrchestrator.startupStages([service("api", dependsOn: ["db"])])

        #expect(stages.map { $0.map(\.id) } == [["shop-api"]])
    }

    @Test("別プロジェクトの同じ名前のサービスは待たない。Compose でないものは最初に起動する")
    func scopesDependenciesByProject() {
        let manual = ContainerSummary(id: "manual", image: "redis", status: .stopped)
        let stages = ComposeOrchestrator.startupStages([
            service("api", project: "blog", dependsOn: ["db"]),
            service("db", project: "shop"),
            manual,
        ])

        #expect(stages.map { Set($0.map(\.id)) } == [["blog-api", "shop-db", "manual"]])
    }

    @Test("依存が循環していたら残りをまとめて起動する")
    func startsCyclesTogether() {
        let stages = ComposeOrchestrator.startupStages([
            service("a", dependsOn: ["b"]),
            service("b", dependsOn: ["a"]),
        ])

        #expect(stages.map { Set($0.map(\.id)) } == [["shop-a", "shop-b"]])
    }
}

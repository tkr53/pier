public enum StartupPlanError: Error, Equatable {
    case unknownDependency(service: String, dependency: String)
    /// 起動順を決められなかったサービス（循環に関わるもの）を名前順で持つ。
    case cyclicDependency(services: [String])
}

public enum StartupPlanner {
    /// depends_onを満たす起動順を「段」の配列で返す。同じ段のサービスは互いに依存しないため並列に起動してよい。
    /// 各段の中は名前順に並べる（Dictionaryの順序は不定なので、結果を決定的にするため）。
    public static func plan(_ project: ComposeProject) throws -> [[String]] {
        for (name, service) in project.services.sorted(by: { $0.key < $1.key }) {
            if let missing = service.dependsOn.sorted().first(where: { project.services[$0] == nil }) {
                throw StartupPlanError.unknownDependency(service: name, dependency: missing)
            }
        }

        var remaining = project.services.mapValues(\.dependsOn)
        var started: Set<String> = []
        var stages: [[String]] = []

        while !remaining.isEmpty {
            let stage = remaining
                .filter { $0.value.isSubset(of: started) }
                .keys
                .sorted()
            if stage.isEmpty {
                throw StartupPlanError.cyclicDependency(services: remaining.keys.sorted())
            }
            stages.append(stage)
            started.formUnion(stage)
            stage.forEach { remaining.removeValue(forKey: $0) }
        }
        return stages
    }
}

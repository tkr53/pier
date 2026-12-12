import ComposeKit

public enum ComposeCheckFinding: Sendable, Equatable {
    public enum Severity: Sendable, Equatable {
        /// up が失敗する。
        case error
        /// 起動はするが、動きが Docker と変わることがある。
        case warning
        /// CLI では動くが、MCP からの up では断られる。
        case note
    }

    case unreadable(reason: String)
    case invalidDependencies(StartupPlanError)
    case rejectedBeforeStartup(ComposeError)
    case ignoredKey(IgnoredComposeKey)
    case unpinnedImage(service: String, image: String)
    case buildRejectedByAgents(service: String)
    case hostPathRejectedByAgents(service: String, path: String)

    public var severity: Severity {
        switch self {
        case .unreadable, .invalidDependencies, .rejectedBeforeStartup: .error
        case .ignoredKey, .unpinnedImage: .warning
        case .buildRejectedByAgents, .hostPathRejectedByAgents: .note
        }
    }
}

extension ComposeOrchestrator {
    /// ファイルだけで分かることに限る。ポートの空きなどは調べた時と起動する時で変わるので見ない。
    public static func check(_ yaml: String, projectName: String, environment: [String: String] = [:]) -> [ComposeCheckFinding] {
        let ignoredKeys: [IgnoredComposeKey]
        do {
            ignoredKeys = try ComposeParser.ignoredKeys(in: yaml)
        } catch {
            return [.unreadable(reason: String(describing: error))]
        }
        let project: ComposeProject
        do {
            project = try ComposeParser.parse(yaml, environment: environment)
        } catch {
            return [.unreadable(reason: String(describing: error))] + ignoredKeys.map(ComposeCheckFinding.ignoredKey)
        }
        return startupErrors(in: project, projectName: projectName)
            + ignoredKeys.map(ComposeCheckFinding.ignoredKey)
            + project.services.sorted(by: { $0.key < $1.key }).flatMap(serviceFindings)
    }

    private static func startupErrors(in project: ComposeProject, projectName: String) -> [ComposeCheckFinding] {
        do {
            try validateBeforeStartup(project, projectName: projectName, allowsBuild: true)
            _ = try StartupPlanner.plan(project)
            return []
        } catch let error as ComposeError {
            return [.rejectedBeforeStartup(error)]
        } catch let error as StartupPlanError {
            return [.invalidDependencies(error)]
        } catch {
            return [.unreadable(reason: String(describing: error))]
        }
    }

    private static func serviceFindings(name: String, service: ComposeService) -> [ComposeCheckFinding] {
        var findings: [ComposeCheckFinding] = []
        if let image = service.image, !isPinned(image) {
            findings.append(.unpinnedImage(service: name, image: image))
        }
        if service.build != nil {
            findings.append(.buildRejectedByAgents(service: name))
        }
        for volume in service.volumes {
            if case .hostPath(let path) = volume.source {
                findings.append(.hostPathRejectedByAgents(service: name, path: path))
            }
        }
        return findings
    }

    /// `localhost:5000/app` の ":" はレジストリのポートなので、タグは最後の "/" より後ろだけで見る。
    static func isPinned(_ image: String) -> Bool {
        if image.contains("@") { return true }
        let lastComponent = image.split(separator: "/").last ?? Substring(image)
        guard let colon = lastComponent.lastIndex(of: ":") else { return false }
        return lastComponent[lastComponent.index(after: colon)...] != "latest"
    }
}

import Foundation

struct ProviderPaths: Sendable {
    let home: URL
    let codexRoot: URL
    let codexSkillsRoot: URL
    let claudeRoot: URL
    let claudeConfiguration: URL
    let codexSharedSkillRoots: [URL]
    let claudeSharedSkillRoots: [URL]
    init(home: URL, codexRoot: URL? = nil, codexSkillsRoot: URL? = nil, claudeRoot: URL? = nil, claudeConfiguration: URL? = nil, codexSharedSkillRoots: [URL] = [], claudeSharedSkillRoots: [URL] = []) {
        self.home = home
        self.codexRoot = codexRoot ?? home.appendingPathComponent(".codex", isDirectory: true)
        self.codexSkillsRoot = codexSkillsRoot ?? home.appendingPathComponent(".agents/skills", isDirectory: true)
        self.claudeRoot = claudeRoot ?? home.appendingPathComponent(".claude", isDirectory: true)
        self.claudeConfiguration = claudeConfiguration ?? home.appendingPathComponent(".claude.json")
        self.codexSharedSkillRoots = codexSharedSkillRoots; self.claudeSharedSkillRoots = claudeSharedSkillRoots
    }
    func instructionFile(for provider: ProviderID) -> URL {
        switch provider {
        case .codex: codexRoot.appendingPathComponent("AGENTS.md")
        case .claude: claudeRoot.appendingPathComponent("CLAUDE.md")
        }
    }
    func instructionFiles(for provider: ProviderID) -> [URL] {
        provider == .codex ? [instructionFile(for: provider), codexRoot.appendingPathComponent("AGENTS.override.md")] : [instructionFile(for: provider)]
    }
    func skillsRoot(for provider: ProviderID) -> URL {
        provider == .codex ? codexSkillsRoot : claudeRoot.appendingPathComponent("skills", isDirectory: true)
    }
    func sharedSkillRoots(for provider: ProviderID) -> [URL] {
        provider == .codex ? codexSharedSkillRoots : claudeSharedSkillRoots
    }
    func skillRoots(for provider: ProviderID) -> [URL] {
        let primary = skillsRoot(for: provider)
        let legacy = codexRoot.appendingPathComponent("skills", isDirectory: true)
        return provider == .codex && primary.standardizedFileURL != legacy.standardizedFileURL ? [primary, legacy] : [primary]
    }
    var reservedSkillTargets: [URL] {
        [instructionFile(for: .codex), codexRoot.appendingPathComponent("AGENTS.override.md"), codexRoot.appendingPathComponent("config.toml"), instructionFile(for: .claude), claudeConfiguration]
    }
    var fileRoots: [ScanRoot] {
        ProviderID.allCases.flatMap { provider in
            instructionFiles(for: provider).map { ScanRoot(url: $0, provider: provider, kind: .instructions, relativePrefix: "\(provider.rawValue)/instructions") }
                + skillRoots(for: provider).map { root in
                    let peers = skillRoots(for: provider).filter { $0 != root && FileManager.default.fileExists(atPath: $0.path) }
                    return ScanRoot(url: root, provider: provider, kind: .skill, relativePrefix: "\(provider.rawValue)/skills", additionalAllowedRoots: peers + sharedSkillRoots(for: provider), reservedTargets: reservedSkillTargets)
                }
        }
    }
}
struct ScanRoot: Sendable {
    let url: URL
    let provider: ProviderID
    let kind: ItemKind
    let relativePrefix: String
    var additionalAllowedRoots: [URL] = []
    var reservedTargets: [URL] = []
}

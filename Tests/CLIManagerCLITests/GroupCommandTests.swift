@testable import CLIManagerCLI
import CLIManagerCore
import Foundation
import Testing

@Suite("Group commands")
struct GroupCommandTests {
    private let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))

    @discardableResult
    private func register(_ name: String, _ command: String, _ options: String...) throws -> ProjectImportResult {
        let flags = ["--path", paths.root.deletingLastPathComponent().path, "--name", name, "--command", command]
        return try importProject(args: parseImportArguments((flags + options)[...]), paths: paths)
    }

    @discardableResult
    private func group(_ args: String...) throws -> GroupResult {
        try runGroupCommand(args[...], paths: paths)
    }

    @Test("Registration previews network and group together without writing, then preserves duplicate records")
    func registration() throws {
        let url = "http://127.0.0.1:4100/console/"
        let preview = try register("Web", "serve", "--port", "4100", "--port", "4200",
                                   "--url", url, "--group", "Team", "--dry-run")
        #expect(preview.group == "Team")
        #expect(preview.project.network?.ports == [4100, 4200])
        #expect(preview.project.network?.webURL == url)
        #expect(!FileManager.default.fileExists(atPath: paths.root.path))
        let saved = try register("Web", "serve", "--port", "4100", "--port", "4200", "--url", url, "--group", "Team")
        #expect(saved.project.network == preview.project.network)
        let duplicate = try register("Renamed", "serve", "--group", "Other")
        #expect(duplicate.action == .unchanged)
        #expect(duplicate.project == saved.project)
        let second = try register("Other", "worker", "--group", "team")
        #expect(second.group == "Team")
        #expect(try group("list").groups.map(\.name) == ["Team"])
        #expect(try group("list").projects.map(\.group) == ["Team", "Team"])
    }

    @Test("Create and move a batch, rename, ungroup and remove without changing the projects file")
    func batch() throws {
        let web = try register("UI", "web").project
        let api = try register("API", "api").project
        let data = try Data(contentsOf: paths.projectsFile)
        let preview = try group("create", "开发", web.id.uuidString, "API", "--dry-run")
        #expect(preview.action == "preview")
        #expect(preview.groups.first?.projectIDs == [web.id, api.id])
        #expect(!FileManager.default.fileExists(atPath: paths.groupsFile.path))
        try group("create", "开发", web.id.uuidString, "API")
        try group("create", "Services")
        try group("move", "Services", "UI", "API")
        try group("rename", "Services", "Local tools")
        #expect(try group("list").projects.map(\.group) == ["Local tools", "Local tools"])
        try group("ungroup", "API")
        #expect(try group("list").projects.map(\.group) == ["Local tools", nil])
        try group("remove", "Local tools")
        let final = try group("list")
        #expect(final.groups.map(\.name) == ["开发"])
        #expect(final.projects.allSatisfy { $0.group == nil })
        #expect(try Data(contentsOf: paths.projectsFile) == data)
    }

    @Test("Missing and ambiguous selectors leave the entire batch untouched")
    func rejectsPartialMoves() throws {
        try register("Web", "web", "--group", "Tools")
        try register("API", "server")
        let second = try register("API", "other").project
        let original = try Data(contentsOf: paths.groupsFile)
        #expect(throws: CLIError.self) { try group("ungroup", "Web", "API") }
        #expect(throws: CLIError.self) { try group("create", "New", "Web", "Missing") }
        #expect(throws: CLIError.self) { try group("move", "Unknown", "Web") }
        #expect(try Data(contentsOf: paths.groupsFile) == original)
        try group("move", "Tools", second.id.uuidString)
        #expect(try group("list").projects.map(\.group) == ["Tools", nil, "Tools"])
    }
}

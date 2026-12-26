import CLIManagerCore
import Foundation
import Testing
@testable import CLIManagerApp

@Suite("Project groups")
struct ProjectGroupsTests {
    let api = Project(name: "API", path: "/repos/dashboard", startCommand: "npm run server")
    let jobs = Project(name: "Jobs", path: "/repos/dashboard", startCommand: "npm run worker")
    let web = Project(name: "Web", path: "/repos/client", startCommand: "npm run dev")

    @Test("Group membership survives reopening and is independent of paths and later imports")
    func persistence() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("groups.json")
        var groups = try ProjectGroups.load(from: url)
        #expect(groups.groups.isEmpty)
        let group = try groups.create(name: "  Dashboard  ")
        groups.move(web.id, to: group)
        groups.move(api.id, to: group)
        try groups.save(to: url)
        let saved = try ProjectGroups.load(from: url)
        #expect(saved == groups)
        let sections = saved.sections(for: [api, jobs, web], search: "")
        #expect(sections.map(\.name) == ["Dashboard", "Ungrouped"])
        #expect(sections.map(\.projects) == [[api, web], [jobs]])
    }

    @Test("Moves are exclusive, empty groups persist, and deleting a group keeps its projects")
    func membership() throws {
        var groups = ProjectGroups()
        let first = try groups.create(name: "First")
        let second = try groups.create(name: "Second")
        groups.move(api.id, to: first)
        groups.move(api.id, to: second)
        #expect(groups.groupID(for: api.id) == second)
        #expect(groups.sections(for: [api], search: "").map(\.projects) == [[], [api]])
        groups.move(api.id, to: nil)
        #expect(groups.groupID(for: api.id) == nil)
        groups.move(jobs.id, to: second)
        groups.remove(second)
        let sections = groups.sections(for: [api, jobs], search: "")
        #expect(sections.map(\.id) == [first, nil])
        #expect(sections.last?.projects == [api, jobs])
    }

    @Test("Names are trimmed, unique and distinct from Ungrouped")
    func names() throws {
        var groups = ProjectGroups()
        #expect(throws: (any Error).self) { try groups.create(name: "  \n") }
        #expect(throws: (any Error).self) { try groups.create(name: "ungrouped") }
        let first = try groups.create(name: "Services")
        let second = try groups.create(name: "Testing")
        #expect(throws: (any Error).self) { try groups.create(name: " services ") }
        #expect(throws: (any Error).self) { try groups.rename(second, to: "SERVICES") }
        try groups.rename(first, to: " services\n")
        #expect(groups.groups.map(\.name) == ["services", "Testing"])
    }

    @Test("An empty Ungrouped section remains a drop target without cluttering search results")
    func ungroupedDropTarget() throws {
        var groups = ProjectGroups()
        let target = try groups.create(name: "Services")
        groups.move(api.id, to: target)
        let sections = groups.sections(for: [api], search: "", includeUngroupedTarget: true)
        #expect(sections.map(\.id) == [target, nil])
        #expect(sections.last?.projects.isEmpty == true)
        #expect(groups.sections(for: [api], search: "API", includeUngroupedTarget: true).map(\.id) == [target])
        #expect(ProjectGroups().sections(for: [], search: "", includeUngroupedTarget: true).isEmpty)
    }

    @Test("Search finds project names, paths, commands and entire groups")
    func search() throws {
        var groups = ProjectGroups()
        let group = try groups.create(name: "产品团队")
        try groups.create(name: "Empty")
        groups.move(api.id, to: group)
        groups.move(web.id, to: group)
        func matches(_ text: String) -> [[Project]] {
            groups.sections(for: [api, jobs, web], search: text).map(\.projects)
        }
        #expect(matches("aPi") == [[api]])
        #expect(matches("/REPOS/DASH") == [[api], [jobs]])
        #expect(matches("  run WORKER ") == [[jobs]])
        #expect(matches("团队") == [[api, web]])
        #expect(matches("missing").isEmpty)
        #expect(matches("Empty").isEmpty)
    }
}

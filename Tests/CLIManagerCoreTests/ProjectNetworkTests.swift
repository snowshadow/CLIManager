import CLIManagerCore
import Foundation
import Testing

@Suite("Project ports and web page")
struct ProjectNetworkTests {
    @Test("Optional fields, local URLs and multiple registered ports")
    func configuration() throws {
        #expect(try ProjectNetwork.parse(ports: " ", webURL: "") == nil)
        let onlyPorts = try #require(try ProjectNetwork.parse(ports: "65535, 1, 1", webURL: ""))
        #expect(onlyPorts.registeredPorts == [1, 65535])
        #expect(onlyPorts.browserURL == nil)

        let page = try #require(try ProjectNetwork.parse(ports: "", webURL: " http://127.0.0.1:8766/ "))
        #expect(page.registeredPorts == [8766])
        #expect(page.browserURL?.absoluteString == "http://127.0.0.1:8766/")
        #expect(try ProjectNetwork.parse(ports: "", webURL: "https://[::1]/")?.localWebPort == 443)
        #expect(try ProjectNetwork.parse(ports: "", webURL: "http://LOCALHOST/")?.localWebPort == 80)
        #expect(try ProjectNetwork.parse(ports: "", webURL: "https://example.org/")?.registeredPorts == [])
    }

    @Test("Invalid ports are never silently dropped", arguments: ["0", "65536", "1234,", "1, ,2", "1.5", "-1", "1:3"])
    func rejectsPorts(_ input: String) {
        #expect(throws: (any Error).self) { try ProjectNetwork.parse(ports: input, webURL: "") }
    }

    @Test("Only valid web destinations can be opened", arguments: [
        "file:///tmp", "javascript:alert(1)", "ssh://localhost", "localhost:8080", "http://",
        "http://localhost:0/", "https://host:65536/", "https://bad host", "http://user@host/"
    ])
    func rejectsURL(_ input: String) throws {
        #expect(throws: (any Error).self) { try ProjectNetwork.parse(ports: "", webURL: input) }
        let data = try JSONSerialization.data(withJSONObject: ["ports": [], "webURL": input])
        #expect(try JSONDecoder().decode(ProjectNetwork.self, from: data).browserURL == nil)
    }

    @Test("Legacy projects survive adding, editing and clearing network metadata")
    func roundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = AppPaths(root: directory).projectsFile
        let service = ProjectService(repository: JSONProjectRepository(fileURL: file))
        let legacy = try service.addProject(name: "Old", path: directory.path, startCommand: "echo hi")
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("network"))
        let config = try ProjectNetwork.parse(ports: "8766", webURL: "http://127.0.0.1:8766/")
        var web = try service.addProject(name: "Web", path: directory.path, startCommand: "serve", network: config)
        #expect(try service.loadProjects() == [legacy, web])
        web.network = nil
        try service.updateProject(web)
        let saved = try service.loadProjects()
        #expect(saved[0] == legacy)
        #expect(saved[1].network == nil)
        #expect(saved[1].id == web.id)
    }
}

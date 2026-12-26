import CLIManagerCore
import Foundation

let groupUsage = """
  CLIManagerCLI group list
  CLIManagerCLI group create NAME [PROJECT ...]
  CLIManagerCLI group move NAME PROJECT [PROJECT ...]
  CLIManagerCLI group ungroup PROJECT [PROJECT ...]
  CLIManagerCLI group rename NAME NEW_NAME
  CLIManagerCLI group remove NAME

PROJECT is a project UUID or a unique project name. Add --dry-run to preview any change.
"""

struct GroupResult: Encodable {
    let action: String
    let groups: [ProjectGroup]
    let projects: [Entry]

    struct Entry: Encodable {
        let id: UUID
        let name: String
        let path: String
        let ports: [Int]
        let group: String?
    }
}

extension ProjectGroups {
    func named(_ name: String) -> ProjectGroup? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return groups.first { $0.name.localizedCaseInsensitiveCompare(key) == .orderedSame }
    }
}

func runGroupCommand(_ arguments: ArraySlice<String>, paths: AppPaths = AppPaths()) throws -> GroupResult {
    if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
        print(groupUsage)
        exit(0)
    }
    let dryRun = arguments.contains("--dry-run")
    let words = arguments.filter { $0 != "--dry-run" }
    if let unknown = words.first(where: { $0.hasPrefix("--") }) {
        throw CLIError.unsupportedArgument(unknown)
    }
    guard let operation = words.first else { throw CLIError.message(groupUsage) }
    let values = Array(words.dropFirst())

    func execute() throws -> GroupResult {
        let projects = try JSONProjectRepository(fileURL: paths.projectsFile).loadProjects()
        let original = try ProjectGroups.load(from: paths.groupsFile)
        var updated = original

        func existingGroup(_ name: String) throws -> UUID {
            guard let group = original.named(name) else { throw CLIError.message("Group not found: \(name)") }
            return group.id
        }

        func move(_ selectors: ArraySlice<String>, to group: UUID?) throws {
            // Resolve the entire selection before saving any changes.
            let ids = try selectors.map { selector -> UUID in
                if let id = UUID(uuidString: selector), projects.contains(where: { $0.id == id }) { return id }
                let matches = projects.filter { $0.name.localizedCaseInsensitiveCompare(selector) == .orderedSame }
                guard let project = matches.first else { throw CLIError.message("Project not found: \(selector)") }
                guard matches.count == 1 else {
                    throw CLIError.message("Multiple projects named \(selector). Use a project ID from group list.")
                }
                return project.id
            }
            for id in ids { updated.move(id, to: group) }
        }

        switch operation {
        case "list" where values.isEmpty:
            break
        case "create" where !values.isEmpty:
            let id = try updated.create(name: values[0])
            try move(values.dropFirst(), to: id)
        case "move" where values.count >= 2:
            try move(values.dropFirst(), to: existingGroup(values[0]))
        case "ungroup" where !values.isEmpty:
            try move(values[...], to: nil)
        case "rename" where values.count == 2:
            try updated.rename(existingGroup(values[0]), to: values[1])
        case "remove" where values.count == 1:
            updated.remove(try existingGroup(values[0]))
        default:
            throw CLIError.message(groupUsage)
        }

        if updated != original && !dryRun { try updated.save(to: paths.groupsFile) }
        let action: String
        if operation == "list" { action = "list" }
        else if dryRun { action = "preview" }
        else { action = updated == original ? "unchanged" : "updated" }
        return GroupResult(action: action, groups: updated.groups, projects: projects.map { project in
            let group = updated.groups.first { $0.projectIDs.contains(project.id) }
            return GroupResult.Entry(id: project.id, name: project.name, path: project.path,
                                     ports: project.network?.registeredPorts ?? [], group: group?.name)
        })
    }

    return try dryRun || operation == "list" ? execute() : paths.withWriteLock(execute)
}

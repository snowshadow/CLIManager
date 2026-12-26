import CLIManagerCore
import Foundation

struct ProjectSection: Identifiable {
    let id: UUID?
    let name: String
    let projects: [Project]
}

extension ProjectGroups {
    func sections(for projects: [Project], search: String, states: [UUID: RuntimeState] = [:],
                  includeUngroupedTarget: Bool = false) -> [ProjectSection] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        var membership: [UUID: UUID] = [:]
        for group in groups {
            for id in group.projectIDs { membership[id] = group.id }
        }
        let buckets = Dictionary(grouping: projects) { membership[$0.id] }
        func section(id: UUID?, name: String) -> ProjectSection? {
            var matches = buckets[id] ?? []
            if !query.isEmpty && !name.localizedStandardContains(query) {
                matches = matches.filter { project in
                    let ports = (project.network?.registeredPorts ?? []) + (states[project.id]?.listeningPorts ?? [])
                    return project.name.localizedStandardContains(query) || project.path.localizedStandardContains(query)
                        || project.startCommand.localizedStandardContains(query)
                        || ports.contains { String($0).contains(query) }
                }
            }
            let keepEmpty = query.isEmpty && (id != nil || (includeUngroupedTarget && !projects.isEmpty))
            guard !matches.isEmpty || keepEmpty else { return nil }
            return ProjectSection(id: id, name: name, projects: matches)
        }
        var result = groups.compactMap { section(id: $0.id, name: $0.name) }
        if let others = section(id: nil, name: Self.ungrouped) { result.append(others) }
        return result
    }
}

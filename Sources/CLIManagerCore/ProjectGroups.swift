import Foundation

package struct ProjectGroup: Identifiable, Codable, Equatable {
    package let id: UUID
    package var name: String
    package var projectIDs: Set<UUID>
}

package struct ProjectGroups: Equatable, Codable {
    package static let ungrouped = String(localized: "Ungrouped")
    package private(set) var groups: [ProjectGroup] = []

    package init() {}

    package static func load(from url: URL) throws -> ProjectGroups {
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return Self()
        }
    }

    package func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    @discardableResult
    package mutating func create(name: String) throws -> UUID {
        let group = ProjectGroup(id: UUID(), name: try validatedName(name), projectIDs: [])
        groups.append(group)
        return group.id
    }

    package mutating func rename(_ id: UUID, to name: String) throws {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].name = try validatedName(name, excluding: id)
    }

    package mutating func remove(_ id: UUID) {
        groups.removeAll { $0.id == id }
    }

    package mutating func move(_ projectID: UUID, to groupID: UUID?) {
        guard groupID == nil || groups.contains(where: { $0.id == groupID }) else { return }
        for index in groups.indices {
            if groups[index].id == groupID {
                groups[index].projectIDs.insert(projectID)
            } else {
                groups[index].projectIDs.remove(projectID)
            }
        }
    }

    package func groupID(for projectID: UUID) -> UUID? {
        groups.first { $0.projectIDs.contains(projectID) }?.id
    }

    private func validatedName(_ raw: String, excluding id: UUID? = nil) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw NameError.empty }
        if name.localizedCaseInsensitiveCompare(Self.ungrouped) == .orderedSame ||
            groups.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            throw NameError.duplicate
        }
        return name
    }

    private enum NameError: LocalizedError {
        case empty, duplicate

        var errorDescription: String? {
            switch self {
            case .empty: String(localized: "Enter a group name.")
            case .duplicate: String(localized: "This group name is already in use.")
            }
        }
    }
}

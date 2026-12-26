import CLIManagerCore
import Foundation

struct CLIArguments {
    let path: String
    let name: String?
    let command: String?
    let network: ProjectNetwork?
    let group: String?
    let dryRun: Bool
}

struct CLIInstallArguments {
    let target: String?
}

enum CLIError: LocalizedError {
    case missingSubcommand
    case unsupportedSubcommand(String)
    case missingValue(String)
    case missingPath
    case unsupportedArgument(String)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message):
            return message
        case .missingSubcommand:
            return "Missing subcommand."
        case .unsupportedSubcommand(let command):
            return "Unsupported subcommand: \(command)"
        case .missingValue(let flag):
            return "Missing value for \(flag)."
        case .missingPath:
            return "--path is required."
        case .unsupportedArgument(let arg):
            return "Unsupported argument: \(arg)"
        }
    }
}

func usage() -> String {
    """
    Usage:
      CLIManagerCLI import --path /absolute/project/path [--name "Project"] [--command "swift run"]
                           [--port 8766]... [--url http://127.0.0.1:8766/] [--group NAME] [--dry-run]
      CLIManagerCLI install-cli [--target /opt/homebrew/bin/climanager]
    \(groupUsage)

    Subcommands:
      import       Register a local CLI project in CLIManager
      group        List or edit groups and move multiple projects
      install-cli  Install the `climanager` shell command as a symlink
    """
}

func parseImportArguments(_ args: ArraySlice<String>) throws -> CLIArguments {
    var path: String?
    var name: String?
    var command: String?
    var ports: [String] = []
    var webURL = ""
    var group: String?
    var dryRun = false

    var arguments = args.makeIterator()
    func readValue(_ flag: String) throws -> String {
        guard let value = arguments.next(), !value.hasPrefix("--") else {
            throw CLIError.missingValue(flag)
        }
        if flag != "--name", flag != "--command", value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw CLIError.missingValue(flag)
        }
        return value
    }
    while let arg = arguments.next() {
        switch arg {
        case "--path": path = try readValue(arg)
        case "--name": name = try readValue(arg)
        case "--command": command = try readValue(arg)
        case "--port": ports.append(try readValue(arg))
        case "--url": webURL = try readValue(arg)
        case "--group": group = try readValue(arg)
        case "--dry-run": dryRun = true
        case "--help", "-h":
            print(usage())
            exit(0)
        default:
            throw CLIError.unsupportedArgument(arg)
        }
    }

    guard let path else { throw CLIError.missingPath }
    let network = try ProjectNetwork.parse(ports: ports.joined(separator: ","), webURL: webURL)
    return CLIArguments(path: path, name: name, command: command, network: network, group: group, dryRun: dryRun)
}

func parseInstallArguments(_ args: ArraySlice<String>) throws -> CLIInstallArguments {
    var target: String?

    var index = args.startIndex
    while index < args.endIndex {
        let arg = args[index]
        switch arg {
        case "--target":
            index = args.index(after: index)
            guard index < args.endIndex else { throw CLIError.missingValue("--target") }
            target = args[index]
        case "--help", "-h":
            print(usage())
            exit(0)
        default:
            throw CLIError.unsupportedArgument(arg)
        }
        index = args.index(after: index)
    }

    return CLIInstallArguments(target: target)
}

func expandPath(_ path: String) -> String {
    NSString(string: path).expandingTildeInPath
}

func normalizedDirectoryURL(_ path: String) -> URL {
    URL(fileURLWithPath: expandPath(path), isDirectory: true).standardizedFileURL
}

func encodeResult(_ result: some Encodable) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(result)
    if let output = String(data: data, encoding: .utf8) {
        print(output)
    }
}

func importProject(args: CLIArguments, paths: AppPaths = AppPaths()) throws -> ProjectImportResult {
    let projectURL = normalizedDirectoryURL(args.path)
    let normalizedPath = projectURL.path
    let projectName = args.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        ? args.name!.trimmingCharacters(in: .whitespacesAndNewlines)
        : projectURL.lastPathComponent

    let command = try {
        if let explicit = args.command?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        return try ProjectCommandInferrer().inferStartCommand(projectDirectory: projectURL)
    }()

    func register() throws -> ProjectImportResult {
        let repository = JSONProjectRepository(fileURL: paths.projectsFile)
        let file = paths.projectsFile.path
        let existing = try repository.loadProjects()
        if let duplicate = existing.first(where: { $0.path == normalizedPath && $0.startCommand == command }) {
            return ProjectImportResult(action: .unchanged, project: duplicate, projectsFile: file)
        }

        try ProjectValidator().validate(name: projectName, path: normalizedPath, startCommand: command, in: existing)
        let project = Project(name: projectName, path: normalizedPath, startCommand: command, network: args.network)
        var groups: ProjectGroups?
        var groupName: String?
        if let name = args.group {
            var updated = try ProjectGroups.load(from: paths.groupsFile)
            let id = try updated.named(name)?.id ?? updated.create(name: name)
            updated.move(project.id, to: id)
            groupName = updated.named(name)?.name
            groups = updated
        }
        if !args.dryRun {
            try repository.saveProjects(existing + [project])
            do {
                try groups?.save(to: paths.groupsFile)
            } catch {
                throw CLIError.message("Project \(project.id) registered. Group assignment failed: \(error.localizedDescription)")
            }
        }
        return ProjectImportResult(action: args.dryRun ? .preview : .created, project: project,
                                   projectsFile: file, group: groupName)
    }

    return try args.dryRun ? register() : paths.withWriteLock(register)
}

func installCLI(args: CLIInstallArguments) throws {
    let executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    let targetURL = args.target.map { URL(fileURLWithPath: expandPath($0)) } ?? CLIInstaller.defaultInstallURL()
    let result = try CLIInstaller().installCLI(linkURL: targetURL, targetExecutableURL: executableURL)
    try encodeResult(result)
}

func main() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let subcommand = args.first else {
        throw CLIError.missingSubcommand
    }

    switch subcommand {
    case "import":
        try encodeResult(importProject(args: parseImportArguments(args.dropFirst())))
    case "group":
        try encodeResult(runGroupCommand(args.dropFirst()))
    case "install-cli":
        try installCLI(args: try parseInstallArguments(args.dropFirst()))
    case "--help", "-h":
        print(usage())
    default:
        throw CLIError.unsupportedSubcommand(subcommand)
    }
}

do {
    try main()
} catch {
    fputs(error.localizedDescription + "\n", stderr)
    exit(1)
}

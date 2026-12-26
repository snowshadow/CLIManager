import Darwin
import Foundation

/// Identify the directory itself, including paths reached through a symlink.
private struct DirectoryID: Hashable {
    let device: dev_t
    let inode: ino_t

    init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }

    init?(pid: pid_t) {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let directory = info.pvi_cdir.vip_vi.vi_stat
        device = dev_t(bitPattern: directory.vst_dev)
        inode = directory.vst_ino
    }
}

struct ExternalProcess {
    let pid: pid_t
    let startedAt: Date

    static func find(for projects: [Project], excluding reserved: Set<pid_t>) -> [UUID: ExternalProcess] {
        var byDirectory: [DirectoryID: [Project]] = [:]
        for project in projects {
            guard let directory = DirectoryID(path: project.path) else { continue }
            byDirectory[directory, default: []].append(project)
        }
        guard !byDirectory.isEmpty else { return [:] }

        // Walk the user's processes once. Only inspect arguments in registered directories.
        var buffer = [UInt8](repeating: 0, count: Int(ARG_MAX))
        var candidates: [UUID: [ExternalProcess]] = [:]
        var ambiguousPIDs: Set<pid_t> = []
        for pid in userPIDs() where pid > 1 && pid != getpid() && !reserved.contains(pid) {
            guard let directory = DirectoryID(pid: pid), let possible = byDirectory[directory],
                  let startedAt = startTime(pid: pid),
                  let argv = arguments(pid: pid, buffer: &buffer) else { continue }

            let matches = possible.filter { matchesCommand($0.startCommand, arguments: argv) }
            if matches.count > 1 { ambiguousPIDs.insert(pid) }
            for project in matches {
                candidates[project.id, default: []].append(ExternalProcess(pid: pid, startedAt: startedAt))
            }
        }

        // Never choose arbitrarily between processes or give two projects control of one PID.
        return candidates.compactMapValues { matches in
            guard matches.count == 1, let match = matches.first, !ambiguousPIDs.contains(match.pid) else { return nil }
            return match
        }
    }

    static func startTime(pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }

    static func matchesCommand(_ command: String, arguments: [String]) -> Bool {
        let words = command.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let executable = words.first, let first = arguments.first else { return false }

        // npm rewrites the process title to the whole command, padding the other arguments with NULs.
        if executable == "npm", first.hasPrefix("npm "), arguments.dropFirst().allSatisfy(\.isEmpty) {
            return first == words.joined(separator: " ")
        }

        let name = (first as NSString).lastPathComponent
        if name == "node", arguments.count >= 2 {
            let script = (arguments[1] as NSString).lastPathComponent
            if (executable == "npm" && ["npm", "npm-cli.js"].contains(script)) ||
                (executable == "pnpm" && ["pnpm", "pnpm.cjs"].contains(script)) {
                return arguments.dropFirst(2).elementsEqual(words.dropFirst())
            }
        }
        return (executable.contains("/") ? first : name) == executable &&
            arguments.dropFirst().elementsEqual(words.dropFirst())
    }

    private static func userPIDs() -> ArraySlice<pid_t> {
        let type = UInt32(PROC_UID_ONLY)
        let stride = MemoryLayout<pid_t>.stride
        let bytes = proc_listpids(type, getuid(), nil, 0)
        guard bytes > 0 else { return [] }
        var ids = [pid_t](repeating: 0, count: Int(bytes) / stride + 64)
        let length = proc_listpids(type, getuid(), &ids, Int32(ids.count * stride))
        guard length > 0 else { return [] }
        return ids.prefix(Int(length) / stride)
    }

    private static func arguments(pid: pid_t, buffer: inout [UInt8]) -> [String]? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = buffer.count
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }

        // KERN_PROCARGS2 gives argc, the executable path, padding, then NUL-separated argv.
        // Preserve empty arguments and stop at argc, before the environment.
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 0, argc <= size else { return nil }
        var bytes = buffer[MemoryLayout<Int32>.size..<size].drop { $0 != 0 }.drop { $0 == 0 }
        var result: [String] = []
        for _ in 0..<argc {
            guard let end = bytes.firstIndex(of: 0),
                  let argument = String(bytes: bytes[..<end], encoding: .utf8) else { return nil }
            result.append(argument)
            bytes = bytes[(end + 1)...]
        }
        return result
    }
}

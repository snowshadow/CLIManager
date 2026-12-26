import Darwin

enum ListeningPorts {
    /// A launcher (e.g. npm) may delegate the actual listener to a descendant.
    static func scan(rootPID: Int32) -> [Int] {
        guard rootPID > 1 else { return [] }
        var pending = [rootPID]
        var visited = Set<pid_t>()
        var ports = Set<Int>()
        // proc_listchildpids returns a PID count, but takes the buffer length in bytes.
        let capacity = proc_listchildpids(rootPID, nil, 0)
        var children = [pid_t](repeating: 0, count: max(32, Int(capacity)))
        while let pid = pending.popLast() {
            guard pid > 1, visited.insert(pid).inserted, let listeners = listeners(of: pid) else { continue }
            ports.formUnion(listeners)
            let count = children.withUnsafeMutableBytes {
                proc_listchildpids(pid, $0.baseAddress, Int32($0.count))
            }
            if count > 0 { pending.append(contentsOf: children.prefix(Int(count))) }
        }
        return ports.sorted()
    }

    private static func listeners(of pid: pid_t) -> [Int]? {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return nil }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride)
        let length = fds.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard length > 0 else { return [] }
        return fds.prefix(Int(length) / stride).compactMap { fd in
            guard fd.proc_fdtype == PROX_FDTYPE_SOCKET else { return nil }
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == SOCKINFO_TCP else { return nil }
            let tcp = info.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN,
                  let port = UInt16(exactly: tcp.tcpsi_ini.insi_lport), port != 0 else { return nil }
            return Int(UInt16(bigEndian: port))
        }
    }
}

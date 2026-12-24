import Foundation
import ProcessRunner
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The processes this one started and has not reaped, for an exit that leaves no time to end them in order.
enum ChildProcesses {
    /// Kills every live child with its process group. adb, simctl and extensions lead groups of their own,
    /// so nothing else ends them when amoo exits. A child in a session of its own was started to outlive
    /// amoo and is left alone.
    ///
    /// Safe to call while other threads still start processes: it looks again for a child that a racing
    /// thread started, a few times at most.
    static func killAll() {
        var killed: Set<pid_t> = []
        for _ in 0 ..< 3 {
            let live = pids().filter { !killed.contains($0) && getsid($0) != $0 }
            guard !live.isEmpty else { return }
            for pid in live {
                // Only a group the child leads: its group may otherwise be amoo's own.
                _ = kill(getpgid(pid) == pid ? -pid : pid, SIGKILL)
                killed.insert(pid)
            }
        }
    }

    /// The direct children of this process.
    static func pids() -> [pid_t] {
        #if canImport(Darwin)
        var children = [pid_t](repeating: 0, count: 4096)
        let count = proc_listchildpids(getpid(), &children, Int32(children.count * MemoryLayout<pid_t>.stride))
        return children.prefix(Int(max(0, count))).filter { $0 > 0 }
        #else
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []
        return entries.compactMap(pid_t.init).filter { ProcessAncestry.parentPID(of: $0) == getpid() }
        #endif
    }
}

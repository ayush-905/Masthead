import Darwin
import Foundation

/// Facts about running processes, read with sysctl (no special permission needed).
public enum ProcessLookup {
    private static func info(_ pid: pid_t) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        return info
    }

    public static func parentPid(of pid: pid_t) -> pid_t? {
        guard let info = info(pid) else { return nil }
        let parent = info.kp_eproc.e_ppid
        return parent > 0 ? parent : nil
    }

    /// The short process name, e.g. "zsh" or "node".
    public static func name(of pid: pid_t) -> String? {
        guard var info = info(pid) else { return nil }
        return withUnsafeBytes(of: &info.kp_proc.p_comm) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
    }

    /// The terminal device a process belongs to, e.g. "/dev/ttys003", or nil if it has none.
    public static func controllingTTY(of pid: pid_t) -> String? {
        guard let info = info(pid) else { return nil }
        let device = info.kp_eproc.e_tdev
        guard device != -1, device != 0, let name = devname(device, S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    public static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "ksh"]

    /// The agent process for a hook: the hook's parent, or the one above it when the agent ran the hook through a shell.
    public static func agentPid(hookParent: pid_t) -> pid_t {
        guard let name = name(of: hookParent), shells.contains(name), let grandparent = parentPid(of: hookParent) else {
            return hookParent
        }
        return grandparent
    }

    /// The process and its parents, nearest first, up to launchd.
    public static func ancestry(of pid: pid_t, limit: Int = 32) -> [pid_t] {
        var chain: [pid_t] = []
        var current: pid_t? = pid
        while let pid = current, pid > 1, chain.count < limit {
            chain.append(pid)
            current = parentPid(of: pid)
        }
        return chain
    }
}

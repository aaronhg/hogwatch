import AppKit
import UniformTypeIdentifiers

/// What the panel shows for a process
struct Identity {
    let name: String
    let icon: NSImage
}

/// Looks up display names and icons, and remembers them while the panel is open.
final class Identities {
    private var known: [Int32: (processName: String, identity: Identity)] = [:]

    func identity(of usage: Usage) -> Identity {
        // The name check catches a reused PID
        if let hit = known[usage.pid], hit.processName == usage.name { return hit.identity }
        let identity = Self.lookUp(usage)
        known[usage.pid] = (usage.name, identity)
        return identity
    }

    func forget() { known = [:] }

    private static func lookUp(_ usage: Usage) -> Identity {
        // A helper inside an app takes the icon of the outermost app
        let path = executablePath(usage.pid)
        let file = path.flatMap(outermostApp) ?? path
        return Identity(name: displayName(usage),
                        icon: file.map { NSWorkspace.shared.icon(forFile: $0) } ?? NSWorkspace.shared.icon(for: .unixExecutable))
    }

    /// The system's name also tells which app a shared helper works for, such as the web content processes of WebKit
    static func displayName(_ usage: Usage) -> String {
        NSRunningApplication(processIdentifier: usage.pid)?.localizedName ?? usage.name
    }

    private static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }
}

import Foundation

/// Filesystem layout shared by the app and the hook bridge.
public enum IslandPaths {
    public static var home: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".island-replica", isDirectory: true)
    }
    public static var runDir: URL { home.appendingPathComponent("run", isDirectory: true) }
    public static var binDir: URL { home.appendingPathComponent("bin", isDirectory: true) }
    public static var cacheDir: URL { home.appendingPathComponent("cache", isDirectory: true) }
    public static var socket: URL { runDir.appendingPathComponent("island.sock") }
    public static var installedBridge: URL { binDir.appendingPathComponent("island-bridge") }
    public static var usageCache: URL { cacheDir.appendingPathComponent("rate-limits.json") }
    public static var bridgeLog: URL { home.appendingPathComponent("bridge.log") }
}

/// The root fan helper (a LaunchDaemon) and the socket Island talks to it on.
/// Protocol: one command per line, one reply line ("ok" or "err <reason>").
///   hello           → "ok <version>"
///   set <fan> <rpm> → pin one fan (clamped to its min–max)
///   auto            → give every fan back to macOS
///   lid 1 | lid 0   → keep the Mac running with the lid closed (pmset disablesleep), or stop
/// When Island disconnects (quits or crashes), the helper gives the fans back to macOS and
/// turns lid-close sleep back on.
public enum FanHelper {
    public static let label = "local.island.fanhelper"
    public static let version = "4"
    public static let socket = "/var/run/local.island.fanhelper.sock"
    public static let installedBinary = "/Library/PrivilegedHelperTools/local.island.fanhelper"
    public static let plist = "/Library/LaunchDaemons/local.island.fanhelper.plist"
    /// Exists while the helper has lid-close sleep turned off. /var/run is cleared at boot.
    public static let lidMarker = "/var/run/local.island.lidawake"
}

/// One hook invocation, sent bridge → app as a single JSON line.
public struct WireEnvelope: Codable {
    public var source: String
    public var payloadJSON: String
    public var env: [String: String]
    public var bridgePid: Int32
    public var agentPid: Int32
    public var tty: String?
    public var expectsResponse: Bool
    public var sentAt: Double

    public init(source: String, payloadJSON: String, env: [String: String], bridgePid: Int32,
                agentPid: Int32, tty: String?, expectsResponse: Bool, sentAt: Double) {
        self.source = source; self.payloadJSON = payloadJSON; self.env = env
        self.bridgePid = bridgePid; self.agentPid = agentPid; self.tty = tty
        self.expectsResponse = expectsResponse; self.sentAt = sentAt
    }
}

/// App → bridge reply for blocking events. `stdout` is printed verbatim by the bridge.
public struct WireResponse: Codable {
    public var stdout: String
    public init(stdout: String) { self.stdout = stdout }
}

/// Environment variables that identify the host terminal / IDE.
public let terminalEnvironmentKeys = [
    "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "ITERM_SESSION_ID", "TERM_SESSION_ID",
    "KITTY_WINDOW_ID", "KITTY_LISTEN_ON", "WEZTERM_PANE", "WEZTERM_UNIX_SOCKET", "TMUX", "TMUX_PANE", "__CFBundleIdentifier",
    "GHOSTTY_RESOURCES_DIR", "VSCODE_PID", "ZELLIJ", "WARP_IS_LOCAL_SHELL_SESSION",
    "CLAUDE_PROJECT_DIR", "ANTHROPIC_MODEL",
]

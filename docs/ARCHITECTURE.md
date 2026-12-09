# Architecture

Island is a single Swift package containing five targets:

| Target | Kind | Role |
|---|---|---|
| `IslandReplica` | executable (the app) | The menu-bar-less app: notch window, all eight sections, settings, socket server |
| `island-bridge` | executable | Tiny CLI that agent hooks call. Forwards each hook event to the app |
| `island-fan-helper` | executable | Root LaunchDaemon that writes fan speeds through the SMC |
| `IslandShared` | library | File paths, wire types and the fan-helper protocol shared by all three executables |
| `SMCKit` | C library | Minimal Apple SMC access (read sensors, read and write fan keys) via IOKit |

`scripts/build-app.sh` packages them as `Island.app`, with the helpers in `Contents/Helpers/`.

## The app

`main.swift` contains the `AppDelegate`, which starts the long-lived services:

- `SessionStore`: state for every agent session (status, tool, todos, pending approvals)
- `IslandViewModel`: what the notch shows (open or closed, current section, live activity)
- `SocketServer`: the Unix socket the bridge talks to
- `NotchWindowController` (`NotchWindow.swift`): a non-activating `NSPanel` above the menu bar. Clicks
  pass through everywhere except over the island itself
- Feature singletons: `NowPlaying`, `ClipboardStore`, `KeepAwake`, `WindowManager`, `UsageReader`,
  `FanControl`, `SystemMonitor`

Views live in `Views/`. There is one file per section (`MusicView`, `CalendarView`, `SystemView`, …), plus
shared pieces (`NookComponents`, `GlassTheme`, `Theme`).

### Hot keys

Global Carbon hot keys (`HotKeys.swift`) are registered **only while the user is addressing the open
island**: they clicked it, opened the switcher, or the pointer is on an approval card. An approval that pops
open on its own never captures keystrokes meant for the terminal. See
[user research, P0 #1](research/user-research.md) for why.

## Agent integration

```
Claude Code / Codex ──hook──▶ island-bridge ──Unix socket──▶ Island.app
                     ◀─stdout─ (decision JSON) ◀──────────── (user clicks Allow / Deny)
```

1. **Install.** `HookInstaller` copies `island-bridge` to `~/.island-replica/bin/` and adds hook entries to
   `~/.claude/settings.json` for SessionStart/End, UserPromptSubmit, Pre/PostToolUse, PermissionRequest,
   Notification, Stop, Subagent*, PreCompact, PostToolUseFailure and StopFailure. The edit is surgical:
   key order and all entries Island doesn't own are kept, a timestamped backup is written first, and the
   file is left untouched if it can't be parsed. `CodexHookInstaller` does the same for Codex.
2. **Forward.** Each hook runs `island-bridge --source claude`, which reads the payload from stdin and sends one
   newline-terminated JSON envelope to `~/.island-replica/run/island.sock`.
3. **Block (approvals only).** For `PermissionRequest`, the bridge keeps the connection open until the user
   decides. The app then writes the hook's `hookSpecificOutput.decision`, and the bridge prints it to stdout.
   Questions are answered through `updatedInput.answers`.
4. **Never break the agent.** The bridge always exits 0. If Island isn't running, the agent falls back to its
   own prompt.

**Context ring:** `ContextUsage` reads the latest token usage from the session transcript (Claude) or the last
`token_count` event (Codex) and compares it with the model's context window.

**Jump to terminal:** `TerminalJumper` brings the session's terminal to the front. It focuses the exact tab in Terminal.app and iTerm2 (via AppleScript) and the right pane in tmux, WezTerm and kitty. For other terminals, it activates the app.

## Fan helper

Reading SMC sensors needs no special rights, so the app does that itself. Writing fan keys needs root, so
it is delegated to `island-fan-helper`:

- `FanControl.installHelper()` copies the helper to `/Library/PrivilegedHelperTools/local.island.fanhelper`
  and loads a LaunchDaemon. macOS shows its own administrator prompt.
- The helper listens on a socket that only the installing user's UID (and root) may connect to (socket owner plus peer
  credential check).
- Protocol: one command per line, one reply per line. The commands are `hello`, `set <fan> <rpm>`, `auto`,
  and `lid 1|0`.
- RPMs are clamped to each fan's own min–max. If macOS takes the fan back (after sleep, or
  `thermalmonitord` on newer Apple silicon), the helper reapplies the speed.
- **When Island disconnects for any reason, the helper returns the fans to macOS and re-enables lid-close sleep.**

## On-disk state

| Path | Contents |
|---|---|
| `~/.island-replica/bin/island-bridge` | Installed hook bridge |
| `~/.island-replica/run/island.sock` | App socket |
| `~/.island-replica/cache/rate-limits.json` | Optional usage header data, from the status-line wrapper |
| `~/.island-replica/bridge.log` | Bridge log (JSON lines) |
| `~/Library/Preferences/local.island.replica.plist` | User settings |

> The `island-replica` names (bundle ID, folder, target) are kept from early development so that existing
> installs keep working.

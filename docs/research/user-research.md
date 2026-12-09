# Island: improvements backed by user evidence

Researched 2026-11-26. Sources:
- About 690 GitHub issues from the four closest apps: Vibe Island (`vibeislandapp/vibe-island`), Vibe Notch / Claude Island (`farouqaldori/vibe-notch`), Open Vibe Island (`Octane0411/open-vibe-island`) and CodeIsland (`wxtsky/CodeIsland`).
- `anthropics/claude-code` feature requests about notifications.
- An Oct 2026 study of 1,744 notch-app bug reports plus 11k Reddit comments (Abdiraimov, Medium).
- The vibecoding.app review of Vibe Island (Aug 2026) and LINUX DO and sspai threads.

Each item below was checked against this codebase. Issue references use the form `repo#n`.

**The main finding:** people do not stop using these apps because a feature is missing. They stop when the app **misses an approval, takes their keystrokes, gets their state wrong, or damages their config.** Island already gets several things right that competitors get wrong:
- It backs up `settings.json` and refuses to overwrite it when it can't parse it.
- It handles `StopFailure` separately.
- It doesn't play the completion sound for subagents.
- It matches approvals to sessions by connection.

The top priorities are four bugs in this code that match the most-reported complaints in the category.

---

## P0: bugs in Island today that match proven complaints

### 1. Auto-expand takes global shortcuts while the user is typing in another app
**Evidence:**
- `vibe-island#237`: a global shortcut overrode the foreground app's shortcuts.
- The vibecoding.app review says a release "enabled global keyboard shortcuts… which overrode standard shell bindings" and that a paying user dropped the app over it.
- The Medium study lists "It takes your shortcuts" as one of the six reasons people uninstall notch apps.

> **Fixed (2026-11-26):** an approval that opens on its own registers no shortcuts until the pointer is on the island or the user clicks it. Bypass moved to ⇧⌘B. (The completion reveal never registered shortcuts; an earlier version of this note said it did.)

**In the code:** `expand(.interaction)` runs on every incoming approval, and it registers system-wide Carbon hot keys: Esc, ⌘Y, ⌘N, ⌘B, ⌃G and ⌘1–9 (`main.swift:73-89`). While a card is open on its own:
- Esc in the terminal, which is how you interrupt Claude, is captured.
- ⌘B, which toggles the sidebar in VS Code and Cursor, **turns on Bypass permissions**.
- ⌘Y, which opens History in Safari and Redo in many apps, **approves the tool call**.

**Fix:** register panel hot keys only when the user opened the island (hover, click or the switcher), or when the island panel itself has key focus. For cards that open on their own, use click targets or one opt-in chord. Never bind bare Esc globally. Bypass should never be a single keystroke.

### 2. Smart suppression hides approvals from background tabs
**Evidence:**
- Missed approvals are the problem this whole category exists to solve: `claude-code#36885`, `#70591`, `#2654`. The review sums up the buyer as someone who "keep[s] missing approval prompts".
- `open-vibe-island#547`: a card closed by a stray click left an approval nobody saw.
- `CodeIsland#292` and `open-vibe-island#487` show people want suppression, but it has to be accurate.

> **Fixed (2026-11-26):** Island now suppresses only when the session's own Terminal.app or iTerm2 tab is in front. tmux panes and other terminals are never suppressed. The persistent count badge is still to do.

**In the code:** `isSuppressed` (`IslandViewModel.swift:188`) compares only the terminal's **app bundle ID** with the frontmost app, and it's on by default. Most users run every session as tabs in one terminal app. With iTerm or Ghostty in front, an approval from any background tab only pulses a glow and doesn't expand.

**Fix:** suppress only when the frontmost *tab or pane* is the session's own. You can tell for Terminal.app and iTerm2 by TTY or session ID, the same lookup the jumper already does. If you can't tell, don't suppress. Keep a persistent badge with a count on the collapsed island while anything is blocking.

### 3. A session can get stuck on "Thinking…" after it stopped
**Evidence:**
- `vibe-notch#98`: "Notch stuck on 'Processing...' after `run_in_background` Bash: PostToolUse races after Stop".
- `open-vibe-island#579` and `#576`: background subagent state.
- `claude-code#87351` (open): a turn ending is not the same as the session finishing when background work is still running.

> **Fixed (2026-11-26):** after Stop, a late PostToolUse, or a subagent's PreToolUse (one with `agent_id`), no longer reopens the turn. The "Background work running" state is still to do.

**In the code:** `SessionStore.swift:246` sets `status = .thinking` on any `PostToolUse` that arrives with no pending interaction. That includes one that arrives *after* `Stop`. Nothing moves the session back to idle. Because `.thinking` counts as active, the idle sweep never removes the session either.

**Fix:** after `Stop`, a late `PostToolUse` or `SubagentStop` should update details without changing status. Show "Background work running" as a separate state, and play the completion sound when the last background job finishes, not at every turn end. That second part answers the request in `#87351` directly.

### 4. Every install rewrites the whole `settings.json`
**Evidence:**
- From the Medium study's worst-rated group: an installer that "destructively reformats ~/.claude/settings.json".
- `open-vibe-island#416`: "Register hooks via Claude Code plugin manifest instead of mutating user's global settings.json".
- `vibe-notch#7`: the same request, with 4 👍.
- `vibe-island#245`: an update re-added a hook the user had replaced, so every prompt showed two cards.

> **Fixed (2026-11-26):** the installer now uses `OrderedJSON`, which keeps key order and number spelling. It writes only when something changed and keeps the 5 newest backups. A second bug turned up while testing and is fixed too: the usage bridge took any status line containing `island-statusline` for its own wrapper. That included Vibe Island's `vibe-island-statusline`, so the user's status line was dropped. Shipping the hooks as a plugin is still to do.

**In the code:** `HookInstaller.save` re-serialises with `.sortedKeys` and `.prettyPrinted`. That reorders every key the user wrote and removes their formatting. It also leaves a new full backup on every save, with no limit.

**Fix, two steps:**
- Now: insert only the hook entries, keep the user's key order, and keep at most N backups.
- Better: ship the hooks as a **Claude Code plugin** that contains `hooks/hooks.json`, so install and uninstall never touch the user's file. That also covers `CLAUDE_CONFIG_DIR` (item 7).

---

## P1: high demand, clear gaps

### 5. Jump to the exact tab or pane in every terminal, not just the app
**Evidence:** this is the most-reported functional gap across all four repos.
- `vibe-island#186` (jumps to the app, not the window, tab or Space), `#218` and `#256` (tmux), `#154` and `#261` (cmux).
- `open-vibe-island#379` (iTerm opens the first window), `#511` and `#483` (multiple IDE windows), `#415` (VS Code forks detected as VS Code).
- `CodeIsland#199`, `#198` and `#213`.
- The review calls jump-back "the real feature… the difference between resuming in two seconds and resuming in twenty."

> **Fixed (2026-11-26):** what each jump now does:
> - **tmux:** selects the window and pane and moves an attached client to that session. Then it uses the client's tty to find the outer Terminal.app or iTerm2 tab. Tested against a real tmux server.
> - **WezTerm:** `wezterm cli activate-pane`.
> - **kitty:** `kitty @ focus-window`, which only works when kitty's remote control is enabled.
> - **VS Code, Cursor, Windsurf, VSCodium and Zed:** open the session's git root, which focuses the window that has it open. If no window has that folder open, the IDE opens a new window. Not tested live.
>
> Ghostty and Warp still only bring the app forward.

**In the code:** only Terminal.app (by TTY) and iTerm2 (by session ID) select the tab. Ghostty, Warp, WezTerm, kitty, VS Code, Cursor and tmux only bring the app forward.

**Fix, in order of reach:**
1. **tmux:** `TMUX_PANE` is already captured, so run `tmux select-window`/`select-pane`.
2. **VS Code-family:** open the session's `cwd` with that IDE's CLI, which raises the right window.
3. **WezTerm and kitty:** use their remote-control CLIs (`wezterm cli activate-pane`, `kitty @ focus-window`).
4. **Ghostty:** match the window title to the session.

Also handle fullscreen apps and other Spaces (`vibe-island#197`, `open#341`).

### 6. Multiple displays, clamshell mode and wake from sleep
**Evidence:**
- Medium study: 74 display bugs and 26 requests. The second most-discussed issue in the whole data set is the island disappearing after long sleep.
- `vibe-island#10` and `#168`, `open-vibe-island#656`, `#603` and `#493`, `vibe-notch#19` and `#22`, `CodeIsland#263`.

> **Fixed (2026-11-26):** Settings → Display → Screen has four choices: Built-in, Main display, Display with the pointer, or a specific display by name. A named display is remembered across reconnects, and Island falls back to the built-in display while it's missing. After wake, unlock or a display change, the panel is re-placed and brought to the front, then again 1.5 s later. Not tested here: this Mac has one display and I couldn't trigger sleep. "All screens" isn't done.

**In the code:** `layout()` always uses the notched screen, or falls back to `NSScreen.main`. There is no screen picker and no option for "the screen with the mouse" or "all screens". There is no `didWake` handling. A user on an external monitor with the lid open never sees the island.

**Fix:**
- Add a display setting: Built-in, Active screen, or All screens. Remember the choice across reconnects.
- Re-run `layout()` on `NSWorkspace.didWakeNotification` and on screen-parameter changes. The panel needs to be ordered front again after wake.

### 7. Sessions that never show up
**Evidence:**
- `vibe-notch#11`: 10 comments, "No session detected".
- `CodeIsland#269`: `$CLAUDE_CONFIG_DIR` is ignored. Also `vibe-island#249` and `open#711` (multiple accounts).
- `open-vibe-island#399`: hooks dropped in auto mode.

> **Fixed (2026-11-26):** Integrations lists every Claude config folder: `~/.claude`, `$CLAUDE_CONFIG_DIR`, any `~/.claude-*` folder that has a `settings.json` or `projects/`, and folders you add. Each shows its status (Installed, Partial, Needs update or Not installed) with its own Install, Repair and Uninstall buttons. A new **Diagnostics** pane shows:
> - hook status per folder and whether the bridge binary is present
> - how many events have arrived and the last one
> - a **Send Test Event** button that sends a test event through the real bridge
> - recent bridge errors
>
> Not checked visually: the panes compile, but I couldn't screenshot Settings without Screen Recording permission.

**In the code:** `HookInstaller` hard-codes `~/.claude/settings.json`. When the socket connection fails, the bridge only writes to a log file, and the app gives the user nothing to look at.

**Fix:**
- Honour `CLAUDE_CONFIG_DIR`, or move to the plugin approach in item 4.
- Add a **Diagnostics** pane: hooks found per config dir, last event received with timestamp, a "Send test event" button, and socket status. The ClaudeNotch maintainer in the `vibe-notch#11` thread gives a debug view as the reason people move to their app.

### 8. Approval cards that stay after the user answered in the terminal
**Evidence:**
- `vibe-island#28`, translated: "after choosing in the terminal, the island still shows the question". A reply says requests pile up until the latest one can't be found.
- `CodeIsland#216` and `#224`, `vibe-notch#29`.
- `claude-code#36885` notes that a rejection made by hand in the terminal fires no hook.

> **Fixed (2026-11-26):** the likely root cause was the hook command `/bin/sh -c '…; exit 0'`. When Claude Code kills the hook after you answer in the terminal, only `sh` dies, and the bridge stays blocked, holding the card open. Three changes:
> - The bridge now exits when its parent or the agent goes away. This also covers existing installs. Tested: kill only the `sh` wrapper and the card clears within about a second.
> - New installs use `exec`. Repair upgrades old entries in place.
> - Read-only reminders clear on a new prompt, or when a tool starts more than 2 s after the reminder. Tested.

**In the code:** this is partly handled through `PostToolUse` and the bridge connection closing. The `.reminder` cards created from `Notification` events are cleared only by a later `PostToolUse`. A denial made in the terminal, or an Esc, leaves them in place.

**Fix:**
- Clear a session's reminders on its next `UserPromptSubmit`, `Stop` or `PreToolUse`.
- Optionally read the end of the transcript to catch a rejection made in the terminal. The Sound Notification tool mentioned in `#36885` does this.

---

## P2: real demand, lower urgency or higher cost

| Opportunity | Evidence | Note |
|---|---|---|
| **Usage always visible** when collapsed, including the 5-hour window | `vibe-island#26`, `#199`, `open#624`, `#492` | Already read from `rate-limits.json`. Needs a compact collapsed layout. |
| **Stay out of the menu bar's way**: island width and an option to shift its position | `vibe-island#180` (3 👍), `#193` (menu bar icons hidden), `vibe-notch#41` (3 👍), `#100`, `CodeIsland#219` (overlap with Bartender) | Width override exists. Positioning doesn't. |
| **Idle CPU and battery**: stop the 8 fps pet when collapsed and idle | `vibe-island#213`, `CodeIsland#299` (10% idle CPU), `#225`, `open#618`, `#553`. Medium: "Media mate using 0% idle" is the bar | `PixelPet` runs a `TimelineView` at 8 fps whenever it's visible. Measure it, then pause it when nothing is active. |
| **Notifications when away from the notch** (clamshell, another room) | `claude-code#28765` (17 comments), `#70591`, `vibe-notch#1`, `CodeIsland` iOS companion threads | Claude Code Remote Control now pushes to phones natively. A macOS notification fallback when no notch screen is visible is cheap and doesn't duplicate that. |
| **Codex CLI support** | The most requested second agent in all four repos | Large scope. Answering approvals for Codex has been fragile in every app that tried (`open#506`, `#519`, `CodeIsland#393`). Do the P0 and P1 work first. |
| **SSH remote sessions** | `vibe-notch#5` and `#66`, `vibe-island#23` | Strong demand but the area competitors report the most bugs in: `vibe-island#160` locks up the computer, `#265` makes the agent wait 600 s, `CodeIsland#190`. Leave it for later. |

> **P2 status (2026-11-26):**
> - **Collapsed usage:** done and tested. The closed island shows the limit closest to running out, such as "5h 86%", orange from 80% used and red from 95%. Toggle: Display → "Also show on the closed island".
> - **Position:** done and tested. Display → Position shifts the island sideways (measured: +200 pt moves the panel exactly 200 pt). Clamped to the screen.
> - **Idle CPU:** done but not measured. The pet's 8 fps clock now pauses unless it's working, needs you or is compacting. I couldn't measure the idle state, because this session kept the island busy.
> - **macOS notifications:** done but not tested live. Notifications → "macOS notifications" can be Never, When the island isn't on my screen (the default), or Always. They cover approvals, questions and finished turns. Clicking opens the island or jumps to the session, and approval notifications are withdrawn once answered. The first one triggers macOS's permission prompt.
> - **Codex:** built, but only Island's side is tested. Settings → Integrations → Codex installs Island's hooks into `~/.codex/hooks.json` and adds `hooks = true` under the existing `[features]` table in `config.toml`. It never adds a second `[features]` table and never overrides `hooks = false`. Codex sessions show with a Codex badge and their model. Codex approval cards offer Allow, Deny and **Answer in Terminal**: Codex hides its own prompt while a hook is deciding, and it rejects Bypass or "always allow" replies from hooks. Interrupt (Esc) ends the turn quietly.
>   - Tested: the installer on scratch config files, simulated Codex events through the real bridge, and the reply JSON against the Codex docs.
>   - Not tested: a live Codex run. Installing into the real `~/.codex` was blocked by this session's permission check.
> - **SSH:** not started.

## Deliberately not recommended
- **More agents first.** The review's point is that 26 agents watched with only three answerable sells breadth that users find misleading. Making Claude Code work very well is the advantage.
- **New animations or flourishes.** Medium study: boring.notch's "wobbly" animation got four issues asking to turn it off within three weeks, with 69 upvotes between them. `open#500` and `CodeIsland#298` are complaints about animation.

# Installing Island: instructions for AI coding agents

You are an AI agent (Claude Code, Codex, Cursor, …) helping someone install **Island**, a macOS notch app,
on their Mac. Follow these steps in order. They take about five minutes, mostly compiling.

## Rules

- **Tell the user what you're about to do before each step that changes their system**, and wait if they object.
- **Never type a password or use `sudo`.** Nothing here needs it. If macOS shows a dialog (Command Line Tools,
  permissions), ask the user to click through it, then continue.
- **Only change what these steps say.** The installer edits `~/.claude/settings.json` and, if Codex is
  installed, `~/.codex/hooks.json` and `~/.codex/config.toml`. It backs up each file first and only touches
  Island's own entries. Don't edit these files by hand.
- If a step fails, read the error, check [Troubleshooting](#troubleshooting), and tell the user plainly what
  happened. Don't improvise workarounds that change other system settings.

## Step 1: Check the Mac

```bash
sw_vers -productVersion        # must be 14.0 or later
xcrun --find swift             # must print a path
```

- If macOS is older than 14, stop and tell the user Island needs macOS 14 Sonoma or later.
- If `xcrun --find swift` fails, run `xcode-select --install`. Ask the user to click **Install** in the dialog
  and tell you when it's finished (a few minutes), then check again.

## Step 2: Get the source

Clone into a folder that **isn't synced by iCloud**. Don't use `~/Desktop` or `~/Documents` if iCloud Drive
syncs them, because iCloud makes duplicate files (`Foo 2.swift`) that break the build. `~/Developer` is a
good default. Ask the user if they'd like somewhere else.

```bash
mkdir -p ~/Developer && cd ~/Developer
git clone https://github.com/gaoluyi040207-debug/island-notch.git
cd island-notch
```

If the folder already exists, run `git pull --ff-only` inside it instead.

## Step 3: Install

Tell the user: *"This will build Island, install it to ~/Applications, and add Island's hooks to your Claude
Code settings (backed up first). It will also start Island."* If they don't want the hooks, add `--no-hooks`.

```bash
./scripts/install.sh
```

The first build takes a few minutes. Use a timeout of at least 10 minutes, or run it in the background.
The script ends with `✓ Island is installed`.

## Step 4: Verify

```bash
~/Applications/Island.app/Contents/MacOS/Island --hooks-status
```

Success looks like `Claude Code: 13/13 hooks` and `Bridge: installed`, with exit code 0. Also confirm the app is
running:

```bash
pgrep -fl "Applications/Island.app/Contents/MacOS/Island"
```

Optionally, show the user a demo. It puts sample sessions in the notch; remove them afterwards:

```bash
./scripts/demo.sh sessions     # look at the notch
./scripts/demo.sh end
```

## Step 5: Tell the user what's next

Summarize in a few lines:

1. Island is in the notch. Hover over it or click it to open it.
2. **Restart any Claude Code or Codex sessions that were already running**, including the one you're running
   in, so they pick up the hooks. Codex asks them to trust the new hooks once.
3. macOS asks for permissions only when they first use a feature: Accessibility (window snapping),
   Calendars, Automation (Music/Spotify, jumping to the terminal), and an administrator password for fan control.
4. To update later, run `./scripts/install.sh` again in the same folder.

## Troubleshooting

| Problem | What to do |
|---|---|
| `error: ... cannot find ... in scope` or `invalid redeclaration` | Look for duplicate files: `find Sources -name '* 2.*'`. These are iCloud copies. If they're identical to the originals, remove them, then move the clone out of iCloud-synced folders |
| `xcrun: error: invalid active developer path` | Run `xcode-select --install` (see Step 1) |
| Build fails with a Swift version error | Island needs Swift 5.10+ (Xcode 15.3+). Show the user `swift --version` and suggest updating Xcode or the Command Line Tools |
| `--install-hooks` says a file "could not be parsed" | The user's settings file has invalid JSON. Show them the path and the problem. Don't rewrite the file yourself |
| `another PermissionRequest hook is installed` | Another app also handles approvals. Tell the user both apps will get every approval request, and suggest running one at a time |
| Island doesn't appear in the notch | Run `open ~/Applications/Island.app`. On a Mac without a notch it sits at the top centre of the screen. Island hides while a full-screen app is in front |

## Uninstall

```bash
~/Applications/Island.app/Contents/MacOS/Island --uninstall-hooks
pkill -f "Applications/Island.app/Contents/MacOS/Island"
rm -rf ~/Applications/Island.app ~/.island-replica
```

If the user enabled fan control, they should first open **Settings → System → Uninstall** in Island to
remove the helper. That step needs their administrator password.

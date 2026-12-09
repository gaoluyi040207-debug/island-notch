# Island

**A native macOS notch hub for media, calendar, files, system stats, window tiling, and your AI coding agents.**

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![Swift 5.10+](https://img.shields.io/badge/Swift-5.10%2B-F05138?logo=swift&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-blue)
[![Build](https://github.com/gaoluyi040207-debug/island-notch/actions/workflows/build.yml/badge.svg)](https://github.com/gaoluyi040207-debug/island-notch/actions/workflows/build.yml)

Island turns the MacBook notch into a small control centre. Hover or click to open it. A floating tab bar
underneath (or <kbd>⌃⌥1</kbd>–<kbd>8</kbd>) switches between eight sections. Its standout feature is
**Agents**: live Claude Code and Codex sessions in the notch, where you can approve tool calls, answer
questions and review plans without switching to the terminal.

Built with Swift and SwiftUI. No third-party dependencies.

<p align="center">
  <img src="docs/images/approval.png" width="680" alt="Island's Agents section showing a pending Edit approval with Deny, Allow Once and Bypass buttons above two other Claude Code sessions">
</p>

> Island is an independent project. It is not affiliated with or endorsed by Anthropic, OpenAI, or the
> makers of any other notch app. See [Acknowledgements](#acknowledgements).

---

## Contents

- [Features](#features)
- [Requirements](#requirements)
- [Install](#install)
- [Connect your agents](#connect-your-agents)
- [Permissions](#permissions)
- [Privacy](#privacy)
- [Project layout](#project-layout)
- [Documentation](#documentation)
- [Contributing](#contributing)
- [Acknowledgements](#acknowledgements)
- [License](#license)

## Features

<table>
  <tr>
    <td width="50%"><img src="docs/images/agents.png" alt="Agents section with three live sessions, their tasks and context rings"><br><sub><b>Agents</b>: live sessions, tasks and context usage</sub></td>
    <td width="50%"><img src="docs/images/system.png" alt="System section with processor, graphics, memory and fan gauges and fan control"><br><sub><b>System</b>: plain-language performance and fan control</sub></td>
  </tr>
  <tr>
    <td colspan="2"><img src="docs/images/nook.png" alt="Nook section with now playing, volume and battery tiles, a Pomodoro timer and to-dos"><br><sub><b>Nook</b>: media, volume, battery, focus timer and to-dos</sub></td>
  </tr>
</table>

<sub>Screenshots use the sample data from <code>scripts/demo.sh</code>.</sub>

| Section | What it does |
|---|---|
| **Nook** | Widget row: now playing, volume (drag to set) and battery tiles, a Pomodoro focus/break timer, and to-dos |
| **Music** | Spotify and Apple Music player with artwork, progress and transport controls |
| **Calendar** | Agenda with **Join** buttons for meetings, plus a month grid (EventKit) |
| **Tray** | Park files in the notch, drag them back out, or AirDrop them. Dropping a file on the notch opens Tray and AirDrop drop zones |
| **System** | How hard your Mac is working, in plain words: a one-line verdict; CPU, GPU, memory and fan gauges with temperatures; top apps; power, network and free storage. Includes optional **fan control** |
| **Clipboard** | Opt-in clipboard history for text, links, images and files. Pin, search, filter, pause. Password-manager secrets are never saved |
| **Agents** | Live Claude Code and Codex sessions. Approve or deny tool calls, answer questions, review plans, and jump to the right terminal tab. A context ring shows how full each session's context window is. **Keep Awake** stops the Mac from idle-sleeping while an agent works |
| **Windows** | Drag-to-snap window tiling with six layouts (halves, thirds, wide + side, main + stack, quarters, top + bottom; <kbd>⌃⌥⌘1</kbd>–<kbd>6</kbd>). Hold <kbd>⌥</kbd> to move a window freely. Placements are remembered |

**When closed**, the notch shows a single live activity. Priority goes to an agent that is working or
needs you, then a running timer, then the track that's playing.

**Appearance:** on macOS 26 and later, the open notch uses the system's native Liquid Glass by default. You
can also choose a classic opaque black style. Reduce Transparency and older macOS versions use the black
style automatically. On a Force Touch trackpad, controls give haptic feedback.

## Requirements

- macOS 14 Sonoma or later (Liquid Glass needs macOS 26)
- Xcode 15.3+ or a Swift 5.10+ toolchain
- A Mac with a notch is recommended. Displays without a notch are supported too.

## Install

There are no prebuilt releases yet. Build from source:

```bash
git clone https://github.com/gaoluyi040207-debug/island-notch.git
cd island-notch
./scripts/build-app.sh
open ~/Applications/Island.app
```

`build-app.sh` builds a universal release binary and signs it with your Apple Development certificate
if you have one (ad hoc otherwise). It then installs `Island.app` to `~/Applications`. To override the
signing identity, set `SIGN_ID="..."`. To install somewhere else, set `INSTALL_DIR=...`.

To compile without packaging the app:

```bash
swift build
```

## Connect your agents

Open **Settings → Integrations → Install**. Island adds its hooks to `~/.claude/settings.json` and saves a
timestamped backup first. Only Island's own entries are changed, and if the file can't be parsed Island
leaves it alone. Restart any running Claude Code sessions afterwards. If Codex is installed, it appears on the same screen.

> **Note:** if another app has also registered a `PermissionRequest` hook, both apps receive every approval
> and whichever answers first wins. Run one at a time.

You can try every agent state without a real agent:

```bash
scripts/demo.sh sessions   # three sample sessions
scripts/demo.sh approval   # a blocking Edit approval with a diff
scripts/demo.sh question   # a multiple-choice question
scripts/demo.sh plan       # a plan review
scripts/demo.sh complete   # a finished turn
scripts/demo.sh end        # remove the sample sessions
```

## Permissions

macOS asks for each permission the first time you use the feature that needs it.

| Feature | Permission |
|---|---|
| Windows (snapping) | Accessibility |
| Music, jump-to-terminal | Automation (per app) |
| Calendar | Calendars |
| Clipboard history | Pasteboard access |
| Fan control, lid-closed Keep Awake | Administrator password, once, to install a small helper |

**About the fan helper:** changing fan speed needs root. The first time you choose a speed, Island installs a
LaunchDaemon at `/Library/PrivilegedHelperTools/local.island.fanhelper`. The helper:

- accepts commands only from your user account
- keeps every speed inside the fan's own safe range
- hands the fans back to macOS whenever Island quits or crashes

Island always starts with the fans on Auto. You can remove the helper in **Settings → System → Uninstall**.
See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#fan-helper) for details.

## Privacy

Island has no analytics and no server. Everything it reads stays on your Mac: clipboard history, calendar
events, agent transcripts and system stats. Its own state lives in `~/.island-replica/`.

## Project layout

```
.
├── Package.swift               Swift package: one app and two helper executables
├── Sources/
│   ├── IslandReplica/          The app (AppKit + SwiftUI)
│   │   ├── Nook/               Media, calendar, clipboard, timer and to-do stores
│   │   ├── System/             System monitor, fan control, Keep Awake, window manager
│   │   └── Views/              SwiftUI views for each section
│   ├── IslandShared/           Paths and wire types shared by the app and helpers
│   ├── island-bridge/          CLI that agent hooks call; forwards events to the app
│   ├── island-fan-helper/      Root LaunchDaemon that sets fan speeds
│   └── SMCKit/                 Small C wrapper for the Apple SMC (sensors, fans)
├── Resources/Fonts/            Departure Mono (SIL OFL)
├── scripts/                    Build, demo and debug scripts
└── docs/                       Architecture, development guide and research notes
```

## Documentation

- [Architecture](docs/ARCHITECTURE.md): how the app, the hook bridge and the fan helper fit together
- [Development guide](docs/DEVELOPMENT.md): building, debugging and testing states
- [User research](docs/research/user-research.md): evidence-backed priorities from similar tools' issue trackers
- [Changelog](CHANGELOG.md)

## Contributing

Issues and pull requests are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first. To report a
security problem, see [SECURITY.md](SECURITY.md).

## Acknowledgements

- Island's design was inspired by existing macOS notch apps, especially [NotchNook](https://lo.cafe/notchnook)
  and [Vibe Island](https://github.com/vibeislandapp/vibe-island), and by window tilers such as Shoji. Island
  is a separate, independent implementation. It shares no code or artwork with them, and all names belong to
  their owners.
- [Departure Mono](https://departuremono.com) by Helena Zhang, used under the
  [SIL Open Font License](Resources/Fonts/OFL.txt).

## License

[MIT](LICENSE) © 2026 Luyi. The bundled font has its own license; see [Resources/Fonts/OFL.txt](Resources/Fonts/OFL.txt).

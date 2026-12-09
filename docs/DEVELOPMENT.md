# Development guide

## Build

```bash
swift build                    # debug build of all targets
swift build -c release         # release build
./scripts/build-app.sh         # package, sign and install ~/Applications/Island.app
```

`build-app.sh` environment variables:

| Variable | Default | Effect |
|---|---|---|
| `CONFIG` | `release` | SwiftPM configuration |
| `SIGN_ID` | first "Apple Development" identity, else ad hoc | Code-signing identity |
| `INSTALL_DIR` | `~/Applications` | Where the app is installed |

**Why sign with a certificate?** macOS remembers privacy grants such as Accessibility by signing identity.
With a development certificate, they survive rebuilds. With an ad-hoc build, you have to grant them again
after every rebuild.

**Why install outside the repo?** iCloud-synced folders like `~/Documents` add Finder metadata to bundles. That
breaks the signature check macOS runs before granting permissions, so the script runs the app from
`~/Applications`.

## Try states without a real agent

With Island running and its hooks installed:

```bash
scripts/demo.sh sessions | approval | bash | question | plan | complete | end
```

The demo sends synthetic hook events through the installed bridge. The demo transcripts are written to
`~/.island-replica/demo/`.

## Debug helpers

| Command | What it does |
|---|---|
| `scripts/debug-app.sh` | Rebuilds and launches `IslandDebug.app` as a regular (Dock) app for screenshots |
| `scripts/snap.sh [out.png]` | Saves a rendering of the island's current state (default `build/snapshot.png`) |
| `notifyutil -p local.island.expand` / `.collapse` / `.settings` | Open, close, or show settings |
| `notifyutil -p local.island.tab.<name>` | Open a section (`nook`, `music`, `calendar`, `tray`, `agents`, …) |

`build/` is git-ignored, so snapshots and build output never get committed.

## Code style

- Keep to Swift and SwiftUI with Apple frameworks only. Avoid third-party dependencies unless there's a strong reason.
- Write comments that explain *why* the code does something, not what it does.
- Files are grouped by feature (`Nook/`, `System/`, `Views/`). Put new code next to related code.
- Anything that edits user config (such as `~/.claude/settings.json`) must back it up first, change only
  Island's own entries, and leave the file alone if it can't be parsed.

## Continuous integration

`.github/workflows/build.yml` runs `swift build` in debug and release mode on `macos-latest` for every push
to `main` and every pull request.

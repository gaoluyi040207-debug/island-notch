# Contributing to Island

Thanks for your interest! Bug reports, ideas and pull requests are all welcome.

## Reporting bugs and requesting features

Open an [issue](../../issues/new/choose) and pick the matching template. For agent-related bugs, the bridge log
at `~/.island-replica/bridge.log` usually helps. Please remove anything private (paths, prompts, code)
before pasting it.

## Making a change

1. Fork the repo and create a branch from `main` (`fix/approval-timeout`, `feat/lyrics`, …).
2. Build and try your change:
   ```bash
   swift build
   ./scripts/build-app.sh && open ~/Applications/Island.app
   scripts/demo.sh sessions   # for agent UI changes
   ```
3. Keep each pull request focused on one change and explain *why* in the description.
4. Use clear, imperative commit messages (`Fix stuck "Thinking…" after StopFailure`). A
   [Conventional Commits](https://www.conventionalcommits.org) prefix (`fix:`, `feat:`, `docs:`) is welcome
   but not required.

See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) for debug helpers and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
for how the pieces fit together.

## Ground rules

- **Don't take the user's keystrokes.** Global shortcuts are registered only while the user is addressing
  the island.
- **Never lose an approval.** Anything that could hide or drop a pending approval needs a very good reason.
- **Protect user config.** Back it up, change only Island's own entries, and refuse to write a file you
  couldn't parse.
- **Stay local.** No analytics, no network calls that send user data.
- **Don't use other apps' assets.** Do not submit icons, artwork, sounds or code copied from other apps.

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE).

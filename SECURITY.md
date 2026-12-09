# Security policy

Island runs a privileged helper (for fan control) and handles agent tool approvals, so security reports are
taken seriously.

## Reporting a vulnerability

Please **do not open a public issue**. Report it privately through
[GitHub Security Advisories](../../security/advisories/new) ("Report a vulnerability"). Include:

- what an attacker could do, and under what conditions
- steps to reproduce, or a proof of concept
- the macOS version and the Island commit you tested

You should get a reply within a week. Once a fix is released, you'll be credited unless you'd rather not be.

## Scope

The following areas are especially relevant:

- `island-fan-helper` (runs as root): who may connect, input validation, and restoring the fans and sleep
  settings
- the app socket at `~/.island-replica/run/island.sock` and the approval flow
- edits to `~/.claude/settings.json` and Codex config
- clipboard history, including whether secrets from password managers are excluded

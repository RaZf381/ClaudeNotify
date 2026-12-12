# Contributing to ClaudeNotify

Thanks for helping improve ClaudeNotify! This project deliberately stays small:
a hook script, an engine, an installer, and docs. Please keep changes focused.

---

## Development setup

```powershell
git clone <your-fork-url> ClaudeNotify
cd ClaudeNotify
npm install        # no dependencies; prepares npm metadata
npm test           # unit tests and isolated PowerShell settings integration; no toasts
```

On Windows, the PowerShell integration tests default to Windows PowerShell 5.1. If
execution policy blocks the script, do not bypass the policy. Run the permitted
PowerShell integration with PowerShell 7 instead:

```powershell
$env:CLAUDENOTIFY_TEST_POWERSHELL = 'pwsh.exe'
npm test
Remove-Item Env:CLAUDENOTIFY_TEST_POWERSHELL
```

The JavaScript unit tests run under Node.js. PowerShell integration tests use only
temporary profiles and settings files.

No build step, no dependencies — Node 18+ and PowerShell are all you need.

## Project rules (from CLAUDE.md)

1. **Preserve existing config** — never modify the user's FreeLLMAPI or ECC settings.
2. **Small, focused files** — each file does one thing well.
3. **No unnecessary dependencies** — use Windows built-ins where possible.
4. **Test on real Windows** — toasts need genuine Windows, not WSL.

## Running tests

```powershell
npm test
```

The automated suite never displays real toasts. It covers:

- Engine contract (exports, five notification types, titles)
- Hook dispatch using documented `hook_event_name` inputs and notification mocks
- Malformed and oversized input, per-session behavior, private-by-default content
- Process argument/timeout/failure behavior with mocked PowerShell execution
- Settings merge, verified backup, atomic writes, malformed JSON, and exact uninstaller matching
- Versioned installer/uninstaller subprocesses against isolated temporary user profiles
- Failure injection and abrupt child-process exits at staging, deployment, settings, and verification boundaries
- Verified manifest/hash ownership, bounded version retention, concurrent settings edits, and settings parse failure

To explicitly verify toast display manually:

```powershell
node src/cli.js notify --type info --message "Manual toast check"
```

## Code conventions

- **ESM** (`import`/`export`) — `package.json` sets `"type": "module"`.
- **No new runtime dependencies** without discussion — the toast path must stay
  native (PowerShell + WinRT).
- **Async notification hooks** — do not print hook decision JSON or echo event payloads.
  Failures must produce generic diagnostics that exclude payload contents.
- **Sanitize all text** bound for PowerShell/XML — use the `clean`/`escapeXml`/
  `escapePs` helpers in the engine; never hand-roll quoting.
- **Absolute paths in installer hooks** — hooks run from any project directory.
- Update CHANGELOG.md for any user-visible change.

## Submitting changes

1. Fork, branch (`feat/my-change`), commit.
2. Run `npm test` and confirm 0 failures.
3. Open a pull request describing **what** changed and **why**; include before/after
   behavior for user-visible changes.

## Reporting bugs

Include the output of:

```powershell
npm test
node --version
$PSVersionTable.PSVersion
```

and, for toast problems, the steps in TROUBLESHOOTING.md section 1 you tried.

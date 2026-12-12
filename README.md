# ClaudeNotify

**Windows desktop toast notifications for Claude Code.**

ClaudeNotify registers user-level Claude Code hooks and shows a native Windows toast when:

- ✅ A task completes (`Stop`)
- ❌ A response fails or errors (`StopFailure`)
- 🔐 Claude needs permission to run a tool (`PermissionRequest`)
- ⏳ Your input is required — permission prompts, dialogs, idle prompts (`Notification`)

It uses the Windows toast API through PowerShell and WinRT. It has no cloud notification
service, telemetry, paid API, or runtime package dependency.

---

## How it works (in one paragraph)

ClaudeNotify safely merges four hook entries into the current Windows user's Claude Code
`~/.claude/settings.json`. Each install deploys a new immutable version; settings switch
to that version only after its files and ownership manifest validate. The hook parses
bounded JSON from stdin, maps the event, and launches PowerShell without a shell. It
does not return permission decisions. Notification content, including the project
folder name, is hidden by default; short event content and project name are included
only when `CLAUDENOTIFY_INCLUDE_CONTENT=1` is explicitly set.

```
Claude Code event ──> claulenotify-hook.js ──> notification_engine.js ──> powershell.exe ──> Windows toast
     (JSON on stdin)      (map + sanitize)        (encode PS script)        (WinRT toast)
```

## Requirements

| Requirement | Why |
|---|---|
| Windows 10 (build 19041+) or Windows 11 | Toast API |
| Node.js 18+ | Runs the hook using the absolute `node.exe` path recorded at install time |
| Claude Code | Emits the events we listen to |

## Quick start

```powershell
# From the project root
.\install\install.ps1

# Test it immediately
node src\cli.js notify --type task-completed --message "Hello from ClaudeNotify"
```

Restart Claude Code so it picks up the new hooks. A toast appears when Claude finishes
responding for a turn or needs your attention.

### Uninstall

```powershell
.\uninstall\uninstall.ps1              # removes hooks surgically, keeps everything else
.\uninstall\uninstall.ps1 -WhatIf      # preview what would change
.\uninstall\uninstall.ps1 -RestoreBackup   # restore only ClaudeNotify hook entries from backup
```

The installer verifies a settings backup before changing settings. Versioned installs
keep old deployments available during and after upgrades. The uninstaller removes only
entries with ClaudeNotify's event ID and a valid owned deployment path. It preserves
ECC hooks, environment variables, API keys and unrelated files. `-RestoreBackup` merges
only ClaudeNotify hook entries from the backup and preserves newer unrelated settings.

## Documentation

| Document | Contents |
|---|---|
| [INSTALLATION.md](INSTALLATION.md) | Step-by-step install, what the installer changes, rollback |
| [CONFIGURATION.md](CONFIGURATION.md) | Hook events, notification types, event payload mapping |
| [TROUBLESHOOTING.md](TROUBLESHOOTING.md) | No toasts? Focus Assist? Duplicate entries? Start here |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Dev setup, running tests, code conventions |
| [CHANGELOG.md](CHANGELOG.md) | Version history |

## Testing

Run `npm test` for the automated JavaScript, mocked notification, and isolated PowerShell
integration suites. Tests use temporary settings and do not display real toasts.

## Known limitations

- Windows PowerShell 5.1 is the installer target, but its runtime behavior has not been
  verified in environments where AuthorizationManager blocks script execution. The
  isolated PowerShell integration tests have been run with PowerShell 7. This does not
  establish that a complete global installation has been tested.
- Windows may label these toasts as PowerShell because the notification engine uses the
  built-in WinRT toast API from PowerShell.

## Project layout

```
ClaudeNotify/
├── src/
│   ├── notification_engine.js   # Sends toasts via PowerShell + WinRT
│   ├── config.js                # settings.json helper functions
│   ├── cli.js                   # Manual test commands (notify/test/hook)
│   └── hooks/
│       └── claulenotify-hook.js # shared hook entrypoint and event dispatcher
├── install/
│   └── install.ps1              # Per-user versioned installer
├── uninstall/
│   └── uninstall.ps1            # Surgical uninstaller
├── tests/
│   ├── test_notification_engine.js
│   └── test_settings_helpers.ps1
├── package.json
└── CLAUDE.md                    # Guidelines for Claude Code agents
```

## CLI usage

```powershell
# Send one notification
node src\cli.js notify --type permission-requested --message "Bash" --project ClaudeNotify

# Fire all five types (visual check)
node src\cli.js test

# Simulate a Claude Code hook call
echo '{"hook_event_name":"Stop","last_assistant_message":"Done!"}' | node src\cli.js hook

# Inspect hook behavior in detail
echo '{"hook_event_name":"Notification","notification_type":"idle_prompt"}' | node src\cli.js hook --debug
```

## Privacy & security

- **No network.** Nothing leaves your machine. No paid APIs, no telemetry.
- **No credential access.** The hook does not inspect environment credentials or settings values.
- **Private by default.** Toasts use generic content. Set `CLAUDENOTIFY_INCLUDE_CONTENT=1` to show short assistant summaries, error details, and permission descriptions.
- **Project names are hidden by default.** They are included only with the same explicit content opt-in.
- **Async hooks.** Hook entries run asynchronously and return no decision or permission output.
- **Never decides permissions.** ClaudeNotify is read-only where permissions are
  concerned; it notifies, it never approves or denies.

## License

[MIT](LICENSE)

# Troubleshooting ClaudeNotify

Work top to bottom — the most common cause is first.

---

## 1. No toast appears at all

### a) Did the test command work?

```powershell
node src\cli.js notify --type info --message "direct test"
```

- **Toast shows** → the engine works; the problem is hook wiring. Jump to (c).
- **No toast** → continue to (b).

### b) Is the engine's PowerShell path healthy?

```powershell
powershell -NoProfile -Command "& { [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null; 'WinRT OK' }"
```

- **Error** → you may be on an unsupported Windows build or a stripped-down install.
- **"WinRT OK"** → continue.

### c) Are the hooks registered?

```powershell
node -e "const s=require('fs').readFileSync(require('os').homedir()+'/.claude/settings.json','utf8');console.log(s.includes('claulenotify-hook.js')?'hooks present':'hooks missing')"
```

If it prints "hooks present" but no toast fires during real events, restart
Claude Code — hooks are read at session start.

### d) Focus Assist / Do Not Disturb

Windows suppresses toasts during Focus Assist, full-screen apps, or presentation
mode. Right-click the clock → Focus Assist → Off (or allow priority notifications).

### e) Toasts are on but arrive late

The hook runs async and launches PowerShell with a 10-second child-process timeout.
If PowerShell cold-start is slow, a toast may be skipped after the timeout.

## 2. Toasts show as "PowerShell"

Expected. Windows only shows toasts for a registered AppUserModelID, and we use
PowerShell's own registered AppID. Registering a custom AppID requires a Start-menu
shortcut with an AppUserModelID property — a possible future feature, not a bug.

## 3. Duplicate hooks after reinstall

The installer refreshes entries only when both the expected event ID and installed
hook path match. If you edited either one by hand, it may add a fresh entry; review the
settings before removing entries.

## 4. "node is not recognized"

The installer records the absolute `node.exe` path it resolved. If that file later
moved or was removed, rerun the installer after installing Node.js.

## 4b. "ClaudeNotify hooks error in Claude Code" / hook stderr spam

The hook writes generic diagnostics to stderr without payload contents. Asynchronous
delivery failures do not change Claude's permission decision.

1. Ensure `CLAUDENOTIFY_DISABLE` is not set (it disables toasts too).
2. If you see `[ClaudeNotify] Notification delivery failed.` repeatedly, run the
   direct test in (1a); if that fails too, see (1b).

## 5. Installation or settings recovery

1. `.\uninstall\uninstall.ps1 -WhatIf` lists verified deployments and previews scope.
2. Installer settings backups named `settings.json.claulenotify_backup_<timestamp>_<id>`
   are stored beside settings and created before each settings update.
3. `.\uninstall\uninstall.ps1 -RestoreBackup` restores only ClaudeNotify hook entries
   from the newest ClaudeNotify backup. Current unrelated settings are preserved.
4. Versioned deployments live under `%LOCALAPPDATA%\ClaudeNotify\versions`. Recent
   verified versions are retained for recovery; paths for incomplete staging artifacts
   are reported rather than silently deleted.
## 6. Still stuck?

Run the unit tests (`npm test`) and include the failing section in a bug report. Tests
use isolated temporary settings and show no toasts. If local execution policy blocks
the test file under Windows PowerShell 5.1, use PowerShell 7 with
`$env:CLAUDENOTIFY_TEST_POWERSHELL='pwsh.exe'; npm test`.
Also include:

```powershell
node --version
$PSVersionTable.PSVersion
Get-Item "$env:USERPROFILE\.claude\settings.json" | Select-Object Length, LastWriteTime
```

---

*ClaudeNotify never changes permission decisions — it notifies only. Duplicate alerts
can still occur if a permission request also generates a delayed permission notification.*

# ClaudeNotify - Development Guidelines

**Project:** Independent Windows desktop notification utility for Claude Code
**Purpose:** Send desktop toast notifications when Claude Code events occur (task completion, permission requests, errors, etc.)

## Architecture Overview (Beginner-Friendly)

ClaudeNotify is built with three main pieces:

1. **Notification Engine** (`src/notification_engine.js`) - The heart of the app. This uses Windows' built-in toast system to show notifications on your desktop.

2. **Hook integration** (`install/install.ps1`, `install/settings_helpers.ps1`) - Creates immutable, hash-verified deployments and safely merges ClaudeNotify-owned hooks into user settings. `src/config.js` contains Node settings helper functions and is not used by the PowerShell installer.

3. **Command-Line Interface** (`src/cli.js`) - Lets you test notifications by running simple commands like `claulenotify notify --type task-completed`.

## Key Files

- `src/notification_engine.js` - Sends Windows toast notifications
- `src/config.js` - Node settings helper functions (not used by the installer)
- `src/cli.js` - Command-line interface
- `src/hooks/` - Event handlers for different Claude Code events
- `install/install.ps1` - Versioned PowerShell installer
- `uninstall/uninstall.ps1` - PowerShell uninstaller script

## Development Rules

1. **Preserve existing config** - Modify only verified ClaudeNotify hook entries; preserve ECC and unrelated settings
2. **Small, focused files** - Each file should do one thing well
3. **No unnecessary dependencies** - Use Windows built-ins where possible
4. **Test on real Windows** - Toast notifications need genuine Windows, not WSL; never test installation against the real profile

## Running Tests

```powershell
# Run unit tests
npm test

# Test a notification (manual test)
node src/cli.js notify --type task-completed --message "Test notification"
```

## Installation

```powershell
# From the project root
.\install\install.ps1
```

## Uninstallation

```powershell
# From the project root
.\uninstall\uninstall.ps1
```

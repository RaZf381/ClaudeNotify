# Installing ClaudeNotify

ClaudeNotify installs per user and adds hooks to that user's Claude Code
`settings.json`. Close active Claude Code sessions before installing or upgrading so
they do not keep using an older hook path.

## Requirements

- Windows 10 build 19041 or later, or Windows 11.
- Node.js 18 or later. The installer records the resolved absolute `node.exe` path.
- Claude Code with user settings support.
- Windows PowerShell 5.1 is the primary installer target. PowerShell 7 is supported
  for testing, but this release has not been runtime-tested under Windows PowerShell
  5.1 in environments where AuthorizationManager blocks script execution.

## Install or upgrade

From the project root, run:

```powershell
.\install\install.ps1
```

The installer validates settings and paths, stages the hook, engine, package metadata
and a hash-bearing ownership manifest, then deploys a new immutable version under:

```text
%LOCALAPPDATA%\ClaudeNotify\versions\v<UTC timestamp>-<unique id>\
```

Only after that version validates does it back up and atomically update
`%USERPROFILE%\.claude\settings.json` to point to the new version. Existing settings,
ECC hooks and unrelated hook entries are preserved. The previous deployments remain
available; normal upgrades retain up to three verified versions and do not remove a
version referenced by the managed user settings. Unknown files are never recursively
deleted.

The install is global to the current Windows user, so hooks apply across their Claude
Code projects. Restart Claude Code after installation. Verify toast delivery with the
manual command below; it displays a real toast.

```powershell
node .\src\cli.js notify --type info --message "Manual toast check"
```

## Transaction and recovery

Each new deployment is written to a unique staging directory, then renamed into its
final version path on the same volume. The active version is never moved or overwritten.
Settings are switched only after the new version is complete and verified. Therefore:

- A crash before the settings replacement leaves the previous hook setting and
  previous deployment in place; a complete or partial unreferenced staging/version
  directory may remain for manual inspection.
- A crash during settings replacement leaves the old or new settings file because the
  helper uses same-directory atomic replacement where Windows supports it. Both target
  versions exist before the replacement begins.
- A crash after replacement leaves the settings pointing at the already verified new
  version. The previous version remains available for recovery.
- A failure detected by the running installer restores the verified original settings
  when they have not been concurrently edited, then removes its uncommitted staging or
  version directory only when ownership and reparse-point checks pass. A fresh install
  also removes newly created empty installation directories. If another process changed
  settings, ClaudeNotify leaves that file untouched and reports the backup path.

Atomicity across settings and deployment filesystems cannot be promised as one
multi-file OS transaction. The design instead keeps both old and new immutable targets
available across the settings switch. A process crash can leave staging debris; the
installer ignores it because it lacks a valid immutable-version manifest. A detected
failure attempts guarded cleanup and reports any recovery directory it cannot safely
remove.

## Uninstall

Preview first if desired:

```powershell
.\uninstall\uninstall.ps1 -WhatIf
```

Then remove ClaudeNotify-owned hooks and verified deployments:

```powershell
.\uninstall\uninstall.ps1
```

The uninstaller validates each version's exact path, manifest, required file list and
SHA-256 hashes. It removes settings entries only when both the event-specific
ClaudeNotify ID and an owned installed hook path match. If settings cannot be parsed,
or ownership cannot be verified, it stops before removing deployment files. Unknown
files and non-empty directories are preserved.

`-RestoreBackup` is a safe recovery option: it restores only ClaudeNotify hook entries
from the most recent ClaudeNotify backup, merging them into current settings. It does
not replace unrelated settings with an older snapshot. Referenced versions are kept.

## Testing

Automated tests use temporary settings and deployment directories and do not show
toasts. See [CONTRIBUTING.md](CONTRIBUTING.md) for test commands and limitations.

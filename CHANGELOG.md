# Changelog

All notable changes to ClaudeNotify are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Fixed
- Use Claude Code's documented `hook_event_name`, StopFailure fields, PermissionRequest `tool_input`, and current Notification subtypes.
- Use one shared hook implementation for installed hooks and CLI hook mode; default notification content is generic.
- Refuse malformed settings files, create verified backups, and atomically replace settings without a UTF-8 BOM.
- Pin Node and PowerShell executable paths, avoid shell-based child execution, and omit credential variables from the PowerShell child environment.
- Require an event-specific ID and the installed hook path when refreshing or removing a hook.
- Replace toast-producing routine tests with mocked delivery and isolated installer/uninstaller integration tests.
- Deploy immutable, manifest- and SHA-256-verified versions before switching Claude Code settings, retaining prior versions for recovery.
- Make uninstall restore only ClaudeNotify hook entries from backups and stop safely when settings or ownership cannot be verified.
- Hide project folder names from notifications unless content opt-in is enabled.

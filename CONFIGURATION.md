# Configuring ClaudeNotify

How ClaudeNotify's hooks map Claude Code events to notifications, and everything you
can tune.

---

## The pipeline

```
Claude Code event ──> claulenotify-hook.js ──> notification_engine.js ──> powershell.exe ──> Windows toast
     (JSON on stdin)      (map + sanitize)        (encode PS script)        (WinRT toast)
```

The hook reads Claude Code's JSON payload from **stdin** and dispatches using
`hook_event_name`. Notification content and the project folder name are hidden by default. Set
`CLAUDENOTIFY_INCLUDE_CONTENT=1` to include short assistant summaries, error details,
and permission descriptions. PowerShell runs by absolute path with an argument array.

## Hook events → notification types

| Claude Code event | Trigger | Notification type | Message source |
|---|---|---|---|
| `Stop` | Main assistant finished responding for this turn | `task-completed` | Generic by default; opt-in uses a short `last_assistant_message` summary |
| `StopFailure` | Turn ended due to an API error | `error-or-failed-response` | Generic by default; opt-in uses `error_details` or `error` |
| `PermissionRequest` | A tool needs a permission decision | `permission-requested` | `tool_name`; opt-in may include `tool_input.description` |
| `Notification` (`permission_prompt`, `idle_prompt`, `elicitation_dialog`, `elicitation_url_dialog`, `agent_needs_input`) | Input is required | `user-input-required` | Generic message |
| `Notification` (`agent_completed`) | A background agent completed | `task-completed` | Generic message |
| `Notification` (`auth_storage_failure`) | Authentication could not be saved | `error-or-failed-response` | Generic message |
| `Notification` (`quota_auto_resume_stale`) | Usage reset while the computer slept; user must resume | `user-input-required` | Generic message |
| `Notification` (`quota_auto_resume_fired`, `quota_auto_resume_disabled`) | Usage-limit auto-resume state | `info` | Generic message |
| `Notification` (other) | Other documented or future subtype | `info` | Generic message |

The quota auto-resume subtypes require Claude Code 2.1.234 or later; `auth_storage_failure`
requires 2.1.288 or later. ClaudeNotify remains generic for unrecognized subtypes.

## Hook behavior and failure handling

- Unknown events do not notify. Malformed JSON and non-object payloads are skipped
  with generic diagnostics that do not include payload text.
- Input is bounded to 1 MiB by bytes; oversized input is skipped without being echoed.
- The installed hooks use `async: true`, so Claude Code runs them in the background
  and does not use their output to change the action that triggered them. A missing
  executable or other launch problem can still produce a Claude Code hook warning.
- Notification delivery can fail or time out; in that case a toast may be missing.
- The hook **never** changes permission decisions — it has no ability to approve or
  deny anything.

## The five notification types

| Type slug | Title shown |
|---|---|
| `task-completed` | Claude Code - Response Complete |
| `permission-requested` | Claude Code - Permission Required |
| `user-input-required` | Claude Code - Input Required |
| `error-or-failed-response` | Claude Code - Error |
| `info` | Claude Code |

When content opt-in is enabled, the project name is derived from the last path segment
of `cwd` and shown at the front of the title. The hook does not read credential or
settings values.

## What you can configure today

ClaudeNotify is deliberately low-configuration ("it just works"). What exists:

### Disable toasts for a single command run

Set `CLAUDENOTIFY_DISABLE=1` in the environment before the hook runs to skip toast delivery.

### Include event text in notifications

Set `CLAUDENOTIFY_INCLUDE_CONTENT=1` to display a short assistant summary, API error
detail, or permission description. This may expose sensitive text on the desktop or
lock screen. The default is off.

### Adjusting timeouts

In `~/.claude/settings.json`, each ClaudeNotify hook entry has `"timeout": 10`
(seconds). You can raise it if your machine is slow to spawn PowerShell.

### Removing specific events

Delete the corresponding event entry from `hooks.<Event>` in `~/.claude/settings.json`.
The uninstaller requires both the exact ClaudeNotify event ID and its installed hook
path before removing an entry.

## What does NOT affect notifications

- Focus Assist / Do-Not-Disturb: toasts are suppressed by Windows, not by us.
- Toasts show "PowerShell" as the app name — that's a limitation of using an
  already-registered AppUserModelID (see TROUBLESHOOTING.md).
- Full-screen apps auto-suppress toasts per Windows toast settings.

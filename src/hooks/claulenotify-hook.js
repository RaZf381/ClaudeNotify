#!/usr/bin/env node
import { pathToFileURL } from 'node:url';
import { sendNotification, NOTIFICATION_TYPES } from '../notification_engine.js';

export const MAX_STDIN_BYTES = 1024 * 1024;
const INCLUDE_CONTENT = process.env.CLAUDENOTIFY_INCLUDE_CONTENT === '1';

function boundedText(value, fallback, max = 150) {
  if (!INCLUDE_CONTENT || typeof value !== 'string' || !value.trim()) return fallback;
  const line = value.split(/\r?\n/).map(part => part.trim()).find(Boolean);
  if (!line) return fallback;
  return line.length > max ? `${line.slice(0, max)}...` : line;
}

/** Process one documented Claude Code hook payload. */
export async function handleHookPayload(input, notify = sendNotification) {
  let payload;
  try {
    payload = JSON.parse(input);
  } catch {
    return { ok: false, reason: 'invalid-json' };
  }
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
    return { ok: false, reason: 'invalid-payload' };
  }

  const event = payload.hook_event_name;
  let type;
  let message;
  switch (event) {
    case 'Stop':
      type = NOTIFICATION_TYPES.TASK_COMPLETED;
      message = boundedText(payload.last_assistant_message, 'Claude finished responding');
      break;
    case 'StopFailure': {
      type = NOTIFICATION_TYPES.ERROR_OR_FAILED_RESPONSE;
      const detail = payload.error_details || payload.error;
      message = boundedText(typeof detail === 'string' ? detail : '', 'Claude encountered an API error');
      break;
    }
    case 'PermissionRequest': {
      type = NOTIFICATION_TYPES.PERMISSION_REQUESTED;
      const toolName = typeof payload.tool_name === 'string' ? payload.tool_name.slice(0, 80) : 'tool';
      const description = INCLUDE_CONTENT && typeof payload.tool_input?.description === 'string'
        ? `: ${payload.tool_input.description.slice(0, 80)}`
        : '';
      message = INCLUDE_CONTENT ? `Permission required: ${toolName}${description}` : 'Claude is waiting for permission';
      break;
    }
    case 'Notification': {
      const subtype = payload.notification_type;
      if (['permission_prompt', 'idle_prompt', 'elicitation_dialog', 'elicitation_url_dialog', 'agent_needs_input'].includes(subtype)) {
        type = NOTIFICATION_TYPES.USER_INPUT_REQUIRED;
        message = 'Claude is waiting for your input';
      } else if (subtype === 'agent_completed') {
        type = NOTIFICATION_TYPES.TASK_COMPLETED;
        message = 'A Claude agent finished';
      } else if (subtype === 'auth_storage_failure') {
        type = NOTIFICATION_TYPES.ERROR_OR_FAILED_RESPONSE;
        message = 'Claude could not save authentication';
      } else if (subtype === 'quota_auto_resume_fired') {
        type = NOTIFICATION_TYPES.INFO;
        message = 'Claude resumed after usage became available';
      } else if (subtype === 'quota_auto_resume_stale') {
        type = NOTIFICATION_TYPES.USER_INPUT_REQUIRED;
        message = 'Claude is waiting for you to resume after a usage reset';
      } else if (subtype === 'quota_auto_resume_disabled') {
        type = NOTIFICATION_TYPES.INFO;
        message = 'Claude stopped waiting for usage to become available';
      } else {
        // Includes auth_success, elicitation_complete/response, quota notices,
        // plugin_notification and future subtypes without exposing their text.
        type = NOTIFICATION_TYPES.INFO;
        message = 'Claude Code notification';
      }
      break;
    }
    default:
      return { ok: true, notified: false, event: typeof event === 'string' ? event : null };
  }

  const projectName = INCLUDE_CONTENT && typeof payload.cwd === 'string'
    ? payload.cwd.split(/[\\/]/).filter(Boolean).at(-1)?.slice(0, 80) ?? null
    : null;
  const delivered = await notify(type, message, projectName);
  return { ok: true, notified: true, delivered: delivered !== false, event, type, message };
}

export async function readBoundedStdin(stream = process.stdin, maxBytes = MAX_STDIN_BYTES) {
  const chunks = [];
  let size = 0;
  for await (const chunk of stream) {
    const buffer = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    if (size + buffer.length > maxBytes) {
      stream.destroy?.();
      return null;
    }
    chunks.push(buffer);
    size += buffer.length;
  }
  return Buffer.concat(chunks, size).toString('utf8');
}

export async function runHook(stream = process.stdin, notify = sendNotification) {
  const input = await readBoundedStdin(stream);
  if (input === null) {
    console.error('[ClaudeNotify] Hook input exceeded the size limit; notification skipped.');
    return;
  }
  if (!input.trim()) return;
  const result = await handleHookPayload(input, notify);
  if (!result.ok) console.error('[ClaudeNotify] Hook input was invalid; notification skipped.');
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  runHook().catch(() => {
    console.error('[ClaudeNotify] Hook failed; notification skipped.');
    process.exitCode = 0;
  });
}

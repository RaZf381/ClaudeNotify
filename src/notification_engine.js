import { execFile } from 'node:child_process';
import { join } from 'node:path';

export const NOTIFICATION_TYPES = Object.freeze({
  TASK_COMPLETED: 'task-completed',
  PERMISSION_REQUESTED: 'permission-requested',
  USER_INPUT_REQUIRED: 'user-input-required',
  ERROR_OR_FAILED_RESPONSE: 'error-or-failed-response',
  INFO: 'info'
});

export const NOTIFICATION_TITLES = Object.freeze({
  [NOTIFICATION_TYPES.TASK_COMPLETED]: 'Claude Code - Response Complete',
  [NOTIFICATION_TYPES.PERMISSION_REQUESTED]: 'Claude Code - Permission Required',
  [NOTIFICATION_TYPES.USER_INPUT_REQUIRED]: 'Claude Code - Input Required',
  [NOTIFICATION_TYPES.ERROR_OR_FAILED_RESPONSE]: 'Claude Code - Error',
  [NOTIFICATION_TYPES.INFO]: 'Claude Code'
});

const values = new Set(Object.values(NOTIFICATION_TYPES));
const MAX_DISPLAY_CHARS = 180;

function cleanText(value) {
  return String(value ?? '')
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, ' ')
    .replace(/[\r\n\t]+/g, ' ')
    .replace(/\s{2,}/g, ' ')
    .trim()
    .slice(0, MAX_DISPLAY_CHARS);
}

function escapeXml(value) {
  return cleanText(value)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

function escapePowerShell(value) {
  return value.replace(/'/g, "''");
}

export function buildToastScript(type, message, projectName = null) {
  if (!values.has(type)) throw new TypeError('Invalid notification type');
  const titleText = projectName
    ? `[${cleanText(projectName)}] ${NOTIFICATION_TITLES[type]}`
    : NOTIFICATION_TITLES[type];
  const title = escapePowerShell(escapeXml(titleText));
  const body = escapePowerShell(escapeXml(message));
  return [
    "$ErrorActionPreference = 'Stop'",
    'try {',
    '  $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]',
    '  $null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]',
    `  $title = '${title}'`,
    `  $message = '${body}'`,
    '  $xml = New-Object Windows.Data.Xml.Dom.XmlDocument',
    `  $xml.LoadXml('<toast><visual><binding template="ToastGeneric"><text>' + $title + '</text><text>' + $message + '</text></binding></visual></toast>')`,
    '  $toast = New-Object Windows.UI.Notifications.ToastNotification -ArgumentList $xml',
    "  $appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\\WindowsPowerShell\\v1.0\\powershell.exe'",
    '  [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show($toast)',
    '  exit 0',
    '} catch {',
    '  exit 1',
    '}'
  ].join('\r\n');
}

export function getPowerShellPath(env = process.env, platform = process.platform) {
  if (platform !== 'win32') return null;
  const root = env.SystemRoot || env.WINDIR || 'C:\\Windows';
  return join(root, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
}

export function getPowerShellEnvironment(source = process.env) {
  const safe = {};
  for (const key of ['SystemRoot', 'WINDIR', 'TEMP', 'TMP', 'USERPROFILE', 'LOCALAPPDATA', 'APPDATA']) {
    if (typeof source[key] === 'string') safe[key] = source[key];
  }
  return safe;
}

export function executePowerShell(script, {
  executable = getPowerShellPath(),
  execFileImpl = execFile,
  timeout = 10000
} = {}) {
  if (!executable) return Promise.reject(new Error('Windows PowerShell is unavailable'));
  const encoded = Buffer.from(script, 'utf16le').toString('base64');
  return new Promise((resolve, reject) => {
    execFileImpl(executable, ['-NoProfile', '-NonInteractive', '-EncodedCommand', encoded], {
      timeout,
      windowsHide: true,
      maxBuffer: 64 * 1024,
      env: getPowerShellEnvironment()
    }, error => error ? reject(error) : resolve());
  });
}

export async function sendNotification(type, message, projectName = null, options = {}) {
  if (!values.has(type)) return false;
  if (process.env.CLAUDENOTIFY_DISABLE === '1') return true;
  try {
    await executePowerShell(buildToastScript(type, message, projectName), options);
    return true;
  } catch {
    // Never log process errors: PowerShell diagnostics may contain user content.
    console.error('[ClaudeNotify] Notification delivery failed.');
    return false;
  }
}

export function isWindows() {
  return process.platform === 'win32';
}

export function log(message) {
  console.error(String(message));
}

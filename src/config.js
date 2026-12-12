/**
 * Node settings helpers retained for library callers. The production installer and
 * uninstaller are PowerShell scripts; this module never installs files by itself.
 */
import { readFileSync, writeFileSync, existsSync, lstatSync, renameSync, copyFileSync, readdirSync, unlinkSync } from 'node:fs';
import { join, basename, dirname, resolve, relative, isAbsolute } from 'node:path';
import { homedir } from 'node:os';
import { createHash } from 'node:crypto';

export const PROJECT_ID = 'claulenotify';
const EVENTS = ['Stop', 'StopFailure', 'PermissionRequest', 'Notification'];
const OWNED_VERSION_FILES = ['package.json', 'notification_engine.js', 'scripts\\claulenotify-hook.js'];

function matchesHookCommand(command, scriptPath) {
  if (typeof command !== 'string') return false;
  const escapedPath = scriptPath.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  return new RegExp(`^(?:"[^"]+"|node)\\s+"${escapedPath}"$`, 'i').test(command);
}

export function getClaudeSettingsPath() {
  return join(process.env.CLAUDE_CONFIG_DIR || join(homedir(), '.claude'), 'settings.json');
}

export function getInstallationPath() {
  return join(process.env.LOCALAPPDATA || join(homedir(), 'AppData', 'Local'), 'ClaudeNotify');
}

function isWithin(root, candidate) {
  const rel = relative(resolve(root), resolve(candidate));
  return rel !== '' && rel !== '..' && !rel.startsWith(`..${process.platform === 'win32' ? '\\' : '/'}`) && !isAbsolute(rel);
}

function verifyVersionHook(hookPath) {
  const root = resolve(getInstallationPath());
  if (!isWithin(join(root, 'versions'), hookPath) || basename(hookPath) !== 'claulenotify-hook.js') return false;
  try {
    const versionDir = dirname(dirname(hookPath));
    const versionsDir = join(root, 'versions');
    const manifestPath = join(versionDir, '.claulenotify-manifest.json');
    const manifest = JSON.parse(readFileSync(manifestPath, 'utf8').replace(/^\uFEFF/, ''));
    if (lstatSync(root).isSymbolicLink() || lstatSync(versionsDir).isSymbolicLink() || lstatSync(versionDir).isSymbolicLink() || lstatSync(join(versionDir, 'scripts')).isSymbolicLink() || lstatSync(manifestPath).isSymbolicLink()) return false;
    if (manifest.product !== 'ClaudeNotify' || manifest.schemaVersion !== 2 || manifest.versionId !== basename(versionDir) || resolve(manifest.installPath) !== resolve(versionDir)) return false;
    if (!Array.isArray(manifest.ownedFiles) || manifest.ownedFiles.length !== OWNED_VERSION_FILES.length) return false;
    for (const rel of OWNED_VERSION_FILES) {
      const record = manifest.ownedFiles.find(entry => entry.path === rel);
      if (!record || !/^[a-f0-9]{64}$/.test(record.sha256)) return false;
      const target = join(versionDir, ...rel.split(/[\\/]/));
      if (lstatSync(target).isSymbolicLink()) return false;
      const digest = createHash('sha256').update(readFileSync(target)).digest('hex');
      if (digest !== record.sha256) return false;
    }
    return true;
  } catch { return false; }
}

function getOwnedHookPaths(settings) {
  const candidates = new Set();
  for (const event of EVENTS) {
    for (const entry of settings?.hooks?.[event] || []) {
      if (entry?.id !== `${PROJECT_ID}-${event}`) continue;
      for (const inner of entry.hooks || []) {
        const match = typeof inner?.command === 'string' && inner.command.match(/^(?:"[^"]+"|node)\s+"([^"]+)"$/i);
        if (match) candidates.add(resolve(match[1]));
      }
    }
  }
  const valid = [...candidates].filter(verifyVersionHook);
  const root = resolve(getInstallationPath());
  const legacy = resolve(join(root, 'scripts', 'claulenotify-hook.js'));
  if (candidates.has(legacy)) {
    try {
      const manifest = JSON.parse(readFileSync(join(root, '.claulenotify-manifest.json'), 'utf8').replace(/^\uFEFF/, ''));
      if (manifest.product === 'ClaudeNotify' && manifest.schemaVersion === 1 && resolve(manifest.installPath) === root && !lstatSync(legacy).isSymbolicLink()) valid.push(legacy);
    } catch { /* Leave an unverified settings entry untouched. */ }
  }
  return [...new Set(valid)];
}

function findInstalledHookPath(settings) {
  const configured = getOwnedHookPaths(settings)[0];
  if (configured) return configured;
  const versions = join(getInstallationPath(), 'versions');
  try {
    return readdirSync(versions, { withFileTypes: true })
      .filter(entry => entry.isDirectory())
      .map(entry => join(versions, entry.name, 'scripts', 'claulenotify-hook.js'))
      .filter(verifyVersionHook)
      .sort((a, b) => b.localeCompare(a))[0] || null;
  } catch { return null; }
}

export function getScriptPath(scriptName, settings = null) {
  if (typeof scriptName !== 'string' || !scriptName || basename(scriptName) !== scriptName) {
    throw new TypeError('scriptName must be a file name');
  }
  const active = findInstalledHookPath(settings || readSettings());
  if (!active) throw new Error('No verified ClaudeNotify deployment is installed; run install/install.ps1.');
  return scriptName === 'claulenotify-hook.js' ? active : join(dirname(dirname(active)), scriptName);
}

export function readSettings() {
  const path = getClaudeSettingsPath();
  if (!existsSync(path)) return null;
  try { return JSON.parse(readFileSync(path, 'utf8').replace(/^\uFEFF/, '')); }
  catch {
    console.error('[Config] Settings file is not valid JSON; no changes were made.');
    throw new Error('Settings file contains invalid JSON');
  }
}

export function writeSettings(settings) {
  const path = getClaudeSettingsPath();
  if (!settings || typeof settings !== 'object' || Array.isArray(settings)) return false;
  const directory = dirname(path);
  if (existsSync(directory) && lstatSync(directory).isSymbolicLink()) return false;
  const temp = `${path}.tmp.${process.pid}.${Date.now()}`;
  try {
    if (existsSync(path) && lstatSync(path).isSymbolicLink()) throw new Error('Refusing to replace a symbolic-link settings file.');
    if (existsSync(path)) {
      const backup = `${path}.backup.${Date.now()}.${process.pid}`;
      copyFileSync(path, backup);
      if (readFileSync(backup).compare(readFileSync(path)) !== 0) throw new Error('Settings backup verification failed');
    }
    writeFileSync(temp, `${JSON.stringify(settings, null, 2)}\n`, { encoding: 'utf8', flag: 'wx' });
    renameSync(temp, path);
    return true;
  } catch (error) {
    console.error('[Config] Settings write failed; review any temporary or backup files before retrying.');
    try { unlinkSync(temp); } catch { /* no temporary file remains */ }
    return false;
  }
}

export function mergeSettings(existingSettings = null) {
  if (existingSettings !== null && (!existingSettings || typeof existingSettings !== 'object' || Array.isArray(existingSettings))) {
    throw new TypeError('Existing settings must be a JSON object');
  }
  const settings = existingSettings || readSettings() || {};
  if (!settings || typeof settings !== 'object' || Array.isArray(settings)) throw new TypeError('Existing settings must be a JSON object');
  const hookPath = findInstalledHookPath(settings);
  if (!hookPath) throw new Error('No verified ClaudeNotify deployment is installed; use install/install.ps1 to create one.');
  const ownedPaths = getOwnedHookPaths(settings);
  const result = { ...settings, hooks: { ...(settings.hooks || {}) } };
  if (Array.isArray(settings.hooks) || typeof result.hooks !== 'object') throw new TypeError('hooks must be an object');
  for (const event of EVENTS) {
    const entries = result.hooks[event] || [];
    if (!Array.isArray(entries)) throw new TypeError(`hooks.${event} must be an array`);
    const kept = entries.filter(entry => !(entry?.id === `${PROJECT_ID}-${event}` && entry.hooks?.some(inner => ownedPaths.some(path => matchesHookCommand(inner?.command, path)))));
    result.hooks[event] = [...kept, {
      id: `${PROJECT_ID}-${event}`,
      matcher: '.*',
      hooks: [{ type: 'command', command: `"${process.execPath}" "${hookPath}"`, timeout: 10, async: true }]
    }];
  }
  return result;
}

export function removeClaudeNotifyHooks(settings) {
  if (!settings || !settings.hooks) return settings;
  if (typeof settings.hooks !== 'object' || Array.isArray(settings.hooks)) throw new TypeError('hooks must be an object');
  const ownedPaths = getOwnedHookPaths(settings);
  const hooks = { ...settings.hooks };
  for (const event of EVENTS) {
    if (!hooks[event]) continue;
    if (!Array.isArray(hooks[event])) throw new TypeError(`hooks.${event} must be an array`);
    hooks[event] = hooks[event].filter(entry => !(entry?.id === `${PROJECT_ID}-${event}` && entry.hooks?.some(inner => ownedPaths.some(path => matchesHookCommand(inner?.command, path)))));
    if (hooks[event].length === 0) delete hooks[event];
  }
  return Object.keys(hooks).length ? { ...settings, hooks } : Object.fromEntries(Object.entries(settings).filter(([key]) => key !== 'hooks'));
}

export function isInstalled(settings) {
  return EVENTS.some(event => (settings?.hooks?.[event] || []).some(entry =>
    entry?.id === `${PROJECT_ID}-${event}` && entry.hooks?.some(inner => getOwnedHookPaths(settings).some(path => matchesHookCommand(inner?.command, path)))
  ));
}

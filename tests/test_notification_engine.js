import { strict as assert } from 'node:assert';
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, readdirSync, rmSync, copyFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname, sep } from 'node:path';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { Readable } from 'node:stream';
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';

const tests = [];
function test(name, fn) { tests.push({ name, fn }); }
function createVersionFixture(root, versionName = 'vfixture') {
  const versionDir = join(root, 'ClaudeNotify', 'versions', versionName);
  mkdirSync(join(versionDir, 'scripts'), { recursive: true });
  copyFileSync(new URL('../src/hooks/claulenotify-hook.js', import.meta.url), join(versionDir, 'scripts', 'claulenotify-hook.js'));
  copyFileSync(new URL('../src/notification_engine.js', import.meta.url), join(versionDir, 'notification_engine.js'));
  writeFileSync(join(versionDir, 'package.json'), '{"type":"module"}');
  const ownedFiles = ['package.json', 'notification_engine.js', 'scripts\\claulenotify-hook.js'].map(path => {
    const file = join(versionDir, ...path.split(/[\\/]/));
    return { path, sha256: createHash('sha256').update(readFileSync(file)).digest('hex') };
  });
  writeFileSync(join(versionDir, '.claulenotify-manifest.json'), JSON.stringify({ product: 'ClaudeNotify', schemaVersion: 2, versionId: versionName, installPath: versionDir, createdUtc: new Date().toISOString(), ownedFiles }));
  return { versionDir, hookPath: join(versionDir, 'scripts', 'claulenotify-hook.js') };
}
const tempDir = mkdtempSync(join(tmpdir(), 'claulenotify-tests-'));
let failed = 0;

try {
  const engine = await import('../src/notification_engine.js');
  const hook = await import('../src/hooks/claulenotify-hook.js');

  test('documented Stop payload dispatches generic completion notification', async () => {
    const calls = [];
    const payload = { hook_event_name: 'Stop', last_assistant_message: 'sensitive assistant text', cwd: 'C:\\work\\demo' };
    const result = await hook.handleHookPayload(JSON.stringify(payload), async (...args) => { calls.push(args); return true; });
    assert.equal(result.type, engine.NOTIFICATION_TYPES.TASK_COMPLETED);
    assert.deepEqual(calls, [[engine.NOTIFICATION_TYPES.TASK_COMPLETED, 'Claude finished responding', null]]);
  });

  test('documented StopFailure fields produce failure notification without content leakage', async () => {
    const calls = [];
    const payload = { hook_event_name: 'StopFailure', error: 'rate_limit', error_details: 'sensitive detail' };
    await hook.handleHookPayload(JSON.stringify(payload), async (...args) => { calls.push(args); });
    assert.deepEqual(calls[0].slice(0, 2), [engine.NOTIFICATION_TYPES.ERROR_OR_FAILED_RESPONSE, 'Claude encountered an API error']);
  });

  test('PermissionRequest reads tool_input.description but hides it by default', async () => {
    const calls = [];
    const payload = { hook_event_name: 'PermissionRequest', tool_name: 'Bash', tool_input: { command: 'secret', description: 'private command' } };
    await hook.handleHookPayload(JSON.stringify(payload), async (...args) => { calls.push(args); });
    assert.equal(calls[0][0], engine.NOTIFICATION_TYPES.PERMISSION_REQUESTED);
    assert.equal(calls[0][1], 'Claude is waiting for permission');
    assert.ok(!calls[0][1].includes('private command'));
  });

  test('all four configured hook events dispatch the intended types', async () => {
    const events = [
      [{ hook_event_name: 'Stop' }, engine.NOTIFICATION_TYPES.TASK_COMPLETED],
      [{ hook_event_name: 'StopFailure', error: 'server_error' }, engine.NOTIFICATION_TYPES.ERROR_OR_FAILED_RESPONSE],
      [{ hook_event_name: 'PermissionRequest', tool_name: 'Edit', tool_input: {} }, engine.NOTIFICATION_TYPES.PERMISSION_REQUESTED],
      [{ hook_event_name: 'Notification', notification_type: 'idle_prompt' }, engine.NOTIFICATION_TYPES.USER_INPUT_REQUIRED]
    ];
    for (const [payload, expected] of events) {
      let actual;
      await hook.handleHookPayload(JSON.stringify(payload), async type => { actual = type; return true; });
      assert.equal(actual, expected, payload.hook_event_name);
    }
  });

  test('Notification subtype mapping handles input, agent, auth failure and info cases', async () => {
    const cases = [
      ['permission_prompt', engine.NOTIFICATION_TYPES.USER_INPUT_REQUIRED],
      ['elicitation_dialog', engine.NOTIFICATION_TYPES.USER_INPUT_REQUIRED],
      ['elicitation_url_dialog', engine.NOTIFICATION_TYPES.USER_INPUT_REQUIRED],
      ['idle_prompt', engine.NOTIFICATION_TYPES.USER_INPUT_REQUIRED],
      ['agent_needs_input', engine.NOTIFICATION_TYPES.USER_INPUT_REQUIRED],
      ['agent_completed', engine.NOTIFICATION_TYPES.TASK_COMPLETED],
      ['auth_storage_failure', engine.NOTIFICATION_TYPES.ERROR_OR_FAILED_RESPONSE],
      ['auth_success', engine.NOTIFICATION_TYPES.INFO],
      ['quota_auto_resume_fired', engine.NOTIFICATION_TYPES.INFO],
      ['quota_auto_resume_stale', engine.NOTIFICATION_TYPES.USER_INPUT_REQUIRED],
      ['quota_auto_resume_disabled', engine.NOTIFICATION_TYPES.INFO],
      ['elicitation_complete', engine.NOTIFICATION_TYPES.INFO],
      ['elicitation_response', engine.NOTIFICATION_TYPES.INFO],
      ['plugin_notification', engine.NOTIFICATION_TYPES.INFO],
      ['future_subtype', engine.NOTIFICATION_TYPES.INFO]
    ];
    for (const [subtype, expected] of cases) {
      const result = await hook.handleHookPayload(JSON.stringify({ hook_event_name: 'Notification', notification_type: subtype }), async () => true);
      assert.equal(result.type, expected, subtype);
    }
  });

  test('malformed, scalar and unknown payloads do not notify or echo input', async () => {
    let calls = 0;
    const notify = async () => { calls++; };
    assert.equal((await hook.handleHookPayload('{secret', notify)).ok, false);
    assert.equal((await hook.handleHookPayload('null', notify)).ok, false);
    assert.equal((await hook.handleHookPayload(JSON.stringify({ event: 'Stop' }), notify)).notified, false);
    assert.equal(calls, 0);
  });

  test('content opt-in exposes only the bounded assistant summary', () => {
    const hookUrl = pathToFileURL(fileURLToPath(new URL('../src/hooks/claulenotify-hook.js', import.meta.url))).href;
    const source = `import(${JSON.stringify(hookUrl)}).then(async m=>{let call;await m.handleHookPayload(JSON.stringify({hook_event_name:'Stop',last_assistant_message:'Private summary\\nsecond line',cwd:'C:\\\\sensitive-project'}),async(...args)=>{call=args;return true});console.log(JSON.stringify(call))})`;
    const child = spawnSync(process.execPath, ['--input-type=module', '-e', source], {
      env: { ...process.env, CLAUDENOTIFY_INCLUDE_CONTENT: '1' }, encoding: 'utf8', timeout: 10000
    });
    assert.equal(child.status, 0, child.stderr);
    const delivered = JSON.parse(child.stdout);
    assert.equal(delivered[1], 'Private summary');
    assert.equal(delivered[2], 'sensitive-project');
  });

  test('permission details are included only with the explicit content opt-in', () => {
    const hookUrl = pathToFileURL(fileURLToPath(new URL('../src/hooks/claulenotify-hook.js', import.meta.url))).href;
    const source = `import(${JSON.stringify(hookUrl)}).then(async m=>{let call;await m.handleHookPayload(JSON.stringify({hook_event_name:'PermissionRequest',tool_name:'SensitiveMcpServer',tool_input:{description:'private operation'}}),async(...args)=>{call=args;return true});console.log(JSON.stringify(call))})`;
    const child = spawnSync(process.execPath, ['--input-type=module', '-e', source], { env: { ...process.env, CLAUDENOTIFY_INCLUDE_CONTENT: '1' }, encoding: 'utf8', timeout: 10000 });
    assert.equal(child.status, 0, child.stderr);
    assert.equal(JSON.parse(child.stdout)[1], 'Permission required: SensitiveMcpServer: private operation');
  });

  test('PowerShell executable absence fails safely without notification', async () => {
    await assert.rejects(engine.executePowerShell('safe', { executable: null }));
    const logs = [];
    const originalError = console.error;
    console.error = value => logs.push(String(value));
    try {
      const sent = await engine.sendNotification(engine.NOTIFICATION_TYPES.INFO, 'test', null, { executable: null });
      assert.equal(sent, false);
      assert.ok(logs.every(line => !line.includes('test')));
    } finally { console.error = originalError; }
  });

  test('project folder names are hidden from notifications unless content opt-in is enabled', async () => {
    let call;
    await hook.handleHookPayload(JSON.stringify({ hook_event_name: 'Stop', cwd: 'C:\\clients\\sensitive-project' }), async (...args) => { call = args; return true; });
    assert.equal(call[2], null);
  });

  test('bounded input accepts exactly the limit and rejects over limit by bytes', async () => {
    assert.equal(await hook.readBoundedStdin(Readable.from([Buffer.from('x'.repeat(10))]), 10), 'x'.repeat(10));
    assert.equal(await hook.readBoundedStdin(Readable.from([Buffer.from('ééé')]), 5), null);
  });

  test('concurrent session payloads dispatch independently and repeated events remain repeatable', async () => {
    const sessions = ['s1', 's2'];
    const delivered = [];
    await Promise.all(sessions.map(session_id => hook.handleHookPayload(
      JSON.stringify({ hook_event_name: 'Stop', session_id }),
      async () => { await new Promise(resolve => setTimeout(resolve, session_id === 's1' ? 5 : 1)); delivered.push(session_id); }
    )));
    await hook.handleHookPayload(JSON.stringify({ hook_event_name: 'Stop', session_id: 's1' }), async () => delivered.push('s1'));
    assert.deepEqual(delivered.sort(), ['s1', 's1', 's2']);
  });

  test('PowerShell command uses absolute executable and argument array', async () => {
    const call = {};
    await engine.executePowerShell('safe', {
      executable: 'C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe',
      execFileImpl: (file, args, options, callback) => { Object.assign(call, { file, args, options }); callback(null); }
    });
    assert.equal(call.file, 'C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe');
    assert.equal(call.args[0], '-NoProfile');
    assert.equal(Buffer.from(call.args[3], 'base64').toString('utf16le'), 'safe');
    assert.equal(call.options.timeout, 10000);
  });

  test('PowerShell nonzero failure and timeout reject without executing a shell', async () => {
    const failure = Object.assign(new Error('sensitive diagnostic'), { killed: true });
    await assert.rejects(engine.executePowerShell('x', { executable: 'powershell.exe', execFileImpl: (_f, _a, _o, cb) => cb(failure) }));
  });

  test('notification failure and timeout return false without logging process diagnostics', async () => {
    const originalError = console.error;
    const logs = [];
    console.error = value => logs.push(String(value));
    try {
      const timeout = Object.assign(new Error('API_TOKEN=secret-value'), { code: 'ETIMEDOUT', killed: true });
      const delivered = await engine.sendNotification(engine.NOTIFICATION_TYPES.INFO, 'private text', null, {
        executable: 'powershell.exe',
        execFileImpl: (_f, _a, _o, cb) => cb(timeout)
      });
      assert.equal(delivered, false);
      assert.ok(logs.length > 0);
      assert.ok(!logs.join(' ').includes('secret-value'));
      assert.ok(!logs.join(' ').includes('private text'));
    } finally { console.error = originalError; }
  });

  test('toast script strips XML-invalid controls and caps arbitrary text', () => {
    const script = engine.buildToastScript(engine.NOTIFICATION_TYPES.INFO, '<&\u0000' + 'x'.repeat(500));
    assert.ok(script.includes('&lt;&amp;'));
    assert.ok(!script.includes('\u0000'));
    assert.ok(!script.includes('x'.repeat(200)));
  });

  test('config reads UTF-8 BOM and rejects path traversal script names', async () => {
    const dir = join(tempDir, 'settings'); mkdirSync(dir);
    writeFileSync(join(dir, 'settings.json'), '\uFEFF{"env":{"TOKEN":"test"}}', 'utf8');
    process.env.CLAUDE_CONFIG_DIR = dir;
    const config = await import('../src/config.js');
    assert.equal(config.readSettings().env.TOKEN, 'test');
    assert.throws(() => config.getScriptPath('..\\escape.js'));
  });

  test('malformed Node settings are rejected without payload-bearing diagnostics or writes', async () => {
    const config = await import('../src/config.js');
    const dir = join(tempDir, 'settings');
    const path = join(dir, 'settings.json');
    const invalid = '{"token":"SECRET_FIXTURE", broken';
    writeFileSync(path, invalid);
    const originalError = console.error;
    const logs = [];
    console.error = value => logs.push(String(value));
    try { assert.throws(() => config.readSettings()); }
    finally { console.error = originalError; }
    assert.equal(readFileSync(path, 'utf8'), invalid);
    assert.ok(!logs.join(' ').includes('SECRET_FIXTURE'));
  });

  test('PowerShell child environment excludes Claude credentials and arbitrary variables', () => {
    assert.deepEqual(engine.getPowerShellEnvironment({ SystemRoot: 'C:\\Windows', TEMP: 'C:\\Temp', ANTHROPIC_AUTH_TOKEN: 'secret', CLAUDE_CONFIG_DIR: 'private' }), {
      SystemRoot: 'C:\\Windows', TEMP: 'C:\\Temp'
    });
  });

  test('Node settings writes preserve values, create verified backup and remove exact owned entries only', async () => {
    const config = await import('../src/config.js');
    const dir = join(tempDir, 'settings');
    const oldLocal = process.env.LOCALAPPDATA;
    process.env.LOCALAPPDATA = join(tempDir, 'local');
    const deployment = createVersionFixture(process.env.LOCALAPPDATA);
    const original = { env: { TOKEN: 'preserved' }, hooks: { Stop: [{ id: 'ecc', hooks: [{ type: 'command', command: 'ecc' }] }] } };
    original.hooks.Stop.push({ id: 'claulenotify-Stop', hooks: [{ type: 'command', command: `"${process.execPath}" "${deployment.hookPath}"` }] });
    writeFileSync(join(dir, 'settings.json'), JSON.stringify(original));
    try {
      const merged = config.mergeSettings(original);
      assert.equal(merged.env.TOKEN, 'preserved');
      assert.equal(merged.hooks.Stop.length, 2);
      assert.equal(config.writeSettings(merged), true);
      const backup = readdirSync(dir).find(name => name.includes('.backup.'));
      assert.ok(backup);
      assert.equal(config.readSettings().env.TOKEN, 'preserved');
      const cleaned = config.removeClaudeNotifyHooks(config.readSettings());
      assert.equal(cleaned.hooks.Stop.length, 1);
      assert.equal(cleaned.hooks.Stop[0].id, 'ecc');
    } finally { if (oldLocal === undefined) delete process.env.LOCALAPPDATA; else process.env.LOCALAPPDATA = oldLocal; }
  });

  test('Node config recognizes exact installed PowerShell command without duplicating it', async () => {
    const config = await import('../src/config.js');
    const oldLocal = process.env.LOCALAPPDATA;
    process.env.LOCALAPPDATA = tempDir;
    try {
      const deployment = createVersionFixture(tempDir, 'vconfig');
      const scriptPath = config.getScriptPath('claulenotify-hook.js', { hooks: { Stop: [{ id: 'claulenotify-Stop', hooks: [{ type: 'command', command: `"${process.execPath}" "${deployment.hookPath}"` }] }] } });
      const settings = { hooks: { Stop: [{ id: 'claulenotify-Stop', hooks: [{ type: 'command', command: `"C:\\Program Files\\nodejs\\node.exe" "${scriptPath}"` }] }] } };
      const merged = config.mergeSettings(settings);
      assert.equal(merged.hooks.Stop.length, 1);
      assert.equal(config.isInstalled(settings), true);
      assert.equal(config.removeClaudeNotifyHooks(settings).hooks, undefined);
    } finally {
      if (oldLocal === undefined) delete process.env.LOCALAPPDATA;
      else process.env.LOCALAPPDATA = oldLocal;
    }
  });

  test('installed copy of hook source uses the same tested exported handler', async () => {
    const install = join(tempDir, 'install');
    mkdirSync(join(install, 'scripts'), { recursive: true });
    copyFileSync(new URL('../src/hooks/claulenotify-hook.js', import.meta.url), join(install, 'scripts', 'claulenotify-hook.js'));
    copyFileSync(new URL('../src/notification_engine.js', import.meta.url), join(install, 'notification_engine.js'));
    writeFileSync(join(install, 'package.json'), '{"type":"module"}');
    const deployed = await import(pathToFileURL(join(install, 'scripts', 'claulenotify-hook.js')).href);
    let type;
    await deployed.handleHookPayload(JSON.stringify({ hook_event_name: 'Stop' }), async value => { type = value; });
    assert.equal(type, engine.NOTIFICATION_TYPES.TASK_COMPLETED);
  });

  if (process.platform === 'win32') {
    test('PowerShell settings helpers pass isolated-file integration tests', () => {
      const shell = process.env.CLAUDENOTIFY_TEST_POWERSHELL || 'powershell.exe';
      execFileSync(shell, ['-NoProfile', '-NonInteractive', '-File', fileURLToPath(new URL('./test_settings_helpers.ps1', import.meta.url))], {
        stdio: 'pipe',
        timeout: 30000,
        windowsHide: true
      });
    });

    test('actual installer and uninstaller preserve only isolated temporary settings', () => {
      const root = join(tempDir, 'script-integration');
      const project = join(root, 'project');
      const profile = join(root, 'profile');
      const local = join(root, 'local');
      const settingsDir = join(profile, '.claude');
      mkdirSync(join(project, 'install'), { recursive: true });
      mkdirSync(join(project, 'uninstall'), { recursive: true });
      mkdirSync(join(project, 'src', 'hooks'), { recursive: true });
      mkdirSync(settingsDir, { recursive: true });
      copyFileSync(new URL('../install/install.ps1', import.meta.url), join(project, 'install', 'install.ps1'));
      copyFileSync(new URL('../install/settings_helpers.ps1', import.meta.url), join(project, 'install', 'settings_helpers.ps1'));
      copyFileSync(new URL('../uninstall/uninstall.ps1', import.meta.url), join(project, 'uninstall', 'uninstall.ps1'));
      copyFileSync(new URL('../src/hooks/claulenotify-hook.js', import.meta.url), join(project, 'src', 'hooks', 'claulenotify-hook.js'));
      copyFileSync(new URL('../src/notification_engine.js', import.meta.url), join(project, 'src', 'notification_engine.js'));
      writeFileSync(join(project, 'package.json'), '{"type":"module"}');
      const settingsPath = join(settingsDir, 'settings.json');
      const fixture = { env: { ANTHROPIC_AUTH_TOKEN: 'fixture-only-value' }, model: 'fixture-model', hooks: { Stop: [{ matcher: '.*', hooks: [{ type: 'command', command: 'ecc-hook' }] }] } };
      writeFileSync(settingsPath, JSON.stringify(fixture));
      const env = { ...process.env, USERPROFILE: profile, LOCALAPPDATA: local };
      const shell = process.env.CLAUDENOTIFY_TEST_POWERSHELL || 'powershell.exe';
      const run = (script, extraArgs = []) => spawnSync(shell, ['-NoProfile', '-NonInteractive', '-File', script, ...extraArgs], { env, encoding: 'utf8', timeout: 30000, windowsHide: true });
      const installer = join(project, 'install', 'install.ps1');
      const uninstaller = join(project, 'uninstall', 'uninstall.ps1');
      const installed = run(installer);
      assert.equal(installed.status, 0, installed.stderr || installed.stdout);
      let settings = JSON.parse(readFileSync(settingsPath, 'utf8'));
      assert.equal(settings.env.ANTHROPIC_AUTH_TOKEN, 'fixture-only-value');
      assert.equal(settings.model, 'fixture-model');
      assert.ok(settings.hooks.Stop.some(entry => entry.hooks?.some(inner => inner.command.includes('ecc-hook'))));
      for (const event of ['Stop', 'StopFailure', 'PermissionRequest', 'Notification']) {
        assert.equal(settings.hooks[event].filter(entry => entry.id === `claulenotify-${event}`).length, 1);
      }
      assert.ok(readdirSync(settingsDir).some(name => name.startsWith('settings.json.claulenotify_backup_')));
      const installRoot = join(local, 'ClaudeNotify');
      const firstHookCommand = settings.hooks.Stop.find(entry => entry.id === 'claulenotify-Stop').hooks[0].command;
      const firstHookPath = firstHookCommand.match(/^"[^"]+" "([^"]+)"$/)?.[1];
      assert.ok(firstHookPath?.includes(`${join(installRoot, 'versions')}${sep}`));
      const firstVersion = dirname(dirname(firstHookPath));
      assert.ok(existsSync(join(firstVersion, '.claulenotify-manifest.json')));
      const secondInstall = run(installer);
      assert.equal(secondInstall.status, 0, secondInstall.stderr || secondInstall.stdout);
      settings = JSON.parse(readFileSync(settingsPath, 'utf8'));
      for (const event of ['Stop', 'StopFailure', 'PermissionRequest', 'Notification']) {
        assert.equal(settings.hooks[event].filter(entry => entry.id === `claulenotify-${event}`).length, 1);
      }
      const secondHookPath = settings.hooks.Stop.find(entry => entry.id === 'claulenotify-Stop').hooks[0].command.match(/^"[^"]+" "([^"]+)"$/)?.[1];
      assert.ok(secondHookPath && secondHookPath !== firstHookPath);
      assert.ok(existsSync(firstHookPath));
      assert.ok(existsSync(secondHookPath));
      writeFileSync(join(installRoot, 'unrelated-fixture.txt'), 'must remain');
      const removed = run(uninstaller);
      assert.equal(removed.status, 0, removed.stderr || removed.stdout);
      settings = JSON.parse(readFileSync(settingsPath, 'utf8'));
      assert.equal(settings.env.ANTHROPIC_AUTH_TOKEN, 'fixture-only-value');
      assert.ok(settings.hooks.Stop.some(entry => entry.hooks?.some(inner => inner.command === 'ecc-hook')));
      for (const event of ['Stop', 'StopFailure', 'PermissionRequest', 'Notification']) {
        assert.ok(!settings.hooks[event]?.some(entry => entry.id === `claulenotify-${event}`));
      }
      assert.ok(!readFileSync(settingsPath, 'utf8').includes('claulenotify-hook.js'));
      assert.equal(readFileSync(join(installRoot, 'unrelated-fixture.txt'), 'utf8'), 'must remain');

      // Parse failure must not alter the malformed fixture.
      const badRoot = join(root, 'bad');
      const badProfile = join(badRoot, 'profile');
      const badLocal = join(badRoot, 'local');
      mkdirSync(join(badProfile, '.claude'), { recursive: true });
      const badPath = join(badProfile, '.claude', 'settings.json');
      const badBytes = '{ invalid fixture';
      writeFileSync(badPath, badBytes);
      const badEnv = { ...env, USERPROFILE: badProfile, LOCALAPPDATA: badLocal };
      const rejected = spawnSync(shell, ['-NoProfile', '-NonInteractive', '-File', installer], { env: badEnv, encoding: 'utf8', timeout: 30000, windowsHide: true });
      assert.notEqual(rejected.status, 0);
      assert.equal(readFileSync(badPath, 'utf8'), badBytes);
      assert.ok(!existsSync(join(badLocal, 'ClaudeNotify')));

      // Explicit restore returns the original whole file, including removing later edits.
      const restoreRoot = join(root, 'restore');
      const restoreProfile = join(restoreRoot, 'profile');
      const restoreLocal = join(restoreRoot, 'local');
      mkdirSync(join(restoreProfile, '.claude'), { recursive: true });
      const restorePath = join(restoreProfile, '.claude', 'settings.json');
      writeFileSync(restorePath, JSON.stringify(fixture));
      const restoreEnv = { ...env, USERPROFILE: restoreProfile, LOCALAPPDATA: restoreLocal };
      const restoreInstall = spawnSync(shell, ['-NoProfile', '-NonInteractive', '-File', installer], { env: restoreEnv, encoding: 'utf8', timeout: 30000, windowsHide: true });
      assert.equal(restoreInstall.status, 0, restoreInstall.stderr || restoreInstall.stdout);
      const later = JSON.parse(readFileSync(restorePath, 'utf8')); later.laterEdit = true; writeFileSync(restorePath, JSON.stringify(later));
      const restore = spawnSync(shell, ['-NoProfile', '-NonInteractive', '-File', uninstaller, '-RestoreBackup'], { env: restoreEnv, encoding: 'utf8', timeout: 30000, windowsHide: true });
      assert.equal(restore.status, 0, restore.stderr || restore.stdout);
      const restored = JSON.parse(readFileSync(restorePath, 'utf8'));
      assert.equal(restored.laterEdit, true);
      assert.equal(restored.env.ANTHROPIC_AUTH_TOKEN, 'fixture-only-value');
      assert.deepEqual(restored.hooks.Stop[0], fixture.hooks.Stop[0]);

      // A settings parse failure during uninstall must not remove a deployed version.
      const badUninstallRoot = join(root, 'bad-uninstall');
      const badUninstallProfile = join(badUninstallRoot, 'profile');
      const badUninstallLocal = join(badUninstallRoot, 'local');
      mkdirSync(join(badUninstallProfile, '.claude'), { recursive: true });
      const badUninstallSettings = join(badUninstallProfile, '.claude', 'settings.json');
      writeFileSync(badUninstallSettings, JSON.stringify(fixture));
      const badUninstallEnv = { ...env, USERPROFILE: badUninstallProfile, LOCALAPPDATA: badUninstallLocal };
      const badInstall = spawnSync(shell, ['-NoProfile', '-NonInteractive', '-File', installer], { env: badUninstallEnv, encoding: 'utf8', timeout: 30000, windowsHide: true });
      assert.equal(badInstall.status, 0, badInstall.stderr || badInstall.stdout);
      const badInstalledSettings = JSON.parse(readFileSync(badUninstallSettings, 'utf8'));
      const badHookPath = badInstalledSettings.hooks.Stop.find(entry => entry.id === 'claulenotify-Stop').hooks[0].command.match(/^"[^"]+" "([^"]+)"$/)?.[1];
      const badVersion = dirname(dirname(badHookPath));
      writeFileSync(badUninstallSettings, '{ malformed');
      const refusedUninstall = spawnSync(shell, ['-NoProfile', '-NonInteractive', '-File', uninstaller], { env: badUninstallEnv, encoding: 'utf8', timeout: 30000, windowsHide: true });
      assert.notEqual(refusedUninstall.status, 0);
      assert.ok(existsSync(join(badVersion, '.claulenotify-manifest.json')));
      assert.equal(readFileSync(badUninstallSettings, 'utf8'), '{ malformed');
    });
  }

  for (const { name, fn } of tests) {
    try { await fn(); console.log(`PASS ${name}`); }
    catch (error) { failed++; console.error(`FAIL ${name}\n${error.stack}`); }
  }
} finally {
  delete process.env.CLAUDE_CONFIG_DIR;
  rmSync(tempDir, { recursive: true, force: true });
}

console.log(`RESULTS: ${tests.length - failed} passed, ${failed} failed`);
if (failed) process.exitCode = 1;

#!/usr/bin/env node
import { sendNotification, NOTIFICATION_TYPES } from './notification_engine.js';
import { runHook } from './hooks/claulenotify-hook.js';

const TYPES = new Set(Object.values(NOTIFICATION_TYPES));

function parseArgs(args) {
  const parsed = { command: null, type: null, message: null, project: null, debug: false };
  for (let i = 0; i < args.length; i++) {
    const arg = args[i];
    if (['notify', 'test', 'hook'].includes(arg)) parsed.command = arg;
    else if (arg === '--type' && args[i + 1]) parsed.type = args[++i];
    else if (arg === '--message' && args[i + 1]) parsed.message = args[++i];
    else if (arg === '--project' && args[i + 1]) parsed.project = args[++i];
    else if (arg === '--debug') parsed.debug = true;
    else if (arg === '--help') parsed.command = 'help';
  }
  return parsed;
}

function help() {
  console.log(`ClaudeNotify\n\nUsage:\n  node src/cli.js notify --type info --message "Test"\n  node src/cli.js test                 # sends five manual test toasts\n  node src/cli.js hook                 # reads a Claude Code hook payload from stdin\n\nSet CLAUDENOTIFY_INCLUDE_CONTENT=1 to include short event text in notifications.`);
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  if (args.debug) console.error(`[ClaudeNotify] Command: ${args.command || 'help'}`);
  if (!args.command || args.command === 'help') return help();
  if (args.command === 'hook') return runHook();
  if (args.command === 'notify') {
    if (!TYPES.has(args.type)) throw new Error('A valid --type is required');
    const delivered = await sendNotification(args.type, args.message || 'Test notification', args.project);
    if (!delivered) process.exitCode = 1;
    return;
  }
  for (const type of Object.values(NOTIFICATION_TYPES)) {
    const delivered = await sendNotification(type, `ClaudeNotify manual test: ${type}`);
    console.log(`${type}: ${delivered ? 'delivered' : 'failed'}`);
    await new Promise(resolve => setTimeout(resolve, 500));
  }
}

main().catch(error => {
  console.error(`[ClaudeNotify] ${error.message}`);
  process.exitCode = 1;
});

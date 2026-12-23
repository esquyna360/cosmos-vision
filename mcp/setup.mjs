import { execFile, execFileSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { DeskClient } from './client.js';

const run = promisify(execFile);
const root = fileURLToPath(new URL('..', import.meta.url));
const app = `${root}build/Cosmos Vision.app`;
const serverScript = `${root}mcp/server.js`;
const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const ifNotListed = `If it is not in the list, press "+" and choose ${app} (Command + Shift + G lets you paste the path).`;
const human = {
  accessibility: 'The user must turn on "Cosmos Vision" in System Settings > Privacy & Security > Accessibility. The pane is open. ' + ifNotListed,
  screen_recording: 'The user must turn on "Cosmos Vision" in System Settings > Privacy & Security > Screen & System Audio Recording. The pane is open. Any "Quit & Reopen" button is safe to press. ' + ifNotListed,
  microphone: 'The user must press Allow in the microphone dialog, or turn on "Cosmos Vision" in System Settings > Privacy & Security > Microphone.',
  voice_model: 'Nothing to do: the voice model is downloading (~600 MB). Run setup again to keep waiting.'
};
const order = Object.keys(human);
const isDone = (value) => value === 'granted' || value === 'ready';

async function ask(cmd, args = {}) {
  const desk = new DeskClient();
  try { return await desk.call(cmd, args); } finally { desk.close(); }
}

async function appState() {
  const state = await ask('setup').catch(() => null);
  return state?.voice_model ? state : null;
}

async function appIsRunning() {
  return run('/usr/bin/pgrep', ['-x', 'CosmosVision']).then(() => true, () => false);
}

async function openApp() {
  await run('/usr/bin/open', [app]);
  for (let tries = 0; tries < 40; tries += 1) {
    const state = await appState();
    if (state) return state;
    await pause(250);
  }
  throw new Error('The app did not answer after opening.');
}

async function restartApp() {
  await run('/usr/bin/pkill', ['-x', 'CosmosVision']).catch(() => {});
  while (await appIsRunning()) await pause(200);
  return openApp();
}

async function claudeState() {
  try {
    await run('claude', ['auth', 'status']);
    return { ok: true };
  } catch (error) {
    return { ok: false, fix: error.code === 'ENOENT' ? 'Install Claude Code: curl -fsSL https://claude.ai/install.sh | bash' : 'The user must log in: claude auth login' };
  }
}

async function claudeToolsPointHere() {
  return run('claude', ['mcp', 'get', 'cosmos-vision']).then(({ stdout }) => stdout.includes(serverScript), () => false);
}

function nodeForClaude() {
  const own = `${root}.runtime/node/bin/node`;
  return existsSync(own) ? own : 'node';
}

export async function connectClaude() {
  if (await claudeToolsPointHere()) return;
  await run('claude', ['mcp', 'remove', '-s', 'user', 'cosmos-vision']).catch(() => {});
  await run('claude', ['mcp', 'add', '-s', 'user', 'cosmos-vision', '--', nodeForClaude(), serverScript]);
}

async function brainIsRunning() {
  return run('/usr/bin/pgrep', ['-f', 'node voice/brain.mjs']).then(() => true, () => false);
}

export async function doctor() {
  const [claude, state, brain, tools] = await Promise.all([claudeState(), appState(), brainIsRunning(), claudeToolsPointHere()]);
  const checks = [
    { name: 'claude_login', ...claude },
    { name: 'app', ok: Boolean(state), ...(state ? { version: state.version } : { fix: 'node mcp/cli.mjs setup' }) },
    { name: 'installed_copy', ok: Boolean(state) && `${state.folder}/` === root, ...(state && `${state.folder}/` !== root ? { fix: `Another copy is running from ${state.folder}. Quit it, then run setup.` } : {}) },
    { name: 'brain', ok: brain, ...(brain ? {} : { fix: 'The app starts it. See ~/Library/Logs/CosmosVision/brain.log' }) },
    ...order.map((name) => {
      const value = state?.[name] ?? 'unknown';
      return { name, ok: isDone(value), state: value, ...(isDone(value) ? {} : { fix: value === 'needs_restart' ? 'node mcp/cli.mjs setup' : human[name] }) };
    }),
    { name: 'claude_code_tools', ok: tools, optional: true, ...(tools ? {} : { fix: 'node mcp/cli.mjs setup --tools' }) }
  ];
  return { ready: checks.every((check) => check.ok || check.optional), language: state?.language, checks };
}

async function waitFor(name, deadline) {
  let state = await appState() ?? await openApp();
  if (isDone(state[name])) return true;
  if (state[name] !== 'needs_restart') {
    await ask('setup', { ask: name });
    console.log(`\n[${name}] ${human[name]}`);
  }
  while (Date.now() < deadline) {
    state = await appState() ?? (await appIsRunning() ? state : await openApp());
    if (state[name] === 'needs_restart') state = await restartApp();
    if (isDone(state[name])) { console.log(`[${name}] ok`); return true; }
    if (String(state[name]).startsWith('failed')) { console.log(`[${name}] ${state[name]}`); return false; }
    await pause(1500);
  }
  return false;
}

function forgetPermissions() {
  for (const service of ['Accessibility', 'ScreenCapture']) execFileSync('/usr/bin/tccutil', ['reset', service, 'local.deskagent']);
}

export async function setup(options) {
  const valueOf = (flag) => options.includes(flag) ? options[options.indexOf(flag) + 1] : undefined;
  const deadline = Date.now() + Number(valueOf('--wait') ?? 300) * 1000;
  if (options.includes('--tools')) { await connectClaude(); console.log('[claude_code_tools] ok'); return; }
  const claude = await claudeState();
  if (!claude.ok) { console.log(`[claude_login] ${claude.fix}`); process.exitCode = 1; return; }
  if (options.includes('--ask-again')) { forgetPermissions(); await restartApp(); }
  await (await appState() ?? openApp());
  const language = valueOf('--language');
  if (language) await ask('config', { set: { language } });
  await ask('setup', { ask: 'voice_model' });
  for (const name of order) {
    if (await waitFor(name, deadline)) continue;
    console.log(`\nWaiting for: ${name}. When it is done, run again: node mcp/cli.mjs setup`);
    process.exitCode = 2;
    return;
  }
  for (let tries = 0; tries < 20 && !await brainIsRunning(); tries += 1) await pause(500);
  const report = await doctor();
  console.log(JSON.stringify(report, null, 2));
  console.log(report.ready ? '\nReady. Press Control + Option + Space and talk.' : '\nNot ready: see the "fix" fields above.');
  process.exitCode = report.ready ? 0 : 1;
}

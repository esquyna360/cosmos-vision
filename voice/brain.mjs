import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { DeskClient } from '../mcp/client.js';
import { runPlan, warmPlanner } from '../core/planner.mjs';
import { resolveRoute, sessionArgs } from '../core/models.mjs';
import { mcpConfig } from '../core/mcp-config.mjs';
import { personalPreferences } from '../core/personal.mjs';
import { phrase, useLanguageOf } from '../core/phrases.mjs';

const here = fileURLToPath(new URL('.', import.meta.url));
const prompt = readFileSync(`${here}prompt.md`, 'utf8') + personalPreferences;
const desk = new DeskClient();
const poll = new DeskClient();
const sessions = new Map();
const recent = [];

function log(...parts) {
  console.log(new Date().toISOString().slice(11, 23), ...parts);
}

function show(text, status) {
  return desk.call('say', { text, status }).catch(() => {});
}

function sessionFor(route) {
  const key = `${route.model}|${route.effort}`;
  if (sessions.has(key)) return sessions.get(key);
  const child = spawn('claude', [
    ...sessionArgs(route),
    '--dangerously-skip-permissions',
    '--mcp-config', mcpConfig,
    '--system-prompt', prompt
  ], { cwd: here, stdio: ['pipe', 'pipe', 'inherit'] });
  const session = { key, child, pending: [] };
  createInterface({ input: child.stdout }).on('line', (line) => handleEvent(session, line));
  child.on('exit', (code) => { log(`sessão ${key} saiu (${code})`); if (sessions.get(key) === session) sessions.delete(key); });
  sessions.set(key, session);
  log(`sessão ${key} iniciada`);
  return session;
}

function handleEvent(session, line) {
  let event;
  try { event = JSON.parse(line); } catch { return; }
  const turn = session.pending[0];
  if (!turn) return;
  if (event.type === 'assistant') {
    for (const block of event.message?.content ?? []) {
      if (block.type === 'tool_use') busy(`${phrase('doing')} · ${block.name.replace('mcp__cosmos-vision__desktop_', '')}`);
      if (block.type === 'tool_use' && !turn.firstTool) {
        turn.firstTool = Date.now();
        log(`  1ª ação em ${turn.firstTool - turn.at} ms (${block.name.replace('mcp__cosmos-vision__', '')})`);
      }
      if (block.type === 'text' && block.text.trim()) turn.reply = block.text.trim();
    }
  }
  if (event.type === 'user' && turn.firstTool && !turn.acted) {
    const results = (event.message?.content ?? []).filter((block) => block.type === 'tool_result');
    if (results.length) {
      turn.acted = Date.now();
      log(`  ação concluída em ${turn.acted - turn.at} ms`);
    }
  }
  if (event.type === 'user' && turn.firstTool) busy(`${phrase('thinking')} · ${session.key.split('|')[0]}`);
  if (event.type === 'result') {
    session.pending.shift();
    if (!sessions_busy()) busy(null);
    const reply = (turn.reply || event.result || '').replace(/\*\*/g, '').trim();
    const seconds = ((Date.now() - turn.at) / 1000).toFixed(1).replace('.', ',');
    log(`  pronto em ${seconds} s via ${session.key} (${event.num_turns} turnos): ${reply.slice(0, 140)}`);
    remember(turn.text, reply);
    show(reply || phrase('done'), `${session.key.replace('|', ' · ')} · ${seconds} s`);
    turn.done?.();
  }
}

function sessions_busy() {
  for (const session of sessions.values()) if (session.pending.length) return true;
  return false;
}

function remember(said, reply) {
  recent.push(`ele: ${said} → você: ${reply}`);
  while (recent.length > 4) recent.shift();
}

async function screenState() {
  const [status, screens, windows] = await Promise.all([
    desk.call('status', {}).catch(() => ({})),
    desk.call('screens', {}).catch(() => ({})),
    desk.call('windows', {}).catch(() => ({}))
  ]);
  const monitors = Object.values(screens).filter((s) => typeof s === 'object').map((s) => `${s.index}: ${s.name} ${s.width}x${s.height} em ${s.x},${s.y}`).join('; ');
  const list = Object.values(windows)
    .filter((w) => typeof w === 'object' && w.width > 200 && w.height > 120)
    .filter((w) => !(w.app === 'Finder' && !w.title))
    .map((w) => `${w.app}${w.index ? `[${w.index}]` : ''} "${String(w.title).slice(0, 40)}" ${w.x},${w.y} ${w.width}x${w.height}${w.minimized ? ' minimizada' : ''}`)
    .join('\n');
  return `[estado]\napp da frente: ${status.frontmost ?? '?'}\nmonitores: ${monitors}\njanelas deste desktop:\n${list || '(nenhuma)'}${recent.length ? `\núltimas trocas:\n${recent.join('\n')}` : ''}\n[/estado]`;
}

function busy(label) {
  return desk.call('busy', label ? { label } : {}).catch(() => {});
}

let current = null;

async function handle(heard, heardAt) {
  let text = heard;
  const at = heardAt;
  const controller = new AbortController();
  current = controller;
  busy(phrase('understanding'));
  const route = resolveRoute(useLanguageOf(await desk.call('config', {}).catch(() => ({}))));
  let prefix = '';
  {
    busy(`${phrase('thinking')} · ${route.model}`);
    const outcome = await runPlan(desk, text, {
      voice: true,
      ...route,
      history: recent.slice(-3),
      signal: controller.signal,
      log: (line) => log(line)
    }).catch((error) => ({ status: 'falhou', reason: error.message, steps: [] }));
    const seconds = ((Date.now() - at) / 1000).toFixed(1).replace('.', ',');
    if (outcome.status === 'cancelado') return;
    if (outcome.status === 'ruido') {
      log(`  ignorado (não era pedido) em ${seconds} s`);
      busy(null);
      return;
    }
    if (outcome.status === 'feito') {
      log(`  feito pelo planejador em ${seconds} s: ${outcome.reply}`);
      remember(text, outcome.reply);
      busy(null);
      show(outcome.reply, `${route.model} · ${seconds} s`);
      return;
    }
    if (outcome.steps?.length) prefix = `[já feito pelo planejador: ${outcome.steps.map((step) => step.say).join(' ')}]\n`;
    log(`  ${outcome.status} (${outcome.reason ?? '-'}) → ${route.model} em ${seconds} s`);
  }
  if (controller.signal.aborted) return;
  busy(`${phrase('thinking')} · ${route.model}`);
  const session = sessionFor(route);
  const state = await screenState();
  await new Promise((resolve) => {
    session.pending.push({ text, at, reply: '', done: resolve });
    session.child.stdin.write(JSON.stringify({ type: 'user', message: { role: 'user', content: `${state}\n\n${prefix}${text}` } }) + '\n');
    controller.signal.addEventListener('abort', resolve);
  });
}

async function interrupt() {
  log('interrompido');
  current?.abort();
  waiting = null;
  for (const session of sessions.values()) session.child.kill('SIGKILL');
  sessions.clear();
  desk.call('resume').catch(() => {});
  busy(null);
  show(phrase('stopped'), phrase('stoppedStatus'));
  const route = resolveRoute(useLanguageOf(await desk.call('config', {}).catch(() => ({}))));
  warmPlanner(route);
  sessionFor(route);
}

if (process.env.COSMOS_VISION_OWNED) {
  process.stdin.on('end', () => process.exit(0));
  process.stdin.resume();
}

const startRoute = resolveRoute(useLanguageOf(await desk.call('config', {}).catch(() => ({}))));
warmPlanner(startRoute);
sessionFor(startRoute);
log(`cérebro pronto (${startRoute.model} ${startRoute.effort})`);

let waiting = null;
let working = false;
const staleMs = 20_000;

async function worker() {
  if (working) return;
  working = true;
  while (waiting) {
    const item = waiting;
    waiting = null;
    const age = Date.now() - item.at;
    if (age > staleMs) { log(`  descartado por idade (${Math.round(age / 1000)} s): "${item.text}"`); continue; }
    await handle(item.text, item.at).catch((error) => { log('erro:', error.message); busy(null); });
  }
  working = false;
}

for (;;) {
  let item;
  try {
    item = await poll.call('utterance', { timeout: 25 });
  } catch (error) {
    log('socket:', error.message);
    await new Promise((r) => setTimeout(r, 2000));
    continue;
  }
  if (!item?.text) continue;
  log(`ouvi: "${item.text}"${item.interrupt ? ' [parar]' : ''}${item.engine ? ` · motor ${item.engine}, silêncio ${item.silence_ms} ms, finalização ${item.finalize_ms} ms${item.apple ? `, apple: "${item.apple}"` : ''}` : ''}`);
  if (item.interrupt) { await interrupt(); continue; }
  const age = item.at ? Date.now() - item.at * 1000 : 0;
  if (age > staleMs) { log(`  descartado por idade (${Math.round(age / 1000)} s)`); continue; }
  if (waiting) log(`  substituído pela frase nova: "${waiting.text}"`);
  waiting = { text: item.text, at: Date.now() };
  worker();
}

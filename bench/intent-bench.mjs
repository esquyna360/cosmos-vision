import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { DeskClient } from '../mcp/client.js';
import { parseTree } from '../core/elements.mjs';
import { runPlan, warmPlanner } from '../core/planner.mjs';
import { resolveRoute } from '../core/models.mjs';
import { mcpConfig } from '../core/mcp-config.mjs';
import { tasks } from './intent-tasks.mjs';

const mode = process.argv[2] ?? 'plan';
const only = process.argv[3] ? process.argv[3].split(',').map(Number) : null;
const out = process.argv[4];
const route = resolveRoute({ model: process.env.MODEL, effort: process.env.EFFORT });
const desk = new DeskClient();
const here = fileURLToPath(new URL('.', import.meta.url));

async function screen(desk) {
  const status = await desk.call('status', {}).catch(() => ({}));
  const front = status.frontmost || '';
  let read = {};
  try { read = await desk.call('read', { app: front, mode: 'tree', visible_only: true }); } catch {}
  const tree = read.tree ?? '';
  const url = tree.match(/textfield "(?:Address and search bar|Endereço e barra de pesquisa|Smart Search field)" = "([^"]*)"/)?.[1] ?? '';
  return { front, window: read.window ?? '', url, elements: parseTree(tree) };
}

function agent(model) {
  const child = spawn('claude', ['-p', '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose', '--model', model, '--effort', 'low',
    '--dangerously-skip-permissions', '--strict-mcp-config', '--mcp-config', mcpConfig, '--tools', '',
    '--disallowedTools', 'mcp__cosmos-vision__desktop_intent',
    '--system-prompt', 'Você opera o Mac do usuário pelas ferramentas desktop_* do Cosmos Vision. Faça o pedido o mais rápido possível, com o mínimo de chamadas, e responda em uma frase curta. Nada destrutivo, nada de enviar mensagens.'],
    { cwd: `${here}../voice`, stdio: ['pipe', 'pipe', 'ignore'] });
  const waiting = [];
  createInterface({ input: child.stdout }).on('line', (line) => {
    let event; try { event = JSON.parse(line); } catch { return; }
    if (event.type === 'result') waiting.shift()?.(event);
  });
  return {
    ask(text) { return new Promise((resolve) => { waiting.push(resolve); child.stdin.write(JSON.stringify({ type: 'user', message: { role: 'user', content: text } }) + '\n'); }); },
    close() { child.kill(); }
  };
}

const session = mode === 'plan' ? null : agent(mode);
if (mode === 'plan') { warmPlanner(route); await new Promise((r) => setTimeout(r, 4000)); }
if (session) await session.ask('Responda só "ok".');
const rows = [];
for (const [index, task] of tasks.entries()) {
  if (only && !only.includes(index)) continue;
  if (task.setup) await desk.call('act', { fast: true, actions: task.setup });
  await new Promise((r) => setTimeout(r, 400));
  const before = await screen(desk);
  const shot = async () => (await desk.call('screenshot', { max_width: 600 })).jpeg_base64;
  const framesBefore = task.check === 'changed' ? await shot() : '';
  const started = Date.now();
  let detail = '';
  if (session) {
    const event = await session.ask(task.text);
    detail = `${event.num_turns} turnos: ${String(event.result).slice(0, 80)}`;
  } else {
    const outcome = await runPlan(desk, task.text, { ...route, log: process.env.VERBOSE ? (l) => console.log(l) : undefined });
    detail = `${outcome.status}: ${outcome.reply ?? outcome.reason ?? ''}`.slice(0, 90) + `  {${(outcome.timings ?? []).map((t) => `ler ${t.ler} pensar ${t.pensar}${t.primeira != null ? ` 1ª ação ${t.primeira} fim ${t.total}` : ''}`).join(' | ')}}`;
  }
  const ms = Date.now() - started;
  await new Promise((r) => setTimeout(r, 300));
  const after = await screen(desk);
  const ok = task.check === 'changed' ? (await shot()) !== framesBefore : task.check(after);
  if (!ok) detail += `  [tela: ${after.front} | ${after.window.slice(0, 50)} | ${after.url.slice(0, 60)}]`;
  rows.push({ index, kind: task.kind, ok, ms, detail });
  console.log(`${String(index).padStart(2)} ${ok ? '✅' : '❌'} ${(ms / 1000).toFixed(1).padStart(5)} s  ${task.kind.padEnd(28)} ${detail}`);
  if (task.cleanup) await desk.call('act', { fast: true, actions: task.cleanup }).catch(() => {});
}
const okRows = rows.filter((r) => r.ok);
console.log(`\n${mode}: ${okRows.length}/${rows.length} certos, mediana ${(rows.map((r) => r.ms).sort((a, b) => a - b)[Math.floor(rows.length / 2)] / 1000).toFixed(1)} s, soma ${(rows.reduce((s, r) => s + r.ms, 0) / 1000).toFixed(1)} s`);
if (out) writeFileSync(out, JSON.stringify(rows, null, 1));
session?.close();
desk.close();
process.exit(0);

import { fileURLToPath } from 'node:url';
import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { readFileSync } from 'node:fs';
import { parseTree, candidates } from './elements.mjs';
import { resolveRoute, sessionArgs } from './models.mjs';
import { personalPreferences } from './personal.mjs';
import { phrase } from './phrases.mjs';

const here = fileURLToPath(new URL('.', import.meta.url));
const systemPrompt = readFileSync(`${here}planner.md`, 'utf8') + personalPreferences;
const recycleAfter = 9;
const poolSize = 2;
const warmAttempts = 4;
const slowStartMs = 1100;
const browserName = /Brave|Chrome|Safari|Arc|Edge|Firefox|Opera|Vivaldi/i;

class PlannerSession {
  constructor(route) {
    this.turns = 0;
    this.turn = null;
    this.child = spawn('claude', [...sessionArgs(route), '--include-partial-messages', '--system-prompt', systemPrompt], { cwd: here, stdio: ['pipe', 'pipe', 'ignore'] });
    this.child.stdin.on('error', () => {});
    createInterface({ input: this.child.stdout }).on('line', (line) => {
      let event;
      try { event = JSON.parse(line); } catch { return; }
      const delta = event.type === 'stream_event' ? event.event : null;
      if (delta?.type === 'message_start' && this.turn) this.startMs = Date.now() - this.turn.askedAt;
      if (delta?.type === 'content_block_delta' && delta.delta?.type === 'text_delta' && this.turn) {
        this.turn.text += delta.delta.text;
        this.turn.onText?.(this.turn.text);
      }
      if (event.type === 'result') this.finish(String(event.result ?? ''));
    });
    this.child.on('exit', () => {
      this.dead = true;
      this.finish('');
    });
  }

  finish(answer) {
    const turn = this.turn;
    this.turn = null;
    turn?.done(answer);
  }

  ask(content, { timeoutMs, onText, signal }) {
    this.turns++;
    return new Promise((resolve) => {
      const giveUp = () => this.finish('');
      const timer = setTimeout(giveUp, timeoutMs);
      signal?.addEventListener('abort', giveUp, { once: true });
      this.turn = {
        text: '',
        askedAt: Date.now(),
        onText,
        done: (answer) => {
          clearTimeout(timer);
          signal?.removeEventListener('abort', giveUp);
          resolve(answer);
        }
      };
      this.child.stdin.write(JSON.stringify({ type: 'user', message: { role: 'user', content } }) + '\n');
    });
  }

  close() {
    this.child.kill('SIGKILL');
  }
}

class SessionPool {
  constructor(route) {
    this.route = route;
    this.ready = [];
    this.warming = 0;
    this.waiters = [];
  }

  prepare() {
    this.ready = this.ready.filter((session) => !session.dead);
    if (!this.ready.length && !this.warming) this.ready.push(new PlannerSession(this.route));
    this.fill();
  }

  fill() {
    while (this.ready.length + this.warming < poolSize) {
      this.warming++;
      this.warm().finally(() => {
        this.warming--;
        if (!this.warming && !this.ready.length) this.release(null);
      });
    }
  }

  async warm() {
    for (let attempt = 1; attempt <= warmAttempts; attempt++) {
      const session = new PlannerSession(this.route);
      const answer = await session.ask('Aquecimento, sem pedido. Responda só {}', { timeoutMs: 10000 });
      const usable = answer && !session.dead;
      const lastChance = attempt === warmAttempts || this.waiters.length > 0;
      if (usable && (session.startMs <= slowStartMs || lastChance)) return this.release(session);
      session.close();
    }
  }

  release(session) {
    const waiter = this.waiters.shift();
    if (session) this.ready.push(session);
    if (waiter) waiter(session);
  }

  async acquire() {
    this.ready = this.ready.filter((session) => !session.dead);
    if (this.ready.length) return this.ready[0];
    this.fill();
    return new Promise((resolve) => this.waiters.push(resolve));
  }

  retire(session) {
    session.close();
    this.ready = this.ready.filter((other) => other !== session);
    this.fill();
  }
}

const pools = new Map();

function poolFor(route) {
  const key = `${route.model}|${route.effort}`;
  if (!pools.has(key)) pools.set(key, new SessionPool(route));
  return pools.get(key);
}

export function warmPlanner(route = resolveRoute()) {
  poolFor(route).fill();
}

async function askPlanner(route, content, options) {
  const pool = poolFor(route);
  const session = await pool.acquire();
  if (!session) return '';
  const answer = await session.ask(content, options);
  const slow = session.startMs > slowStartMs && pool.ready.length > 1;
  if (session.turns >= recycleAfter || !answer || slow) pool.retire(session);
  return answer;
}

function parsePlan(raw) {
  const text = String(raw).trim();
  const start = text.indexOf('{');
  const end = text.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  try { return JSON.parse(text.slice(start, end + 1)); } catch { return null; }
}

export function completeActions(partial) {
  const opening = partial.match(/^[^[]*?"actions"\s*:\s*\[/);
  if (!opening) return null;
  const head = opening[0];
  const app = head.match(/"app"\s*:\s*("(?:[^"\\]|\\.)*")/);
  const actions = [];
  let depth = 0;
  let quoted = false;
  let from = -1;
  for (let index = head.length; index < partial.length; index++) {
    const char = partial[index];
    if (quoted) {
      if (char === '\\') index++;
      else if (char === '"') quoted = false;
      continue;
    }
    if (char === '"') quoted = true;
    else if (char === '{' || char === '[') { if (depth++ === 0) from = index; }
    else if (char === '}') {
      if (--depth > 0) continue;
      const action = parsePlan(partial.slice(from, index + 1));
      if (!action) return null;
      actions.push(action);
    } else if (char === ']') {
      if (depth === 0) break;
      depth--;
    }
  }
  return { app: app ? JSON.parse(app[1]) : '', actions };
}

function relevantLines(request, tree) {
  const picked = candidates(request, parseTree(tree), 40);
  if (!picked.length) return '';
  return `elementos que combinam com o pedido (podem estar fora da lista abaixo):\n${picked.map((e) => `[${e.ref}] ${e.role} "${e.label}"`).join('\n')}`;
}

function compactTree(tree, limit) {
  const lines = String(tree).split('\n').map((line) => line.trim()).filter((line) => /^\[e\d+\]/.test(line));
  const useful = lines.filter((line) => !/^\[e\d+\] (group|row|cell|column|scrollarea|splitgroup|layoutarea|unknown)$/.test(line.replace(/ \*foco\*$/, '')));
  const out = [];
  let size = 0;
  for (const line of useful) {
    if (size + line.length > limit) { out.push(`… (+${useful.length - out.length} elementos)`); break; }
    out.push(line);
    size += line.length + 1;
  }
  return out.join('\n');
}

export async function lookAt(desk, { limit = 6000, request = '', menus = false, image = true } = {}) {
  const seen = await desk.call('look', { menus, image });
  const front = seen.app || '';
  const browser = browserName.test(front);
  const lines = String(seen.tree ?? '').split('\n');
  const menuItems = lines.map((line) => line.match(/\[e\d+\] menuitem "([^"]+)"/)?.[1]).filter(Boolean);
  const tabs = lines
    .map((line) => line.match(/\[(e\d+)\] tab "([^"]*)"(?: = "(\d)")?/))
    .filter(Boolean)
    .map(([, ref, title, value]) => ({ ref, title, active: value === '1' }));
  const tabLines = tabs.map(({ title, active }) => `${active ? '(ATIVA) ' : ''}"${title.replace(/ - (Pinned|Memory usage - [\d.]+ [MG]B)/g, '').slice(0, 80)}"`);
  const tree = browser ? lines.filter((line) => !/\[e\d+\] tab "/.test(line)).join('\n') : lines.join('\n');
  const list = (seen.windows ?? [])
    .filter((w) => w.width > 200 && w.height > 120 && w.title)
    .map((w) => `${w.app} "${String(w.title).slice(0, 60)}" ${w.x},${w.y} ${w.width}x${w.height}${w.minimized ? ' minimizada' : ''}`);
  return {
    front,
    window: seen.window ?? '',
    elements: parseTree(tree),
    tabs,
    image: seen.image,
    ms: seen._ms,
    text: [
      `app da frente: ${front || '?'}${seen.window ? ` — janela "${seen.window}"` : ''}`,
      seen.image ? `imagem anexa: a janela da frente, ${seen.image.width}x${seen.image.height} px` : '',
      `apps abertos: ${(seen.apps ?? []).join(', ')}`,
      `janelas deste desktop:\n${list.join('\n') || '(nenhuma)'}`,
      menuItems.length ? `menu aberto agora (para escolher use {"do":"menu_item","title":"..."}):\n${menuItems.map((item) => `"${item}"`).join('\n')}` : '',
      browser && tabLines.length ? `abas do navegador (${tabLines.length} no total; títulos; para ir a uma aba use {"do":"tab","title":"parte do título"}):\n${tabLines.join('\n')}` : '',
      request ? relevantLines(request, tree) : '',
      `elementos da janela da frente (ref papel "rótulo" = "valor"):\n${compactTree(tree, browser ? Math.min(limit, 2500) : limit) || '(árvore vazia)'}`
    ].filter(Boolean).join('\n')
  };
}

function messageContent(text, image) {
  if (!image) return text;
  return [
    { type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data: image.jpeg_base64 } },
    { type: 'text', text }
  ];
}

export function toScreenPoints(step, image) {
  const { px, to_px: toPx, ...rest } = step;
  if (!px && !toPx) return step;
  if (!image) throw new Error('px sem imagem da tela');
  const place = ([x, y]) => [image.origin[0] + x * image.points_per_pixel, image.origin[1] + y * image.points_per_pixel];
  if (px) [rest.x, rest.y] = place(px);
  if (toPx) [rest.to_x, rest.to_y] = place(toPx);
  return rest;
}

const wasHalted = (error) => /interrompido pelo usuário/.test(error.message);
const haltReason = 'o usuário apertou Esc duas vezes; pare e não tente de novo';

class Runner {
  constructor(desk, view, signal) {
    this.desk = desk;
    this.view = view;
    this.signal = signal;
    this.app = '';
    this.queue = [];
    this.taken = 0;
    this.ran = 0;
    this.logs = [];
    this.ok = true;
    this.activated = false;
    this.usedTab = false;
    this.work = Promise.resolve();
  }

  accept(actions, app) {
    if (!this.taken) this.app = app || '';
    else if (app && app !== (this.app || this.view.front)) {
      this.queue = [];
      this.ok = false;
      this.logs.push(`ERRO: app "${app}" veio depois das ações, que rodaram em "${this.app || this.view.front}"`);
      return;
    }
    const fresh = actions.slice(this.taken);
    if (!fresh.length) return;
    this.taken = actions.length;
    this.queue.push(...fresh);
    this.work = this.work.then(() => this.drain());
  }

  async drain() {
    while (this.queue.length && this.ok && !this.signal?.aborted) {
      this.firstAt ??= Date.now();
      const special = this.queue.findIndex((step) => step.do === 'tab' || step.do === 'menu_item');
      const count = special === 0 ? 1 : special < 0 ? this.queue.length : special;
      const steps = this.queue.splice(0, count);
      try {
        if (special === 0) await this.pick(steps[0]);
        else await this.act(steps.map((step) => toScreenPoints(step, this.view.image)));
        this.ran += steps.length;
      } catch (error) {
        if (wasHalted(error)) this.halted = true;
        this.logs.push(`ERRO: ${error.message}`);
        this.ok = false;
      }
    }
  }

  async act(actions) {
    const app = this.app && !this.activated ? { app: this.app } : {};
    this.activated = true;
    const result = await this.desk.call('act', { ...app, fast: true, status: 'executando', actions });
    this.logs.push(String(result.log ?? ''));
    if (result.ok === false) this.ok = false;
  }

  async pick(step) {
    const target = step.do === 'tab' ? await this.tabRef(step.title) : await this.findRef(step.title, 'menuitem');
    if (!target) throw new Error(`${step.do === 'tab' ? 'aba' : 'item de menu'} não encontrado: ${step.title}`);
    await this.act([{ do: 'click', ...target, ...(step.button ? { button: step.button } : {}) }, { do: 'wait', ms: 120 }]);
  }

  async tabRef(title) {
    const known = this.ran === 0 && !this.usedTab && (!this.app || this.app === this.view.front);
    this.usedTab = true;
    const tab = known ? bestMatch(this.view.tabs, title) : null;
    return tab ? { target: tab.ref, expect: tab.title } : this.findRef(title, 'tab');
  }

  async findRef(title, role) {
    const found = await this.desk.call('find', { app: this.app || this.view.front, text: String(title ?? ''), role });
    const matches = [...String(found.matches ?? '').matchAll(/\[(e\d+)\] \S+ "([^"]*)"/g)].map(([, ref, label]) => ({ ref, title: label }));
    const match = bestMatch(matches, title);
    return match ? { target: match.ref } : null;
  }

  async finish() {
    await this.work;
    return { ok: this.ok, log: this.logs.join('\n') };
  }
}

function bestMatch(options, title) {
  const wanted = String(title ?? '').toLowerCase();
  if (!wanted) return null;
  return options.find((option) => option.title.toLowerCase() === wanted) ?? options.find((option) => option.title.toLowerCase().includes(wanted)) ?? null;
}

function describeError(acted) {
  return String(acted?.log ?? acted?.error ?? '').split('\n').filter((line) => /ERRO/.test(line)).join('; ');
}

async function waitForScreen(desk, view, plan) {
  if (plan.wait_ms) return desk.call('act', { fast: true, actions: [{ do: 'wait', ms: plan.wait_ms }] });
  const quiet = browserName.test(plan.app || view.front) ? 250 : 120;
  return desk.call('settle', { app: view.front, window: view.window, max_ms: 350, quiet_ms: quiet });
}

export async function runPlan(desk, request, options = {}) {
  const { maxRounds = 5, log = () => {}, signal, history = [], voice = false, image = true } = options;
  const route = resolveRoute(options);
  const started = Date.now();
  const steps = [];
  const timings = [];
  const outcome = (status, extra = {}) => ({ status, ...extra, steps, timings, ms: Date.now() - started });
  poolFor(route).prepare();
  let view = await lookAt(desk, { request, image });
  let message = [
    voice ? 'Origem: fala transcrita por voz (pode ter erros de transcrição; interprete pelo sentido e pelos nomes da tela).' : 'Origem: pedido escrito.',
    history.length ? `Trocas recentes:\n${history.join('\n')}` : '',
    `[tela]\n${view.text}\n[/tela]`,
    `Pedido: ${request}`
  ].filter(Boolean).join('\n\n');

  for (let round = 0; round < maxRounds; round++) {
    if (signal?.aborted) return outcome('cancelado');
    const askedAt = Date.now();
    const runner = new Runner(desk, view, signal);
    const raw = await askPlanner(route, messageContent(message, view.image), {
      timeoutMs: 20000,
      signal,
      onText: (partial) => {
        const ready = completeActions(partial);
        if (ready) runner.accept(ready.actions, ready.app);
      }
    });
    const plan = parsePlan(raw);
    const thinkMs = Date.now() - askedAt;
    log(`  rodada ${round + 1}: ler ${view.ms} ms, ${route.model} ${thinkMs} ms → ${raw.replace(/\s+/g, ' ').slice(0, 220)}`);
    if (plan && Array.isArray(plan.actions) && !plan.ignore) runner.accept(plan.actions, plan.app);
    const acted = await runner.finish();
    const actions = plan?.actions ?? [];
    if (runner.taken) {
      steps.push({ actions, ok: acted.ok, say: plan?.say ?? '' });
      timings.push({ ler: Math.round(view.ms), pensar: thinkMs, primeira: runner.firstAt - askedAt, total: Date.now() - askedAt });
      log(`    ${runner.ran} passo(s), o primeiro aos ${runner.firstAt - askedAt} ms, fim aos ${Date.now() - askedAt} ms${acted.ok ? '' : ` com erro: ${describeError(acted)}`}`);
    } else {
      timings.push({ ler: Math.round(view.ms), pensar: thinkMs });
    }
    if (signal?.aborted) return outcome('cancelado');
    if (runner.halted) return outcome('cancelado', { reason: haltReason });
    if (!plan) return outcome('falhou', { reason: 'resposta sem JSON', raw });
    if (plan.ignore) return outcome('ruido', { reply: plan.say ?? '' });
    if (plan.config && Object.keys(plan.config).length) {
      await desk.call('config', { set: plan.config }).catch((error) => log(`  config falhou: ${error.message}`));
    }
    const next = plan.next ?? 'done';
    if (next === 'agent') return outcome('agente', { reason: plan.reason ?? plan.say ?? '' });
    if (next === 'done' && acted.ok) return outcome('feito', { reply: plan.say ?? phrase('done') });
    try {
      await waitForScreen(desk, view, plan);
    } catch (error) {
      if (wasHalted(error)) return outcome('cancelado', { reason: haltReason });
      throw error;
    }
    view = await lookAt(desk, { request, image, menus: actions.some((step) => step.button === 'right') });
    message = [
      acted.ok ? 'Executei os passos.' : `A execução falhou: ${describeError(acted)}`,
      `[tela agora]\n${view.text}\n[/tela]`,
      `Pedido original: ${request}`,
      'Responda com o próximo plano em JSON (next "done" se já está atendido).'
    ].join('\n\n');
  }
  return outcome('parcial', { reason: 'limite de rodadas' });
}

export function describePlan(outcome) {
  const lines = [`status: ${outcome.status} em ${(outcome.ms / 1000).toFixed(1)} s`];
  if (outcome.reply) lines.push(`resposta: ${outcome.reply}`);
  if (outcome.reason) lines.push(`motivo: ${outcome.reason}`);
  outcome.steps?.forEach((step, index) => lines.push(`${index + 1}. ${step.say || ''} ${JSON.stringify(step.actions)}${step.ok ? '' : ' (com erro)'}`));
  if (outcome.timings) lines.push(`tempos: ${outcome.timings.map((t) => Object.entries(t).map(([name, ms]) => `${name} ${ms} ms`).join(', ')).join(' | ')}`);
  return lines.join('\n');
}

import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js';
import { z } from 'zod';
import { DeskClient } from './client.js';

const desk = new DeskClient();
const server = new McpServer({ name: 'cosmos-vision', version: '0.2.1' });

const text = (value) => ({ content: [{ type: 'text', text: value }] });
const fail = (error) => ({ content: [{ type: 'text', text: `Erro: ${error.message}` }], isError: true });

function formatRead(result) {
  const parts = [];
  const head = [result.app && `app: ${result.app}`, result.window && `janela: ${result.window}`].filter(Boolean).join(' | ');
  if (head) parts.push(head);
  const t = result.timings ?? {};
  parts.push(`tempos: ${Object.entries(t).map(([k, v]) => `${k}=${v}`).join(' ')} total=${result._ms ?? '?'}ms`);
  if (result.note) parts.push(result.note);
  if (result.tree !== undefined) parts.push(`árvore (${result.nodes} nós):\n${result.tree}`);
  if (result.ocr !== undefined) parts.push(`OCR (${result.ocr_boxes} trechos, refs oN clicáveis):\n${result.ocr}`);
  return parts.join('\n\n');
}

const appArg = z.string().optional().describe('Nome, bundle id ou pid do app. Sem isso, usa o app em primeiro plano.');

server.registerTool('desktop_status', {
  description: 'Mostra se o Cosmos Vision está rodando, as permissões (Acessibilidade e Gravação de Tela), se está pausado e qual app está na frente.'
}, async () => {
  try { return text(JSON.stringify(await desk.call('status'), null, 2)); } catch (e) { return fail(e); }
});

server.registerTool('desktop_apps', {
  description: 'Lista os apps abertos com nome, bundle id, pid, se está na frente e títulos das janelas.'
}, async () => {
  try {
    const apps = await desk.call('apps');
    const list = Object.values(apps).filter((a) => typeof a === 'object');
    return text(list.map((a) => `${a.frontmost ? '▶ ' : '  '}${a.name} (${a.bundle}, pid ${a.pid})${a.windows?.length ? ' — ' + a.windows.join(' | ') : ''}`).join('\n'));
  } catch (e) { return fail(e); }
});

server.registerTool('desktop_read', {
  description: 'Lê o que está na janela de um app como texto. mode=auto usa a árvore de acessibilidade e cai para OCR quando ela vem vazia; tree só árvore; ocr só OCR; both os dois. Cada elemento vem com uma ref (eN da árvore, oN do OCR) para usar em desktop_act. Senhas aparecem como [oculto].',
  inputSchema: {
    app: appArg,
    mode: z.enum(['auto', 'tree', 'ocr', 'both']).optional(),
    all_windows: z.boolean().optional(),
    visible_only: z.boolean().optional().describe('Padrão true: só o que está visível na janela.'),
    frames: z.boolean().optional().describe('Inclui o centro de cada elemento em coordenadas de tela.'),
    max_nodes: z.number().int().optional()
  }
}, async (args) => {
  try { return text(formatRead(await desk.call('read', args))); } catch (e) { return fail(e); }
});

server.registerTool('desktop_find', {
  description: 'Procura elementos pelo texto (rótulo ou valor) na janela inteira, inclusive fora da área visível. Devolve refs eN com posição.',
  inputSchema: { text: z.string(), app: appArg, role: z.string().optional().describe('Filtra por papel: button, link, textfield, text, menuitem…') }
}, async (args) => {
  try {
    const r = await desk.call('find', args);
    return text(`${r.count} resultado(s) em ${r.app} (${r._ms}ms):\n${r.matches}`);
  } catch (e) { return fail(e); }
});

const action = z.object({
  do: z.enum(['press', 'click', 'drag', 'release', 'stroke', 'window', 'focus', 'set', 'type', 'paste', 'say', 'key', 'scroll', 'menu', 'wait', 'activate', 'open']),
  target: z.string().optional().describe('Ref eN (árvore) ou oN (OCR) da última leitura.'),
  x: z.number().optional(),
  y: z.number().optional(),
  text: z.string().optional(),
  keys: z.string().optional().describe('Atalhos separados por espaço, ex.: "cmd+t", "return", "cmd+shift+4".'),
  dx: z.number().int().optional(),
  dy: z.number().int().optional().describe('Positivo rola para baixo, em pixels.'),
  ms: z.number().int().optional(),
  app: z.string().optional(),
  url: z.string().optional(),
  button: z.enum(['left', 'right']).optional(),
  count: z.number().int().optional(),
  to: z.string().optional().describe('drag: ref de destino (eN/oN).'),
  path: z.array(z.string()).optional().describe('menu: caminho na barra de menus do app, ex.: ["Window","Full Screen Tile","Left of Screen"]. Sem path, menu abre o menu de contexto do target.'),
  display: z.number().int().optional().describe('window: índice do monitor (desktop_screens).'),
  region: z.enum(['full', 'left', 'right', 'top', 'bottom']).optional().describe('window: parte do monitor.'),
  index: z.number().int().optional().describe('window: qual janela do app (padrão 0).'),
  width: z.number().optional(),
  height: z.number().optional(),
  points: z.array(z.array(z.number())).optional().describe('stroke: [[x,y],...] em coordenadas de tela; o mouse percorre com o botão pressionado (desenho).'),
  to_x: z.number().optional(),
  to_y: z.number().optional(),
  say: z.string().optional().describe('Frase curta mostrada ao usuário no painel da tela antes deste passo.'),
  secret: z.boolean().optional().describe('Esconde o texto digitado no efeito da tela.')
});

server.registerTool('desktop_act', {
  description: [
    'Executa uma sequência de ações no Mac, em ordem, numa chamada só. Prefira mandar vários passos juntos.',
    'press: aciona o elemento por AXPress (ou clique no centro se não houver ação). Alguns apps SwiftUI aceitam AXPress sem reagir: confira com read_after e, se nada mudou, use click com o mesmo target. set: troca o valor de um campo direto (mais rápido que type).',
    'type: digita tecla a tecla (com target, foca antes). paste: cola via área de transferência e restaura o conteúdo anterior; melhor para texto longo. key: atalhos. click: x,y ou target. window: move/redimensiona a janela de app para display+region ou x,y,width,height. drag: arrasta de target (ou x,y) até to (ou to_x,to_y), ex.: mover arquivo para uma pasta no Finder. scroll: dy/dx. focus, menu (com path: item da barra de menus; sem path: menu de contexto do target), wait (ms), activate (app), open (app ou url).',
    'app no topo traz esse app para frente antes. read_after devolve a leitura da tela depois das ações.'
  ].join(' '),
  inputSchema: {
    actions: z.array(action).min(1),
    app: appArg,
    say: z.string().optional().describe('O que você está fazendo, em uma frase, para o usuário ler na tela.'),
    status: z.string().optional().describe('Texto curto da pílula no topo da tela.'),
    fast: z.boolean().optional().describe('Sem deslizar o mouse até o alvo (mais rápido, menos visível).'),
    read_after: z.boolean().optional(),
    read_mode: z.enum(['auto', 'tree', 'ocr', 'both']).optional()
  }
}, async (args) => {
  try {
    const r = await desk.call('act', args);
    let out = `${r.ok ? 'ok' : 'falhou'} em ${r._ms}ms\n${r.log}`;
    if (r.after) out += `\n\n--- depois ---\n${formatRead(r.after)}`;
    return r.ok ? text(out) : { ...text(out), isError: true };
  } catch (e) { return fail(e); }
});

server.registerTool('desktop_intent', {
  description: [
    'Caminho rápido: executa um pedido em linguagem natural (português, inglês ou espanhol) direto na tela. Um planejador Sonnet 5.6 vê a imagem da janela, a árvore da tela e as abas, e executa os passos enquanto responde (~1–2 s), sem você precisar ler a árvore.',
    'Resolve sozinho: clicar em algo visível pelo nome, abrir item com clique duplo, digitar um trecho do pedido num campo e confirmar, abrir app, abrir pasta ou arquivo do disco pelo nome, abrir site, pesquisar na web, atalhos (voltar, Esc, Enter, nova aba), rolar, e encadear até 6 desses passos.',
    'Use primeiro para navegação e cliques. Se voltar status fallback ou parcial, continue você mesmo com as outras ferramentas a partir da tela atual (os passos feitos estão listados). Não envia, não apaga, não escreve texto que não esteja no pedido.'
  ].join(' '),
  inputSchema: {
    text: z.string().describe('O pedido, como uma pessoa falaria: "abre a pasta cosmos-vision no Finder", "clica em Threads", "pesquisa clima em Lisboa".'),
    max_steps: z.number().int().min(1).max(10).optional()
  }
}, async ({ text: request, max_steps }) => {
  try {
    const { runPlan, describePlan } = await import('../core/planner.mjs');
    const outcome = await runPlan(desk, request, { maxRounds: max_steps ?? 5 });
    return text(describePlan(outcome));
  } catch (e) { return fail(e); }
});

server.registerTool('desktop_say', {
  description: 'Mostra uma mensagem para o usuário no painel futurista da tela, digitada em tempo real. Use para narrar o que está fazendo ou avisar algo.',
  inputSchema: { text: z.string() }
}, async ({ text: line }) => {
  try { await desk.call('say', { text: line }); return text('mostrado'); } catch (e) { return fail(e); }
});

server.registerTool('desktop_screens', {
  description: 'Lista os monitores com índice e retângulo em coordenadas globais (origem no canto superior esquerdo do principal). Use x,y dentro de outro monitor para clicar lá; desktop_screenshot e desktop_read com display=N capturam um monitor inteiro.'
}, async () => {
  try {
    const r = await desk.call('screens');
    return text(Object.values(r).filter((s) => typeof s === 'object').map((s) => `${s.index}: ${s.name} ${s.width}x${s.height} em ${s.x},${s.y}${s.main ? ' (principal)' : ''}`).join('\n'));
  } catch (e) { return fail(e); }
});

server.registerTool('desktop_windows', {
  description: 'Lista janelas (de um app ou de todos) com posição e tamanho em coordenadas globais.',
  inputSchema: { app: appArg }
}, async (args) => {
  try {
    const r = await desk.call('windows', args);
    return text(Object.values(r).filter((w) => typeof w === 'object').map((w) => `${w.app} [${w.index}] "${w.title}" ${w.width}x${w.height} em ${w.x},${w.y}${w.minimized ? ' (minimizada)' : ''}`).join('\n'));
  } catch (e) { return fail(e); }
});

server.registerTool('desktop_config', {
  description: 'Lê ou muda a configuração do próprio Cosmos Vision. Sem set, devolve a configuração atual. Chaves de set: language (idioma da voz e da interface: auto = idioma do Mac, pt, en, es), panel (icone: só um ícone flutuante com balão curto, padrão; completo: painel grande com borda na tela), hud_scale (0.55 a 1.4, tamanho do painel; 0.8 é o padrão; só vale no painel completo), silence_ms (pausa que fecha uma frase falada, 500 a 2500), model (auto, haiku, sonnet, opus: cérebro de voz; padrão sonnet = Sonnet 5.6, auto = o mesmo), effort (low, medium, high; padrão low), effects (true/false: cursor, mira e cliques desenhados na tela; não deixa nada mais rápido e não esconde o ícone), listening (só false: desliga o microfone; ligar é só pela mão do usuário), microphone (parte do nome do microfone, ou "padrão"), voice_mode (continuo: ouve tudo; palavra: só frases que começam com "Cosmos"; segurar: só enquanto ⌃⌥Espaço estiver apertado), speech_engine (novo, antigo), adaptive_silence, whisper (true/false: transcrição local precisa, ao vivo e no final, pelo Parakeet; Whisper é a reserva).',
  inputSchema: { set: z.record(z.string(), z.any()).optional() }
}, async (args) => {
  try { const r = await desk.call('config', args); return text(JSON.stringify(r)); } catch (e) { return fail(e); }
});

server.registerTool('desktop_menus', {
  description: 'Lista os itens da barra de menus de um app num caminho (vazio = menus do topo). Use para descobrir o path da ação menu.',
  inputSchema: { app: appArg, path: z.array(z.string()).optional() }
}, async (args) => {
  try { const r = await desk.call('menus', args); return text(r.items.join(' | ')); } catch (e) { return fail(e); }
});

server.registerTool('desktop_screenshot', {
  description: 'Imagem da janela do app (ou da tela inteira). Use só quando precisar entender algo visual; para texto, desktop_read é mais rápido e mais barato. Para clicar, prefira refs eN/oN: a origem da janela informada pelo ScreenCaptureKit pode não bater com a do app (visto no Brave).',
  inputSchema: { app: appArg, full_screen: z.boolean().optional(), display: z.number().int().optional(), max_width: z.number().int().optional() }
}, async (args) => {
  try {
    const r = await desk.call('screenshot', args);
    return {
      content: [
        { type: 'image', data: r.jpeg_base64, mimeType: 'image/jpeg' },
        { type: 'text', text: `${r.width}x${r.height}px; ponto de tela = origem ${r.screen_origin.join(',')} + pixel × ${r.points_per_pixel.toFixed(3)}` }
      ]
    };
  } catch (e) { return fail(e); }
});

await server.connect(new StdioServerTransport());

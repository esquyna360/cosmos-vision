import { execFileSync } from 'node:child_process';
import { DeskClient } from '../mcp/client.js';

const desk = new DeskClient();
const targets = (process.argv[2] ?? 'Finder,Brave Browser,Google Chrome,Safari,Terminal,Ghostty,Visual Studio Code,Slack,Notes,System Settings,Figma').split(',');
const launchMissing = process.argv.includes('--launch');
const median = (xs) => [...xs].sort((a, b) => a - b)[Math.floor(xs.length / 2)];
const tokens = (chars) => Math.round(chars / 3.5);

const status = await desk.call('status');
if (!status.accessibility) { console.log('Sem permissão de Acessibilidade. Libere o Cosmos Vision e rode de novo.'); process.exit(1); }

const running = Object.values(await desk.call('apps')).filter((a) => typeof a === 'object');
const launched = [];
const rows = [];

for (const name of targets) {
  let app = running.find((a) => a.name.toLowerCase() === name.toLowerCase());
  if (!app && launchMissing) {
    try {
      execFileSync('open', ['-g', '-a', name]);
      await new Promise((r) => setTimeout(r, 2500));
      launched.push(name);
      app = { name };
    } catch { }
  }
  if (!app) { rows.push({ app: name, note: 'não está aberto' }); continue; }

  const row = { app: name };
  try {
    const times = [];
    let last;
    for (let i = 0; i < 3; i++) {
      last = await desk.call('read', { app: name, mode: 'tree' });
      times.push(last.timings.tree_ms);
    }
    Object.assign(row, {
      tree_ms: median(times),
      first_ms: times[0],
      nodes: last.nodes,
      visited: last.visited,
      tree_tokens: tokens(last.tree.length),
      text_chars: last.text_chars
    });
  } catch (e) { row.tree_error = e.message; }

  if (status.screenRecording) {
    try {
      const ocr = await desk.call('ocr', { app: name });
      Object.assign(row, { capture_ms: ocr.timings.capture_ms, ocr_ms: ocr.timings.ocr_ms, ocr_boxes: ocr.boxes, ocr_tokens: tokens(ocr.ocr.length) });
      const fast = await desk.call('ocr', { app: name, ocr: 'fast' });
      row.ocr_fast_ms = fast.timings.ocr_ms;
      const shot = await desk.call('screenshot', { app: name });
      Object.assign(row, { shot_ms: shot._ms, shot_px: `${shot.width}x${shot.height}`, image_tokens: Math.round((shot.width * shot.height) / 750) });
    } catch (e) { row.ocr_error = e.message; }
  }
  rows.push(row);
  console.error(JSON.stringify(row));
}

for (const name of launched) {
  try { execFileSync('osascript', ['-e', `quit app "${name}"`]); } catch { }
}

console.table(rows);
desk.close();

import { execFileSync } from 'node:child_process';
import { mkdirSync, readFileSync, existsSync } from 'node:fs';
import { DeskClient } from '../mcp/client.js';

const [phrasesPath, outDir, voices = 'Luciana,Eddy'] = process.argv.slice(2);
const phrases = JSON.parse(readFileSync(phrasesPath, 'utf8'));
const vocab = ['Slack', 'Brave', 'Cosmos', 'Cosmos Vision', 'Spotify', 'Outlook', 'VS Code', 'Mariana', 'Ricardo',
  'anuncios-gerais', 'suporte-interno', 'threads', 'Sonnet', 'Haiku', 'Opus', 'playlist'];
mkdirSync(outDir, { recursive: true });

const normalize = (text) => text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim().split(' ').filter(Boolean);
function wordErrors(ref, hyp) {
  const a = normalize(ref), b = normalize(hyp);
  const d = Array.from({ length: a.length + 1 }, (_, i) => [i, ...Array(b.length).fill(0)]);
  for (let j = 1; j <= b.length; j++) d[0][j] = j;
  for (let i = 1; i <= a.length; i++) for (let j = 1; j <= b.length; j++)
    d[i][j] = Math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
  return { errors: d[a.length][b.length], words: a.length };
}

const files = [];
for (const voice of voices.split(',')) phrases.forEach((text, i) => {
  const file = `${outDir}/${voice}-${String(i).padStart(2, '0')}.wav`;
  if (!existsSync(file)) execFileSync('say', ['-v', voice, '-o', file, '--file-format=WAVE', '--data-format=LEI16@16000', text]);
  files.push({ file, text, voice });
});

const desk = new DeskClient();
const configs = (process.env.ENGINES ?? 'antigo,novo').split(',').flatMap((e) => [[e, []], [e, vocab]]);
const summary = [];
for (const [engine, words] of configs) {
  let errors = 0, total = 0, exact = 0; const times = []; const misses = [];
  for (const { file, text } of files) {
    const r = await desk.call('transcribe', { path: file, engine, words });
    const hyp = r.text ?? `[erro: ${r.error}]`;
    const e = wordErrors(text, hyp);
    errors += e.errors; total += e.words; if (e.errors === 0) exact++;
    times.push(r.ms ?? 0);
    if (e.errors) misses.push(`${text}  →  ${hyp}`);
  }
  times.sort((x, y) => x - y);
  const label = `${engine}${words.length ? ' + vocabulário' : ''}`;
  summary.push({ label, wer: (100 * errors / total).toFixed(1) + '%', exatas: `${exact}/${files.length}`, mediana_ms: times[Math.floor(times.length / 2)] });
  console.log(`\n== ${label}: WER ${(100 * errors / total).toFixed(1)}%, ${exact}/${files.length} exatas, mediana ${times[Math.floor(times.length / 2)]} ms`);
  misses.forEach((m) => console.log('  ' + m));
}
console.log('\n' + JSON.stringify(summary, null, 1));
desk.close();

import { DeskClient } from './client.js';

const [cmd, raw, ...rest] = process.argv.slice(2);
if (cmd === 'doctor' || cmd === 'setup') {
  const { doctor, setup } = await import('./setup.mjs');
  if (cmd === 'setup') await setup([raw, ...rest].filter(Boolean));
  else {
    const report = await doctor();
    console.log(JSON.stringify(report, null, 2));
    process.exitCode = report.ready ? 0 : 1;
  }
  process.exit();
}
const desk = new DeskClient();
try {
  if (cmd === 'plan') {
    const { runPlan, describePlan } = await import('../core/planner.mjs');
    const args = raw ? JSON.parse(raw) : {};
    const outcome = await runPlan(desk, args.text, { model: args.model, effort: args.effort, image: args.image, log: (line) => console.log(line) });
    console.log(describePlan(outcome));
    process.exit(0);
  }
  const result = await desk.call(cmd, raw ? JSON.parse(raw) : {});
  const { tree, ocr, log, after, matches, ...summary } = result;
  if (cmd === 'screenshot') {
    const save = JSON.parse(raw || '{}').save;
    if (save) { (await import('node:fs')).writeFileSync(save, Buffer.from(summary.jpeg_base64, 'base64')); summary.saved = save; }
    delete summary.jpeg_base64;
  }
  console.log(JSON.stringify(summary));
  for (const [name, value] of Object.entries({ log, matches, tree, ocr })) if (value) console.log(`--- ${name}\n${value}`);
  if (after) {
    const { tree: t, ocr: o, ...meta } = after;
    console.log('--- after', JSON.stringify(meta));
    if (t) console.log(t);
    if (o) console.log('--- after ocr\n' + o);
  }
} catch (error) {
  console.log('ERRO:', error.message);
} finally {
  desk.close();
}

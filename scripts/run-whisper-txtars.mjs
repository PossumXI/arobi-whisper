// Runs Arobi Whisper's integration testscripts (gno.land/r/arobi/whisper/testdata/*.txtar)
// on an in-memory gno.land node against sibling immaculate-sdk-agent-builder.
//
//   node scripts/run-whisper-txtars.mjs <gno checkout> [assurance repo]
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const [gno, assuranceArg] = process.argv.slice(2);
if (!gno) throw new Error('usage: run-whisper-txtars.mjs <gno checkout> [immaculate-sdk-agent-builder path]');

const assuranceRepo = path.resolve(
  assuranceArg || process.env.ASSURANCE_REPO || path.join(repo, '..', 'immaculate-sdk-agent-builder'),
);
const harness = path.join(gno, 'gno.land', 'pkg', 'integration');
if (!fs.existsSync(path.join(harness, 'testscript_gnoland.go'))) {
  throw new Error(`no gno integration harness under ${gno}`);
}

const packages = [
  ['gno.land/p/arobi/signals', path.join(assuranceRepo, 'gno.land/p/arobi/signals'), 'signals'],
  ['gno.land/p/arobi/assurance', path.join(assuranceRepo, 'gno.land/p/arobi/assurance'), 'passurance'],
  ['gno.land/p/arobi/whisper', path.join(repo, 'gno.land/p/arobi/whisper'), 'pwhisper'],
  ['gno.land/r/arobi/whisper', path.join(repo, 'gno.land/r/arobi/whisper'), 'rwhisper'],
];

const section = (name, raw) => {
  const text = raw.replace(/\r\n/g, '\n');
  if (/^-- .* --$/m.test(text)) throw new Error(`${name} has a line that txtar would read as a file header`);
  return `-- ${name} --\n${text.endsWith('\n') ? text : `${text}\n`}`;
};

let archive = '';
for (const [, dir, as] of packages) {
  for (const f of fs.readdirSync(dir).sort()) {
    if (f === 'gnomod.toml' || (f.endsWith('.gno') && !f.endsWith('_test.gno') && !f.endsWith('_filetest.gno'))) {
      archive += section(`${as}/${f}`, fs.readFileSync(path.join(dir, f), 'utf8'));
    }
  }
}
const loads = ['loadpkg gno.land/p/nt/avl/v0', ...packages.map(([p, , as]) => `loadpkg ${p} $WORK/${as}`)].join('\n');

const dataDir = path.join(repo, 'gno.land', 'r', 'arobi', 'whisper', 'testdata');
const scenarios = fs.readdirSync(dataDir).filter((f) => f.endsWith('.txtar')).sort();
const written = [];
try {
  for (const f of scenarios) {
    const name = `whisper_${f.replace(/\.txtar$/, '')}`;
    const body = fs.readFileSync(path.join(dataDir, f), 'utf8').replace(/\r\n/g, '\n');
    const out = path.join(harness, 'testdata', `${name}.txtar`);
    fs.writeFileSync(out, `${loads}\n\n${body}\n${archive}`);
    written.push(out);
  }
  const r = spawnSync('go', ['test', '-run', '^TestTestdata$/^whisper_', '-v', '-timeout', '30m', '.'], {
    cwd: harness,
    stdio: 'inherit',
    env: { ...process.env, GOWORK: 'off', GNOROOT: gno },
  });
  process.exitCode = r.status ?? 1;
} finally {
  for (const f of written) fs.rmSync(f, { force: true });
}

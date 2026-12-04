// tools/code-metrics.js
// Size / comment-density baseline for the refactor rounds.
//
// Counts every Lua file that actually ships with the addon:
//   total lines = code + comment + blank
//   code    -- a line with at least one non-comment character (trailing `-- note` stays code)
//   comment -- a line whose only content is a comment (including `--[[ ]]` block bodies)
//   blank   -- a whitespace-only line
//
// Excluded from the walk (never part of the load list / generated / vendored):
//   .git .workbuddy tools docs Libs node_modules framexml-source Assets
//
// Usage:
//   node tools/code-metrics.js               working tree
//   node tools/code-metrics.js --rev HEAD    a committed snapshot (baseline comparison)
//   node tools/code-metrics.js --json        machine-readable output
//   node tools/code-metrics.js --top 20      rows in the "largest files" table (default 15)
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { classifyLines } = require('./lib/lua-scan');

const ROOT = path.join(__dirname, '..');
const EXCLUDED_DIRS = new Set([
  '.git', '.workbuddy', 'tools', 'docs', 'Libs', 'node_modules', 'framexml-source', 'Assets',
]);

const argv = process.argv.slice(2);
const hasFlag = (name) => argv.includes(name);
const optValue = (name, fallback) => {
  const i = argv.indexOf(name);
  return i >= 0 && argv[i + 1] ? argv[i + 1] : fallback;
};

const AS_JSON = hasFlag('--json');
const REV = optValue('--rev', null);
const TOP = Math.max(1, parseInt(optValue('--top', '15'), 10) || 15);

function walkLua(dir, out = []) {
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    if (ent.isDirectory()) {
      if (EXCLUDED_DIRS.has(ent.name)) continue;
      walkLua(path.join(dir, ent.name), out);
    } else if (/\.lua$/i.test(ent.name)) {
      out.push(path.join(dir, ent.name));
    }
  }
  return out;
}

function readSource(absPath) {
  if (!REV) return fs.readFileSync(absPath, 'utf8');
  const rel = path.relative(ROOT, absPath).split(path.sep).join('/');
  return execFileSync('git', ['show', `${REV}:${rel}`], { cwd: ROOT, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
}

function measure(src) {
  const lines = src.split(/\r?\n/);
  const flags = classifyLines(src);
  let code = 0, comment = 0, blank = 0;
  for (let i = 0; i < lines.length; i++) {
    if (lines[i].trim() === '') { blank++; continue; }
    const f = flags[i] || { code: false, comment: false };
    if (f.code) code++;
    else if (f.comment) comment++;
    else blank++;
  }
  return { total: lines.length, code, comment, blank };
}

function section(rel) {
  const p = rel.split('/');
  if (p.length === 1) return '(root)';
  if (p[0] === 'Modules' && p.length > 2) return `Modules/${p[1]}`;
  return p[0];
}

const files = walkLua(ROOT).map((abs) => {
  const rel = path.relative(ROOT, abs).split(path.sep).join('/');
  return { rel, ...measure(readSource(abs)) };
});

const total = files.reduce((a, f) => {
  a.total += f.total; a.code += f.code; a.comment += f.comment; a.blank += f.blank;
  return a;
}, { total: 0, code: 0, comment: 0, blank: 0 });

const pct = (n) => total.total ? ((n / total.total) * 100).toFixed(1) : '0.0';

const bySection = new Map();
for (const f of files) {
  const key = section(f.rel);
  const acc = bySection.get(key) || { files: 0, total: 0, code: 0, comment: 0, blank: 0 };
  acc.files++; acc.total += f.total; acc.code += f.code; acc.comment += f.comment; acc.blank += f.blank;
  bySection.set(key, acc);
}
const sections = [...bySection.entries()].sort((a, b) => b[1].total - a[1].total);
const largest = [...files].sort((a, b) => b.total - a.total).slice(0, TOP);

if (AS_JSON) {
  console.log(JSON.stringify({ rev: REV || 'worktree', total, files, sections: [...bySection] }, null, 2));
} else {
  console.log(`Lua files : ${files.length}${REV ? `  (rev ${REV})` : ''}`);
  console.log(`Total     : ${total.total}`);
  console.log(`  code    : ${total.code}  (${pct(total.code)}%)`);
  console.log(`  comment : ${total.comment}  (${pct(total.comment)}%)`);
  console.log(`  blank   : ${total.blank}  (${pct(total.blank)}%)`);
  console.log('');
  console.log('By section:');
  for (const [name, s] of sections) {
    console.log(`  ${name.padEnd(28)} ${String(s.total).padStart(6)} lines  ${String(s.files).padStart(3)} files  comment ${s.total ? ((s.comment / s.total) * 100).toFixed(0) : 0}%`);
  }
  console.log('');
  console.log(`Largest ${largest.length} files:`);
  for (const f of largest) {
    console.log(`  ${f.rel.padEnd(52)} ${String(f.total).padStart(6)} lines  code ${String(f.code).padStart(5)}  comment ${String(f.comment).padStart(5)} (${((f.comment / f.total) * 100).toFixed(0)}%)`);
  }
}

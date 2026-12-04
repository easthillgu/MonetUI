// tools/comment-strip-check.js
// Hard evidence that a refactor commit only touched comments.
//
// For every Lua file it compares `git show <rev>:<file>` against the working tree after
// both sides are (a) stripped of comments and (b) collapsed to a whitespace-normalized
// token stream (strings kept verbatim). Equal streams => no executable change.
//
// Usage:
//   node tools/comment-strip-check.js                compare worktree vs HEAD
//   node tools/comment-strip-check.js --rev HEAD~1   compare worktree vs another commit
//   node tools/comment-strip-check.js Utils/Skin.lua one or more files only
//   node tools/comment-strip-check.js --quiet        failures + summary only
//
// Exit 1 on any mismatch (or on a file that does not exist in the comparison rev).
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { normalizeCode } = require('./lib/lua-scan');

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
const REV = optValue('--rev', 'HEAD');
const QUIET = hasFlag('--quiet');
const EXPLICIT = [];
for (let i = 0; i < argv.length; i++) {
  if (argv[i] === '--rev') { i++; continue; }
  if (!argv[i].startsWith('--')) EXPLICIT.push(argv[i]);
}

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

function relOf(abs) {
  return path.relative(ROOT, abs).split(path.sep).join('/');
}

const files = EXPLICIT.length
  ? EXPLICIT.map((p) => path.resolve(ROOT, p))
  : walkLua(ROOT);

function showRev(rel) {
  try {
    return execFileSync('git', ['show', `${REV}:${rel}`], {
      cwd: ROOT, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], maxBuffer: 64 * 1024 * 1024,
    });
  } catch {
    return null;
  }
}

function contextDiff(a, b) {
  let i = 0;
  const n = Math.min(a.length, b.length);
  while (i < n && a[i] === b[i]) i++;
  const from = Math.max(0, i - 50);
  const window = (s) => JSON.stringify(s.slice(from, i + 70));
  return { at: i, old: window(a), next: window(b) };
}

let checked = 0;
const failures = [];
const missing = [];

for (const abs of files) {
  const rel = relOf(abs);
  if (!fs.existsSync(abs)) { missing.push(`${rel} (working tree missing)`); continue; }
  const before = showRev(rel);
  if (before === null) { missing.push(`${rel} (absent in ${REV})`); continue; }
  checked++;

  const a = normalizeCode(before);
  const b = normalizeCode(fs.readFileSync(abs, 'utf8'));
  if (a !== b) {
    failures.push({ rel, diff: contextDiff(a, b) });
  } else if (!QUIET) {
    console.log(`  ok    ${rel}`);
  }
}

for (const m of missing) console.log(`  MISS  ${m}`);
for (const f of failures) {
  console.log(`  DIFF  ${f.rel}  (first difference at offset ${f.diff.at})`);
  console.log(`        ${REV}: ${f.diff.old}`);
  console.log(`     worktree: ${f.diff.next}`);
}

console.log('');
console.log(`comment-strip-check: ${checked} file(s) compared against ${REV}, ` +
  `${failures.length} code difference(s), ${missing.length} unreachable file(s)`);

process.exit(failures.length || missing.length ? 1 : 0);

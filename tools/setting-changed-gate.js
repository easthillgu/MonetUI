// C5 改动标记行为闸门：包装 Lua harness 断言（Set 事件 / 值比较 / 容差 / 还原 / 表拷贝）。
// Run: node tools/setting-changed-gate.js
const path = require('path');
const { spawnSync } = require('child_process');

const root = path.join(__dirname, '..');
const probe = path.join(__dirname, 'harness', 'setting-changed-probe.lua');
const r = spawnSync('lua', [probe], { cwd: root, encoding: 'utf8' });
if (r.stdout) process.stdout.write(r.stdout);
if (r.stderr) process.stdout.write(r.stderr);
if (r.error) { console.error('setting-changed-gate: ' + r.error.message); process.exit(1); }
process.exit(r.status == null ? 1 : r.status);

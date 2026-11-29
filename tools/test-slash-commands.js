// 斜杠命令闸门入口：/mui help 输出必须与迁移前逐字一致。
// Run: node tools/test-slash-commands.js
const { spawnSync } = require('child_process');
const path = require('path');

const r = spawnSync('lua', [path.join(__dirname, 'harness', 'slash-command-probe.lua'), process.cwd()], {
  cwd: process.cwd(), encoding: 'utf8',
});
if (r.stdout) process.stdout.write(r.stdout);
if (r.stderr) process.stderr.write(r.stderr);
if (r.error) { console.error(r.error.message); process.exit(1); }
process.exit(r.status == null ? 1 : r.status);

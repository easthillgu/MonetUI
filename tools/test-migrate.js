// 数据库迁移闸门入口：用老存档夹具离线跑 ns:Migrate。
// Run: node tools/test-migrate.js
const { spawnSync } = require('child_process');
const path = require('path');

const r = spawnSync('lua', [path.join(__dirname, 'harness', 'migrate-probe.lua'), process.cwd()], {
  cwd: process.cwd(), encoding: 'utf8',
});
if (r.stdout) process.stdout.write(r.stdout);
if (r.stderr) process.stderr.write(r.stderr);
if (r.error) { console.error(r.error.message); process.exit(1); }
process.exit(r.status == null ? 1 : r.status);

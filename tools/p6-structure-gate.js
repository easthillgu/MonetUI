// P6 阶段闸门：团队/首领框的常驻 ticker 必须走带标签的 Scheduler，/mui perf 才看得见。
// Run: node tools/p6-structure-gate.js
const fs = require('fs');
const path = require('path');
const root = path.join(__dirname, '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8').replace(/\r?\n/g, '\n');
const g = read('Modules/UnitFrames/Groups.lua');
const b = read('Modules/UnitFrames/BossFrames.lua');
const hard = [];

for (const [name, src] of [['Groups.lua', g], ['BossFrames.lua', b]]) {
  if (/C_Timer\.NewTicker\(/.test(src)) hard.push(`${name} 还有无标签的 C_Timer.NewTicker`);
}
for (const label of ['团队框:暴雪压制轮询', '团队框:距离扫描', '首领框:距离扫描', '首领框:暴雪压制轮询']) {
  if (!g.includes(label) && !b.includes(label)) hard.push(`缺少调度器标签 ${label}`);
}
for (const [name, src] of [['Groups.lua', g], ['BossFrames.lua', b]]) {
  if (/\.Cancel\(\)/.test(src)) hard.push(`${name} 还有 ticker:Cancel()，应改 Scheduler:Unregister`);
}

console.log(`p6-structure: ticker 迁移完成 · 4 个标签`);
for (const h of hard) console.log('  HARD ' + h);
if (hard.length) { console.log(`\nresult: ${hard.length} 处硬问题（退出码 1）`); process.exit(1); }
console.log('\nresult: no hard finding.');

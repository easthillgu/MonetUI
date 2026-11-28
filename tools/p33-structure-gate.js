// P3.3 阶段闸门：SimpleConfig 的页面注册 / 高度收口结构必须完整。
// 静态检查，不建面板（harness 不跑 Config:Build）。
// Run: node tools/p33-structure-gate.js
const fs = require('fs');
const path = require('path');
const src = fs.readFileSync(path.join(__dirname, '..', 'Config', 'SimpleConfig.lua'), 'utf8').replace(/\r?\n/g, '\n');

const EXPECT = [
  'theme', 'chat', 'skins', 'unitFrames', 'groups', 'actionBars', 'nameplates',
  'cooldown', 'minimap', 'infoBar', 'notify', 'tweaks', 'modules',
];
const hard = [];
const registered = [...src.matchAll(/SimpleConfig:AddPage\(\{\s*key\s*=\s*"([^"]+)"/g)].map(m => m[1]);
if (JSON.stringify(registered) !== JSON.stringify(EXPECT)) {
  hard.push(`页面注册顺序不符：期望 ${EXPECT.join(',')} 实得 ${registered.join(',')}`);
}
const endCalls = src.split('\n').filter(l => /\bEndPage\(/.test(l) && !/function EndPage\(/.test(l)).length;
if (endCalls !== EXPECT.length) hard.push(`EndPage 调用 ${endCalls} 处，期望 ${EXPECT.length}`);
if ((src.match(/EndPage\(notifyPage\)/g) || []).length !== 1) hard.push('notifyPage 的高度没有走 EndPage(notifyPage)');
if (!/pageDefs = \{\}/.test(src)) hard.push('Build 重建时没有清空 pageDefs');
if (!/for _, def in ipairs\(pageDefs\) do def\.build\(\) end/.test(src)) hard.push('没有按注册顺序执行页面 builder');
// 除 EndPage 实现本身，不许再有手写 bodyHeight 结算
const bodyLines = src.split('\n').filter(l => /\.bodyHeight\s*=\s*-row\.y/.test(l));
if (bodyLines.length !== 1 || !bodyLines[0].includes('(page or sec)')) {
  hard.push(`还有 ${bodyLines.length} 处手写 bodyHeight 结算（应只剩 EndPage 内一处）`);
}

console.log(`p33-structure: 页面 ${registered.length} · EndPage 调用 ${endCalls} · 手写高度 ${bodyLines.length}`);
for (const h of hard) console.log('  HARD ' + h);
if (hard.length) { console.log(`\nresult: ${hard.length} 处硬问题（退出码 1）`); process.exit(1); }
console.log('\nresult: no hard finding.');

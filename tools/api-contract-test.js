// 公共 API 契约闸门：文档 (docs/API-v1.md) 与源码 (Utils/PublicAPI.lua) 双向对照，
// 再用现有 Lua harness 跑一遍真实调用，断言错类型必须被拒且不抛。
//
// Run: node tools/api-contract-test.js
const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

const root = path.join(__dirname, '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8').replace(/\r?\n/g, '\n');
const hard = [];

// ---------------------------------------------------------------------------
// 1) 源码方法名（只认 `function API:X(...)` 的公开方法；本地 helper 是 `local function`）
// ---------------------------------------------------------------------------
const src = read('Utils/PublicAPI.lua');
const srcMethods = new Set();
for (const m of src.matchAll(/^function API:([A-Za-z_]\w*)\s*\(/gm)) srcMethods.add(m[1]);

// ---------------------------------------------------------------------------
// 2) 文档方法名：方法表的 `| `API:X(` 形式；只取方法表那一段到「约束与纪律」之前
// ---------------------------------------------------------------------------
const doc = read('docs/API-v1.md');
const docSection = doc.split('## 方法表')[1];
if (!docSection) {
  hard.push('docs/API-v1.md 缺少「## 方法表」段');
} else {
  const table = docSection.split('## 约束与纪律')[0];
  const docMethods = new Set();
  for (const m of table.matchAll(/`API:([A-Za-z_]\w*)\s*\(/g)) docMethods.add(m[1]);
  for (const name of srcMethods) {
    if (!docMethods.has(name)) hard.push(`文档少写方法 API:${name}`);
  }
  for (const name of docMethods) {
    if (!srcMethods.has(name)) hard.push(`文档写了源码不存在的方法 API:${name}`);
  }
  console.log(`api-contract: 源码方法 ${srcMethods.size} · 文档方法 ${docMethods.size}`);
}

// ---------------------------------------------------------------------------
// 3) Lua harness：public-api-probe.lua 已跑完整调用/错误/机密/工厂/换肤面，
//    这里只转发它的结果。它内部不依赖 gtest，纯 assert，失败即非 0 退出。
// ---------------------------------------------------------------------------
const probe = path.join(__dirname, 'harness', 'public-api-probe.lua');
const lua = spawnSync('lua', [probe], { cwd: root, encoding: 'utf8' });
if (lua.error) {
  hard.push('无法运行 lua harness（lua 不在 PATH？）: ' + lua.error.message);
} else {
  if (lua.stdout) process.stdout.write(lua.stdout);
  if (lua.stderr) process.stdout.write(lua.stderr);
  if (lua.status !== 0) hard.push(`public-api-probe.lua 退出码 ${lua.status}`);
}

// ---------------------------------------------------------------------------
// 4) 常量与能力位契约（静态断言，harness 里不一定覆盖）
// ---------------------------------------------------------------------------
if (!/API\.VERSION\s*=\s*1\b/.test(src)) hard.push('API.VERSION 必须是 1');
if (!/\bAPI\.REV\s*=/.test(src)) hard.push('缺少 API.REV');
if (!/^function API:Has\s*\(/m.test(src)) hard.push('缺少 API:Has 能力位探测');
if (/VERSION\s*=\s*2/.test(src)) hard.push('v1 契约里不能出现 VERSION = 2');

for (const h of hard) console.log('  HARD ' + h);
if (hard.length) { console.log(`\nresult: ${hard.length} 处硬问题（退出码 1）`); process.exit(1); }
console.log('\nresult: no hard finding.');

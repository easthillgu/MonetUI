#!/usr/bin/env node
// C2 跨页设置搜索的结构闸门（2026-12-09 Wave 2）。
//
// 为什么要它：搜索的索引是**建页时顺手登记**的，页面文件里的别名表键写错（标签打错一个字）
// 不会报错、不会崩 —— 只是那条别名永远命中不了。静态闸门在这里的价值就是把
// 「别名键必须真存在于同一页的行工厂标签里」变成退出码。
//
// 判定（任一不满足 = 硬问题，退出码 1）：
//   1) Config/Search.lua 存在，且挂进 Config.xml（在 Pages 之后）；
//   2) SimpleConfig 在 MakeCheckbox / MakeDropdown / MakeButton / Group 里登记索引；
//   3) SimpleConfig 暴露 EnsureAllPages / ScrollTo / SearchIndex / SetKeywords；
//   4) Search:Query 先 EnsureAllPages 再匹配；点结果走 SelectPageByKey + ScrollTo（先建页再滚）；
//   5) Core 注册了 find / search 命令；
//   6) 每个页面的 SetKeywords 别名键，必须真的出现在同一文件的工厂标签里。

const fs = require("node:fs");
const path = require("node:path");

const ROOT = path.resolve(__dirname, "..");
const read = (rel) => fs.readFileSync(path.join(ROOT, rel), "utf8");
const hard = [];

const cfgSrc = read("Config/SimpleConfig.lua");
const xml = read("Config/Config.xml");
const core = read("Core.lua");

// 1) 文件与加载序
if (!fs.existsSync(path.join(ROOT, "Config/Search.lua"))) hard.push("Config/Search.lua 不存在");
const xmlSearchAt = xml.indexOf('<Script file="Search.lua"/>');
const xmlCvarAt = xml.indexOf('<Script file="Pages/CVar.lua"/>');
if (xmlSearchAt === -1) hard.push("Config.xml 没有加载 Search.lua（新 .lua 不挂 xml = 静默不加载）");
if (xmlSearchAt !== -1 && xmlCvarAt !== -1 && xmlSearchAt < xmlCvarAt) {
  hard.push("Search.lua 必须排在 Pages/* 之后（别名表在页面加载时注册）");
}

// 2) 行工厂登记索引
for (const [name, re] of [
  ["MakeCheckbox", /IndexRow\("check", parent, label, yOffset/],
  ["MakeDropdown", /IndexRow\("drop", parent, caption, y/],
  ["MakeButton", /IndexRow\("button", parent, label, y\)/],
  ["Group", /IndexRow\("section", parent, caption, y\)/],
]) {
  if (!re.test(cfgSrc)) hard.push(`${name} 没有登记搜索索引（C2）`);
}
if (!/local function IndexRow\(kind, parent, label, y, path\)/.test(cfgSrc)) hard.push("IndexRow 不存在");
if (!/searchPageOf\[body\] = entry/.test(cfgSrc)) hard.push("BeginPage 没把正文框登记进 searchPageOf（工厂反查不到页）");
if (!/buildingPage = page/.test(cfgSrc)) hard.push("EnsurePage 没有设 buildingPage（索引会落到上一页）");

// 3) 公共读数 / 跳转
for (const method of ["EnsureAllPages", "ScrollTo", "SearchIndex", "SetKeywords"]) {
  if (!new RegExp(`function SimpleConfig:${method}\\(`).test(cfgSrc)) hard.push(`SimpleConfig:${method} 不存在`);
}

// 行 y 是 WoW 锚点负偏移（向下为负），ScrollTo 必须先换算成自上而下距离；
// 直接 setOffset(y-12) 会把负偏移钳到 0，搜索点底部行时停在页首（2026-12-09 实机暴露）。
const scrollBody = (cfgSrc.match(/function SimpleConfig:ScrollTo\(y\)[\s\S]*?\nend\n/) || [""])[0];
if (!/yv < 0 and -yv or yv/.test(scrollBody)) {
  hard.push("ScrollTo 没把 WoW 负锚点偏移换算成自上而下距离（负行会被钳到页首）");
}

// 4) 搜索引擎
const searchSrc = fs.existsSync(path.join(ROOT, "Config/Search.lua")) ? read("Config/Search.lua") : "";
if (searchSrc) {
  if (!/function Search:Query\(text\)/.test(searchSrc)) hard.push("Search:Query 不存在");
  const queryBody = (searchSrc.match(/function Search:Query\(text\)[\s\S]*?\nend\n/) || [""])[0];
  if (!/SimpleConfig:EnsureAllPages\(\)/.test(queryBody)) hard.push("Query 没有先 EnsureAllPages（未建页没有索引）");
  const goBody = (searchSrc.match(/function Search:Go\(row\)[\s\S]*?\nend\n/) || [""])[0];
  if (!/SelectPageByKey/.test(goBody) || !/ScrollTo/.test(goBody)) hard.push("Search:Go 没走 SelectPageByKey + ScrollTo");
  if (/SetOffset/.test(searchSrc)) hard.push("Search.lua 直接调了 SetOffset（滚动只能走 SimpleConfig:ScrollTo）");
  if (!/function Search:Open\(/.test(searchSrc)) hard.push("Search:Open 不存在（/mui find 与面板按钮都要它）");
  // 浮层必须压在正文之上：正文是 panel 的孙代帧，默认层级只比 panel 高一级，
  // 底衬会画在正文文字下面 —— 实机看起来"浮层是透明的、字叠字"（2026-12-09）。
  if (!/SetFrameLevel\(parent:GetFrameLevel\(\) \+/.test(searchSrc)) {
    hard.push("Search.lua 浮层没有抬到正文之上（SetFrameLevel(parent:GetFrameLevel() + …)）");
  }
  const applyBody = (searchSrc.match(/local function Apply\(\)[\s\S]*?\n    end\n/) || [""])[0];
  if (!/f:SetHeight\(40 \+ math\.max\(1, math\.min\(#hits, MAX_RESULTS\)\) \* ROW_H/.test(applyBody)) {
    hard.push("结果浮层没按显示条数收高（必须 min(#hits, MAX_RESULTS)；用 #hits 会高过面板）");
  }
  // Theme 的 bgAlpha 会再乘 SURFACE_FILL(panel≈0.60)，传 0.98 实际 0.588 —— 压着正文就是两行字叠一起。
  // 建框与主题重涂两处都必须把底色写实。
  const solidCalls = (searchSrc.match(/SolidBackground\(f, 0\.98\)/g) || []).length;
  if (solidCalls < 2) hard.push("浮层底色没写实（SolidBackground 要在建框与换主题两处各调一次）");
}

// 5) 命令入口
if (!/RegisterCommand\(\{ "find", "search" \}/.test(core)) hard.push('Core 没有注册 "find" / "search" 命令');

// 6) 别名键必须真出现在同一页的工厂标签里（拼错一个字 = 永远命中不了的死别名）
const pagesDir = path.join(ROOT, "Config/Pages");
let aliasRows = 0;
for (const file of fs.readdirSync(pagesDir).filter((f) => f.endsWith(".lua")).sort()) {
  const src = fs.readFileSync(path.join(pagesDir, file), "utf8");
  const block = src.match(/SimpleConfig:SetKeywords\("([^"]+)",\s*\{([\s\S]*?)\n\}\)/);
  if (!block) continue;
  const key = block[1];
  if (!new RegExp(`key = "${key}"`).test(src)) hard.push(`${file}: SetKeywords 的页 key "${key}" 与该页 AddPage 不一致`);
  const body = block[2];
  const labels = body.match(/\["([^"]+)"\]\s*=\s*"([^"]*)"/g) || [];
  for (const line of labels) {
    const m = line.match(/\["([^"]+)"\]\s*=\s*"([^"]*)"/);
    const label = m[1];
    aliasRows += 1;
    if (!src.includes(`"${label}"`)) {
      hard.push(`${file}: 别名键「${label}」在这一页找不到同名的行工厂标签（拼错了？）`);
    }
    if (m[2].trim() === "") hard.push(`${file}: 别名「${label}」是空串（写了等于没写）`);
  }
}

if (hard.length) {
  for (const h of hard) console.log("HARD " + h);
  console.log(`\nresult: ${hard.length} 处硬问题（退出码 1）`);
  process.exit(1);
}
console.log(`config-search: Search.lua 已挂载 · 4 个工厂登记索引 · 别名 ${aliasRows} 条且全部对得上标签`);
console.log("\nresult: no hard finding.");

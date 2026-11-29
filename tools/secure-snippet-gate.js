// 安全片段逐字快照闸门：P4.5 搬动 Create/Layout/Stance 之前先冻结所有片段字符串与属性名。
// 任何一处字节变化都会让闸门变红；移动文件本身不会（源码集合跨 ActionBars/*.lua）。
// Run: node tools/secure-snippet-gate.js
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const dir = path.join(__dirname, '..', 'Modules', 'ActionBars');
const src = fs.readdirSync(dir).filter(f => f.endsWith('.lua'))
  .map(f => fs.readFileSync(path.join(dir, f), 'utf8').replace(/\r?\n/g, '\n'))
  .join('\n');

// 片段本体（Secure.lua 的 [[...]] 内容，含原缩进）
const SNIPPETS = {
  ON_STATE_PAGE: `    local page = tonumber(newstate) or 1
    self:SetAttribute("actionpage", page)
    self:ChildUpdate("mui-page", page)`,
  EXIT_SNIPPET: `    if CanExitVehicle() or (UnitOnTaxi and UnitOnTaxi("player")) then
        self:Show()
    else
        self:Hide()
    end`,
  KIND_SNIPPET: `    self:SetAttribute("type", message)
    if message == "pet" then
        self:SetAttribute("typerelease", nil)
    else
        self:SetAttribute("typerelease", "actionrelease")
    end
    self:SetAttribute("checkselfcast", true)
    self:SetAttribute("checkfocuscast", true)
    self:SetAttribute("checkmouseovercast", true)`,
  KEYDOWN_SNIPPET: `    self:SetAttribute("useOnKeyDown", message == "true")`,
};

// 生成式片段的模板串、状态驱动条件、模板串、属性名
const LITERALS = [
  `local page = tonumber(message) or 1; self:SetAttribute('action', %d + (page - 1) * 12)`,
  `[petbattle] hide; show`,
  `[petbattle][overridebar][vehicleui][possessbar][shapeshift] hide; show`,
  `[petbattle][overridebar][vehicleui][possessbar] hide; show`,
  `[canexitvehicle]c;[mounted]m;n`,
  `[bar:6]6;[bar:5]5;[bar:4]4;[bar:3]3;[bar:2]2;[possessbar]16;`,
  `[overridebar]18;[shapeshift]17;[vehicleui]16;[bonusbar:5]11;`,
  `[bonusbar:4]10;[bonusbar:3]9;[bonusbar:2]8;[bonusbar:1]7;1`,
  `SecureHandlerStateTemplate`,
  `SecureHandlerStateTemplate, BackdropTemplate`,
  `SecureHandlerClickTemplate`,
  `SecureActionButtonTemplate`,
  `_onstate-page`, `_onstate-exit`,
  `_childupdate-`, `mui-page`, `mui-kind`, `mui-keydown`,
  `"actionpage"`, `"action"`, `"type"`, `"typerelease"`, `"actionrelease"`,
  `"checkselfcast"`, `"checkfocuscast"`, `"checkmouseovercast"`, `"useOnKeyDown"`,
  `SetAttributeNoHandler`, `ChildUpdate`, `RegisterStateDriver`,
];

const hard = [];
for (const [name, text] of Object.entries(SNIPPETS)) {
  if (!src.includes(text)) hard.push(`片段 ${name} 字节变了`);
}
for (const lit of LITERALS) {
  if (!src.includes(lit)) hard.push(`字面量 ${lit} 不见了`);
}

// 额外一层：把片段本体的哈希写进输出，换文件时可以肉眼比对前后一致
const digest = crypto.createHash('sha256')
  .update(Object.values(SNIPPETS).join('\n---\n'))
  .digest('hex').slice(0, 16);

console.log(`secure-snippet: 片段 ${Object.keys(SNIPPETS).length} · 字面量 ${LITERALS.length} · digest ${digest}`);
for (const h of hard) console.log('  HARD ' + h);
if (hard.length) { console.log(`\nresult: ${hard.length} 处硬问题（退出码 1）`); process.exit(1); }
console.log('\nresult: no hard finding.');

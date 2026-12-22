#!/usr/bin/env node
/*
 * tools/audit-zerocost.js
 *
 * A7（docs/ANALYSIS-EUI-FEATURES-2026-12-22.md）："关掉时不花一分钱" —— 不建帧、不注册事件、不挂钩。
 *
 * 模块级零成本已经由 Core 保证（关掉的模块不会跑 Initialize）。这条闸门盯的是**文件作用域**：
 * 模块文件在被 require / 加载的那一刻就执行的语句。那种写法的问题是"关掉的模块照样建帧、照样收事件"，
 * 而且从配置面板上看不出来。
 *
 * 判据：行首没有缩进、且不是注释 / 关键字行、且出现下列之一 ——
 *   建帧   CreateFrame( / CreateTexture( / CreateFontString(
 *   事件   EventBus:Register / EventBus:RegisterUnit / :RegisterEvent(
 *   定时   Scheduler:Every / Scheduler:EveryFrame
 *   钩子   hooksecurefunc(
 *   脚本   :SetScript(
 *
 * 白名单 tools/zerocost-baseline.json：文件 → 允许出现在文件作用域的语句片段（按归一化文本比对）。
 * 基线里"当前不存在的条目"会提示可清理；出现基线外的新条目 ⇒ 退出码 1。
 *
 * 局限（写在这里免得下一个人误信）：判断"是不是文件作用域"用的是行首缩进启发式，不是语法树。
 * 因此本文件的行首风格（正文一律缩进、顶级语句一律顶格）是这条闸门的前提。
 * 需要临时豁免时加 `-- ZEROCOST-OK: 理由` 行尾注释。
 */

const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '..');
const BASELINE = path.join(__dirname, 'zerocost-baseline.json');

const SCAN_DIRS = ['Modules'];
const PATTERNS = [
  ['frame', /\bCreateFrame\s*\(/],
  ['frame', /\bCreateTexture\s*\(/],
  ['frame', /\bCreateFontString\s*\(/],
  ['event', /EventBus:Register(Unit)?\s*\(/],
  ['event', /:RegisterEvent\s*\(/],
  ['timer', /Scheduler:Every(Frame)?\s*\(/],
  ['hook',  /hooksecurefunc\s*\(/],
  ['script', /:SetScript\s*\(/],
];

const KEYWORD = /^(local\s+function|function|if|for|while|repeat|do|end|else|elseif|until|return|break|--)/;

function walk(dir, out) {
  for (const name of fs.readdirSync(dir)) {
    const full = path.join(dir, name);
    const stat = fs.statSync(full);
    if (stat.isDirectory()) walk(full, out);
    else if (name.endsWith('.lua')) out.push(full);
  }
  return out;
}

function normalize(text) {
  return text.replace(/\s+/g, ' ').trim();
}

function scanFile(file) {
  const hits = [];
  const lines = fs.readFileSync(file, 'utf8').split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i];
    if (!raw || /^\s/.test(raw)) continue;          // 有缩进 ⇒ 认为是块内
    const text = raw.trim();
    if (text === '' || KEYWORD.test(text)) continue; // 注释 / 关键字行
    if (text.includes('ZEROCOST-OK')) continue;      // 行尾显式豁免（要写理由）
    for (const [kind, re] of PATTERNS) {
      if (re.test(text)) {
        hits.push({ line: i + 1, kind, text: normalize(text) });
        break;
      }
    }
  }
  return hits;
}

function rel(file) {
  return path.relative(ROOT, file).replace(/\\/g, '/');
}

const files = [];
for (const dir of SCAN_DIRS) {
  const full = path.join(ROOT, dir);
  if (fs.existsSync(full)) walk(full, files);
}

const baseline = fs.existsSync(BASELINE) ? JSON.parse(fs.readFileSync(BASELINE, 'utf8')) : {};
const seenBaseline = new Set();
const offenders = [];

for (const file of files) {
  const key = rel(file);
  const hits = scanFile(file);
  if (hits.length === 0) continue;
  for (const hit of hits) {
    const id = `${key} :: ${hit.kind} :: ${hit.text}`;
    if ((baseline[key] || []).includes(id)) {
      seenBaseline.add(id);
    } else {
      offenders.push({ file: key, ...hit });
    }
  }
}

console.log(`audit-zerocost · 扫描 ${files.length} 个模块文件 · 基线 ${Object.keys(baseline).length} 个文件`);

if (offenders.length === 0) {
  console.log('✓ 没有基线之外的文件作用域建帧 / 事件 / 定时 / 钩子 / 脚本写入。');
} else {
  console.log(`✗ 发现 ${offenders.length} 处**文件作用域**的零成本违规（模块关掉时仍然会发生）：`);
  for (const o of offenders) {
    console.log(`  ${o.file}:${o.line}  [${o.kind}]  ${o.text}`);
  }
  console.log('');
  console.log('处理方式（二选一）：');
  console.log('  · 搬进 Initialize / SetEnabled，或改成首次真正需要时才建（首选）；');
  console.log('  · 确实是"一次就够、且与模块开关无关"的，写进 tools/zerocost-baseline.json（要带理由注释）。');
}

const stale = [];
for (const [file, ids] of Object.entries(baseline)) {
  if (file.startsWith('_') || !Array.isArray(ids)) continue;   // "_note" 之类是注释键
  for (const id of ids) if (!seenBaseline.has(id)) stale.push(id);
}
if (stale.length) {
  console.log('');
  console.log(`· 基线里有 ${stale.length} 条已经不存在（可以清理，不阻塞）：`);
  for (const id of stale) console.log(`    ${id}`);
}

process.exit(offenders.length === 0 ? 0 : 1);

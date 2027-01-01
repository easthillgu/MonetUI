#!/usr/bin/env node
// 皮肤覆盖度发布闸门（自校验）—— 客户端版本 → 本地暴雪数据库 → 覆盖度 100%
//
// 流程（对应 docs/CHECKS.md 的自校验一节，也由 tools/harness/release-dev-gate-probe.lua
// 与 .github/workflows/release.yml 在打包前调用）：
//   1. 读客户端版本：<客户端根>/Wow.exe 的 PE FileVersion（VS_FIXEDFILEINFO）
//      —— 也可以 --version x.y.z.b 显式传入，或 --client <dir> 指定别的客户端根；
//      找不到客户端时（比如 CI）视为「客户端未知」，跳过版本比较、直接按本地库校验。
//   2. 读本地暴雪数据库版本：<framexml-source>/version.txt（Gethe/wow-ui-source @ forever）。
//   3. 客户端版本 > 本地库版本 → 触发一次数据库更新（git pull --ff-only origin forever；
//      本地库不存在则浅克隆一次）。更新后仍落后 → 不通过（--allow-stale-db 才放行）。
//      注意：一次运行最多触发一次更新，不做重试死循环。
//   4. 用 camelot 口径枚举 framexml-source 里的顶层暴雪窗口（真加载 TOC + 非注释 + 非 virtual），
//      分档：皮肤层引用 / 其它模块接管 / 台账豁免（tools/skin-coverage-ledger.js）/ 遗漏。
//   4b. 字体覆盖：按 Blizzard_Fonts_Shared.toc 真加载项（排除 [AllowLoad Glue] 登录界面专属）
//      枚举全部全局字体对象（<FontFamily> / <Font>），逐个核对是否在 Modules/Skins/Skins.lua 的
//      FONT_OBJECTS 或台账 FONT_EXEMPT 里。
//   5. 窗口覆盖度与字体覆盖度都必须 100%（遗漏 0 个），否则打印遗漏清单并 exit 1 —— 拒绝发布。
//
// 用法：
//   node tools/skin-coverage-gate.js                 本地默认：用 WOWFOREVER 客户端 + 本仓 framexml-source
//   node tools/skin-coverage-gate.js --offline       不访问网络/不更新数据库（探针与只读自查用）
//   node tools/skin-coverage-gate.js --json          机器可读输出（CI 日志折叠用）
//   node tools/skin-coverage-gate.js --version 1.60.1.71619   显式指定客户端版本
//   node tools/skin-coverage-gate.js --client <dir>  指定客户端根目录（含 Wow.exe）
//   node tools/skin-coverage-gate.js --source <dir>  指定 framexml-source 目录
//   node tools/skin-coverage-gate.js --allow-stale-db  本地库仍落后客户端时只 WARN 不拦截
'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const { CATEGORIES, EXEMPT, FONT_EXEMPT } = require('./skin-coverage-ledger.js');

const REPO = path.resolve(__dirname, '..');
const UPSTREAM_URL = 'https://github.com/Gethe/wow-ui-source.git';
const UPSTREAM_BRANCH = 'forever';
const DEFAULT_CLIENT_DIR = path.join(os.homedir(), 'Documents', 'Blizzards', 'WOWFOREVER', 'World of Warcraft', '_forever_');
const CLIENT_EXES = ['Wow.exe', 'WowClassic.exe', 'WowForever.exe'];

// ---------------------------------------------------------------------------
// 参数
// ---------------------------------------------------------------------------
function parseArgs(argv) {
  const o = {
    offline: false, json: false, allowStaleDb: false,
    version: null, client: null, source: null,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const next = () => (i + 1 < argv.length ? argv[++i] : null);
    if (a === '--offline') o.offline = true;
    else if (a === '--json') o.json = true;
    else if (a === '--allow-stale-db') o.allowStaleDb = true;
    else if (a === '--version') o.version = next();
    else if (a === '--client') o.client = next();
    else if (a === '--source') o.source = next();
    else if (a === '-h' || a === '--help') {
      console.log(fs.readFileSync(__filename, 'utf8').split('\n').slice(1, 27).join('\n'));
      process.exit(0);
    } else {
      console.error(`未知参数：${a}`);
      process.exit(2);
    }
  }
  return o;
}

// ---------------------------------------------------------------------------
// 版本号：x.y.z.b ⇄ [x, y, z, b]
// ---------------------------------------------------------------------------
function parseVersion(str) {
  if (!str) return null;
  const m = String(str).match(/(\d+)\.(\d+)\.(\d+)(?:\.(\d+))?/);
  if (!m) return null;
  return [Number(m[1]), Number(m[2]), Number(m[3]), Number(m[4] || 0)];
}
function cmpVersion(a, b) {
  for (let i = 0; i < 4; i++) {
    const d = (a[i] || 0) - (b[i] || 0);
    if (d !== 0) return d < 0 ? -1 : 1;
  }
  return 0;
}
const fmtVersion = v => (v ? v.join('.') : '?');

// ---------------------------------------------------------------------------
// 读 Wow.exe 的 PE VS_FIXEDFILEINFO FileVersion（不依赖 PowerShell，跨平台）
// ---------------------------------------------------------------------------
function readPeFileVersion(exePath) {
  const buf = fs.readFileSync(exePath);
  if (buf.length < 0x100 || buf.readUInt16LE(0) !== 0x5a4d) throw new Error('不是 PE 文件');
  const peOff = buf.readUInt32LE(0x3c);
  if (buf.readUInt32LE(peOff) !== 0x00004550) throw new Error('缺 PE 签名');
  const coff = peOff + 4;
  const numSections = buf.readUInt16LE(coff + 2);
  const optSize = buf.readUInt16LE(coff + 16);
  const opt = peOff + 24;
  const magic = buf.readUInt16LE(opt);
  const ddOff = opt + (magic === 0x20b ? 112 : 96); // PE32+ : PE32
  const rsrcRva = buf.readUInt32LE(ddOff + 2 * 8);
  if (!rsrcRva) throw new Error('没有资源目录');
  const secOff = opt + optSize;
  const sections = [];
  for (let i = 0; i < numSections; i++) {
    const s = secOff + i * 40;
    sections.push({
      va: buf.readUInt32LE(s + 12),
      size: Math.max(buf.readUInt32LE(s + 8), buf.readUInt32LE(s + 16)),
      raw: buf.readUInt32LE(s + 20),
    });
  }
  const rvaToOff = (rva) => {
    for (const s of sections) {
      if (rva >= s.va && rva < s.va + s.size) return s.raw + (rva - s.va);
    }
    throw new Error('RVA 不在任何节里：0x' + rva.toString(16));
  };
  const base = rvaToOff(rsrcRva);
  // 资源目录：named/id 计数 + 8 字节条目；高位置 1 → 子目录（相对 base），否则 → 数据条目
  const dirEntries = (rel) => {
    const off = base + rel;
    const named = buf.readUInt16LE(off + 12);
    const ids = buf.readUInt16LE(off + 14);
    const out = [];
    for (let i = 0; i < named + ids; i++) {
      const e = off + 16 + i * 8;
      const nameOrId = buf.readUInt32LE(e);
      const dataOrDir = buf.readUInt32LE(e + 4);
      out.push({ id: nameOrId, dir: dataOrDir, isDir: (dataOrDir & 0x80000000) !== 0 });
    }
    return out;
  };
  const sub = (rel) => dirEntries(rel).find(e => e.isDir && e.dir < 0x80000000);
  const lvl1 = dirEntries(0).find(e => e.isDir && e.id === 16); // RT_VERSION
  if (!lvl1) throw new Error('没有 RT_VERSION');
  const lvl2 = dirEntries(lvl1.dir & 0x7fffffff);
  if (!lvl2.length) throw new Error('RT_VERSION 为空');
  const lvl2Rel = lvl2[0].isDir ? (lvl2[0].dir & 0x7fffffff) : null;
  if (lvl2Rel === null) throw new Error('RT_VERSION 结构异常');
  const lvl3 = dirEntries(lvl2Rel);
  if (!lvl3.length || lvl3[0].isDir) throw new Error('RT_VERSION 数据条目缺失');
  const res = lvl3[0].dir;
  const dataRva = buf.readUInt32LE(base + res);
  const dataSize = buf.readUInt32LE(base + res + 4);
  const vOff = rvaToOff(dataRva);
  const block = buf.subarray(vOff, vOff + dataSize);
  // 优先读 StringFileInfo 的 "FileVersion"（UTF-16）—— 暴雪客户端的 VS_FIXEDFILEINFO 是
  // 把版本串拆成 160.1.7161.9 这种数字拼接（2026-12 实测 Wow.exe），只有 StringFileInfo 才是 1.60.1.71619。
  const key = Buffer.from('FileVersion', 'utf16le');
  for (let at = block.indexOf(key); at >= 0; at = block.indexOf(key, at + key.length)) {
    let p = at + key.length + 2; // 跳过键的 UTF-16 NUL
    while (p + 1 < block.length && block[p] === 0 && block[p + 1] === 0) p += 2;
    let s = '';
    while (p + 1 < block.length && !(block[p] === 0 && block[p + 1] === 0)) {
      s += String.fromCharCode(block[p] | (block[p + 1] << 8));
      p += 2;
    }
    const m = s.match(/^\d+\.\d+\.\d+\.\d+$/);
    if (m) return parseVersion(s);
  }
  // 兜底：VS_FIXEDFILEINFO 的 dwSignature = 0xFEEF04BD
  const sig = Buffer.from([0xbd, 0x04, 0xef, 0xfe]);
  const at = block.indexOf(sig);
  if (at < 0) throw new Error('版本资源里既没有 FileVersion 字符串也没有 VS_FIXEDFILEINFO');
  const ms = block.readUInt32LE(at + 8);
  const ls = block.readUInt32LE(at + 12);
  return [ms >>> 16, ms & 0xffff, ls >>> 16, ls & 0xffff];
}

function detectClientVersion(args) {
  if (args.version) {
    const v = parseVersion(args.version);
    if (!v) { console.error(`--version 无法解析：${args.version}`); process.exit(2); }
    return { version: v, exe: null, note: '--version 指定' };
  }
  const dir = args.client || DEFAULT_CLIENT_DIR;
  for (const name of CLIENT_EXES) {
    const exe = path.join(dir, name);
    if (!fs.existsSync(exe)) continue;
    try {
      return { version: readPeFileVersion(exe), exe, note: path.basename(exe) + ' FileVersion' };
    } catch (e) {
      // PE 解析失败时 Windows 上退回 PowerShell 的 VersionInfo
      if (process.platform === 'win32') {
        const r = spawnSync('powershell', ['-NoProfile', '-Command',
          `(Get-Item -LiteralPath '${exe.replace(/'/g, "''")}').VersionInfo.FileVersion`], { encoding: 'utf8', timeout: 30000 });
        const v = parseVersion((r.stdout || '').trim());
        if (v) return { version: v, exe, note: 'PowerShell VersionInfo' };
      }
      return { version: null, exe, note: `读取失败：${e.message}` };
    }
  }
  return { version: null, exe: null, note: `客户端根不存在或找不到 ${CLIENT_EXES.join(' / ')}（${dir}）` };
}

// ---------------------------------------------------------------------------
// 本地暴雪数据库（framexml-source）
// ---------------------------------------------------------------------------
function findDbDir(explicit) {
  const cands = explicit ? [explicit] : [
    path.join(REPO, 'framexml-source'),
    path.join(REPO, '..', 'MonetUI', 'framexml-source'),
    path.join(os.homedir(), 'Documents', 'wowaddonsdev', 'MonetUI', 'framexml-source'),
  ];
  for (const c of cands) {
    if (c && fs.existsSync(path.join(c, 'version.txt')) && fs.existsSync(path.join(c, 'Interface', 'AddOns'))) return path.resolve(c);
  }
  return explicit ? path.resolve(explicit) : path.resolve(cands[0]);
}
function readDbVersion(dbDir) {
  const f = path.join(dbDir, 'version.txt');
  if (!fs.existsSync(f)) return null;
  return parseVersion(fs.readFileSync(f, 'utf8').trim());
}
function git(args, cwd) {
  const r = spawnSync('git', args, { cwd, encoding: 'utf8', timeout: 240000, windowsHide: true });
  return {
    ok: r.status === 0 && !r.error,
    status: r.status,
    out: ((r.stdout || '') + (r.stderr || '')).trim(),
    error: r.error ? String(r.error.message || r.error) : null,
  };
}
// 只触发一次：库不存在 → 浅克隆；存在 → fetch + ff-only merge
function updateDbOnce(dbDir) {
  if (!fs.existsSync(path.join(dbDir, '.git'))) {
    fs.mkdirSync(path.dirname(dbDir), { recursive: true });
    const r = git(['clone', '--depth', '1', '--branch', UPSTREAM_BRANCH, '--single-branch', UPSTREAM_URL, dbDir], REPO);
    return { ok: r.ok, action: 'clone', detail: r.error || r.out.split(/\r?\n/).slice(-3).join(' | ') };
  }
  const f = git(['-C', dbDir, 'fetch', 'origin', UPSTREAM_BRANCH], REPO);
  if (!f.ok) return { ok: false, action: 'fetch', detail: f.error || f.out.split(/\r?\n/).slice(-3).join(' | ') };
  const m = git(['-C', dbDir, 'merge', '--ff-only', 'FETCH_HEAD'], REPO);
  if (!m.ok) return { ok: false, action: 'merge', detail: m.error || m.out.split(/\r?\n/).slice(-3).join(' | ') };
  return { ok: true, action: 'pull', detail: m.out.split(/\r?\n/)[0] || '' };
}

// ---------------------------------------------------------------------------
// 覆盖度统计（与 camelot 真加载口径一致）
// ---------------------------------------------------------------------------
function parseToc(addonDir, addOnsDir) {
  const res = { files: [], loadOnDemand: null };
  const tocs = fs.readdirSync(addonDir).filter(f => f.toLowerCase().endsWith('.toc'));
  if (!tocs.length) return res;
  const seen = new Map();
  let lodSeen = null;
  for (const f of tocs) {
    const lines = fs.readFileSync(path.join(addonDir, f), 'utf8').split(/\r?\n/);
    let headerAllow = null, lod = null;
    for (const raw of lines) {
      const line = raw.trim();
      if (!line) continue;
      if (line.startsWith('##')) {
        let m = line.match(/^##\s*AllowLoadGameType\s*:\s*(.+)$/i);
        if (m) headerAllow = m[1].split(',').map(s => s.trim().toLowerCase());
        m = line.match(/^##\s*LoadOnDemand\s*:\s*(\d+)/i);
        if (m) lod = parseInt(m[1], 10);
        continue;
      }
      if (line.startsWith('#')) continue;
      const allowM = line.match(/\[AllowLoadGameType([^\]]*)\]/i);
      const exclM = line.match(/\[ExcludeLoadGameType([^\]]*)\]/i);
      const allow = allowM ? allowM[1].split(',').map(s => s.trim().toLowerCase()) : headerAllow;
      const excl = exclM ? exclM[1].split(',').map(s => s.trim().toLowerCase()) : [];
      if (allow && !allow.includes('camelot')) continue;
      if (excl.includes('camelot')) continue;
      const fileRef = line.split(/\s+/)[0].replace(/\[Game\]/g, 'Camelot').replace(/\[Family\]/g, 'Mainline').replace(/\\/g, '/');
      const abs = path.join(addonDir, fileRef);
      if (!fs.existsSync(abs)) continue;
      seen.set(path.basename(fileRef), path.relative(addOnsDir, abs).replace(/\\/g, '/'));
    }
    if (lod !== null) lodSeen = lod;
  }
  res.files = [...seen.values()];
  res.loadOnDemand = lodSeen;
  return res;
}

const TAG = /<(Frame|Button|CheckButton|Slider|DropDownButton|ScrollFrame|EditBox)\b([^>]*?)\/?>/g;
const attrOf = (s, n) => { const m = s.match(new RegExp('\\b' + n + '="([^"]*)"')); return m ? m[1] : null; };
const NON_WINDOW_SUFFIX = /(?:Tooltip|Button|Underlay|Overlay|Display|Status|Alerts|Container|Manager|Cursor|Blur|Background|Backdrop|Tab|Template)$/;
const stripXmlComments = (txt) => txt.replace(/<!--[\s\S]*?-->/g, '');

function collectWindows(addOnsDir) {
  const addonDirs = fs.readdirSync(addOnsDir).filter(d => d.startsWith('Blizzard_') && fs.statSync(path.join(addOnsDir, d)).isDirectory());
  const windows = new Map();
  const stats = { addons: 0, files: 0, virtualSkipped: [] };
  for (const a of addonDirs) {
    const toc = parseToc(path.join(addOnsDir, a), addOnsDir);
    if (!toc.files.length) continue;
    stats.addons += 1;
    stats.files += toc.files.length;
    for (const rel of toc.files) {
      if (!rel.endsWith('.xml')) continue;
      const full = path.join(addOnsDir, rel);
      const txt = stripXmlComments(fs.readFileSync(full, 'utf8'));
      let m;
      TAG.lastIndex = 0;
      while ((m = TAG.exec(txt))) {
        const a2 = m[2];
        const name = attrOf(a2, 'name');
        if (!name || name.includes('Template') || name.includes('.')) continue;
        if (!/^[A-Z][A-Za-z0-9]*$/.test(name)) continue;
        const parent = attrOf(a2, 'parent');
        if (!(parent === 'UIParent' || parent === 'UIParentLoadAddOnBlurFrame' || parent === 'PARENT')) continue;
        const strata = attrOf(a2, 'frameStrata');
        const hidden = attrOf(a2, 'hidden');
        const mouse = attrOf(a2, 'enableMouse');
        if (!(strata || (hidden === 'true' && mouse === 'true'))) continue;
        if (strata === 'TOOLTIP') continue;
        if (NON_WINDOW_SUFFIX.test(name)) continue;
        if (attrOf(a2, 'virtual') === 'true') { // 模板，不实例化 → 不是窗口
          if (!stats.virtualSkipped.includes(name)) stats.virtualSkipped.push(name);
          continue;
        }
        if (!windows.has(name)) windows.set(name, { addon: a, file: rel });
      }
    }
  }
  return { windows, stats };
}

function listLuaRecursive(dir, out = []) {
  if (!fs.existsSync(dir)) return out;
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, ent.name);
    if (ent.isDirectory()) listLuaRecursive(p, out);
    else if (ent.name.endsWith('.lua')) out.push(p);
  }
  return out;
}
function collectRefs(files) {
  const full = new Set();
  const firstSeg = new Set();
  const re = /["']([A-Z][A-Za-z0-9]*(?:\.[A-Z][A-Za-z0-9_]*)*)["']/g;
  for (const f of files) {
    const txt = fs.readFileSync(f, 'utf8');
    for (const s of txt.matchAll(re)) {
      full.add(s[1]);
      firstSeg.add(s[1].split('.')[0]);
    }
  }
  return (name) => full.has(name) || firstSeg.has(name);
}

// ---------------------------------------------------------------------------
// 字体覆盖：Blizzard_Fonts_Shared 真加载共享字体对象
// ---------------------------------------------------------------------------
// 口径：按 Blizzard_Fonts_Shared.toc 实际加载行（跳过 [AllowLoad Glue] 登录界面专属；
// [Family] 解析为 Mainline），解析 <FontFamily name> / <Font name> 定义的全局字体对象。
// 每个都必须落在 Modules/Skins/Skins.lua 的 FONT_OBJECTS 或 FONT_EXEMPT 台账里。
function collectSharedFonts(addOnsDir) {
  const dir = path.join(addOnsDir, 'Blizzard_Fonts_Shared');
  const tocPath = path.join(dir, 'Blizzard_Fonts_Shared.toc');
  const fonts = new Map();
  const sources = [];
  if (!fs.existsSync(tocPath)) return { fonts, sources };
  const toc = fs.readFileSync(tocPath, 'utf8');
  for (let line of toc.split(/\r?\n/)) {
    line = line.trim();
    if (!line || line.startsWith('#')) continue;
    if (/\[AllowLoad Glue\]/.test(line)) continue; // 登录 / 选角界面专属，游戏内不加载
    let rel = line.replace(/\[AllowLoad[^\]]*\]/gi, '').trim(); // 只去加载条件，保留 [Family] 目录占位
    if (!rel || !/\.xml$/i.test(rel)) continue;
    rel = rel.replace(/\[Family\]/g, 'Mainline').replace(/\\/g, '/');
    const full = path.join(dir, rel);
    if (!fs.existsSync(full)) continue;
    sources.push(rel);
    const txt = stripXmlComments(fs.readFileSync(full, 'utf8'));
    for (const m of txt.matchAll(/<(?:FontFamily|Font)\s+name="([^"]+)"/g)) {
      const name = m[1];
      if (!fonts.has(name)) fonts.set(name, rel);
    }
  }
  return { fonts, sources };
}

function collectFontObjects() {
  const file = path.join(REPO, 'Modules', 'Skins', 'Skins.lua');
  const txt = fs.readFileSync(file, 'utf8');
  const m = txt.match(/local FONT_OBJECTS\s*=\s*\{([\s\S]*?)\n\}/);
  const names = new Set();
  if (m) {
    const body = m[1].replace(/--[^\n]*/g, '');
    for (const s of body.matchAll(/"([^"]+)"/g)) names.add(s[1]);
  }
  return names;
}

// ---------------------------------------------------------------------------
// 主流程
// ---------------------------------------------------------------------------
function main() {
  const args = parseArgs(process.argv.slice(2));
  const report = {
    repo: REPO, offline: args.offline,
    clientVersion: null, clientSource: null, clientExe: null,
    dbDir: null, dbVersionBefore: null, dbUpdated: false, dbUpdate: null, dbVersion: null,
    totals: null, coveragePct: null, skinPct: null,
    fontTotals: null, fontCoveragePct: null, fontMissing: [],
    fontStaleLedger: [], fontRedundantLedger: [], invalidFontLedger: [],
    missing: [], staleLedger: [], redundantLedger: [], invalidLedger: [],
    pass: false, reasons: [],
  };
  const lines = [];
  const out = (s) => lines.push(s);
  const finish = (code) => {
    report.exitCode = code;
    if (args.json) {
      console.log(JSON.stringify(report, null, 2));
    } else {
      for (const l of lines) console.log(l);
    }
    process.exit(code);
  };

  // ---- 1. 客户端版本 ----
  const client = detectClientVersion(args);
  report.clientVersion = client.version;
  report.clientSource = client.note;
  report.clientExe = client.exe;

  // ---- 2. 本地暴雪数据库 ----
  const dbDir = findDbDir(args.source);
  report.dbDir = dbDir;
  let dbVersion = readDbVersion(dbDir);
  report.dbVersionBefore = dbVersion ? fmtVersion(dbVersion) : null;

  out('== 覆盖度自校验（MonetUI skin-coverage-gate）==');
  out(`仓库            ：${REPO}`);
  out(`本地暴雪数据库  ：${dbDir}${dbVersion ? '（version.txt = ' + fmtVersion(dbVersion) + '）' : '（缺失）'}`);

  // 数据库缺失 → 一次克隆（离线则直接失败）
  if (!dbVersion) {
    if (args.offline) {
      out('本地暴雪数据库不存在，且当前是 --offline（不联网）→ 无法校验覆盖度。');
      out('请先克隆：git clone --depth 1 --branch forever https://github.com/Gethe/wow-ui-source.git framexml-source');
      report.reasons.push('db-missing');
      return finish(1);
    }
    out('本地暴雪数据库不存在 → 触发一次浅克隆（Gethe/wow-ui-source @ forever）…');
    const r = updateDbOnce(dbDir);
    report.dbUpdate = r;
    if (!r.ok) {
      out(`数据库克隆失败（${r.action}）：${r.detail}`);
      report.reasons.push('db-clone-failed');
      return finish(1);
    }
    report.dbUpdated = true;
    dbVersion = readDbVersion(dbDir);
    report.dbVersionBefore = dbVersion ? fmtVersion(dbVersion) : null;
    out(`克隆完成：version.txt = ${dbVersion ? fmtVersion(dbVersion) : '?'}`);
  }
  report.dbVersion = dbVersion ? fmtVersion(dbVersion) : null;

  // ---- 3. 客户端版本 vs 本地库版本 ----
  let versionOk = true;
  if (!client.version) {
    out(`客户端版本      ：未知（${client.note}）→ 跳过版本比较，直接按本地库校验`);
  } else {
    out(`客户端 Wow.exe  ：${fmtVersion(client.version)}（${client.note}）`);
    if (!dbVersion) {
      out('本地库仍无有效 version.txt → 不通过');
      report.reasons.push('db-version-unreadable');
      versionOk = false;
    } else {
      const c = cmpVersion(client.version, dbVersion);
      if (c <= 0) {
        out(c === 0
          ? `版本核对        ：客户端 == 本地库（${fmtVersion(client.version)}），无需更新`
          : `版本核对        ：客户端 ${fmtVersion(client.version)} < 本地库 ${fmtVersion(dbVersion)}（库更新），无需更新`);
      } else if (args.offline) {
        out(`版本核对        ：客户端 ${fmtVersion(client.version)} > 本地库 ${fmtVersion(dbVersion)}，但当前 --offline 不触发更新（仅告警）`);
      } else {
        out(`版本核对        ：客户端 ${fmtVersion(client.version)} > 本地库 ${fmtVersion(dbVersion)} → 触发一次本地暴雪数据库更新…`);
        const r = updateDbOnce(dbDir);
        report.dbUpdate = r;
        report.dbUpdated = r.ok;
        if (!r.ok) {
          out(`数据库更新失败（${r.action}）：${r.detail}`);
          if (!args.allowStaleDb) { report.reasons.push('db-update-failed'); versionOk = false; }
        } else {
          dbVersion = readDbVersion(dbDir);
          report.dbVersion = dbVersion ? fmtVersion(dbVersion) : null;
          out(`更新完成（${r.action}）：本地库版本 → ${report.dbVersion}`);
          if (!dbVersion || cmpVersion(client.version, dbVersion) > 0) {
            out(`本地库更新后仍落后客户端（客户端 ${fmtVersion(client.version)} > 本地库 ${report.dbVersion}）—— 上游 Gethe/wow-ui-source 还没跟上本客户端版本。`);
            if (args.allowStaleDb) {
              out('（--allow-stale-db：仅告警，继续按现有本地库校验覆盖度）');
            } else {
              report.reasons.push('db-stale-after-update');
              versionOk = false;
            }
          }
        }
      }
    }
  }

  // ---- 4. 覆盖度 ----
  const addOnsDir = path.join(dbDir, 'Interface', 'AddOns');
  if (!fs.existsSync(addOnsDir)) {
    out(`找不到 ${addOnsDir} → 无法枚举暴雪窗口。`);
    report.reasons.push('addons-dir-missing');
    return finish(1);
  }
  const { windows, stats } = collectWindows(addOnsDir);
  const skinRef = collectRefs([
    ...listLuaRecursive(path.join(REPO, 'Modules', 'Skins')),
    ...listLuaRecursive(path.join(REPO, 'Utils')),
  ]);
  const allRef = collectRefs([
    ...listLuaRecursive(path.join(REPO, 'Modules')),
    ...listLuaRecursive(path.join(REPO, 'Utils')),
  ]);

  // 台账合法性
  const ledger = new Map();
  for (const [name, entry] of Object.entries(EXEMPT)) {
    if (!Array.isArray(entry) || entry.length < 2 || !CATEGORIES[entry[0]] || !String(entry[1] || '').trim()) {
      report.invalidLedger.push(name);
      continue;
    }
    ledger.set(name, { category: entry[0], reason: entry[1] });
  }

  const tiers = { skin: [], other: [], exempt: [], missing: [] };
  for (const [name, info] of [...windows.entries()].sort((a, b) => a[0].localeCompare(b[0]))) {
    if (skinRef(name)) tiers.skin.push({ name, ...info });
    else if (allRef(name)) tiers.other.push({ name, ...info });
    else if (ledger.has(name)) tiers.exempt.push({ name, ...info, ...ledger.get(name) });
    else tiers.missing.push({ name, ...info });
  }
  const total = windows.size;
  const accounted = tiers.skin.length + tiers.other.length + tiers.exempt.length;
  const coveragePct = total ? (accounted / total * 100) : 0;
  const skinPct = total ? (tiers.skin.length / total * 100) : 0;

  // 台账过期 / 冗余
  const windowNames = new Set(windows.keys());
  for (const [name, info] of [...windows.entries()]) {
    if (ledger.has(name) && (skinRef(name) || allRef(name))) report.redundantLedger.push(name);
  }
  for (const name of Object.keys(EXEMPT)) {
    if (!windowNames.has(name) && !report.redundantLedger.includes(name)) report.staleLedger.push(name);
  }

  const byCat = {};
  for (const w of tiers.exempt) byCat[w.category] = (byCat[w.category] || 0) + 1;

  report.totals = {
    addons: stats.addons, files: stats.files, windows: total,
    skin: tiers.skin.length, otherModule: tiers.other.length,
    exempt: tiers.exempt.length, exemptByCategory: byCat, missing: tiers.missing.length,
    virtualSkipped: stats.virtualSkipped.length,
  };
  report.coveragePct = Number(coveragePct.toFixed(2));
  report.skinPct = Number(skinPct.toFixed(2));
  report.missing = tiers.missing;
  report.otherModule = tiers.other.map(w => w.name);

  out('');
  out('== 覆盖度核对（camelot 真加载口径：非注释、非 virtual 的顶层暴雪窗口）==');
  out(`暴雪插件 ${stats.addons} 个 / 加载文件 ${stats.files} 个 / 顶层窗口 ${total} 个（另有 ${stats.virtualSkipped.length} 个 virtual 模板不计）`);
  out(`  · 皮肤层引用（Modules/Skins + Utils）         ：${tiers.skin.length}（${skinPct.toFixed(1)}%）`);
  out(`  · 其它模块接管（Modules 其余，如动作条/头像） ：${tiers.other.length} —— ${tiers.other.map(w => w.name).join(', ') || '无'}`);
  out(`  · 登记豁免（tools/skin-coverage-ledger.js）   ：${tiers.exempt.length} —— ` +
    Object.entries(byCat).map(([k, v]) => `${CATEGORIES[k]}×${v}`).join('；'));
  out(`  · 遗漏（既无引用也无豁免）                    ：${tiers.missing.length}`);
  out(`覆盖率（已管 + 已登记豁免）：${accounted}/${total} = ${coveragePct.toFixed(1)}%`);

  if (report.redundantLedger.length) {
    out(`⚠ 台账冗余（已被引用或已从窗口清单消失，建议移出台账）：${report.redundantLedger.join(', ')}`);
  }
  if (report.staleLedger.length) {
    out(`⚠ 台账过期（窗口在当前暴雪库里已不存在/已改名，可删除）：${report.staleLedger.join(', ')}`);
  }
  if (report.invalidLedger.length) {
    out(`✗ 台账条目格式非法（缺 category 或理由）：${report.invalidLedger.join(', ')}`);
  }

  if (tiers.missing.length) {
    const byAddon = new Map();
    for (const w of tiers.missing) {
      if (!byAddon.has(w.addon)) byAddon.set(w.addon, []);
      byAddon.get(w.addon).push(`${w.name}（${w.file}）`);
    }
    out('');
    out(`✗ 覆盖度不足 100%：有 ${tiers.missing.length} 个顶层窗口没有换肤、也没有登记豁免 —— 遗漏清单（按暴雪插件分组）：`);
    for (const [a, arr] of [...byAddon].sort()) out(`  [${a}] ${arr.join(', ')}`);
    out('处理方式：在 Modules/Skins/Coverage.lua（或对应皮肤文件）补上换肤；');
    out('确实不该单独换肤的，写进 tools/skin-coverage-ledger.js 并注明 category 与理由。');
  }

  // ---- 4b. 字体对象覆盖度（Blizzard_Fonts_Shared 真加载共享字体）----
  const { fonts: sharedFonts, sources: fontSources } = collectSharedFonts(addOnsDir);
  const fontObjects = collectFontObjects();
  const fontLedger = new Map();
  for (const [name, entry] of Object.entries(FONT_EXEMPT)) {
    if (!Array.isArray(entry) || entry.length < 2 || !CATEGORIES[entry[0]] || !String(entry[1] || '').trim()) {
      report.invalidFontLedger.push(name);
      continue;
    }
    fontLedger.set(name, { category: entry[0], reason: entry[1] });
  }
  const fontTiers = { covered: [], exempt: [], missing: [] };
  for (const name of [...sharedFonts.keys()].sort()) {
    if (fontObjects.has(name)) fontTiers.covered.push(name);
    else if (fontLedger.has(name)) fontTiers.exempt.push({ name, ...fontLedger.get(name) });
    else fontTiers.missing.push({ name, source: sharedFonts.get(name) });
  }
  for (const name of sharedFonts.keys()) {
    if (fontLedger.has(name) && fontObjects.has(name)) report.fontRedundantLedger.push(name);
  }
  for (const name of Object.keys(FONT_EXEMPT)) {
    if (!sharedFonts.has(name) && !report.fontRedundantLedger.includes(name)) report.fontStaleLedger.push(name);
  }
  const fontTotal = sharedFonts.size;
  const fontAccounted = fontTiers.covered.length + fontTiers.exempt.length;
  const fontPct = fontTotal ? (fontAccounted / fontTotal * 100) : 0;
  report.fontTotals = {
    sources: fontSources.length, fonts: fontTotal,
    covered: fontTiers.covered.length, exempt: fontTiers.exempt.length,
    missing: fontTiers.missing.length,
  };
  report.fontCoveragePct = Number(fontPct.toFixed(2));
  report.fontMissing = fontTiers.missing;

  out('');
  out('== 字体覆盖核对（Blizzard_Fonts_Shared 真加载共享字体对象）==');
  out(`共享字体来源 ${fontSources.length} 个 XML（已排除 [AllowLoad Glue] 登录界面专属）/ 全局字体对象 ${fontTotal} 个`);
  out(`  · FONT_OBJECTS 覆盖（Modules/Skins/Skins.lua） ：${fontTiers.covered.length}`);
  out(`  · 登记豁免（skin-coverage-ledger FONT_EXEMPT） ：${fontTiers.exempt.length}` +
    (fontTiers.exempt.length ? ` —— ` + Object.entries(fontTiers.exempt.reduce((acc, e) => {
      acc[e.category] = (acc[e.category] || 0) + 1; return acc;
    }, {})).map(([k, v]) => `${CATEGORIES[k]}×${v}`).join('；') : ''));
  out(`  · 遗漏（既不在 FONT_OBJECTS 也无豁免）         ：${fontTiers.missing.length}`);
  out(`字体覆盖率（已覆盖 + 已登记豁免）：${fontAccounted}/${fontTotal} = ${fontPct.toFixed(1)}%`);

  if (report.fontRedundantLedger.length) {
    out(`⚠ 字体台账冗余（已进 FONT_OBJECTS 或已从共享字体消失，建议移出 FONT_EXEMPT）：${report.fontRedundantLedger.join(', ')}`);
  }
  if (report.fontStaleLedger.length) {
    out(`⚠ 字体台账过期（共享字体库里已无此名，可删除）：${report.fontStaleLedger.join(', ')}`);
  }
  if (report.invalidFontLedger.length) {
    out(`✗ 字体台账条目格式非法（缺 category 或理由）：${report.invalidFontLedger.join(', ')}`);
  }
  if (fontTiers.missing.length) {
    out('');
    out(`✗ 字体覆盖度不足 100%：有 ${fontTiers.missing.length} 个共享字体对象未换肤也未登记豁免 —— 遗漏清单：`);
    out('  ' + fontTiers.missing.map(f => `${f.name}（${f.source}）`).join(', '));
    out('处理方式：把名字加进 Modules/Skins/Skins.lua 的 FONT_OBJECTS；确实不该在游戏内换肤的写进 tools/skin-coverage-ledger.js 的 FONT_EXEMPT。');
  }

  // ---- 5. 结论 ----
  const pass = versionOk && !tiers.missing.length && !fontTiers.missing.length
    && !report.invalidLedger.length && !report.invalidFontLedger.length
    && total > 0 && fontTotal > 0;
  report.pass = pass;
  if (!versionOk) report.reasons.push('version-not-ok');
  if (tiers.missing.length) report.reasons.push('coverage-below-100');
  if (fontTiers.missing.length) report.reasons.push('font-coverage-below-100');
  if (total === 0) report.reasons.push('no-windows');
  if (fontTotal === 0) report.reasons.push('no-fonts');

  out('');
  if (pass) {
    out(`COVERAGE OK 100%（窗口 ${accounted}/${total}：皮肤层 ${tiers.skin.length} + 其它模块 ${tiers.other.length} + 豁免 ${tiers.exempt.length}；` +
      `字体 ${fontAccounted}/${fontTotal}：FONT_OBJECTS ${fontTiers.covered.length} + 豁免 ${fontTiers.exempt.length}，无遗漏）`);
  } else {
    out(`COVERAGE FAIL —— ${report.reasons.join(' / ')} → 拒绝发布。`);
  }
  return finish(pass ? 0 : 1);
}

main();

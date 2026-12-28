// tools/helper-api-gate.js
// Self-check for the modified Lua code: find hand-written helper functions (or
// inline expressions) that duplicate an official API documented for THIS client
// in docs/api/data/wuxian-api.json (the wuxian 1.60 API snapshot).
//
// Why: a local helper like `Clamp()` / `ShortNumber()` is easy to write, but the
// client already exposes official APIs (math.clamp / AbbreviateNumbers / ...).
// Official APIs usually get secret-value handling, localization and performance
// right; a hand-rolled copy drifts and breaks silently when the client updates.
//
// What it checks (default: working-tree Lua changes vs HEAD + untracked Lua):
//   1. HARD  named helper == a documented global / std-lib API name (not delegating)
//   2. HARD  clear name patterns: ShortNumber -> AbbreviateNumbers, class name
//            wrapper -> UnitClass, etc. (API names are resolved from the snapshot;
//            APIs flagged `x` = missing in game are never suggested)
//   3. HARD/HINT body & inline patterns: math.min+math.max -> math.clamp,
//            |cff%02x... -> C_ColorUtil.GenerateTextColorCode, etc.
//   4. HINT  name-token similarity against all global/namespace APIs (review only)
//
// Scope: only functions touched by added lines (or local helpers called on added
// lines) and added inline lines. Use --all for a whole-addon sweep.
//
// Waiver: put `-- official-api: ok - <reason>` on the function definition line,
// its previous line, or (for inline hits) the hit line / previous line.
//
// Usage:
//   node tools/helper-api-gate.js                 # working tree diff vs HEAD (+ untracked)
//   node tools/helper-api-gate.js --staged        # staged diff only
//   node tools/helper-api-gate.js --base <rev>    # diff against a revision
//   node tools/helper-api-gate.js --all           # whole addon Lua sweep
//   node tools/helper-api-gate.js --strict        # HINT also exits 1
//   node tools/helper-api-gate.js --json          # machine-readable result
//   node tools/helper-api-gate.js --self-test     # internal fixture test
//
// Exit code: 1 when a HARD finding exists (or any finding with --strict), else 0.
'use strict';

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const ROOT = path.resolve(__dirname, '..');
const API_FILE = path.join(ROOT, 'docs', 'api', 'data', 'wuxian-api.json');
const META_FILE = path.join(ROOT, 'docs', 'api', 'data', 'meta.json');
const WAIVER_RE = /--\s*official-api\s*:\s*ok\b/i;
const EXCLUDED_PREFIXES = [
  'tools/', 'docs/', 'Libs/', 'framexml-source/', 'Assets-src/',
  '.git/', '.qoder/', '.workbuddy/', '.opencode/', 'node_modules/',
];

// ---------------------------------------------------------------- args
const argv = process.argv.slice(2);
let mode = 'diff';
let baseRef = 'HEAD';
let strict = false;
let asJson = false;
let selfTest = false;
for (let i = 0; i < argv.length; i++) {
  const a = argv[i];
  if (a === '--all') mode = 'all';
  else if (a === '--staged') mode = 'staged';
  else if (a === '--base') { mode = 'base'; baseRef = argv[++i] || ''; if (!baseRef) fail('--base 需要 revision'); }
  else if (a === '--strict') strict = true;
  else if (a === '--json') asJson = true;
  else if (a === '--self-test') selfTest = true;
  else if (a === '--help' || a === '-h') { printHelp(); process.exit(0); }
  else fail('未知参数: ' + a);
}
function fail(msg) { console.error('helper-api-gate: ' + msg); process.exit(2); }
function printHelp() {
  console.log([
    '用法: node tools/helper-api-gate.js [选项]',
    '  (默认)          检查工作区相对 HEAD 的 Lua 改动 + 未跟踪 Lua 文件',
    '  --staged        只检查暂存区改动',
    '  --base <rev>    检查相对指定 revision 的改动',
    '  --all           扫描全部插件 Lua（全仓基线体检）',
    '  --strict        把 HINT（相似候选/代码模式提示）也当失败（退出码 1）',
    '  --json          输出 JSON',
    '  --self-test     运行内置夹具自检',
    '  豁免写法：函数定义行/上一行，或行内命中行/上一行加 `-- official-api: ok - 原因`',
  ].join('\n'));
}

// ---------------------------------------------------------------- API snapshot
function loadApi() {
  if (!fs.existsSync(API_FILE)) fail('找不到 API 快照: ' + API_FILE);
  const raw = JSON.parse(fs.readFileSync(API_FILE, 'utf8'));
  let meta = {};
  try { meta = JSON.parse(fs.readFileSync(META_FILE, 'utf8')); } catch (e) { meta = {}; }
  const apis = [];
  const byFull = new Map();
  for (const entry of raw) {
    const ns = entry.ns || '';
    const obj = entry.o || '';
    for (const fn of entry.f || []) {
      const flags = fn.fl || {};
      if (flags.x) continue; // documented but verified missing in this client
      const full = (ns ? ns + '.' : obj ? obj + ':' : '') + fn.n;
      const args = (fn.a || []).map(a => a[0] + (a[2] || (a[3] !== null && a[3] !== undefined) ? '?' : ''));
      const rets = (fn.r || []).map(r => r[0]);
      const rec = {
        full, ns, obj, name: fn.n, args, rets,
        desc: fn.d || '', flags,
      };
      apis.push(rec);
      if (!byFull.has(full)) byFull.set(full, rec);
    }
  }
  return { apis, byFull, meta };
}

const API_DATA = loadApi();
const API_BY_FULL = API_DATA.byFull;
const API_ALL = API_DATA.apis;

// Exact-match map: true globals (ns "") and documented Lua std extensions
// (math / string / table). Namespaced C_* short names are too collision-prone
// (C_Club.Flush vs local Flush) and are left to the fuzzy/body checks.
const EXACT_BY_SHORT = new Map();
for (const rec of API_ALL) {
  if (rec.obj) continue;
  if (!(rec.ns === '' || rec.ns === 'math' || rec.ns === 'string' || rec.ns === 'table')) continue;
  const key = rec.name.toLowerCase();
  if (!EXACT_BY_SHORT.has(key)) EXACT_BY_SHORT.set(key, []);
  EXACT_BY_SHORT.get(key).push(rec);
}

function apiRecs(names) {
  const out = [];
  for (const n of names) {
    const rec = API_BY_FULL.get(n);
    if (rec && !out.includes(rec)) out.push(rec);
  }
  return out;
}

// Fuzzy index: documented global / namespace functions (no object methods),
// API `x` already filtered in loadApi().
const FUZZY_POOL = [];
for (const rec of API_ALL) {
  if (rec.obj || rec.ns === 'os') continue;
  FUZZY_POOL.push(rec);
}

// ---------------------------------------------------------------- rules
// Curated name rules: hand-written helper names that typically re-implement an
// official API. Candidate names are kept as full API ids and filtered by the
// snapshot at runtime (an API removed/flagged `x` in a future snapshot is skipped).
const NAME_RULES = [
  {
    re: /^(shorten|short|abbrev|abbreviate|compact)(number|num)$|^(shortnumber|abbrevnumber|formatnumber)$/,
    apis: ['AbbreviateNumbers', 'AbbreviateLargeNumbers', 'C_StringUtil.CreateAbbreviatedNumberFormatter'],
    note: '数字缩写 / 大数短格式',
  },
  {
    re: /^(format|fmt|short|pretty|text)(time|duration|cooldown)$|^(time|duration)(text|string|format|short)$|^secondstotime$/,
    apis: ['C_StringUtil.CreateSecondsFormatter'],
    note: '时长 / 冷却文本格式化',
  },
  {
    re: /^(get|unit)?class(name)?$|^classnameofunit$/,
    apis: ['UnitClass'],
    note: '单位职业名查询',
  },
  {
    re: /^(get|unit)?race(name)?$|^racenameofunit$/,
    apis: ['UnitRace'],
    note: '单位种族名查询',
  },
  {
    re: /^(get)?unitname$|^nameofunit$/,
    apis: ['UnitName'],
    note: '单位名字查询',
  },
  {
    re: /^(get)?unithealth$|^healthofunit$/,
    apis: ['UnitHealth'],
    note: '单位血量查询',
  },
  {
    re: /^(get)?unitpower$|^powerofunit$/,
    apis: ['UnitPower'],
    note: '单位能量查询',
  },
  {
    re: /^(get)?unitlevel$/,
    apis: ['UnitLevel'],
    note: '单位等级查询',
  },
  {
    re: /^(healthpercent|unithealthpercent)$/,
    apis: ['UnitHealthPercent'],
    note: '血量百分比（官方 API 自带机密值处理）',
  },
  {
    re: /^(get)?cursorpos(ition)?$/,
    apis: ['GetCursorPosition'],
    note: '鼠标坐标查询',
  },
  {
    re: /^(is)?(any)?modifier(key)?(s)?(down)?$|^(is)?(any)?mod(down)?$/,
    apis: ['IsModifierKeyDown'],
    note: '组合键判断',
  },
  {
    re: /^(encode|to|stringto)hex$|^hextostring$/,
    apis: ['C_EncodingUtil.EncodeHex'],
    note: '十六进制编码',
  },
  {
    re: /^(decode|from)hex$|^stringfromhex$/,
    apis: ['C_EncodingUtil.DecodeHex'],
    note: '十六进制解码',
  },
  {
    re: /^(encode|decode|to|from)base64$/,
    apis: ['C_EncodingUtil.EncodeBase64', 'C_EncodingUtil.DecodeBase64'],
    note: 'Base64 编解码',
  },
  {
    re: /^(encode|decode|to|from|serialize|deserialize)json$/,
    apis: ['C_EncodingUtil.SerializeJSON', 'C_EncodingUtil.DeserializeJSON'],
    note: 'JSON 序列化',
  },
  {
    re: /^escape(lua)?pattern(s)?$|^luapatternescape$/,
    apis: ['C_StringUtil.EscapeLuaPatterns'],
    note: 'Lua 匹配模式转义',
  },
  {
    re: /^escape(lua)?format(string)?$/,
    apis: ['C_StringUtil.EscapeLuaFormatString'],
    note: 'Lua format 百分号转义',
  },
];

const BODY_RULES = [
  {
    // 只认 `return math.min(... math.max(...))` / `return math.max(... math.min(...))`
    // 这种单行夹紧表达式；长函数里到处出现 min/max 不能当夹紧函数。
    re: /(?:return|=)\s*math\.(?:min|max)\s*\([^\n]{0,100}?math\.(?:min|max)\s*\(/,
    apis: ['math.clamp'], severity: 'HARD', note: '手写上下限夹紧',
    not: /math\.clamp\s*\(/,
  },
  {
    re: /math\.floor\s*\([^()\n]*\*\s*(?:10\b|[A-Za-z_][\w]*)[^()\n]*\+\s*0?\.5\s*\)\s*(?:\/\s*(?:10\b|[A-Za-z_][\w]*))?|math\.floor\s*\([^()\n]*\+\s*0?\.5\s*\)/,
    apis: ['math.round'], severity: 'HINT', note: '手写四舍五入',
    not: /math\.round\s*\(/,
  },
  {
    re: /(?:1000|10000|100000|1000000|100000000)[^\n]{0,140}?["'][^"'\n]*(?:万|亿)[^"'\n]*["']|["'][^"'\n]*(?:万|亿)[^"'\n]*["'][^\n]{0,140}?(?:1000|10000|100000|1000000|100000000)/,
    apis: ['AbbreviateNumbers', 'AbbreviateLargeNumbers'], severity: 'HARD', note: '手写中文数字缩写',
    not: /AbbreviateNumbers\s*\(|AbbreviateLargeNumbers\s*\(/,
  },
  {
    re: /UnitHealth\s*\([^)]*\)[\s\S]{0,200}?UnitHealthMax\s*\(|UnitHealthMax\s*\([^)]*\)[\s\S]{0,200}?UnitHealth\s*\(/,
    apis: ['UnitHealthPercent'], severity: 'HINT', note: '手写单位血量百分比',
    not: /UnitHealthPercent\s*\(/,
  },
  {
    re: /["']WARRIOR["'][\s\S]{0,500}?["']PALADIN["']|["']PALADIN["'][\s\S]{0,500}?["']WARRIOR["']/,
    apis: ['C_ClassColor.GetClassColor'], severity: 'HINT', note: '手写职业颜色表',
    not: /C_ClassColor/,
  },
  {
    re: /(?:\|cff%02x%02x%02x|%02x%02x%02x[^"'\n]{0,40}\|cff|\|cff[^"'\n]{0,40}%02x%02x%02x)/,
    apis: ['C_ColorUtil.GenerateTextColorCode', 'C_ColorUtil.WrapTextInColor'], severity: 'HINT', note: '手拼颜色码',
    not: /C_ColorUtil/,
  },
  {
    re: /IsShiftKeyDown\s*\([\s\S]{0,120}?IsControlKeyDown\s*\([\s\S]{0,120}?IsAltKeyDown\s*\(|IsAltKeyDown\s*\([\s\S]{0,120}?IsControlKeyDown\s*\([\s\S]{0,120}?IsShiftKeyDown\s*\(/,
    apis: ['IsModifierKeyDown'], severity: 'HINT', note: '手写组合键判断',
    not: /IsModifierKeyDown\s*\(/,
  },
  {
    re: /["']%0?2?d:%0?2d["']/,
    apis: ['C_StringUtil.CreateSecondsFormatter'], severity: 'HINT', note: '手写 分:秒 格式化',
    not: /CreateSecondsFormatter\s*\(/,
  },
];

const INLINE_RULES = [
  {
    re: /math\.min\s*\([^\n]*math\.max\s*\(|math\.max\s*\([^\n]*math\.min\s*\(/,
    apis: ['math.clamp'], severity: 'HINT', note: '同一行手写上下限夹紧',
  },
  {
    re: /math\.floor\s*\([^\n]*\+\s*0?\.5\s*\)/,
    apis: ['math.round'], severity: 'HINT', note: '同一行手写四舍五入',
  },
  {
    re: /\|cff%02x%02x%02x|%02x%02x%02x[^"'\n]{0,40}\|cff|\|cff[^"'\n]{0,40}%02x%02x%02x/,
    apis: ['C_ColorUtil.GenerateTextColorCode', 'C_ColorUtil.WrapTextInColor'], severity: 'HINT', note: '同一行手拼颜色码',
  },
  {
    re: /:gsub\s*\(\s*["']\^?%s\+|:gsub\s*\(\s*["']%s\+\$|:gsub\s*\(\s*["']%s\+["']/,
    apis: ['string.trim'], severity: 'HINT', note: '同一行手写去空白',
  },
  {
    re: /string\.find\s*\([^\n]*,\s*1\s*,\s*true\s*\)/,
    apis: ['string.contains'], severity: 'HINT', note: '同 plain 子串查找',
  },
  {
    re: /string\.sub\s*\([^,\n]+,\s*1\s*,\s*#/,
    apis: ['string.startswith'], severity: 'HINT', note: '手写前缀判断',
  },
  {
    re: /string\.sub\s*\([^,\n]+,\s*-#/,
    apis: ['string.endswith'], severity: 'HINT', note: '手写后缀判断',
  },
  {
    re: /IsShiftKeyDown\s*\([^\n]*IsControlKeyDown|IsControlKeyDown\s*\([^\n]*IsShiftKeyDown|IsShiftKeyDown\s*\([^\n]*IsAltKeyDown/,
    apis: ['IsModifierKeyDown'], severity: 'HINT', note: '同一行手写组合键',
  },
  {
    re: /:gsub\s*\([^\n]*["'][^"'\n]*%\[%\]|:gsub\s*\([^\n]*["'][^"'\n]*%%%\^/,
    apis: ['C_StringUtil.EscapeLuaPatterns'], severity: 'HINT', note: '手写 Lua 匹配模式转义',
  },
];

// ---------------------------------------------------------------- Lua tokenizer
const LUA_KEYWORDS = new Set([
  'and', 'break', 'do', 'else', 'elseif', 'end', 'false', 'for', 'function',
  'if', 'in', 'local', 'nil', 'not', 'or', 'repeat', 'return', 'then', 'true',
  'until', 'while',
]);

function matchLongBracket(src, i) {
  if (src[i] !== '[') return null;
  let j = i + 1;
  while (src[j] === '=') j++;
  if (src[j] !== '[') return null;
  return { eq: j - i - 1, contentStart: j + 1 };
}

function tokenize(src) {
  const tokens = [];
  const n = src.length;
  let i = 0, line = 1;
  function advanceNewlines(from, to) {
    for (let k = from; k < to; k++) if (src[k] === '\n') line++;
  }
  while (i < n) {
    const ch = src[i];
    if (ch === '\n') { line++; i++; continue; }
    if (/\s/.test(ch)) { i++; continue; }
    if (ch === '-' && src[i + 1] === '-') {
      const start = i;
      i += 2;
      const lb = matchLongBracket(src, i);
      if (lb) {
        const close = ']' + '='.repeat(lb.eq) + ']';
        const end = src.indexOf(close, lb.contentStart);
        i = end < 0 ? n : end + close.length;
        advanceNewlines(start, i);
      } else {
        while (i < n && src[i] !== '\n') i++;
      }
      continue;
    }
    if (ch === '[') {
      const lb = matchLongBracket(src, i);
      if (lb) {
        const start = i;
        const startLine = line;
        const close = ']' + '='.repeat(lb.eq) + ']';
        const end = src.indexOf(close, lb.contentStart);
        const endPos = end < 0 ? n : end;
        i = end < 0 ? n : end + close.length;
        advanceNewlines(start, i);
        tokens.push({ type: 'string', value: src.slice(lb.contentStart, endPos), line: startLine, start, end: i });
        continue;
      }
    }
    if (ch === '"' || ch === "'") {
      const quote = ch, start = i, startLine = line;
      i++;
      while (i < n) {
        if (src[i] === '\\') { if (src[i + 1] === '\n') line++; i += 2; continue; }
        if (src[i] === quote) { i++; break; }
        if (src[i] === '\n') { line++; i++; break; }
        i++;
      }
      tokens.push({ type: 'string', value: src.slice(start + 1, i - 1), line: startLine, start, end: i });
      continue;
    }
    if (/[A-Za-z_]/.test(ch)) {
      const start = i, startLine = line;
      i++;
      while (i < n && /[A-Za-z0-9_]/.test(src[i])) i++;
      const value = src.slice(start, i);
      tokens.push({ type: LUA_KEYWORDS.has(value) ? 'keyword' : 'ident', value, line: startLine, start, end: i });
      continue;
    }
    if (/[0-9]/.test(ch)) {
      const start = i, startLine = line;
      i++;
      while (i < n && /[0-9A-Za-z_.]/.test(src[i])) i++;
      tokens.push({ type: 'number', value: src.slice(start, i), line: startLine, start, end: i });
      continue;
    }
    tokens.push({ type: 'symbol', value: ch, line, start: i, end: i + 1 });
    i++;
  }
  return tokens;
}

function extractFunctions(src, tokens) {
  const funcs = [];
  for (let i = 0; i < tokens.length; i++) {
    const tok = tokens[i];
    if (tok.type !== 'keyword' || tok.value !== 'function') continue;
    let shortName = null, fullName = null, kind = null, nameTok = tok;
    const prev = tokens[i - 1];
    if (prev && prev.type === 'keyword' && prev.value === 'local') {
      if (tokens[i + 1] && tokens[i + 1].type === 'ident') {
        shortName = tokens[i + 1].value;
        fullName = shortName;
        kind = 'local';
        nameTok = prev;
      } else continue;
    } else if (tokens[i + 1] && tokens[i + 1].type === 'ident') {
      // function A.b:c(...) declaration
      let j = i + 1;
      const chain = [];
      let hasColon = false, hasDot = false;
      chain.push(tokens[j].value);
      j++;
      while (tokens[j] && (tokens[j].value === '.' || tokens[j].value === ':') && tokens[j + 1] && tokens[j + 1].type === 'ident') {
        if (tokens[j].value === ':') hasColon = true; else hasDot = true;
        chain.push(':', tokens[j + 1].value);
        j += 2;
      }
      if (tokens[j] && tokens[j].value === '(') {
        fullName = chain.join('');
        shortName = chain[chain.length - 1];
        kind = hasColon ? 'method' : hasDot ? 'table' : 'global';
        nameTok = tokens[i + 1];
      } else continue;
    } else if (tokens[i + 1] && tokens[i + 1].value === '(') {
      // anonymous function assigned to a name: `local foo = function(...)` / `M.foo = function(...)`
      if (tokens[i - 1] && tokens[i - 1].value === '=') {
        let j = i - 2;
        const rev = [];
        if (tokens[j] && tokens[j].type === 'ident') {
          rev.push(tokens[j].value);
          j--;
          while (tokens[j] && tokens[j].value === '.' && tokens[j - 1] && tokens[j - 1].type === 'ident') {
            rev.push('.', tokens[j - 1].value);
            j -= 2;
          }
          if (tokens[j] && tokens[j].value === ',') continue; // multi-assign, skip
          if (tokens[j] && tokens[j].type === 'keyword' && tokens[j].value === 'local') {
            kind = 'local';
            shortName = rev[0];
            fullName = shortName;
            nameTok = tokens[j];
          } else {
            const fwd = rev.reverse();
            fullName = fwd.join('');
            shortName = rev[0];
            kind = fwd.includes('.') ? 'table' : 'global';
            nameTok = tokens[j + 1] || tok;
          }
        }
      }
      if (!shortName) continue;
    } else continue;

    // Find the matching closing parenthesis of the parameter list.
    let p = i + 1;
    while (p < tokens.length && tokens[p].value !== '(') p++;
    let paren = 0, bodyStartTok = null;
    for (; p < tokens.length; p++) {
      if (tokens[p].value === '(') paren++;
      else if (tokens[p].value === ')') {
        paren--;
        if (paren === 0) { bodyStartTok = tokens[p + 1] || tokens[p]; break; }
      }
    }
    if (!bodyStartTok) continue;

    // Match the function's `end` by counting block openers.
    let depth = 1, endIdx = -1;
    for (let j = i + 1; j < tokens.length; j++) {
      const t = tokens[j];
      if (t.type !== 'keyword') continue;
      if (t.value === 'function' || t.value === 'if' || t.value === 'do' || t.value === 'repeat') depth++;
      else if (t.value === 'end' || t.value === 'until') {
        depth--;
        if (depth === 0) { endIdx = j; break; }
      }
    }
    const endTok = endIdx >= 0 ? tokens[endIdx] : tokens[tokens.length - 1];
    const body = src.slice(bodyStartTok.start, endTok.start);
    funcs.push({
      shortName, fullName, kind,
      startLine: nameTok.line,
      endLine: endTok.line,
      body,
    });
  }
  return funcs;
}

// ---------------------------------------------------------------- matchers
function callsApi(body, rec) {
  const esc = rec.full.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  if (new RegExp('(?:^|[^A-Za-z0-9_.])' + esc + '\\s*\\(').test(body)) return true;
  if (!rec.obj && !rec.ns && new RegExp('_G\\.' + esc + '\\s*\\(').test(body)) return true;
  return false;
}

const TOKEN_SYNONYMS = new Map([
  ['abbrev', 'abbrev'], ['abbreviate', 'abbrev'], ['abbreviation', 'abbrev'],
  ['shorten', 'abbrev'], ['short', 'abbrev'], ['compact', 'abbrev'],
  ['num', 'number'], ['nums', 'number'], ['numbers', 'number'],
  ['fmt', 'format'], ['formatter', 'format'], ['formatted', 'format'],
  ['str', 'string'], ['strings', 'string'], ['txt', 'text'],
  ['colour', 'color'], ['colors', 'color'],
  ['percentage', 'percent'], ['pct', 'percent'],
  ['sec', 'second'], ['secs', 'second'], ['seconds', 'second'],
  ['dur', 'duration'],
  ['pos', 'position'], ['positions', 'position'],
  ['hp', 'health'],
  ['mod', 'modifier'], ['mods', 'modifier'], ['modifier', 'modifier'],
  ['names', 'name'], ['keys', 'key'], ['values', 'value'], ['units', 'unit'],
  ['spells', 'spell'], ['items', 'item'], ['auras', 'aura'],
  ['frames', 'frame'], ['bars', 'bar'], ['points', 'point'],
  ['classes', 'class'], ['races', 'race'],
]);
const STOP_TOKENS = new Set([
  'to', 'from', 'of', 'in', 'on', 'for', 'by', 'the', 'a', 'an', 'and', 'or',
  'not', 'with', 'at', 'as', 'this', 'that', 'now',
  'get', 'set', 'is', 'has', 'can', 'read', 'write', 'do', 'does',
  'base', 'helper', 'util', 'utils', 'handler', 'value', 'data', 'info', 'information',
]);

function nameTokens(name) {
  return String(name)
    .replace(/([a-z0-9])([A-Z])/g, '$1 $2')
    .replace(/([A-Z]+)([A-Z][a-z])/g, '$1 $2')
    .split(/[^A-Za-z0-9]+/)
    .filter(Boolean)
    .map(t => t.toLowerCase())
    .map(t => TOKEN_SYNONYMS.get(t) || t)
    .filter(t => t && !STOP_TOKENS.has(t));
}

function fuzzyCandidates(fnName, excludeFulls) {
  const h = new Set(nameTokens(fnName));
  if (h.size < 2) return [];
  const out = [];
  for (const rec of FUZZY_POOL) {
    if (excludeFulls && excludeFulls.has(rec.full)) continue;
    // A C_* namespace method only makes sense if the helper name also names
    // that domain (e.g. GetSpellName vs C_Spell.GetSpellName); otherwise
    // RefreshOptions would collide with C_GossipInfo.RefreshOptions.
    if (rec.ns && rec.ns.startsWith('C_')) {
      const nsToks = new Set(nameTokens(rec.ns.slice(2)));
      let domain = false;
      for (const t of h) if (nsToks.has(t)) { domain = true; break; }
      if (!domain) continue;
    }
    const a = new Set(nameTokens(rec.name));
    if (!a.size) continue;
    let shared = 0;
    for (const t of h) if (a.has(t)) shared++;
    if (shared < 2) continue;
    // Require one token set to cover the other (only extra generic qualifiers
    // such as Unit/Get/Sort are tolerated). Prevents "RefreshActionBars" from
    // matching GetActionBarPage just because both mention action+bar.
    const helperSubset = [...h].every(t => a.has(t));
    const apiSubset = [...a].every(t => h.has(t));
    if (!helperSubset && !apiSubset) continue;
    const score = (2 * shared) / (h.size + a.size);
    if (score >= 0.7) out.push({ rec, score });
  }
  out.sort((x, y) => y.score - x.score || x.rec.full.length - y.rec.full.length || x.rec.full.localeCompare(y.rec.full));
  return out.slice(0, 2);
}

function analyzeFunction(fn, excludeApis) {
  const findings = [];
  const body = fn.body;
  const lower = fn.shortName.toLowerCase();
  const used = new Set(excludeApis || []);

  // 1) exact name collision with documented global / std-lib API
  const exact = EXACT_BY_SHORT.get(lower) || [];
  for (const rec of exact) {
    if (used.has(rec.full)) continue;
    if (callsApi(body, rec)) { used.add(rec.full); continue; }
    findings.push({
      severity: 'HARD', source: '同名官方 API',
      note: `自写函数与官方 API "${rec.full}" 同名；直接调用官方 API 即可`,
      apis: [rec],
    });
    used.add(rec.full);
  }

  // 2) curated name rules
  for (const rule of NAME_RULES) {
    if (!rule.re.test(lower)) continue;
    const recs = apiRecs(rule.apis).filter(r => !used.has(r.full) && !callsApi(body, r));
    if (!recs.length) continue;
    findings.push({
      severity: 'HARD', source: '重复实现的常见函数',
      note: rule.note + '：官方已有对应 API',
      apis: recs,
    });
    for (const r of recs) used.add(r.full);
  }

  // 3) body patterns
  for (const rule of BODY_RULES) {
    if (rule.not && rule.not.test(body)) continue;
    if (!rule.re.test(body)) continue;
    const recs = apiRecs(rule.apis).filter(r => !used.has(r.full) && !callsApi(body, r));
    if (!recs.length) continue;
    findings.push({
      severity: rule.severity || 'HINT', source: '手写实现模式',
      note: rule.note,
      apis: recs,
    });
    for (const r of recs) used.add(r.full);
  }

  // 4) fuzzy name similarity (HINT only; skipped if exact/rule already hit)
  if (findings.length === 0) {
    for (const cand of fuzzyCandidates(fn.shortName, used)) {
      if (callsApi(body, cand.rec)) continue;
      findings.push({
        severity: 'HINT', source: `名称相似度 ${Math.round(cand.score * 100)}%`,
        note: '可能重复实现；请对照官方 API 签名确认',
        apis: [cand.rec],
      });
    }
  }

  return findings;
}

// ---------------------------------------------------------------- git / files
function isAddonLua(rel) {
  const r = rel.replace(/\\/g, '/');
  if (!r.endsWith('.lua')) return false;
  for (const p of EXCLUDED_PREFIXES) if (r.startsWith(p)) return false;
  return true;
}

function git(args) {
  try {
    return execFileSync('git', ['-C', ROOT, ...args], { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 });
  } catch (e) {
    return '';
  }
}

function addRange(map, file, a, b) {
  if (!map.has(file)) map.set(file, []);
  map.get(file).push([a, b]);
}

function parseDiffAdditions(diffText, out) {
  let cur = null;
  for (const line of diffText.split(/\r?\n/)) {
    if (line.startsWith('+++ ')) {
      let f = line.slice(4).trim();
      if (f.startsWith('"') && f.endsWith('"')) f = f.slice(1, -1);
      if (f === '/dev/null') { cur = null; continue; }
      if (f.startsWith('b/')) f = f.slice(2);
      cur = f;
      continue;
    }
    if (line.startsWith('--- ')) continue;
    if (line.startsWith('@@') && cur) {
      const m = line.match(/\+(\d+)(?:,(\d+))?/);
      if (!m) continue;
      const start = parseInt(m[1], 10);
      const count = m[2] === undefined ? 1 : parseInt(m[2], 10);
      if (count > 0) addRange(out, cur, start, start + count - 1);
    }
  }
}

function listAllAddonLua() {
  const text = git(['ls-files', '--cached', '--others', '--exclude-standard', '--', '*.lua']);
  const files = [];
  for (const line of text.split(/\r?\n/)) {
    const rel = line.trim();
    if (!rel || !isAddonLua(rel)) continue;
    if (fs.existsSync(path.join(ROOT, rel))) files.push(rel);
  }
  return files;
}

function collectTargets() {
  const changes = new Map();
  if (mode === 'all') {
    for (const rel of listAllAddonLua()) {
      const n = fs.readFileSync(path.join(ROOT, rel), 'utf8').split(/\r?\n/).length;
      addRange(changes, rel, 1, Math.max(1, n));
    }
  } else {
    let diff;
    if (mode === 'staged') diff = git(['diff', '--cached', '--unified=0', '--', '*.lua']);
    else if (mode === 'base') diff = git(['diff', baseRef, '--unified=0', '--', '*.lua']);
    else diff = git(['diff', 'HEAD', '--unified=0', '--', '*.lua']);
    parseDiffAdditions(diff, changes);

    if (mode !== 'staged') {
      const others = git(['ls-files', '--others', '--exclude-standard', '--', '*.lua']);
      for (const rel of others.split(/\r?\n/).map(s => s.trim()).filter(Boolean)) {
        if (!isAddonLua(rel)) continue;
        const full = path.join(ROOT, rel);
        if (!fs.existsSync(full)) continue;
        const n = fs.readFileSync(full, 'utf8').split(/\r?\n/).length;
        addRange(changes, rel, 1, Math.max(1, n));
      }
    }
  }
  const result = new Map();
  for (const [rel, ranges] of changes) {
    if (!isAddonLua(rel)) continue;
    if (!fs.existsSync(path.join(ROOT, rel))) continue;
    ranges.sort((a, b) => a[0] - b[0]);
    const merged = [];
    for (const r of ranges) {
      const last = merged[merged.length - 1];
      if (last && r[0] <= last[1] + 1) last[1] = Math.max(last[1], r[1]);
      else merged.push([r[0], r[1]]);
    }
    result.set(rel, merged);
  }
  return result;
}

function rangeIntersects(ranges, start, end) {
  for (const [a, b] of ranges) {
    if (a <= end && b >= start) return true;
  }
  return false;
}

function changedLineNumbers(ranges, maxLine) {
  const out = [];
  for (const [a, b] of ranges) {
    for (let n = Math.max(1, a); n <= Math.min(maxLine, b); n++) out.push(n);
  }
  return out;
}

function stripLuaLineComment(line) {
  let quote = null;
  for (let i = 0; i < line.length; i++) {
    const c = line[i];
    if (quote) {
      if (c === '\\') { i++; continue; }
      if (c === quote) quote = null;
      continue;
    }
    if (c === '"' || c === "'") { quote = c; continue; }
    if (c === '-' && line[i + 1] === '-') return line.slice(0, i);
  }
  return line;
}

function analyzeFile(rel, src, ranges) {
  const lines = src.split(/\r?\n/);
  const tokens = tokenize(src);
  const funcs = extractFunctions(src, tokens);
  const changedLines = changedLineNumbers(ranges, lines.length);
  const changedText = changedLines.map(n => lines[n - 1] || '').join('\n');

  const waivedAt = (lineNo) =>
    WAIVER_RE.test(lines[lineNo - 1] || '') ||
    (lineNo > 1 && WAIVER_RE.test(lines[lineNo - 2] || ''));

  const findings = [];
  let waived = 0;
  const functionFlags = []; // { startLine, endLine, apiFulls:Set }
  const waivedRanges = [];  // functions suppressed by a waiver comment

  const candidates = [];
  for (const fn of funcs) {
    let hit = rangeIntersects(ranges, fn.startLine, fn.endLine);
    if (!hit && fn.shortName.length >= 3) {
      const re = new RegExp('(^|[^A-Za-z0-9_])' + fn.shortName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '([^A-Za-z0-9_]|$)');
      if (re.test(changedText)) hit = true;
    }
    if (hit) candidates.push(fn);
  }

  for (const fn of candidates) {
    if (waivedAt(fn.startLine)) {
      waived++;
      waivedRanges.push([fn.startLine, fn.endLine]);
      continue;
    }
    const found = analyzeFunction(fn);
    for (const f of found) {
      findings.push({
        file: rel, line: fn.startLine, severity: f.severity, source: f.source,
        helper: `${fn.fullName}`, note: f.note, apis: f.apis,
      });
    }
    if (found.length) {
      functionFlags.push({
        startLine: fn.startLine, endLine: fn.endLine,
        apiFulls: new Set(found.flatMap(f => f.apis.map(a => a.full))),
      });
    }
  }

  // Inline expressions on added lines
  const seen = new Set(findings.map(f => `${f.line}:${f.apis.map(a => a.full).join(',')}`));
  for (const lineNo of changedLines) {
    const raw = lines[lineNo - 1] || '';
    const code = stripLuaLineComment(raw);
    if (!code.trim()) continue;
    if (waivedRanges.some(([a, b]) => lineNo >= a && lineNo <= b)) continue;
    const enclosing = functionFlags.filter(f => lineNo >= f.startLine && lineNo <= f.endLine);
    let lineWaived = null;
    for (const rule of INLINE_RULES) {
      if (!rule.re.test(code)) continue;
      const recs = apiRecs(rule.apis).filter(r => {
        if (enclosing.some(f => f.apiFulls.has(r.full))) return false;
        return !callsApi(code, r);
      });
      if (!recs.length) continue;
      const key = `${lineNo}:${recs.map(r => r.full).join(',')}`;
      if (seen.has(key)) continue;
      if (waivedAt(lineNo)) { if (lineWaived === null) lineWaived = true; continue; }
      seen.add(key);
      findings.push({
        file: rel, line: lineNo, severity: rule.severity || 'HINT',
        source: '行内手写模式', helper: null, note: rule.note, apis: recs,
      });
    }
    if (lineWaived) waived++;
  }

  return { findings, functionCount: candidates.length, waived };
}

// ---------------------------------------------------------------- output
function apiSig(rec) {
  return `${rec.full}(${rec.args.join(', ')})` + (rec.rets.length ? ` → ${rec.rets.join(', ')}` : '');
}
function apiText(rec) {
  const tags = [];
  if (rec.flags.p) tags.push('受保护');
  if (rec.flags.s) tags.push('机密返回');
  return apiSig(rec)
    + (tags.length ? ` [${tags.join('/')}]` : '')
    + (rec.desc ? ` — ${rec.desc}` : '');
}

function runCheck() {
  const targets = collectTargets();
  const allFindings = [];
  let fnCount = 0, waived = 0;
  for (const [rel, ranges] of [...targets.entries()].sort((a, b) => a[0].localeCompare(b[0]))) {
    const src = fs.readFileSync(path.join(ROOT, rel), 'utf8');
    const res = analyzeFile(rel, src, ranges);
    fnCount += res.functionCount;
    waived += res.waived;
    allFindings.push(...res.findings);
  }
  const rank = { HARD: 0, HINT: 1 };
  allFindings.sort((a, b) => a.file.localeCompare(b.file) || a.line - b.line || rank[a.severity] - rank[b.severity]);
  const hard = allFindings.filter(f => f.severity === 'HARD').length;
  const hints = allFindings.filter(f => f.severity === 'HINT').length;
  const failed = hard > 0 || (strict && hints > 0);

  if (asJson) {
    console.log(JSON.stringify({
      ok: !failed, mode, strict,
      snapshot: API_DATA.meta.clientVersion || 'unknown',
      files: targets.size, functions: fnCount, waived,
      hard, hints,
      findings: allFindings.map(f => ({
        file: f.file, line: f.line, severity: f.severity, source: f.source,
        helper: f.helper, note: f.note,
        apis: f.apis.map(a => ({ full: a.full, signature: apiSig(a), description: a.desc })),
      })),
    }, null, 2));
  } else {
    console.log(`helper-api-gate: 快照 ${API_DATA.meta.clientVersion || 'unknown'} · 模式 ${mode} · 改动文件 ${targets.size} · 检查函数 ${fnCount}` + (waived ? ` · 已豁免 ${waived}` : ''));
    let lastFile = null;
    for (const f of allFindings) {
      if (f.file !== lastFile) { console.log(`\n${f.file}`); lastFile = f.file; }
      const who = f.helper ? `${f.source} · ${f.helper}` : f.source;
      console.log(`  [${f.severity}] L${f.line} ${who}`);
      console.log(`     ${f.note}`);
      for (const api of f.apis) console.log(`     官方 API: ${apiText(api)}`);
    }
    if (!allFindings.length) {
      console.log('没有发现可用官方 API 替代的自写函数/行内写法。');
    } else {
      console.log('\n提示：用官方 API 替换对应实现；若确因语义/兼容性必须自写，在定义行或上一行加 `-- official-api: ok - 理由`。');
      console.log('查 API 详情: node tools/api-lookup.js <名字>');
    }
    if (failed) console.log(`\nresult: ${hard} 处 HARD` + (hints ? ` + ${hints} 条 HINT` : '') + '（退出码 1）');
    else console.log(`\nresult: no hard finding.` + (hints ? `（${hints} 条 HINT 仅提示，不阻塞；--strict 可升级为失败）` : ''));
  }
  if (selfTest) return 0;
  process.exit(failed ? 1 : 0);
}

// ---------------------------------------------------------------- self-test
function runSelfTest() {
  let pass = 0, fail = 0;
  const check = (name, cond, detail) => {
    if (cond) pass++;
    else { fail++; console.log('FAIL ' + name + (detail ? ' :: ' + detail : '')); }
  };

  // Every curated rule must resolve to at least one API that exists in the snapshot.
  let ruleMiss = 0;
  for (const rule of NAME_RULES) {
    if (!apiRecs(rule.apis).length) { ruleMiss++; console.log('FAIL 规则无可用 API: ' + rule.apis.join(',')); }
  }
  for (const rule of BODY_RULES.concat(INLINE_RULES)) {
    if (!apiRecs(rule.apis).length) { ruleMiss++; console.log('FAIL 模式规则无可用 API: ' + rule.apis.join(',')); }
  }
  check('所有内置规则的 API 都在当前快照里', ruleMiss === 0, 'missing=' + ruleMiss);

  const analyze = (src) => analyzeFile('Test.lua', src, [[1, src.split(/\r?\n/).length]]);
  const apiFulls = (res) => res.findings.flatMap(f => f.apis.map(a => a.full));

  const r1 = analyze('local function Clamp(v, lo, hi)\n  return math.max(lo, math.min(hi, v))\nend\n');
  check('Clamp 同名命中 math.clamp', r1.findings.some(f => f.severity === 'HARD' && f.apis.some(a => a.full === 'math.clamp')), JSON.stringify(apiFulls(r1)));

  const r2 = analyze('local function Clamp(v, lo, hi)\n  return math.clamp(v, lo, hi)\nend\n');
  check('已委托官方 API 不报', r2.findings.length === 0, JSON.stringify(apiFulls(r2)));

  const r3 = analyze('local function ShortNumber(n)\n  if n >= 10000 then return string.format("%.1f万", n / 10000) end\n  return tostring(n)\nend\n');
  check('ShortNumber 提示 AbbreviateNumbers', r3.findings.some(f => f.apis.some(a => a.full === 'AbbreviateNumbers')), JSON.stringify(apiFulls(r3)));

  const r4 = analyze('local x = math.floor(v * 10 + 0.5) / 10\n');
  check('行内 round 写法给 HINT', r4.findings.some(f => f.severity === 'HINT' && f.apis.some(a => a.full === 'math.round')), JSON.stringify(apiFulls(r4)));

  const r5 = analyze('-- official-api: ok - 需要固定半进舍入\nlocal function Round(v)\n  return math.floor(v + 0.5)\nend\n');
  check('豁免注释生效', r5.findings.length === 0 && r5.waived > 0, JSON.stringify(apiFulls(r5)));

  const r6 = analyze('local function RefreshOptions()\n  return true\nend\n');
  check('C_* 同名短函数不误报', r6.findings.length === 0, JSON.stringify(apiFulls(r6)));

  const r7 = analyze('function M:Clamp01(v)\n  return math.max(0, math.min(1, v))\nend\n');
  check('表格方法手写 clamp 命官方 API', r7.findings.some(f => f.apis.some(a => a.full === 'math.clamp' || a.full === 'math.saturate')), JSON.stringify(apiFulls(r7)));

  const r8 = analyze('local function Round(val, d)\n  local mult = 10 ^ (d or 0)\n  return math.floor(val * mult + 0.5) / mult\nend\n');
  check('Math:Round 风格命中 math.round', r8.findings.some(f => f.severity === 'HARD' && f.apis.some(a => a.full === 'math.round')), JSON.stringify(apiFulls(r8)));

  const r9 = analyze('local function EscapePattern(s)\n  return s:gsub("([%%%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1")\nend\n');
  check('手写模式转义命中 EscapeLuaPatterns', r9.findings.some(f => f.apis.some(a => a.full === 'C_StringUtil.EscapeLuaPatterns')), JSON.stringify(apiFulls(r9)));

  const r10 = analyze('local function HealthPercent(unit)\n  return UnitHealth(unit) / UnitHealthMax(unit) * 100\nend\n');
  check('手写血量百分比给 UnitHealthPercent 提示', r10.findings.some(f => f.apis.some(a => a.full === 'UnitHealthPercent')), JSON.stringify(apiFulls(r10)));

  console.log(`helper-api-gate self-test: ${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
}

if (selfTest) runSelfTest();
else runCheck();
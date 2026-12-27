// tools/api-usage-report.js
// Full inventory of every API the addon uses, resolved against docs/api/data/wuxian-api.json.
//
// Usage:
//   node tools/api-usage-report.js                     print markdown
//   node tools/api-usage-report.js --out docs/api/USAGE-INVENTORY.md

const fs = require("fs");
const path = require("path");

const ROOT = path.resolve(__dirname, "..");
const DATA = path.join(ROOT, "docs", "api", "data");
const argv = process.argv.slice(2);
const i = argv.indexOf("--out");
const OUT = i >= 0 && argv[i + 1] ? path.resolve(argv[i + 1]) : null;

const raw = JSON.parse(fs.readFileSync(path.join(DATA, "wuxian-api.json"), "utf8"));
const meta = JSON.parse(fs.readFileSync(path.join(DATA, "meta.json"), "utf8"));
const FLAG_LABEL = {
  p: "受保护", pm: "受保护的方法", re: "受限事件", s: "机密", na: "禁机密参数",
  at: "允许污染代码传机密", r: "受限", h: "可安全钩", m: "可能无返回",
  sp: "机密载荷", u: "去重事件", x: "游戏里没有",
};
const INDEX = new Map();
const put = (kind, name, val) => INDEX.set(kind + "|" + name, { kind, name, ...val });
for (const entry of raw) {
  for (const fn of entry.f || []) {
    const full = entry.ns ? entry.ns + "." + fn.n : entry.o ? entry.o + ":" + fn.n : fn.n;
    put("fn", full, { sig: full + "(" + (fn.a || []).map(a => a[0] + (a[2] ? "?" : "") + ": " + a[1]).join(", ") +
      (fn.r && fn.r.length ? ") → " + fn.r.map(a => a[0] + ": " + a[1]).join(", ") : ")"),
      flags: fn.fl || {}, doc: fn.d || "", group: entry.ns || entry.o || "(global)" });
  }
  for (const ev of entry.e || []) {
    put("event", ev.n, {
      sig: ev.n + " 载荷: " + ((ev.p || []).map(a => a[0] + ": " + a[1]).join(", ") || "无"),
      flags: ev.fl || {}, doc: ev.d || "", group: "(event)",
    });
  }
  for (const t of entry.t || []) {
    if (t.ty !== "Enumeration") continue;
    for (const f of t.f || []) put("enum", "Enum." + t.n + "." + f[0], {
      sig: "Enum." + t.n + "." + f[0] + " = " + f[2], flags: {}, doc: "", group: "(enum)",
    });
  }
}
const ABSENT = new Set([...INDEX.values()].filter(v => v.flags.x).map(v => v.name));

const files = [];
(function walk(dir) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) {
      if (![".git", "tools", "framexml-source", "Libs"].includes(e.name)) walk(p);
    } else if (e.name.endsWith(".lua")) files.push(p);
  }
})(ROOT);
const sources = files.map(f => ({ rel: path.relative(ROOT, f), text: fs.readFileSync(f, "utf8") }));

// Resolve code references using the same "codeOnly / withStrings" split as api-audit.js.
function stripCode(src, keepStrings) {
  const blank = s => s.replace(/[^\n]/g, " ");
  let out = "", i = 0, n = src.length;
  while (i < n) {
    const c = src[i];
    if (c === '"' || c === "'") {
      const q = c; let j = i + 1;
      while (j < n && src[j] !== q) { if (src[j] === "\\") j++; j++; }
      out += keepStrings ? src.slice(i, Math.min(j + 1, n)) : blank(src.slice(i, Math.min(j + 1, n)));
      i = j + 1; continue;
    }
    if (c === "-" && src[i + 1] === "-") {
      let eq = 0, j = i + 2;
      if (src[j] === "[") {
        j++;
        while (src[j] === "=") { eq++; j++; }
        if (src[j] === "[") {
          const close = "]" + "=".repeat(eq) + "]";
          const end = src.indexOf(close, j + 1);
          const stop = end < 0 ? n : end + close.length;
          out += blank(src.slice(i, stop)); i = stop; continue;
        }
      }
      let k = i; while (k < n && src[k] !== "\n") k++;
      out += blank(src.slice(i, k)); i = k; continue;
    }
    out += c; i++;
  }
  return out;
}

const used = new Map(); // "kind|name" -> Set(files)
const addUse = (kind, name, file) => {
  const key = kind + "|" + name;
  if (!INDEX.has(key)) return;
  if (!used.has(key)) used.set(key, new Set());
  used.get(key).add(file);
};
for (const s of sources) {
  const code = stripCode(s.text, false);
  const withStrings = stripCode(s.text, true);
  for (const m of code.matchAll(/\b(C_[A-Za-z0-9_]+)\.([A-Za-z0-9_]+)/g)) addUse("fn", m[1] + "." + m[2], s.rel);
  for (const m of code.matchAll(/(?<![\w.:])([A-Za-z_][A-Za-z0-9_]*)\s*\(/g)) addUse("fn", m[1], s.rel);
  for (const m of withStrings.matchAll(/(?:RegisterEvent|UnregisterEvent|RegisterUnitEvent|IsEventRegistered|EventBus:Register|EventBus:Unregister)\s*\(\s*"([A-Z][A-Z0-9_]+)"/g)) addUse("event", m[1], s.rel);
  for (const m of code.matchAll(/\bEnum\.([A-Za-z0-9_]+)\.([A-Za-z0-9_]+)/g)) addUse("enum", "Enum." + m[1] + "." + m[2], s.rel);
}
const safe = name => "`" + name + "`";
const flagStr = fl => Object.keys(fl || {}).map(k => "「" + (FLAG_LABEL[k] || k) + "」").join(" ");
const lines = [
  "# 项目 API 使用清单（对账 " + meta.clientVersion + "）",
  "",
  "> 自动生成：`node tools/api-usage-report.js --out docs/api/USAGE-INVENTORY.md`。",
  "> 来源：" + meta.source + " · 客户端 " + meta.clientVersion + "（编译 " + meta.buildDate + "）。",
  "> 只列在 `docs/api/data/wuxian-api.json` 有文档条目的实际代码引用；FrameXML 全局与 Widget 方法见 `tools/api-audit.js` 的 INFO 段。",
  "",
];
for (const [kind, title] of [["fn", "函数"], ["event", "事件"], ["enum", "枚举值"]]) {
  const rows = [...used.entries()].filter(([k]) => k.startsWith(kind + "|"))
    .map(([k, files]) => ({ item: INDEX.get(k), files: [...files].sort() }))
    .sort((a, b) => a.item.name.localeCompare(b.item.name));
  lines.push("## " + title + "（" + rows.length + "）", "");
  if (!rows.length) lines.push("（无）", "");
  else {
    lines.push("| 名称 | 标记 | 源文件 |");
    lines.push("|---|---|---|");
    for (const { item, files } of rows) {
      const fl = flagStr(item.flags);
      lines.push("| " + safe(item.sig) + " | " + (fl || "—") + " | " + files.slice(0, 3).join(", ") + (files.length > 3 ? " 等 " + files.length + " 处" : "") + " |");
    }
  }
  lines.push("");
}
lines.push("## 标为「游戏里没有」的 API（" + ABSENT.size + "）", "");
lines.push("这些名字文档里有、实机没有，禁止调用：`" + [...ABSENT].sort().join("`、") + "`。", "");
const text = lines.join("\n");
if (OUT) { fs.writeFileSync(OUT, text); console.log("wrote " + OUT + " (" + used.size + " used symbols)"); }
else console.log(text);

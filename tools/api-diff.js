// tools/api-diff.js
// Diff two wuxianwow API snapshots (docs/api/data/wuxian-api*.json) and cross-check
// every added / removed / changed entry against this addon's Lua sources.
//
// Usage:
//   node tools/api-diff.js                                  prev (70634) -> current
//   node tools/api-diff.js --from A.json --to B.json
//   node tools/api-diff.js --out docs/api/DIFF.md
//   node tools/api-diff.js --json                           machine readable

const fs = require("fs");
const path = require("path");

const ROOT = path.resolve(__dirname, "..");
const DATA = path.join(ROOT, "docs", "api", "data");
const argv = process.argv.slice(2);
function opt(name, fallback) {
  const i = argv.indexOf(name);
  return i >= 0 && argv[i + 1] ? argv[i + 1] : fallback;
}
const FROM = path.resolve(opt("--from", path.join(DATA, "wuxian-api-70634.json")));
const TO = path.resolve(opt("--to", path.join(DATA, "wuxian-api.json")));
const OUT = opt("--out", null);
const JSON_OUT = argv.includes("--json");

function load(file) {
  const data = JSON.parse(fs.readFileSync(file, "utf8"));
  const metaFile = path.join(path.dirname(file), "meta.json");
  let meta = {};
  try { meta = JSON.parse(fs.readFileSync(metaFile, "utf8")); } catch (e) {}
  const items = new Map();
  const add = (kind, name, val) => items.set(kind + "|" + name, { kind, name, ...val });
  for (const entry of data) {
    const group = entry.ns || (entry.o ? "(object) " + entry.o : "(global)");
    for (const fn of entry.f || []) {
      const full = entry.ns ? entry.ns + "." + fn.n : entry.o ? entry.o + ":" + fn.n : fn.n;
      add("fn", full, {
        args: (fn.a || []).map(a => [a[0], a[1], !!a[2], a[3]]),
        ret: (fn.r || []).map(a => [a[0], a[1]]),
        flags: fn.fl || {},
        doc: fn.d || "",
        group,
      });
    }
    for (const ev of entry.e || []) {
      add("event", ev.n, { args: (ev.p || []).map(a => [a[0], a[1]]), flags: ev.fl || {}, doc: ev.d || "", group });
    }
    for (const t of entry.t || []) {
      add(t.ty === "Enumeration" ? "enum" : "struct", (t.ty === "Enumeration" ? "Enum." : "") + t.n, {
        fields: t.f || [], group,
      });
    }
  }
  return { items, meta };
}

const a = load(FROM), b = load(TO);
const added = [], removed = [], changed = [];
for (const [key, item] of b.items) {
  if (!a.items.has(key)) added.push(item);
  else {
    const old = a.items.get(key);
    const diffs = [];
    for (const field of ["args", "ret", "flags", "fields", "doc"]) {
      const x = JSON.stringify(old[field]), y = JSON.stringify(item[field]);
      if (x !== y) diffs.push(field);
    }
    if (diffs.length) changed.push({ ...item, old, diffs });
  }
}
for (const [key, item] of a.items) if (!b.items.has(key)) removed.push(item);

// ---------------------------------------------------------------- source usage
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
function uses(name) {
  // Namespaced/method APIs must match the full path; matching the bare tail would
  // flood the report with unrelated CreateFrame / Cancel / InCombatLockdown calls.
  const target = name.includes(".") || name.includes(":") ? name : name;
  const re = new RegExp("(?<![\\w.:])" + target.replace(/[.*+?^${}()|[\]\\]/g, "\\$&") + "\\b");
  const hits = [];
  for (const s of sources) if (re.test(s.text)) hits.push(s.rel);
  return hits;
}
for (const list of [added, removed, changed]) {
  for (const it of list) it.usedBy = uses(it.name);
}

const summary = {
  from: a.meta.clientVersion || path.basename(FROM),
  fromBuild: a.meta.buildDate || "?",
  to: b.meta.clientVersion || path.basename(TO),
  toBuild: b.meta.buildDate || "?",
  added: added.length, removed: removed.length, changed: changed.length,
  usedAdded: added.filter(i => i.usedBy.length).length,
  usedRemoved: removed.filter(i => i.usedBy.length).length,
  usedChanged: changed.filter(i => i.usedBy.length).length,
  addedItems: added, removedItems: removed, changedItems: changed,
};

if (JSON_OUT) {
  console.log(JSON.stringify(summary, null, 2));
  process.exit(0);
}

function sig(it) {
  const args = (it.args || []).map(a => a[0] + (a[2] ? "?" : "") + ": " + a[1]).join(", ");
  const ret = it.ret && it.ret.length ? " → " + it.ret.map(a => a[0] + ": " + a[1]).join(", ") : "";
  return "(" + args + ")" + ret;
}
function fl(flags) {
  return Object.keys(flags || {}).length ? "  [" + Object.keys(flags).join(",") + "]" : "";
}
function fmt(it) {
  const use = it.usedBy.length ? "  **项目使用**: " + it.usedBy.join(", ") : "";
  return "- `" + it.name + "` " + (it.kind === "event" ? "载荷 " + sig(it) : it.kind === "fn" ? sig(it) : "") + fl(it.flags) + use;
}

const lines = [
  "# API 快照差异：" + summary.from + " → " + summary.to,
  "",
  "> 自动生成：`node tools/api-diff.js --out docs/api/DIFF.md`。来源 https://wuxianwow.com/api/ 。",
  "",
  "| 项 | 数量 | 本项目命中 |",
  "|---|---:|---:|",
  "| 新增 | " + added.length + " | " + summary.usedAdded + " |",
  "| 删除 | " + removed.length + " | " + summary.usedRemoved + " |",
  "| 改动 | " + changed.length + " | " + summary.usedChanged + " |",
  "",
];
const sec = (title, list, render) => {
  lines.push("## " + title + "（" + list.length + "）", "");
  if (!list.length) lines.push("（无）", "");
  else for (const it of list) lines.push(render(it));
  lines.push("");
};
sec("新增", added.sort((x, y) => x.name.localeCompare(y.name)), fmt);
sec("删除", removed.sort((x, y) => x.name.localeCompare(y.name)), fmt);
sec("改动", changed.sort((x, y) => x.name.localeCompare(y.name)), it => {
  const detail = [];
  if (it.diffs.includes("args")) detail.push("参数 " + sig({ args: it.old.args }) + " → " + sig({ args: it.args }));
  if (it.diffs.includes("ret")) detail.push("返回 " + sig({ ret: it.old.ret }) + " → " + sig({ ret: it.ret }));
  if (it.diffs.includes("flags")) detail.push("标记 " + fl(it.old.flags) + " → " + fl(it.flags));
  if (it.diffs.includes("fields")) detail.push("成员 " + JSON.stringify(it.old.fields) + " → " + JSON.stringify(it.fields));
  if (it.diffs.includes("doc")) detail.push("说明文字变更");
  return "- `" + it.name + "` " + detail.join("；") + (it.usedBy.length ? "  **项目使用**: " + it.usedBy.join(", ") : "");
});

const text = lines.join("\n");
if (OUT) {
  fs.writeFileSync(path.resolve(OUT), text);
  console.log("wrote " + OUT + "  (added " + added.length + ", removed " + removed.length + ", changed " + changed.length +
    "; project hits " + (summary.usedAdded + summary.usedRemoved + summary.usedChanged) + ")");
} else {
  console.log(text);
}

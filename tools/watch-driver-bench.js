// tools/watch-driver-bench.js
// 三路 watch 驱动（Utils/Widget.lua）的离线微基准：新码 vs 指定 git 版本的旧码，同一 mock 世界、同一脚本。
//   node tools/watch-driver-bench.js                 # 旧码 = HEAD
//   node tools/watch-driver-bench.js --base=46a402c  # 指定基线 commit
//   node tools/watch-driver-bench.js --runs=3        # 取三次最小值（降噪）
//
// 产物：两行 BENCH（A 移动 / B 静止 / C 显隐翻转 三场景的 CPU 时间），以及一行对比。
// 退出码：0 正常；1 基准跑不起来或语义断言红了；4 找不到 lua。

const { spawnSync } = require("node:child_process");
const path = require("node:path");
const fs = require("node:fs");
const os = require("node:os");

const ROOT = path.resolve(__dirname, "..");
const PROBE = path.join(__dirname, "harness", "watch-driver-bench.lua");

function findLua() {
  const candidates = [];
  if (process.env.MONETUI_LUA) candidates.push(process.env.MONETUI_LUA);
  candidates.push("C:/Users/EastHillGu/AppData/Local/Programs/Lua/bin/lua.exe");
  candidates.push("C:/Users/EastHillGu/AppData/Local/Programs/Lua/bin/lua");
  candidates.push("lua");
  for (const c of candidates) {
    const probe = spawnSync(c, ["-v"], { encoding: "utf8" });
    if (!probe.error && probe.status === 0) return c;
  }
  return null;
}

const args = process.argv.slice(2);
const base = (args.find((a) => a.startsWith("--base=")) || "--base=HEAD").slice(7);
const runs = Number((args.find((a) => a.startsWith("--runs=")) || "--runs=1").slice(7)) || 1;

const lua = findLua();
if (!lua) {
  console.error("找不到 Lua 解释器（试过 MONETUI_LUA / 常见安装路径 / PATH）");
  process.exit(4);
}

function runProbe(widgetPath, tag) {
  let best = null;
  for (let i = 0; i < runs; i++) {
    const r = spawnSync(lua, [PROBE, ROOT, widgetPath, tag], { encoding: "utf8", cwd: ROOT, maxBuffer: 4 * 1024 * 1024 });
    if (r.status !== 0) {
      console.error(`# ${tag} 失败（退出码 ${r.status}）\n${r.stdout || ""}${r.stderr || ""}`);
      process.exit(1);
    }
    const line = (r.stdout || "").split(/\r?\n/).find((l) => l.startsWith("BENCH\t"));
    if (!line) {
      console.error(`# ${tag} 没有输出 BENCH 行\n${r.stdout || ""}${r.stderr || ""}`);
      process.exit(1);
    }
    const m = {};
    line.split("\t").forEach((kv) => {
      const eq = kv.indexOf("=");
      if (eq > 0) m[kv.slice(0, eq)] = kv.slice(eq + 1);
    });
    if (!best || Number(m.A_us_per_tick) < Number(best.A_us_per_tick)) best = { ...m, line };
  }
  return best;
}

const headPath = path.join(os.tmpdir(), `monetui-widget-base-${process.pid}.lua`);
let baseSource;
try {
  const r = spawnSync("git", ["show", `${base}:Utils/Widget.lua`], { encoding: "utf8", cwd: ROOT, maxBuffer: 16 * 1024 * 1024 });
  if (r.status !== 0) throw new Error(r.stderr || "git show 失败");
  baseSource = r.stdout;
} catch (e) {
  console.error(`# 取不到基线源码（${base}:Utils/Widget.lua）：${e.message}`);
  process.exit(1);
}
fs.writeFileSync(headPath, baseSource);

const oldRun = runProbe(headPath, "base");
const newRun = runProbe(path.join(ROOT, "Utils", "Widget.lua"), "work");
fs.unlinkSync(headPath);

console.log(oldRun.line);
console.log(newRun.line);
const f = (v) => Number(v).toFixed(1);
for (const phase of ["A", "B", "C"]) {
  const o = Number(oldRun[`${phase}_us_per_tick`]);
  const n = Number(newRun[`${phase}_us_per_tick`]);
  const pct = o > 0 ? ((n - o) / o) * 100 : 0;
  console.log(`# ${phase}: ${f(o)} → ${f(n)} µs/拍  (${pct >= 0 ? "+" : ""}${pct.toFixed(1)}%)`);
}
console.log(`# 事件数 base enter=${oldRun.enter} leave=${oldRun.leave} show=${oldRun.show} poll=${oldRun.poll} · work enter=${newRun.enter} leave=${newRun.leave} show=${newRun.show} poll=${newRun.poll}`);

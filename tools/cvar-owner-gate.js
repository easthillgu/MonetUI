// tools/cvar-owner-gate.js
// 锁住 2026-12-09 实机暴露的「CVar 页写了不保存」三个口径（详见 docs/HANDOFF.md §26）：
//   1) Utils/CVar.lua 必须有托管登记 API（RegisterOwner / Owner），Info 必须带回 character；
//   2) `isSecure` 不许再当写入门 —— 只有 opts.allowSecure 才放行（本客户端 isSecure 的 CVar
//      照样写得进去，旧的"三旗全拦"把界面缩放 / 姓名板距离挡成"写不了"）；
//   3) 三个会回写 CVar 的模块（Tweaks / Nameplates / Core 自动缩放）必须登记托管，否则玩家
//      在面板写的值下次登录被它们写回去；
//   4) CVar 页写入必须带 allowSecure、写后回读判定、并对托管条目调 adopt。
//
// 判定（任一不满足 = 硬问题，退出码 1）。

const fs = require("node:fs");
const path = require("node:path");

const root = path.resolve(__dirname, "..");
const read = (rel) => fs.readFileSync(path.join(root, rel), "utf8");

const hard = [];
const soft = [];

const cvar = read("Utils/CVar.lua");
for (const api of ["RegisterOwner", "Owner"]) {
  if (!new RegExp(`function CVar\\.${api}\\(`).test(cvar)) hard.push(`CVar.${api} 不存在`);
}
if (!/character\s*=\s*character/.test(cvar)) hard.push("CVar.Info 没把 isStoredServerCharacter 投影成 character");
if (!/allowSecure/.test(cvar)) hard.push("CVar.Write 不认识 opts.allowSecure（isSecure 又被当成写入门了）");
if (/if info and S and \(S\.Bool\(info\.locked.*info\.secure/.test(cvar)) {
  hard.push("CVar.Write 又把 secure 写回三旗硬拦里了");
}
// secure 必须只在 allowSecure 缺省时生效
if (!/secureBlocked\s*=\s*\(not \(opts and opts\.allowSecure\)\) and/.test(cvar)) {
  hard.push("CVar.Write 的 secure 判断不是「只有 allowSecure 才放行」的形状");
}

const owners = [
  ["Modules/Tools/Tweaks.lua", "Tweaks"],
  ["Modules/Nameplates/Nameplates.lua", "Nameplates"],
  ["Core.lua", "Core（uiScale 自动缩放）"],
];
for (const [file, who] of owners) {
  const src = read(file);
  if (!/\.RegisterOwner\(|CVar\.RegisterOwner\(/.test(src)) {
    hard.push(`${who} 没登记托管 CVar（玩家在 CVar 页写的值会被它登录时写回去）`);
  }
}

const page = read("Config/Pages/CVar.lua");
if (!/allowSecure\s*=\s*true/.test(page)) hard.push("CVar 页写入没带 allowSecure（受限条目写不进去）");
if (!/owner\.adopt/.test(page)) hard.push("CVar 页没调 owner.adopt（托管条目仍然会被写回）");
if (!/CVar\.Same\(after, value\)/.test(page)) soft.push("CVar 页没有写后回读判定（写没生效会被当成成功）");
if (!/ns\.Notify|ns:Notify/.test(page)) soft.push("CVar 页的反馈没走 ns:Notify（本客户端 print 不进聊天框）");

if (soft.length) for (const s of soft) console.log("WARN " + s);
if (hard.length) {
  for (const h of hard) console.log("HARD " + h);
  process.exit(1);
}
console.log("cvar-owner-gate: OK（托管登记 / allowSecure / adopt 形状齐全）" + (soft.length ? `，${soft.length} 条提示` : ""));

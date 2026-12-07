// tools/zone-hue-audit.js — 区域色护照的只读闸门（A 地基 · 2026-12-07 总控拍板）
//
// 判据口径（四个数之一）：**带号 + lStep**。
//   - 带号 band = floor(h / 15) * 15（15° 一带，共 24 带），照 P0 护照的 band15；
//   - lStep = round(l * 1000)（l 的千分位台阶，1 档 = 1‰）；
//   - HARD：同一个 (带号, lStep) 单元格里不许出现两个区 —— 同一带同一明度 = 玩家眼里
//     "换了地图界面没变"，这就是 2026-12-06 那轮报告说的色相坍缩。
//     例外：已登记的退化格（`ratifiedDegeneracies`，B 路色相重排的待解项）只锁不新增。
//   - WARN：Δh < d（d = 4°，四个数之一）的区对只**审计**、不阻断 —— 护照 36 区有 35 对
//     Δh < 4°、8 对 < 1°，纯 Δh 口径天然判不完（2026-12-07 拍板原文）。
//
// 证据等级：`文档规则` —— 逐行数值来自本仓已发行 Lua 数据文件（game 截图 / atlas 贴图 /
// 父层派生），未采样 1.60 实机像素。闸门只宣称"可判"，不宣称"观感已升级"。
//
// 三方一致（缺一条都不算绿）：
//   ① 数据文件（三份 MonetColorMap*，运行期优先级 atlas > game > parent）
//   ② Utils/Color.lua 的 `Color.ZONE_HUE_PASSPORT`（随包出去的静态副本）
//   ③ tools/zone-hue-passport.json 的 manifest（不进发行包，逐行标 source/version）
//
// 用法：
//   node tools/zone-hue-audit.js            # 人读摘要，HARD=0 退出 0
//   node tools/zone-hue-audit.js --json     # 机器可读 JSON（同样 HARD=0 才退出 0）
//   node tools/zone-hue-audit.js --emit     # 从数据文件重出 manifest + 打印 Color.lua 表格块
//   node tools/zone-hue-audit.js --verbose  # 列出全部 Δh 审计对
'use strict';

const fs = require('fs');
const path = require('path');

const REPO = path.resolve(__dirname, '..');
const FILES = {
    game: 'Libs/MonetColorMapData-1.0/MonetColorMapData-1.0.lua',
    atlas: 'Libs/MonetColorMapData-1.0/MonetColorMapEnvAtlas.lua',
    parent: 'Libs/MonetColorMapData-1.0/MonetColorMapEnvOverride.lua',
};
const COLOR_LUA = 'Utils/Color.lua';
const MANIFEST = path.join(__dirname, 'zone-hue-passport.json');

// 运行期解析序（LibMonetColor:580-611）：override -> data -> C_Map 父链 -> fallback。
// 换成有效表的写法：game 先落、parent 只补空位（仅当祖先被查到）、atlas 最高优先级顶掉同名。
const PRIORITY = ['atlas', 'game', 'parent', 'fallback'];
const FALLBACK_MAP = 2548; // 河林：认不出的地图一律按它派生（Color.lua 顶部 SetFallbackEnv）

// 逐行证据（manifest 与 Color.lua 共用）：source → 来源说明 + 版本
const SOURCES = {
    game: {
        file: FILES.game,
        source: 'Gamepics 截图 25 区 / 60 张',
        version: '10000@2026-11-08',
    },
    atlas: {
        file: FILES.atlas,
        source: 'wuxianwow 官方区域地图贴图 11 区（2026-12-05 裁 6 区后）',
        version: 'atlas@2026-12-05',
    },
    parent: {
        file: FILES.parent,
        source: '大陆 / 世界父层派生色 3 行（父链未实机核）',
        version: 'derive@2026-12-05',
    },
};

const ROW_RE = /\[(\d+)\]\s*=\s*\{\s*name\s*=\s*'([^']+)'\s*,\s*h\s*=\s*([\d.]+)\s*,\s*s\s*=\s*([\d.]+)\s*,\s*l\s*=\s*([\d.]+)/g;

// 带号 15° 的上一层：30° 家族名（只做给人看的标签，不参与判据）
const FAMILY = {
    0: '红', 30: '橙黄', 60: '黄', 90: '黄绿', 120: '绿', 150: '青绿',
    180: '青', 210: '蓝', 240: '蓝紫', 270: '紫', 300: '品红', 330: '粉红',
};

function readSourceFile(rel) {
    const text = fs.readFileSync(path.join(REPO, rel), 'utf8');
    const rows = [];
    let m;
    ROW_RE.lastIndex = 0;
    while ((m = ROW_RE.exec(text)) !== null) {
        rows.push({ mapID: +m[1], name: m[2], h: +m[3], s: +m[4], l: +m[5] });
    }
    return rows;
}

const dhOf = (a, b) => {
    const d = Math.abs(a.h - b.h) % 360;
    return Math.min(d, 360 - d);
};
const bandOf = (h) => Math.floor(h / 15) * 15;
const lStepOf = (l) => Math.round(l * 1000);
// 家族标签取 12 个 30° 锚点里离 h 最近的那个（按环形距离），避免边界区被叫错名。
const familyOf = (h) => {
    let best = 0;
    let bestD = 999;
    for (let a = 0; a < 360; a += 30) {
        const raw = Math.abs(h - a) % 360;
        const d = Math.min(raw, 360 - raw);
        if (d < bestD) { bestD = d; best = a; }
    }
    return FAMILY[best] || '—';
};

/** 三份数据文件 → 运行期有效表（36 行）。 */
function buildEffective() {
    const raw = {
        game: readSourceFile(FILES.game),
        atlas: readSourceFile(FILES.atlas),
        parent: readSourceFile(FILES.parent),
    };
    const eff = new Map();
    for (const r of raw.game) eff.set(r.mapID, { ...r, src: 'game' });
    for (const r of raw.parent) if (!eff.has(r.mapID)) eff.set(r.mapID, { ...r, src: 'parent' });
    for (const r of raw.atlas) eff.set(r.mapID, { ...r, src: 'atlas' }); // atlas 最高优先级
    const rows = [...eff.values()].sort((a, b) => a.mapID - b.mapID);
    const overridden = raw.atlas.filter((a) => raw.game.some((g) => g.mapID === a.mapID)).map((a) => a.mapID);
    return { rows, raw, overridden };
}

/** 给有效表逐行补 passport 派生列（band / family / lStep / nearestDist）。 */
function decorate(rows) {
    const out = rows.map((r) => ({
        mapID: r.mapID,
        name: r.name,
        h: r.h,
        s: r.s,
        l: r.l,
        band: bandOf(r.h),
        family: familyOf(r.h),
        lStep: lStepOf(r.l),
        nearestDist: 0,
        nearestMap: 0,
        source: r.src,
        version: SOURCES[r.src].version,
    }));
    for (const r of out) {
        let best = 999;
        let bestMap = 0;
        for (const o of out) {
            if (o === r) continue;
            const d = dhOf(r, o);
            if (d < best) { best = d; bestMap = o.mapID; }
        }
        r.nearestDist = +best.toFixed(1);
        r.nearestMap = bestMap;
    }
    return out;
}

/** 读 Color.lua 里的规则三元组 + 静态度护照表。 */
function readColorLua() {
    const text = fs.readFileSync(path.join(REPO, COLOR_LUA), 'utf8');
    const rules = { d: null, bandDeg: null, lStepScale: null, fallback: null };
    const m = text.match(/Color\.ZONE_HUE_RULES\s*=\s*\{([^}]*)\}/);
    if (m) {
        for (const kv of m[1].split(',')) {
            const hit = kv.match(/\s*([A-Za-z]+)\s*=\s*(\d+)/);
            if (hit) rules[hit[1]] = +hit[2];
        }
    }
    const rows = [];
    const block = text.match(/Color\.ZONE_HUE_PASSPORT\s*=\s*\{[\s\S]*?\n\}/);
    if (block) {
        const re = /^\s*\{\s*(\d+),\s*"([^"]+)",\s*([\d.]+),\s*([\d.]+),\s*([\d.]+),\s*(\d+),\s*"([^"]+)",\s*(\d+),\s*([\d.]+),\s*"([^"]+)",\s*"([^"]+)"\s*\},?\s*$/gm;
        let r;
        while ((r = re.exec(block[0])) !== null) {
            rows.push({
                mapID: +r[1], name: r[2], h: +r[3], s: +r[4], l: +r[5], band: +r[6],
                family: r[7], lStep: +r[8], nearestDist: +r[9], source: r[10], version: r[11],
            });
        }
    }
    return { rules, rows };
}

function readManifest() {
    if (!fs.existsSync(MANIFEST)) return null;
    try { return JSON.parse(fs.readFileSync(MANIFEST, 'utf8')); } catch (e) { return null; }
}

/** 全量对拍：返回 { errors, warnings, audit, rows, stats }。 */
function audit() {
    const errors = [];
    const warnings = [];
    const { rows: rawRows, raw, overridden } = buildEffective();
    const derived = decorate(rawRows);
    const lua = readColorLua();
    const manifest = readManifest();

    // —— ① 规则三元组（Color.lua 是唯一真相，manifest 只镜像）
    const expectRules = { d: 4, bandDeg: 15, lStepScale: 1000, fallback: FALLBACK_MAP };
    if (lua.rules.d !== expectRules.d || lua.rules.bandDeg !== expectRules.bandDeg
        || lua.rules.lStepScale !== expectRules.lStepScale || lua.rules.fallback !== expectRules.fallback) {
        errors.push(`规则三元组不符：Color.ZONE_HUE_RULES=${JSON.stringify(lua.rules)} 应为 d=4/bandDeg=15/lStepScale=1000/fallback=${FALLBACK_MAP}`);
    }
    if (manifest && JSON.stringify(manifest.rules) !== JSON.stringify(expectRules)) {
        errors.push(`manifest.rules 与规则三元组不符：${JSON.stringify(manifest.rules)}`);
    }

    // —— ② 来源分布 / 覆盖
    if (derived.length !== 36) errors.push(`有效表 ${derived.length} 行，应为 36（game 25 + atlas 11 + parent 3，atlas 顶掉 3 条同名 game）`);
    if (raw.game.length !== 25) errors.push(`game 源 ${raw.game.length} 行，应为 25`);
    if (raw.atlas.length !== 11) errors.push(`atlas 源 ${raw.atlas.length} 行，应为 11`);
    if (raw.parent.length !== 3) errors.push(`parent 源 ${raw.parent.length} 行，应为 3`);
    const dist = { game: 0, atlas: 0, parent: 0 };
    for (const r of derived) dist[r.source]++;
    if (dist.game !== 22 || dist.atlas !== 11 || dist.parent !== 3) {
        errors.push(`有效表来源分布 game ${dist.game} / atlas ${dist.atlas} / parent ${dist.parent}，应为 22 / 11 / 3（atlas 顶掉 3 条同名 game）`);
    }
    if (!derived.some((r) => r.mapID === FALLBACK_MAP)) errors.push(`兜底区 ${FALLBACK_MAP}（河林）不在有效表里`);
    if (overridden.slice().sort().join(',') !== '1411,1412,1438') {
        // 2026-12-05 已把 6 区从 atlas 移除，这里只剩 1411/1412/1438 三条同名覆盖。
        errors.push(`atlas 覆盖名单变化：${overridden.join(',') || '(无)'}（应为 1411,1412,1438）`);
    }

    // —— ③ Color.lua 静态副本 vs 数据文件
    if (!lua.rows.length) {
        errors.push('Color.ZONE_HUE_PASSPORT 没有解析到行（表缺失或格式变了）');
    } else {
        if (lua.rows.length !== derived.length) errors.push(`Color.lua 表 ${lua.rows.length} 行 ≠ 数据文件有效表 ${derived.length} 行`);
        const byMap = new Map(derived.map((r) => [r.mapID, r]));
        for (const r of lua.rows) {
            const d = byMap.get(r.mapID);
            if (!d) { errors.push(`Color.lua 表 ${r.mapID}（${r.name}）在数据文件里不存在`); continue; }
            if (Math.abs(r.h - d.h) > 1e-6 || Math.abs(r.s - d.s) > 1e-6 || Math.abs(r.l - d.l) > 1e-6) {
                errors.push(`Color.lua 表 ${r.mapID} 的 h/s/l (${r.h}/${r.s}/${r.l}) ≠ 数据文件 (${d.h}/${d.s}/${d.l})`);
            }
            if (r.band !== d.band) errors.push(`Color.lua 表 ${r.mapID} 带号 ${r.band} ≠ 派生 ${d.band}`);
            if (r.lStep !== d.lStep) errors.push(`Color.lua 表 ${r.mapID} lStep ${r.lStep} ≠ 派生 ${d.lStep}`);
            if (r.family !== d.family) errors.push(`Color.lua 表 ${r.mapID} family ${r.family} ≠ 派生 ${d.family}`);
            if (r.source !== d.source) errors.push(`Color.lua 表 ${r.mapID} source ${r.source} ≠ 有效源 ${d.source}`);
            if (r.version !== d.version) errors.push(`Color.lua 表 ${r.mapID} version ${r.version} ≠ ${d.version}`);
            if (Math.abs(r.nearestDist - d.nearestDist) > 0.05) errors.push(`Color.lua 表 ${r.mapID} nearestDist ${r.nearestDist} ≠ 派生 ${d.nearestDist}`);
        }
        for (const d of derived) if (!lua.rows.some((r) => r.mapID === d.mapID)) errors.push(`数据文件行 ${d.mapID}（${d.name}）不在 Color.lua 表里`);
    }

    // —— ④ manifest vs 派生（manifest 不进包，必须和包内副本逐行一致）
    if (!manifest) {
        errors.push('缺 tools/zone-hue-passport.json（先跑 node tools/zone-hue-audit.js --emit）');
    } else {
        const mrows = manifest.rows || [];
        if (mrows.length !== derived.length) errors.push(`manifest ${mrows.length} 行 ≠ 派生 ${derived.length} 行`);
        const byMap = new Map(derived.map((r) => [r.mapID, r]));
        for (const r of mrows) {
            const d = byMap.get(r.mapID);
            if (!d) { errors.push(`manifest ${r.mapID} 在数据文件里不存在`); continue; }
            for (const k of ['h', 's', 'l', 'band', 'lStep', 'source', 'version']) {
                if (r[k] !== d[k]) errors.push(`manifest ${r.mapID} 的 ${k}=${r[k]} ≠ 派生 ${d[k]}`);
            }
        }
        for (const d of derived) if (!mrows.some((r) => r.mapID === d.mapID)) errors.push(`manifest 缺行 ${d.mapID}`);
    }

    // —— ⑤ HARD：同带同 lStep 单元格不许出现两个区（已登记退化格除外）
    const cells = new Map();
    for (const r of derived) {
        const k = `${r.band}/${r.lStep}`;
        if (!cells.has(k)) cells.set(k, []);
        cells.get(k).push(r);
    }
    const ratified = (manifest && manifest.ratifiedDegeneracies) || [];
    const ratifiedKeys = new Set(ratified.map((e) => (e.maps || []).slice().sort().join('-')));
    for (const [cell, group] of cells) {
        if (group.length < 2) continue;
        const key = group.map((r) => r.mapID).sort().join('-');
        if (ratifiedKeys.has(key)) continue;
        errors.push(`同带同 lStep 坍缩（${cell}）：${group.map((r) => `${r.mapID} ${r.name}`).join(' / ')} —— 未在 manifest.ratifiedDegeneracies 登记`);
    }
    for (const e of ratified) {
        const key = (e.maps || []).slice().sort().join('-');
        const group = cells.get(`${e.band}/${e.lStep}`);
        if (!group || group.map((r) => r.mapID).sort().join('-') !== key) {
            warnings.push(`登记退化格已失效（${e.band}/${e.lStep} ${key}）：数据变了，请重跑 --emit 重发 manifest`);
        }
    }

    // —— ⑥ WARN（审计项，不阻断）：Δh < d 的区对
    const pairs = [];
    for (let i = 0; i < derived.length; i++) {
        for (let j = i + 1; j < derived.length; j++) {
            const d = dhOf(derived[i], derived[j]);
            if (d < expectRules.d) {
                pairs.push({ a: derived[i].mapID, aName: derived[i].name, b: derived[j].mapID, bName: derived[j].name, dh: +d.toFixed(1) });
            }
        }
    }
    pairs.sort((x, y) => x.dh - y.dh);
    const under1 = pairs.filter((p) => p.dh < 1).length;
    const sameBandPairs = pairs.filter((p) => derived.find((r) => r.mapID === p.a).band === derived.find((r) => r.mapID === p.b).band).length;

    const sameCell = [...cells.entries()].filter(([, g]) => g.length > 1)
        .map(([cell, g]) => ({ cell, maps: g.map((r) => r.mapID), names: g.map((r) => r.name) }));

    return {
        ok: errors.length === 0,
        errors,
        warnings,
        stats: {
            rows: derived.length,
            sources: dist,
            atlasOverrides: overridden,
            sameCell: sameCell.length,
            dhLtD: pairs.length,
            dhLt1: under1,
            dhSameBand: sameBandPairs,
            d: expectRules.d,
        },
        sameCell,
        audit: pairs,
        rows: derived,
    };
}

function luaTableBlock(rows) {
    const pad = (v, n) => String(v).padEnd(n);
    return rows.map((r) => `    { ${r.mapID}, "${r.name}", ${r.h}, ${r.s}, ${r.l}, ${r.band}, "${r.family}", ${r.lStep}, ${r.nearestDist}, "${r.source}", "${r.version}" },`).join('\n');
}

function emit() {
    const { rows: rawRows } = buildEffective();
    const rows = decorate(rawRows);
    const cells = new Map();
    for (const r of rows) {
        const k = `${r.band}/${r.lStep}`;
        if (!cells.has(k)) cells.set(k, []);
        cells.get(k).push(r);
    }
    const ratifiedDegeneracies = [];
    for (const [cell, group] of cells) {
        if (group.length < 2) continue;
        const [band, lStep] = cell.split('/').map(Number);
        ratifiedDegeneracies.push({
            band, lStep,
            maps: group.map((r) => r.mapID),
            names: group.map((r) => r.name),
            dh: +dhOf(group[0], group[1]).toFixed(1),
            note: '同带同 lStep = 玩家眼里换图不变；属 B 路（色相重排）待解，A 地基只锁不新增',
        });
    }
    const pairs = [];
    for (let i = 0; i < rows.length; i++) {
        for (let j = i + 1; j < rows.length; j++) {
            const d = dhOf(rows[i], rows[j]);
            if (d < 4) pairs.push({ a: rows[i].mapID, b: rows[j].mapID, dh: +d.toFixed(1) });
        }
    }
    const manifest = {
        schema: 1,
        evidence: '文档规则（逐行取自本仓已发行 Lua 数据文件；未采样 1.60 实机像素）',
        generatedBy: 'node tools/zone-hue-audit.js --emit',
        rules: { d: 4, bandDeg: 15, lStepScale: 1000, fallback: FALLBACK_MAP },
        priority: PRIORITY,
        sources: SOURCES,
        ratifiedDegeneracies,
        audit: { dhLtD: pairs.length, dhLt1: pairs.filter((p) => p.dh < 1).length },
        rows: rows.map((r) => ({
            mapID: r.mapID, name: r.name, h: r.h, s: r.s, l: r.l,
            band: r.band, family: r.family, lStep: r.lStep,
            nearestDist: r.nearestDist, nearestMap: r.nearestMap,
            source: r.source, version: r.version,
        })),
    };
    fs.writeFileSync(MANIFEST, JSON.stringify(manifest, null, 2) + '\n', 'utf8');
    console.log(`[emit] ${path.relative(REPO, MANIFEST)}: ${rows.length} 行，退化格 ${ratifiedDegeneracies.length}，Δh<4 ${pairs.length} 对`);
    console.log('\n-- 粘进 Utils/Color.lua（Color.ZONE_HUE_PASSPORT，字段序见 ZONE_HUE_FIELDS）:\n' + luaTableBlock(rows) + '\n');
}

function main() {
    if (process.argv.includes('--emit')) { emit(); return; }
    const asJson = process.argv.includes('--json');
    const verbose = process.argv.includes('--verbose');
    const res = audit();

    if (asJson) {
        const out = {
            ok: res.ok,
            errors: res.errors,
            warnings: res.warnings,
            stats: res.stats,
            sameCell: res.sameCell,
            auditPairs: res.audit,
            rows: res.rows,
        };
        console.log(JSON.stringify(out, null, 2));
    } else {
        console.log('zone-hue-audit · 判据 = 带号(15°) + lStep(1‰) · d=4° 只审计');
        console.log(`有效表 ${res.stats.rows} 行 = game ${res.stats.sources.game} / atlas ${res.stats.sources.atlas} / parent ${res.stats.sources.parent}（atlas 顶掉 3 条同名 game）`);
        console.log(`同带同 lStep 退化格 ${res.stats.sameCell} 个 · Δh<${res.stats.d} ${res.stats.dhLtD} 对（其中 <1° ${res.stats.dhLt1} 对、同带 ${res.stats.dhSameBand} 对）`);
        for (const e of res.errors) console.log('  HARD  ' + e);
        for (const w of res.warnings) console.log('  WARN  ' + w);
        if (verbose) {
            for (const p of res.audit) console.log(`  audit Δh ${p.dh}°  ${p.a} ${p.aName} ↔ ${p.b} ${p.bName}`);
        }
        console.log(res.ok ? 'GREEN · HARD 0（审计项只报不判）' : `RED · HARD ${res.errors.length}`);
    }
    process.exit(res.ok ? 0 : 1);
}

main();

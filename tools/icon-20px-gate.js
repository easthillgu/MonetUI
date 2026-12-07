// tools/icon-20px-gate.js — 插件列表 20×20 剪影闸（A 地基 · 2026-12-07 总控拍板）
//
// 只读检查：把 docs/monet_addon_icon.png 按游戏插件列表的 20×20 呈现缩小一次，
// 量「缩到 20px 还看不看得出是同一张图」，**不生成、不替换、不新增 BLP**、不动贴图源。
//
// 为什么量这几项（都是工程师估计，不是 1.60 实机辨认）：
//   1) 这张图标是全出血的画（莫奈式海面 + 太阳 + 小船），没有透明外轮廓，
//      所以"剪影"只能按**明度结构**判：暗锚（船）、亮锚（太阳）、层次（画布渐变）还在不在。
//   2) 缩小是不可逆的：一旦柔化过度 / 对比被压平，20px 会塌成一块均匀色 —— 玩家认不出，也没法靠 alpha 救。
//
// 判据（每次都在同一条 canvas 路径上量：smoothing=high，直接 128→20）：
//   opaque   alpha≥0.98 的像素占比    ≥ 0.90（插件列表里半透明图标会读作"坏图"）
//   spread   亮度极差（0–255）        ≥ 90  （画面里既有亮锚也有暗锚；现测 141）
//   std      亮度标准差               ≥ 18  （没有塌成平涂；现测 23.6）
//   bright   L ≥ 170 的像素数         ≥ 12  （太阳还在；现测 51）
//   dark     L ≤ 80 的像素数          ≥ 3   （小船还在；现测 5）
//   levels   16 宽亮度桶中 ≥3px 的桶数 ≥ 5   （还有画布层次；现测 7）
//
// 用法：
//   node tools/icon-20px-gate.js            # 人读摘要，全过退出 0
//   node tools/icon-20px-gate.js --json     # 机器可读 JSON
//   node tools/icon-20px-gate.js --src=xx   # 换源图（默认 docs/monet_addon_icon.png）
'use strict';

const path = require('path');
const { loadImage, createCanvas } = require('@napi-rs/canvas');

const REPO = path.resolve(__dirname, '..');
const SRC = (process.argv.find((a) => a.startsWith('--src=')) || '').split('=')[1]
    || path.join(REPO, 'docs', 'monet_addon_icon.png');
const SIZE = 20; // 游戏插件列表的呈现尺寸

const LIMITS = {
    opaque: 0.90,
    spread: 90,
    std: 18,
    bright: 12,
    dark: 3,
    levels: 5,
};

function measure(data, size) {
    const n = size * size;
    const lum = new Array(n);
    let opaque = 0;
    for (let i = 0; i < n; i++) {
        const o = i * 4;
        if (data[o + 3] >= 250) opaque++; // 0.98 ≈ 250/255
        lum[i] = 0.2126 * data[o] + 0.7152 * data[o + 1] + 0.0722 * data[o + 2];
    }
    const mean = lum.reduce((a, b) => a + b, 0) / n;
    const std = Math.sqrt(lum.reduce((a, b) => a + (b - mean) ** 2, 0) / n);
    const buckets = {};
    for (const v of lum) {
        const b = Math.floor(v / 16);
        buckets[b] = (buckets[b] || 0) + 1;
    }
    return {
        opaque: +(opaque / n).toFixed(3),
        spread: +(Math.max(...lum) - Math.min(...lum)).toFixed(1),
        std: +std.toFixed(1),
        bright: lum.filter((v) => v >= 170).length,
        dark: lum.filter((v) => v <= 80).length,
        levels: Object.values(buckets).filter((c) => c >= 3).length,
        mean: +mean.toFixed(1),
    };
}

async function main() {
    const asJson = process.argv.includes('--json');
    const img = await loadImage(SRC);
    const cv = createCanvas(SIZE, SIZE);
    const ctx = cv.getContext('2d');
    ctx.imageSmoothingEnabled = true;
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(img, 0, 0, SIZE, SIZE);
    const px = ctx.getImageData(0, 0, SIZE, SIZE).data;
    const m = measure(px, SIZE);

    const checks = Object.keys(LIMITS).map((k) => ({
        key: k,
        value: m[k],
        min: LIMITS[k],
        pass: m[k] >= LIMITS[k],
    }));
    const failed = checks.filter((c) => !c.pass);

    const out = {
        ok: failed.length === 0,
        src: path.relative(REPO, SRC).replace(/\\/g, '/'),
        sourceSize: `${img.width}×${img.height}`,
        renderSize: `${SIZE}×${SIZE}`,
        metrics: m,
        limits: LIMITS,
        checks,
        failures: failed.map((c) => `${c.key}=${c.value} < ${c.min}`),
    };

    if (asJson) {
        console.log(JSON.stringify(out, null, 2));
    } else {
        console.log(`icon-20px-gate · ${out.src} ${out.sourceSize} → ${out.renderSize}`);
        for (const c of checks) console.log(`  ${c.pass ? 'PASS' : 'FAIL'}  ${c.key.padEnd(7)} ${String(c.value).padStart(6)}  (min ${c.min})`);
        console.log(out.ok ? 'GREEN · 20px 明度结构还在' : `RED · ${TEXT(out.failures)}`);
    }
    process.exit(out.ok ? 0 : 1);
}

function TEXT(list) { return list.join('；'); }

main().catch((e) => { console.error('icon-20px-gate 失败：', e && e.message); process.exit(2); });

-- Utils/NumberFormat.lua
-- 机密安全数字格式化：原始值（含机密）直传客户端 C 侧缩写函数，Lua 不做算术。
-- 依据 1.60.1 本地 API 快照（node tools/api-lookup.js）：
--   AbbreviateNumbers / AbbreviateLargeNumbers / BreakUpLargeNumbers  [允许污染代码传机密]
--   CreateAbbreviateConfig                                           [禁机密参数]（断点表是我们自己的字面量）
-- 纪律（同 Secrets.FormatHealthPercent）：**返回可能是机密字符串** —— 不 concat、不比较，
-- 交给 SetText / SetFormattedText 由 C 侧格式化；`== nil` / `~= nil` 对机密稳定（AGENTS 口径）。
-- 参考机制：EllesmereUI_NumberFormat.lua（只取机制，不抄代码）；Forever 数字小，1 万以下不缩写。
-- 加载期只 localize 全局函数；db.numberFormat 运行期才读（Utils 先于 Core 加载）。

local ADDON_NAME, ns = ...

local NF = {}
ns.NumberFormat = NF

local AbbreviateNumbers    = _G.AbbreviateNumbers
local CreateAbbreviateConfig = _G.CreateAbbreviateConfig
local BreakUpLargeNumbers  = _G.BreakUpLargeNumbers

-- 断点表（最大档在前）：{ breakpoint, abbreviation, significandDivisor, fractionDivisor }。
-- 显示值 = floor(value / significandDivisor) / fractionDivisor，全部一档小数（沿用 Math:ShortNumber(v, 1) 的精度）。
-- Forever 阈值 1 万：K 档从 1e4 起（9999 原样、12345 → 12.3K）；中文千档并进万档（12345 → 1.2万）。
local WESTERN_ROWS = {
    { breakpoint = 1e9, abbreviation = "B", significandDivisor = 1e8, fractionDivisor = 10, abbreviationIsGlobal = false },
    { breakpoint = 1e6, abbreviation = "M", significandDivisor = 1e5, fractionDivisor = 10, abbreviationIsGlobal = false },
    { breakpoint = 1e4, abbreviation = "K", significandDivisor = 100, fractionDivisor = 10, abbreviationIsGlobal = false },
    { breakpoint = 1,   abbreviation = "",  significandDivisor = 1,   fractionDivisor = 1,  abbreviationIsGlobal = false },
}
local CJK_ROWS = {
    { breakpoint = 1e12, abbreviation = "万亿", significandDivisor = 1e11, fractionDivisor = 10, abbreviationIsGlobal = false },
    { breakpoint = 1e8, abbreviation = "亿", significandDivisor = 1e7, fractionDivisor = 10, abbreviationIsGlobal = false },
    { breakpoint = 1e4, abbreviation = "万", significandDivisor = 1000, fractionDivisor = 10, abbreviationIsGlobal = false },
    { breakpoint = 1,   abbreviation = "",   significandDivisor = 1,    fractionDivisor = 1,  abbreviationIsGlobal = false },
}

-- 会话级缓存：两种风格各建一次（CreateAbbreviateConfig 是纯表→config，无副作用）。
local cfgWestern, cfgCJK

local function Config(style)
    if not CreateAbbreviateConfig then return nil end
    if style == "cn" then
        if not cfgCJK then
            local ok, cfg = pcall(CreateAbbreviateConfig, CJK_ROWS)
            if ok then cfgCJK = cfg end
        end
        return cfgCJK
    end
    if not cfgWestern then
        local ok, cfg = pcall(CreateAbbreviateConfig, WESTERN_ROWS)
        if ok then cfgWestern = cfg end
    end
    return cfgWestern
end

--- 当前风格：db.numberFormat == "cn" → 万/亿，否则 K/M/B（与 Config/Pages/UnitFrames.lua 下拉一致）。
function NF.Style()
    if type(ns.DB) ~= "function" then return "auto" end
    local db = ns:DB()
    return (db and db.numberFormat == "cn") and "cn" or "auto"
end

--- 缩写：12345 → "12.3K" / "1.2万"（style 省略时跟随设置）。value 可以是机密数字。
--- 返回 string（可能是机密字符串，调用点不得 concat）或 nil（API 缺失 / 调用被拒 / 入参 nil）。
function NF.Abbrev(value, style)
    if value == nil or not AbbreviateNumbers then return nil end
    local cfg = Config(style or NF.Style())
    local ok, text
    if cfg then
        ok, text = pcall(AbbreviateNumbers, value, cfg)
    else
        ok, text = pcall(AbbreviateNumbers, value)
    end
    if ok then return text end
    return nil
end

--- 千分位全值：8345 → "8,345"。value 可以是机密数字；失败返回 nil。
function NF.Full(value)
    if value == nil or not BreakUpLargeNumbers then return nil end
    local ok, text = pcall(BreakUpLargeNumbers, value)
    if ok then return text end
    return nil
end
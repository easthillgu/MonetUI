-- tools/read-report.lua
-- 读 SavedVariables 里的诊断账本（`/mui colors` → colorReport、`/mui compat` → compatReport）。
-- 为什么要它：聊天框只留最后十几行，多行结论一定被顶掉（HANDOFF 8.13.6①"结果只认账本"）,
-- 而落盘比 /reload 晚 1–2 分钟 —— 这个脚本就是"过一会儿自己再看一次"的那条路。
-- 用法：lua tools/read-report.lua "<WTF>/Account/<账号>/SavedVariables/MonetUI.lua" [报告名]
--   报告名默认全部（colorReport / compatReport / perfReport 都印）；数据是纯表，所以 load 进一个空 env 就跑完了。

local path = arg[1]
if not path then
    print("用法：lua tools/read-report.lua <SavedVariables/MonetUI.lua> [colorReport|compatReport]")
    os.exit(2)
end

local env = {}
local chunk, err = loadfile(path, "t", env)
if not chunk then
    print("读不了：" .. tostring(err))
    os.exit(1)
end
local ok, runErr = pcall(chunk)
if not ok then
    print("执行存档失败（多半是里面混了函数或被截断）：" .. tostring(runErr))
    os.exit(1)
end

local db = rawget(env, "MonetUIDB")
if type(db) ~= "table" then
    print("这份存档里没有 MonetUIDB（插件从没存过盘？）")
    os.exit(1)
end

local function pad(s, w)
    s = tostring(s)
    if #s >= w then return s:sub(1, w) end
    return s .. string.rep(" ", w - #s)
end

--- 表的键排序后逐行拼（cr、存档顶层键这么印）。
local function sortedKeys(t, fmt, sep)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys)
    for i = 1, #keys do keys[i] = fmt(keys[i], t[keys[i]]) end
    return table.concat(keys, sep or "\n")
end

--- 阶梯的固定档序（panel/lost/weave/fill = 暗到亮）。存档里没有 keys 字段，
--- 顺序就是这个声明序，不是字母序。
local LADDER = { "panel", "lost", "weave", "fill" }
local LADDER_SET = {}
for i = 1, #LADDER do LADDER_SET[LADDER[i]] = i end

--- 档名按 LADDER 声明序逐行拼；表里多出来的未知键排序补在尾部。
local function ladderKeys(t, fmt, sep)
    local out = {}
    for _, k in ipairs(LADDER) do
        if t[k] ~= nil then out[#out + 1] = fmt(k, t[k]) end
    end
    local extra = {}
    for k in pairs(t) do
        if not LADDER_SET[k] then extra[#extra + 1] = k end
    end
    table.sort(extra)
    for _, k in ipairs(extra) do out[#out + 1] = fmt(k, t[k]) end
    return table.concat(out, sep or "\n")
end

local wanted = arg[2]

local function showColor(r)
    print(string.format("colorReport  %s | %s | %s",
        pad(r.when or "?", 19), pad(r.client or "?", 28), pad(r.source or "?", 8)))
    print(string.format("  区域 %s mapID=%s 来源=%s 档位=%s 阈值=%s 过线 %s/%s",
        tostring(r.zone or "?"), tostring(r.mapID or "?"), tostring(r.envSource or "?"),
        r.steps and ladderKeys(r.steps, function(k, v)
            return k .. "=" .. tostring(v)
        end, "/") or "?",
        tostring(r.min or "?"), tostring(r.passed or "?"), tostring(r.checked or "?")))
    if type(r.cr) == "table" then
        print("  " .. sortedKeys(r.cr, function(k, v)
            return string.format("%-10s %s", k, tostring(v))
        end):gsub("\n", "\n  "))
    end
    -- §8.123：逐组判定行 + 纠偏记录。聊天框里那几行一定被顶掉，WTF 账本必须能独立还原
    -- 「这一区到底改了什么、控制值是多少、哪一行没过线」。
    if type(r.rows) == "table" and #r.rows > 0 then
        print("  逐组判定：")
        for i = 1, #r.rows do
            local row = r.rows[i]
            if type(row) == "table" then
                local cr = type(row.cr) == "number" and string.format("%.2f", row.cr) or "?"
                local lim = row.min
                    and string.format("线 %.1f  %s", row.min, row.ok and "OK" or "FAIL")
                    or (tostring(row.note or "豁免"))
                print(string.format("    %-12s %s  %s", tostring(row.label or "?"), cr, lim))
            end
        end
    end
    if type(r.adjust) == "table" then
        local a = r.adjust
        print(string.format("  纠偏 %s | 控制值 %s | 补色回避 %s | 填充 L*%s→%s | 文字 L*%s→%s",
            a.applied and "已触发" or "未触发", tostring(a.minContrast or "?"),
            a.fillHue and "Y" or "N",
            a.fillFrom and string.format("%.0f", a.fillFrom) or "-",
            a.fillTo and string.format("%.0f", a.fillTo) or "-",
            a.textFrom and string.format("%.0f", a.textFrom) or "-",
            a.textTo and string.format("%.0f", a.textTo) or "-"))
    end
    if type(r.colors) == "table" then
        print("  " .. sortedKeys(r.colors, function(k, c)
            return string.format("%-6s r=%.3f g=%.3f b=%.3f  L*=%s",
                k, c.r or 0, c.g or 0, c.b or 0, tostring(r.levels and r.levels[k] or "?"))
        end):gsub("\n", "\n  "))
    end
end

local function showCompat(r)
    print(string.format("compatReport %s | %s | %d 项，与假设不符 %s",
        pad(r.when or "?", 19), pad(r.client or "?", 28), tonumber(r.total) or -1, tostring(r.odd)))
    if type(r.rows) == "table" then
        for i = 1, #r.rows do
            local row = r.rows[i]
            if type(row) == "table" then
                print("  " .. table.concat((function()
                    local out = {}
                    for j = 1, #row do out[j] = tostring(row[j]) end
                    return out
                end)(), " | "))
            end
        end
    end
end

local function showPerf(r)
    local totals = type(r.totals) == "table" and r.totals or {}
    local sampleCalls = tonumber(totals.calls) or 0
    local sampleCost = tonumber(totals.cost) or 0
    local backend = r.timingSource or (sampleCalls > 0 and "有样本（旧账本未记来源）" or "未知")
    print(string.format("perfReport %s | 调度器 %s 路 | 调用 %s | 累计 %.4fs | 失败 %s | Lua %.0f KB | paused %s",
        tostring(r.when or "?"), tostring(totals.running or "?"), tostring(totals.calls or "?"),
        sampleCost, tostring(totals.failures or "?"), tonumber(r.luaKB) or -1,
        tostring(r.stalledFrames or "?")))
    print("  计时源：" .. backend .. (sampleCalls == 0 and "；0 调用样本，不能据此判定没有热点。" or ""))
    local groups = { { "subs", "订阅" }, { "external", "外部驱动" } }
    for _, group in ipairs(groups) do
        local rows = type(r[group[1]]) == "table" and r[group[1]] or {}
        table.sort(rows, function(a, b)
            return (tonumber(a.cost) or 0) > (tonumber(b.cost) or 0)
        end)
        print("  " .. group[2] .. "：")
        for i = 1, #rows do
            local row = rows[i]
            print(string.format("    %s · %s · 调用 %s · 累计 %.4fs · 峰值 %.6f s · 失败 %s",
                tostring(row.tag or row.label or row.key or "?"),
                row.everyFrame and "每帧" or string.format("%.3fs", tonumber(row.intervalSec) or 0),
                tostring(row.calls or "?"), tonumber(row.cost) or 0,
                tonumber(row.max) or 0, tostring(row.failures or 0)))
        end
    end
end

local printed = 0
if (not wanted or wanted == "colorReport") and type(db.colorReport) == "table" then
    showColor(db.colorReport)
    printed = printed + 1
end
if (not wanted or wanted == "compatReport") and type(db.compatReport) == "table" then
    showCompat(db.compatReport)
    printed = printed + 1
end
if (not wanted or wanted == "perfReport") and type(db.perfReport) == "table" then
    showPerf(db.perfReport)
    printed = printed + 1
end
if printed == 0 then
    print("存档里没有" .. (wanted or "colorReport / compatReport / perfReport") .. "：命令跑过吗？落盘要等 1–2 分钟。")
    print("现有的顶层键： " .. sortedKeys(db, tostring, ", "))
end

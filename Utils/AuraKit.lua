-- Utils/AuraKit.lua
-- A5（来自 docs/ANALYSIS-EUI-FEATURES-2026-12-22.md）：光环过滤串的规范化 + 按**精确串**共享一次扫描。
--
-- 两条硬规则（EUI AuraKit 的原话，搬成我们口径）：
--   ① 过滤串只有一个规范序：极性（HELPFUL / HARMFUL）在最前，其余 token 按字母序（否定 token 按裸名排），
--      大小写统一、重复 token 去掉、分隔符统一成 "|"。这样"同一组条件换个写法"拿到的永远是同一个串，
--      引擎 / 我们的缓存才能认出"这是同一个问题"。
--   ② 同一轮里多个消费方共用**同一次** `C_UnitAuras.GetAuraDataByIndex` 序列：玩家 buff 条、折叠计数、
--      附魔行以前各扫一遍（BuffFrame 一次更新里实测 2~3 遍）。
--
-- 失效口径（这条比缓存本身重要）：缓存只在**事实变了**的时候作废 ——
--   UNIT_AURA（本文件在 Utils 里注册，早于所有模块 ⇒ EventBus 按注册序派发，模块读之前已经失效）、
--   进入世界、脱战（战斗期光环硬禁读，脱战后才能读到真值）、六类受限状态换边。
-- 绝不按时间 TTL 过期：那会让"刚吃了一个 buff"在这一拍读到上一拍的表。
--
-- 读不到光环时（战斗 / 受限）返回空表 + complete = false，与消费者原本的约定一致（它们会沿用上一轮账本）。

local ADDON_NAME, ns = ...
local EventBus = ns.EventBus
local Secrets  = ns.Secrets

local M = {}
ns.Auras = M

local LIMIT_DEFAULT = 40

-- 规范串的记忆表：原始写法 → 规范串（两个方向都记，规范串再进来是 O(1)）。
local canonical = {}

local function PolarityRank(token)
    if token == "HELPFUL" then return 1 end
    if token == "HARMFUL" then return 2 end
    return 3
end

local function BareName(token)
    return (string.gsub(token, "^!", ""))
end

--- 过滤串规范化。接受 "HARMFUL|PLAYER"、"player,HARMFUL"、"HARMFUL harmful PLAYER" 这类任意写法，
--- 输出唯一规范序："HARMFUL|PLAYER"。
function M:Filter(filter)
    if filter == nil then return "" end
    filter = tostring(filter)
    if filter == "" then return "" end

    local hit = canonical[filter]
    if hit then return hit end

    local seen, tokens, n = {}, {}, 0
    for token in string.gmatch(filter, "([^,|;%s]+)") do
        token = string.upper(token)
        if not seen[token] then
            seen[token] = true
            n = n + 1
            tokens[n] = token
        end
    end

    table.sort(tokens, function(a, b)
        local ra, rb = PolarityRank(a), PolarityRank(b)
        if ra ~= rb then return ra < rb end
        local ba, bb = BareName(a), BareName(b)
        if ba ~= bb then return ba < bb end
        return a < b          -- 同一个裸名的 "X" 与 "!X" 相邻，稳定且可复现
    end)

    local out = table.concat(tokens, "|")
    canonical[filter] = out
    canonical[out] = out
    return out
end

-- ============================================================================
-- 共享扫描
-- ============================================================================

local cache = {}          -- [unit] = { ["<规范串>#<上限>"] = { list, complete, sorted } }
local stats = { scans = 0, hits = 0, misses = 0 }

local function CanReadAuras()
    local fn = Secrets and Secrets.CanReadAuras
    if type(fn) == "function" then return fn() end
    return true
end

--- 到期时间 / spellId 排序（与 BuffFrame 原来那把比较器逐字一致，机密值走 Secrets.Number）。
local function CmpAura(a, b)
    local ea = Secrets.Number(a.expirationTime) or math.huge
    local eb = Secrets.Number(b.expirationTime) or math.huge
    if ea ~= eb then return ea < eb end
    return (Secrets.Number(a.spellId) or 0) < (Secrets.Number(b.spellId) or 0)
end

--- 作废一份（或全部）扫描结果。unit 为 nil 时全清。
function M:Invalidate(unit)
    if unit ~= nil then
        cache[unit] = nil
    else
        cache = {}
    end
end

--- 读一份光环列表。
--- @param unit  单位令牌（"player" / "target" / "nameplate1"…）
--- @param filter 过滤串（任意写法，进来先规范化）
--- @param opts  { limit = 扫描上限, sort = true 要按到期时间排好的那份 }
--- @return list（**只读**，不要原地排序 / 增删）, complete
function M:Scan(unit, filter, opts)
    unit = unit or "player"
    local key = M:Filter(filter)
    local limit = (opts and opts.limit) or LIMIT_DEFAULT
    local slotKey = key .. "#" .. tostring(limit)

    local bucket = cache[unit]
    if not bucket then
        bucket = {}
        cache[unit] = bucket
    end

    local slot = bucket[slotKey]
    if not slot then
        stats.misses = stats.misses + 1
        local list, complete = {}, true
        if CanReadAuras() then
            stats.scans = stats.scans + 1
            for index = 1, limit do
                local ok, aura = pcall(_G.C_UnitAuras.GetAuraDataByIndex, unit, index, key)
                if not ok then
                    complete = false
                    break
                end
                if type(aura) ~= "table" then break end
                list[#list + 1] = aura
            end
        else
            -- 战斗中 / 受限：插件被硬禁读，不当作"0 个光环"，让调用方沿用上一轮。
            complete = false
        end
        slot = { list = list, complete = complete }
        bucket[slotKey] = slot
    else
        stats.hits = stats.hits + 1
    end

    if opts and opts.sort then
        local sorted = slot.sorted
        if not sorted then
            sorted = {}
            for i = 1, #slot.list do sorted[i] = slot.list[i] end
            -- 比较器里一旦漏进机密值，table.sort 的报错会连带中断调用方：整体 pcall。
            pcall(table.sort, sorted, CmpAura)
            slot.sorted = sorted
        end
        return sorted, slot.complete
    end

    return slot.list, slot.complete
end

--- 诊断读数：真扫了几次 / 命中缓存几次 / 当前记着几个单位的表。
function M:Stats()
    local units = 0
    for _ in pairs(cache) do units = units + 1 end
    return {
        scans = stats.scans,
        hits = stats.hits,
        misses = stats.misses,
        units = units,
    }
end

-- ============================================================================
-- 失效订阅（加载期注册：比所有模块都早，模块读到的一定是失效之后的新表）
-- ============================================================================

EventBus:Register("UNIT_AURA", function(_, unit)
    M:Invalidate(unit or "player")
end)

-- 进世界：单位令牌到这时才齐；换地图也会重发，但清一次空表不值钱（全表命中率不会被破坏）。
EventBus:Register("PLAYER_ENTERING_WORLD", function()
    M:Invalidate()
end)

-- 脱战：战斗期是"硬禁读"，脱战后同一个 unit 的读数才有效；不失效就会一直用战斗前那份。
EventBus:Register("PLAYER_REGEN_ENABLED", function()
    M:Invalidate()
end)

-- 六类受限换边（战斗 / 副本 / 挑战 / PvP / 地图 / 聊天）：任一方向都可能改变"能不能读"。
EventBus:Register("MONETUI_RESTRICTION_CHANGED", function()
    M:Invalidate()
end)

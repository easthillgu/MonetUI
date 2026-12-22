-- 临时自测：AuraKit 的规范序与共享扫描（跑完即删，不进仓库）。
local ns = {}
ns.Secrets = {
    CanReadAuras = function() return true end,
    Number = function(v) if type(v) == "number" then return v end return nil end,
}
local handlers = {}
ns.EventBus = {
    Register = function(_, event, fn) handlers[event] = handlers[event] or {}; table.insert(handlers[event], fn) end,
}

local calls = 0
local auraCount = 3
_G.C_UnitAuras = {
    GetAuraDataByIndex = function(unit, index, filter)
        calls = calls + 1
        if index > auraCount then return nil end
        return { spellId = index, expirationTime = 100 + (auraCount - index) }
    end,
}

local chunk = assert(loadfile("Utils/AuraKit.lua"))
chunk("MonetUI", ns)

local A = assert(ns.Auras, "ns.Auras 未注册")

local function eq(actual, expected, label)
    if actual ~= expected then
        error(("%s: 期望 %q，实际 %q"):format(label, tostring(expected), tostring(actual)), 2)
    end
end

-- ① 规范序
eq(A:Filter("HELPFUL"), "HELPFUL", "单极性")
eq(A:Filter("HARMFUL|PLAYER"), "HARMFUL|PLAYER", "极性在前")
eq(A:Filter("player,harmful"), "HARMFUL|PLAYER", "小写 + 逗号 + 逆序")
eq(A:Filter("PLAYER|HARMFUL|PLAYER"), "HARMFUL|PLAYER", "重复 token 去掉")
eq(A:Filter("HELPFUL|RAID|!CROWD_CONTROL"), "HELPFUL|!CROWD_CONTROL|RAID", "否定 token 按裸名排")
eq(A:Filter(""), "", "空串")
eq(A:Filter(nil), "", "nil")

-- ② 同一组条件的两种写法必须得到同一个串（引擎/缓存才认得出）
eq(A:Filter("HARMFUL|PLAYER"), A:Filter("PLAYER harmful "), "两种写法同一个串")

-- ③ 共享扫描：同一 unit + 同一组条件只真扫一次
local list, complete = A:Scan("player", "HELPFUL", { sort = true })
if #list ~= auraCount then error("扫描条数不对：" .. #list) end
if complete ~= true then error("complete 应为 true") end
local firstPass = calls
if firstPass ~= auraCount + 1 then error("首扫次数不对：" .. firstPass) end

local second = A:Scan("player", "helpful", { sort = true })
if calls ~= firstPass then error("同组条件第二次仍在扫：" .. calls) end
if second ~= list then error("排序那份应该被缓存复用") end

-- ④ 不同集合要各扫一遍（"精确串"才共享，不是"极性一样"就共享）
A:Scan("player", "HELPFUL|RAID", { sort = true })
if calls ~= firstPass + auraCount + 1 then error("不同过滤串应各扫一次：" .. calls) end

-- ⑤ 失效后必须重扫
A:Invalidate("player")
A:Scan("player", "HELPFUL", { sort = true })
if calls ~= (firstPass + auraCount + 1) + auraCount + 1 then error("失效后没有重扫：" .. calls) end

-- ⑥ 排序：到期时间升序
if list[1].spellId ~= auraCount then error("排序不对：应按 expirationTime 升序（spellId 倒序）") end

-- ⑦ UNIT_AURA 到达时缓存自动失效（EventBus 注册序：AuraKit 在加载期就挂了）
local before = calls
local fns = handlers["UNIT_AURA"] or {}
if #fns == 0 then error("没有注册 UNIT_AURA 失效") end
fns[1]("UNIT_AURA", "player")
A:Scan("player", "HELPFUL", { sort = true })
if calls <= before then error("UNIT_AURA 之后没有重扫") end

-- ⑧ 读不到光环时 complete = false，不当作"0 个"
ns.Secrets.CanReadAuras = function() return false end
A:Invalidate()
local empty, readable = A:Scan("player", "HARMFUL", { sort = true })
if #empty ~= 0 or readable ~= false then error("受限时约定被破坏") end

local s = A:Stats()
print(string.format("OK · 扫描 %d 次 / 命中 %d 次 / 未命中 %d 次 / 记着 %d 个单位",
    s.scans, s.hits, s.misses, s.units))

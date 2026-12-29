-- tools/harness/tooltip-suppression-probe.lua
-- 2026-12-22 P0-P2：参考 EUI 的抑制（隐藏父框 park / 四档 + peek / 九方位 / 比较框）
-- 静态判据 + 原文执行探针。纯 Lua，不需要游戏。
--
-- 判据来源：`Modules/Tooltip/Tooltip.lua` 的真实源码（静态断言）+ 抽取抑制段原文在桩里跑，
-- 不是照抄逻辑自己验自己。守住三条边界：
--   ① park 用 SetParent(hidden host)，不 Hide、不 alpha（Hide 拉锯 / FadeOut 顶回 / 战斗读 secret）；
--   ② 四档 + peek 的判定链（never / always / peek / boss / combat）正确；
--   ③ 幽灵 park 黏住，档位解除不误放；九方位只改 x0/y0，锚点始终单点。

local failed = 0
local function check(name, ok, detail)
    if not ok then failed = failed + 1 end
    print((ok and "PASS " or "FAIL ") .. name .. (detail and ("  ->  " .. tostring(detail)) or ""))
end

local function read(path)
    local f = assert(io.open(path, "r"), "missing " .. path)
    local s = f:read("*a")
    f:close()
    return s
end

local src = read("Modules/Tooltip/Tooltip.lua")

-- ---------------------------------------------------------------------------
-- ① 静态断言：实现边界
-- ---------------------------------------------------------------------------
check("隐藏宿主懒建 + Hide（自建框，不收暴雪 HUD）",
    src:find("local function EnsureSuppressHost()", 1, true) ~= nil
    and src:find("_G.CreateFrame(\"Frame\", nil, _G.UIParent)", 1, true) ~= nil
    and src:find("host:Hide()", 1, true) ~= nil)

check("park 走 SetParent + 记原父 + 回 TOOLTIP 层",
    src:find("parkOrigParent = okP and parent or nil", 1, true) ~= nil
    and src:find("pcall(tip.SetParent, tip, host)", 1, true) ~= nil
    and src:find("pcall(tip.SetFrameStrata, tip, \"TOOLTIP\")", 1, true) ~= nil)

check("unpark 还原父框 + 作废锚点去重账",
    src:find("pcall(tip.SetParent, tip, parkOrigParent or _G.UIParent)", 1, true) ~= nil
    and src:find("InvalidatePlacement()         -- 换父后锚点全废", 1, true) ~= nil)

check("四档解析 + 老存档 hideInCombat 迁移",
    src:find("local function ResolveShowMode(self)", 1, true) ~= nil
    and src:find("value = (hide == false) and \"always\" or \"outOfCombat\"", 1, true) ~= nil
    and src:find('value ~= "outOfBossCombat"', 1, true) ~= nil)

check("boss 战用 C_InstanceEncounter（不照抄 EUI 裸 IsEncounterInProgress）",
    src:find("api.IsEncounterInProgress", 1, true) ~= nil
    and src:find("_G.IsEncounterInProgress", 1, true) == nil)

check("幽灵 park 黏住：档位解除不误放",
    src:find("local ghostPark = false", 1, true) ~= nil
    and src:find("if tipParked and not ghostPark then UnparkTip(tip) end", 1, true) ~= nil
    and src:find("ClearGhost()   -- owner 已不是幽灵", 1, true) ~= nil)

check("park 时清比较框（ShoppingTooltip1/2）",
    src:find("ClearComparisons()   -- 主提示藏了", 1, true) ~= nil
    and src:find('"ShoppingTooltip1", "ShoppingTooltip2"', 1, true) ~= nil)

check("owner 访问门：IsForbidden + CanBeAccessedInContext",
    src:find("local function OwnerUsable(parent)", 1, true) ~= nil
    and src:find("type(parent.CanBeAccessedInContext)", 1, true) ~= nil)

check("FadeOut 纠偏走轮询（不钩暴雪方法槽）",
    src:find("local function CollapseFade(tip)", 1, true) ~= nil
    and src:find("a > 0 and a < 1", 1, true) ~= nil
    and src:find('hooksecurefunc(GameTooltip, "FadeOut"', 1, true) == nil)

check("九方位只算 x0/y0，锚点仍单点 BOTTOMLEFT",
    src:find("local POS_BOTTOMLEFT = {", 1, true) ~= nil
    and src:find('SetAnchor(tip, "BOTTOMLEFT", ui, "BOTTOMLEFT", x0, y0)', 1, true) ~= nil)

check("固定档锚框懒建 + Mover 注册 + 位置落盘",
    src:find("local function EnsureFixedAnchor()", 1, true) ~= nil
    and src:find('Mover:Register(f, "tooltipFixed"', 1, true) ~= nil
    and src:find("type(db.fixed) ~= \"table\"", 1, true) ~= nil)

check("UberTooltips 探测存在再写（不强写 CVar）",
    src:find("ApplyUberCVar = function()", 1, true) ~= nil
    and src:find('pcall(C.GetCVar, "UberTooltips")', 1, true) ~= nil
    and src:find("not-in-client", 1, true) ~= nil)

-- 2026-12-22 回归：四个后置 local 被定义在前面的函数体引用 ⇒ 全局 nil ⇒ 运行期抛错，
-- 表现是摆位 / park / init 整段静默失效、提示框留在零锚点画到左上角。静态闸门抓不到，
-- 这里按"前向声明必须在顶部、定义改成赋值式"钉死。
check("后置 local 一律前向声明（防全局 nil）",
    (function()
        local head = src:find("local InvalidatePlacement, ApplyPlacement, TooltipUnit", 1, true)
        if not head then return false end
        local names = { "Reset", "ClearComparisons", "ApplyUberCVar" }
        for _, n in ipairs(names) do
            if src:find("local function " .. n, 1, true) then return false end
        end
        return src:find("local Reset, ClearComparisons, ApplyUberCVar", 1, true) ~= nil
            and src:find("Reset = function(tip)", 1, true) ~= nil
            and src:find("ClearComparisons = function()", 1, true) ~= nil
            and src:find("ApplyUberCVar = function()", 1, true) ~= nil
    end)())

check("设置面板暴露全部新键",
    read("Config/Pages/Notify.lua"):find("tooltip.showMode", 1, true) ~= nil
    and read("Config/Pages/Notify.lua"):find("tooltip.cursorPosition", 1, true) ~= nil)

-- ---------------------------------------------------------------------------
-- ② 原文执行：四档判定链（抽取 SuppressedNow 原文，桩里喂不同状态）
-- ---------------------------------------------------------------------------
local from = assert(src:find("local function SuppressedNow()", 1, true))
local upto = assert(src:find("--- 懒建隐藏宿主", from, true))
local body = src:sub(from, upto - 1)

local secrets = {
    Bool = function(v, d) if v == nil then return d end return v and true or false end,
}
env = {
    Secrets = secrets,
    ns = { InCombat = function() return false end },
    pcall = pcall,
    type = type,
    showMode = "outOfCombat",
    peekMod = "none",
    peekHeld = false,
    PeekDown = function() return env.peekHeld end,
    _G = { C_InstanceEncounter = { IsEncounterInProgress = function() return false end } },
}
env._G = setmetatable(env._G, { __index = _G })
local loader = loadstring or load
local chunk = assert(loader(body, "suppressed-body", "t", env))
chunk()

local function decide()
    chunk()  -- 重跑 body 内的 local function 定义后无法取到内部函数；改为下面重新 load 取值
end
-- local function 是 chunk 局部，外部拿不到。改成在 body 尾追加 return SuppressedNow。
local chunk2 = assert(loader(body .. "\nreturn SuppressedNow\n", "suppressed-body2", "t", env))
local SuppressedNow = chunk2()

check("always：任何状态都不抑制", (function()
    env.showMode = "always"; return SuppressedNow() == false
end)(), env.showMode)
check("never：任何状态都抑制", (function()
    env.showMode = "never"; return SuppressedNow() == true
end)(), env.showMode)
check("outOfCombat：脱战不抑制", (function()
    env.showMode = "outOfCombat"; env.ns.InCombat = function() return false end
    return SuppressedNow() == false
end)(), env.showMode)
check("outOfCombat：战斗中抑制", (function()
    env.ns.InCombat = function() return true end; return SuppressedNow() == true
end)(), "inCombat")
check("peek 按下：战斗中临时放行", (function()
    env.peekHeld = true; return SuppressedNow() == false
end)(), "peek")
check("peek 松开：恢复抑制", (function()
    env.peekHeld = false; return SuppressedNow() == true
end)(), "peek-off")
check("outOfBossCombat：普通战斗不抑制", (function()
    env.showMode = "outOfBossCombat"; env.ns.InCombat = function() return true end
    return SuppressedNow() == false
end)(), env.showMode)
check("outOfBossCombat：首领战抑制", (function()
    env._G.C_InstanceEncounter.IsEncounterInProgress = function() return true end
    return SuppressedNow() == true
end)(), "inBoss")
check("outOfBossCombat：首领旗标黏住但已脱战 ⇒ 不抑制（不锁死提示）", (function()
    env.ns.InCombat = function() return false end
    return SuppressedNow() == false
end)(), "stale-encounter")
check("首领 API 缺席：不抑制（不卡死提示）", (function()
    env._G.C_InstanceEncounter = nil; return SuppressedNow() == false
end)(), "no-api")

-- ---------------------------------------------------------------------------
-- ③ 原文执行：park/unpark 整段（专抓「后置 local 变全局 nil」这类静态闸门抓不到的错）
--    把抑制段 + P1 前半段一起喂给桩环境，任何一次 ParkTip 抛错都会让整条 chunk 失败。
-- ---------------------------------------------------------------------------
do
    local from = assert(src:find("-- 抑制：显示档位", 1, true))
    local upto = assert(src:find("--- 单点强制：", from, true))
    local body = src:sub(from, upto - 1)

    local host, tip = {}, {}
    local function Frame(name)
        local f = { _name = name, _parent = nil, _alpha = 1, _numPoints = 1 }
        function f:Hide() self._hidden = true end
        function f:SetFrameStrata(s) self._strata = s end
        function f:SetParent(p) self._parent = p end
        function f:GetParent() return self._parent end
        function f:GetNumPoints() return self._numPoints end
        return f
    end
    host = Frame("host")
    tip = Frame("GameTooltip")

    local S = { Bool = function(v, d) if v == nil then return d end return v and true or false end,
                Number = function(v) return type(v) == "number" and v or nil end }
    local e = {
        Secrets = S, pcall = pcall, type = type, tostring = tostring, ipairs = ipairs,
        _G = setmetatable({ GameTooltip = tip, UIParent = Frame("UIParent"),
            CreateFrame = function() return host end }, { __index = _G }),
        ns = { InCombat = function() return false end },
        M = { Settings = function() return {} end, GetSetting = function() return nil end },
        showMode = "always", peekMod = "none", hideInCombat = true,
        suppressHost = nil, tipParked = false, parkOrigParent = nil, ghostPark = false,
        suppressN = 0, unparkN = 0, peekN = 0, suppressState = "unparked", suppressSkips = {},
        InvalidatePlacement = function() end, ApplyPlacement = function() end,
        TooltipUnit = function() return nil end, Reset = function() end,
        wasShown = false, mode = "cursor", cursorKey = nil, mmKey = nil, lastAnchor = nil,
    }
    -- 前向声明在真实文件顶部；桩里给等价于"已声明未赋值"的 nil，赋值由原文完成。
    local tail = [[
        return {
            ApplySuppression = ApplySuppression, ParkTip = ParkTip, UnparkTip = UnparkTip,
            ClearComparisons = ClearComparisons, SuppressedNow = SuppressedNow,
        }
    ]]
    local loader = loadstring or load
    local fn, err = loader(body .. tail, "suppress-body", "t", e)
    check("抑制段 + 比较框清理原文可加载（无语法/引用错）", fn ~= nil, tostring(err))
    if fn then
        local okRun, api = pcall(fn)
        check("抑制段原文可执行（不抛 attempt to call global 'ClearComparisons'）", okRun, tostring(api))
        if okRun and type(api) == "table" then
            e.showMode = "never"
            local ok = pcall(api.ApplySuppression, tip, "tick")
            check("★ park 真跑通：SetParent 到隐藏 host 且没被后置 local 打断",
                ok and e.tipParked == true and tip._parent == host,
                "parked=" .. tostring(e.tipParked) .. " parent=" .. tostring(tip._parent and tip._parent._name))
            e.showMode = "always"
            local ok2 = pcall(api.ApplySuppression, tip, "tick")
            check("★ unpark 真跑通：还原原父框", ok2 and e.tipParked == false,
                "parked=" .. tostring(e.tipParked))
        end
    end
end

print(failed == 0 and "ALL PASS" or (failed .. " FAILED"))
os.exit(failed == 0 and 0 or 1)

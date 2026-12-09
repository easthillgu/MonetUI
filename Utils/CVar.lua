-- Utils/CVar.lua
-- CVar 读写的唯一实现。以前有两份：Init.lua 那份带 locked/secure/readonly 检查 + 写后复验，
-- Core.lua 那份只 pcall —— 同名同义两套行为，改一处另一处不会跟着变（2026-12-07 收口）。
--
-- 为什么放在 Utils 而不是 Core：Init.lua 比 Core.lua 先加载，而它在加载期之后的 Prepare 里就要写
-- CVar；Utils 晚于 Init 加载但早于 Core，两边都能用到同一份。
--
-- 机密值口径（AGENTS「秘密值」一节）：写入前先把值过成字符串，读不了的值一律不写、不比较。
-- 全部是**点方法**（`ns.CVar.Write(...)`），不是冒号方法 —— 测试与调用点都按普通函数传参。

local ADDON_NAME, ns = ...

local CVar = {}
ns.CVar = CVar

--- 这个值此刻能不能读/参与运算：机密值、以及客户端说"当前上下文读不了"的值都算不能。
function CVar.CanRead(value)
    local S = ns.Secrets
    return not (S and S.IsSecret and S.IsSecret(value))
        and not (S and S.CanRead and not S.CanRead(value))
end

--- 归一成可以交给 SetCVar 的字符串；读不了或不是标量就返回 nil。
function CVar.Text(value)
    if not CVar.CanRead(value) then return nil end
    if type(value) == "string" or type(value) == "number" then return tostring(value) end
    return nil
end

--- 两个 CVar 值是否等价：能当数字比就按数字比（"0.5333" 与 "0.53330" 不算不同）。
function CVar.Same(a, b)
    a, b = CVar.Text(a), CVar.Text(b)
    if not a or not b then return false end
    local na, nb = tonumber(a), tonumber(b)
    if na and nb then return na == nb end
    return a == b
end

--- 读 CVar，返回 value, true；读不到返回 nil, false。
function CVar.Read(name)
    if not (ns.Compat and ns.Compat.ReadCVar) then return nil, false end
    return ns.Compat:ReadCVar(name)
end

--- C_CVar.GetCVarInfo 的字段投影；没有这个 API 返回 nil（老客户端）。
--- `character` = isStoredServerCharacter（按角色存档）。它只在 `secure` 一起为真时有意义：
--- 2026-12-09 · 71346 实测 `nameplateMaxDistance` 写给进去一次之后就再也写不动了
--- （`SetCVar` 返回 nil、`ConsoleExec` 回 false，直到会话结束），而同类但账号级的
--- `uiScale` 连写多次都正常 ⇒ 面板只对"受限但账号级"的条目放行。
function CVar.Info(name)
    local api = _G.C_CVar
    if not api or type(api.GetCVarInfo) ~= "function" then return nil end
    local ok, value, default, _, character, locked, secure, readonly = pcall(api.GetCVarInfo, name)
    if not ok then return nil end
    return { value = value, default = default, character = character,
             locked = locked, secure = secure, readonly = readonly }
end

--- 优先按 CVar 接口读；读不到再退回 GetCVarInfo 里的值。返回 value, true / nil, false。
function CVar.Current(name)
    local value, ok = CVar.Read(name)
    if ok then return value, true end
    local info = CVar.Info(name)
    if info and CVar.CanRead(info.value) and type(info.value) ~= "nil" then return info.value, true end
    return nil, false
end

--- 这个 CVar 在当前客户端认不认（值或默认值有一个不是 nil 就算存在）。
function CVar.Exists(name)
    local info = CVar.Info(name)
    return info ~= nil and (type(info.value) ~= "nil" or type(info.default) ~= "nil")
end

-- ---------------------------------------------------------------- 托管归属（"改了不保存"的真凶）
-- 有些 CVar 不是玩家一个人在写：MonetUI 自己的模块在**登录时按模块设置再写一遍**
-- （控制台优化的开关、姓名板的显示单位、主题的自动缩放）。玩家在 CVar 页手写这类条目，
-- 本会话一切正常，下一次登录就被模块写回它自己的值 —— 玩家看到的是「改了不保存，reload 自动归位」。
-- 2026-12-09 · 1.60.1 / 71346 实测：写 `cameraDistanceMaxZoomFactor=2` / `ffxDeath=1`，
-- 当场读回正常；跑一次 `ns.Tweaks:Apply()`（登录时同一段代码）立刻变回 4 / 0。
--
-- 所以模块在这里登记"我托管了谁 + 我写的目标值是什么 + 我怎么让"，并且提供 `adopt(value)`：
-- 面板写成功后调它，模块把**自己的设置**改成同一个值（下次登录再写，写的就是玩家要的值）。
-- 只登记不给 adopt 也允许（值改不了的那种：客户端 isSecure 的 uiScale 只能靠界面提示）。
local owners = {}

--- @param name string CVar 名
--- @param spec table { owner = 模块名（给人看，如 "控制台优化"）, note = 具体哪一项,
---                     active = function() 是否正在托管, adopt = function(value) 让模块设置跟随 }
function CVar.RegisterOwner(name, spec)
    if type(name) ~= "string" or type(spec) ~= "table" then return end
    owners[name] = spec
end

--- 这个 CVar 有没有模块托管（没有返回 nil）。
function CVar.Owner(name)
    return owners[name]
end

--- 写 CVar。返回 true 或 false, 原因字符串。
--- @param opts table|nil
---   `verify = false` 时跳过写后复验。
---   `allowSecure = true` 时不把 `isSecure` 当门（只有面板这么用，见下面的实测口径）。
---   **缩放这类会被客户端量化的值必须传 verify=false**：uiScale 写 0.5333 后读回来的字符串未必逐字相等，
---   复验会稳定误报「写入未生效」，把一次成功的写入报成失败（Core 的 ApplyAutoScale 就是这个情况）。
---   枚举/开关类（旧的战斗文字 CVar、autoLootRange）保持默认复验。
function CVar.Write(name, value, opts)
    value = CVar.Text(value)
    if not value then return false, "原值不可读" end

    local info = CVar.Info(name)
    local S = ns.Secrets
    -- `isLockedFromUser` / `isReadOnly` 是客户端明确不给写，写了也不生效 → 直接说清楚。
    --
    -- **`isSecure` 不当门**（2026-12-09 · 1.60.1 / 71346 实机直测，推翻了 8.26.6 第 2 条）：
    -- 这台客户端对 `uiScale` / `useUiScale` / `nameplateMaxDistance` 都答 `isSecure = true`，
    -- 但 `pcall(C_CVar.SetCVar, ...)` 照样写得进去（`uiScale` 0.5333→0.711111、
    -- `nameplateMaxDistance` 41→60，回读即时变化、pcall 不抛）。旧结论是**被我们这道门自己
    -- 挡出来的**：当年只看到"写调用返回被拒"，没直测过 SetCVar 本身。
    -- 后果就是玩家在 CVar 页改「界面缩放」「姓名板最大距离」永远失败（消息还只落工坊日志，
    -- 玩家看到的只是"写了不保存、reload 照旧"）。
    -- 现在只有显式 `opts.allowSecure`（面板：玩家自己按的按钮、当场回读给他看）才放行；
    -- 模块登录期自动写保持保守，不因为这条放宽而偷偷改玩家的值。
    if info then
        local secureBlocked = (not (opts and opts.allowSecure)) and S.Bool(info.secure, false)
        if S.Bool(info.locked, false) or S.Bool(info.readonly, false) or secureBlocked then
            return false, "客户端禁止写入"
        end
    end

    local api = _G.C_CVar
    local setter = (api and api.SetCVar) or _G.SetCVar
    if type(setter) ~= "function" then return false, "SetCVar 不可用" end
    local ok = pcall(setter, name, value)
    if not ok then return false, "写入被拒" end

    if opts and opts.verify == false then return true end

    local after, known = CVar.Read(name)
    if not known or not CVar.CanRead(after) then return false, "复验值不可读" end
    if not CVar.Same(after, value) then return false, "写入未生效" end
    return true
end
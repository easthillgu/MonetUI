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
function CVar.Info(name)
    local api = _G.C_CVar
    if not api or type(api.GetCVarInfo) ~= "function" then return nil end
    local ok, value, default, _, _, locked, secure, readonly = pcall(api.GetCVarInfo, name)
    if not ok then return nil end
    return { value = value, default = default, locked = locked, secure = secure, readonly = readonly }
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

--- 写 CVar。返回 true 或 false, 原因字符串。
--- @param opts table|nil  `verify = false` 时跳过写后复验。
---   **缩放这类会被客户端量化的值必须传 verify=false**：uiScale 写 0.5333 后读回来的字符串未必逐字相等，
---   复验会稳定误报「写入未生效」，把一次成功的写入报成失败（Core 的 ApplyAutoScale 就是这个情况）。
---   枚举/开关类（旧的战斗文字 CVar、autoLootRange）保持默认复验。
function CVar.Write(name, value, opts)
    value = CVar.Text(value)
    if not value then return false, "原值不可读" end

    local info = CVar.Info(name)
    local S = ns.Secrets
    if info and S and (S.Bool(info.locked, false) or S.Bool(info.secure, false) or S.Bool(info.readonly, false)) then
        return false, "客户端禁止写入"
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
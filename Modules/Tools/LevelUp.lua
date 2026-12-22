-- Modules/Tools/LevelUp.lua
-- 升级提示：PLAYER_LEVEL_UP 一次带齐等级与各项增量（生命 / 法力 / 力量敏捷耐力智力精神 / 新天赋点），
-- 直接组装成一行交给 ns.Toast:Notify。纯事件驱动，平时零开销；通知模块关着就退回聊天框一行。
-- 不读任何"查询式"门（CanMeasureHealth 那类），数值一律先过 Secrets.Number 再格式化。

local ADDON_NAME, ns = ...
local Secrets = ns.Secrets

local M = { name = "LevelUp" }
ns.LevelUp = M

local ICON = "monet_info"

local enabled   -- 模块开关（Initialize 只在启用时跑，但事件订阅不随停用注销，回调自己守门）

--- 一个增量拼成 "+N 力量"；取不到（机密 / nil / 0）就返回 nil。
local function Delta(value, label)
    local n = Secrets.Number(value, nil)
    if not n or n == 0 then return nil end
    return string.format("+%d %s", n, label)
end

local function Compose(level, health, power, talents, _, str, agi, sta, int, spi)
    local parts = {}
    local function add(text)
        if text then parts[#parts + 1] = text end
    end

    add(Delta(health, "生命"))
    add(Delta(power, "法力"))
    add(Delta(str, "力量"))
    add(Delta(agi, "敏捷"))
    add(Delta(sta, "耐力"))
    add(Delta(int, "智力"))
    add(Delta(spi, "精神"))
    add(Delta(talents, "天赋"))

    local detail = table.concat(parts, "  ·  ")
    local head = "升到 " .. tostring(Secrets.Number(level, "?") or "?") .. " 级"
    return head, detail ~= "" and detail or nil
end

local function OnLevelUp(_, level, health, power, talents, numPvp, str, agi, sta, int, spi)
    if not enabled then return end
    local ok, head, detail = pcall(Compose, level, health, power, talents, numPvp, str, agi, sta, int, spi)
    if not ok then return end

    local Toast = ns.Toast
    if Toast and type(Toast.Notify) == "function" and Toast.active then
        Toast:Notify(head, detail, { icon = ICON, kind = "levelup", hold = 6 })
    else
        ns:Print(head .. (detail and ("  " .. detail) or ""))
    end
end

function M:Apply() end

function M:Initialize()
    enabled = true
    ns.EventBus:Register("PLAYER_LEVEL_UP", OnLevelUp)
end

function M:SetEnabled(value)
    enabled = value and true or false
end

ns:Register("LevelUp", M)

-- Utils/ModuleDefs.lua
-- 模块清单的**唯一来源**：默认开关、配置面板分组、中文名都在这里写一次。
--
-- 为什么放在 Utils 而不是 Config：Utils.xml 在 Core.lua 之前加载，而 Core 在加载期就要
-- 用这张表投影出 DEFAULTS.modules；Config 在 Core 之后，来不及喂它。这里只放纯数据，
-- 加载期不碰任何 ns:Xxx() 接口（那些方法要到 Core 才存在）。
--
-- 字段：
--   key     必须和 Modules/** 里 `ns:Register("Key", M)` 的名字逐字相同。
--   default 显式写 true/false —— 不再靠 IsModuleEnabled 的 "nil ≠ false 当开" 隐式默认，
--           否则玩家关一次落盘 false、重开又写出 true（true ≠ 默认 nil，StripDefaults 清不掉）。
--   group / label 两者齐全 = 进配置面板的模块管理页（顺序 = 本表顺序）。
--   没有 group/label 的两种：ownToggle = 面板上有自己的专属开关（BossFrames/GroupFrames），
--   dev = 仅开发版（release 的 strip-dev 会把注册文件摘掉，玩家没有也不需要开关）。
local ADDON_NAME, ns = ...

local defs = {
    -- 外观与交互
    { key = "Chat",         label = "聊天条",     default = true, group = "外观与交互" },
    { key = "Skins",        label = "界面美化",   default = true, group = "外观与交互" },
    { key = "Tooltip",      label = "鼠标提示",   default = true, group = "外观与交互" },
    { key = "Cursor",       label = "光标效果",   default = true, group = "外观与交互" },
    -- 战斗与动作
    { key = "UnitFrames",   label = "单位框架",   default = true, group = "战斗与动作" },
    { key = "ActionBars",   label = "动作条",     default = true, group = "战斗与动作" },
    { key = "Nameplates",   label = "姓名板",     default = true, group = "战斗与动作" },
    { key = "Cooldown",     label = "冷却计时",   default = true, group = "战斗与动作" },
    { key = "BuffFrame",    label = "增益光环",   default = true, group = "战斗与动作" },
    -- 地图与信息
    { key = "Minimap",      label = "小地图",     default = true, group = "地图与信息" },
    { key = "InfoBar",      label = "信息栏",     default = true, group = "地图与信息" },
    { key = "Bags",         label = "分类背包",   default = true, group = "地图与信息" },
    { key = "QuestTracker", label = "任务追踪",   default = true, group = "地图与信息" },
    -- 提醒与系统
    { key = "Toast",        label = "通知横幅",   default = true, group = "提醒与系统" },
    { key = "Durability",   label = "耐久警告",   default = true, group = "提醒与系统" },
    { key = "Tweaks",       label = "控制台优化", default = true, group = "提醒与系统" },
    { key = "WhatsNew",     label = "更新提示",   default = true, group = "提醒与系统" },
    { key = "KeyFeeder",    label = "按键反馈",   default = true, group = "提醒与系统" },
    -- 面板上有自己的设置键（不走通用的 ns:SetModuleEnabled 开关）
    { key = "GroupFrames",  default = true },
    { key = "BossFrames",   default = true },
    -- 仅开发版：strip-dev 摘掉注册文件，玩家侧不存在
    { key = "DevTools",     default = true, dev = true },
    { key = "Report",       default = true, dev = true },
    { key = "DevProbe",     default = true, dev = true },
}

local byKey = {}
for _, def in ipairs(defs) do byKey[def.key] = def end

ns.MODULES = defs
ns.MODULE_BY_KEY = byKey

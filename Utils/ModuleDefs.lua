-- Utils/ModuleDefs.lua
-- 模块清单的唯一来源：默认开关、配置面板分组、中文名都只在这里写一次。
-- 为什么在 Utils：Utils.xml 先于 Core.lua 加载，Core 加载期就要用这张表投影 DEFAULTS.modules；这里只放纯数据，不碰 ns:Xxx()（那些要到 Core 才有）。
-- 字段：key 必须与 ns:Register("Key", M) 逐字相同；default 必须显式 true/false（靠 nil 当开会把玩家关掉的又写成 true，StripDefaults 清不掉）；group+label 齐全才进面板（顺序 = 本表顺序）；ownToggle = 有专属开关；dev = 仅开发版（release 的 strip-dev 摘掉注册文件）。
local ADDON_NAME, ns = ...

local defs = {
    -- 外观与交互
    { key = "Chat",         label = "聊天条",     default = true, group = "外观与交互" },
    { key = "Skins",        label = "界面美化",   default = true, group = "外观与交互" },
    { key = "Tooltip",      label = "鼠标提示",   default = true, group = "外观与交互" },
    { key = "Cursor",       label = "光标效果",   default = true, group = "外观与交互" },
    { key = "Motion",       label = "动效",       default = true, group = "外观与交互" },
    -- 战斗与动作
    { key = "UnitFrames",   label = "单位框架",   default = true, group = "战斗与动作" },
    { key = "ActionBars",   label = "动作条",     default = true, group = "战斗与动作" },
    { key = "Nameplates",   label = "姓名板",     default = true, group = "战斗与动作" },
    { key = "Cooldown",     label = "冷却计时",   default = true, group = "战斗与动作" },
    { key = "BuffFrame",    label = "增益光环",   default = true, group = "战斗与动作" },
    -- 地图与信息
    { key = "Minimap",      label = "小地图",     default = true, group = "地图与信息" },
    { key = "MinimapDrawer", label = "插件图标抽屉", default = true, group = "地图与信息" },
    { key = "InfoBar",      label = "信息栏",     default = true, group = "地图与信息" },
    { key = "Bags",         label = "分类背包",   default = true, group = "地图与信息" },
    { key = "QuestTracker", label = "任务追踪",   default = true, group = "地图与信息" },
    { key = "Map",          label = "世界地图增强", default = true, group = "地图与信息" },
    -- 提醒与系统
    { key = "Toast",        label = "通知横幅",   default = true, group = "提醒与系统" },
    { key = "Durability",   label = "耐久警告",   default = true, group = "提醒与系统" },
    { key = "Tweaks",       label = "控制台优化", default = true, group = "提醒与系统" },
    { key = "WhatsNew",     label = "更新提示",   default = true, group = "提醒与系统" },
    { key = "KeyFeeder",    label = "按键反馈",   default = true, group = "提醒与系统" },
    { key = "Merchant",     label = "商人助手",   default = true, group = "提醒与系统" },
    { key = "Uprank",       label = "自动升阶",   default = true, group = "提醒与系统" },
    { key = "DialogKeys",   label = "任务键盘",   default = true, group = "提醒与系统" },
    { key = "Shifter",      label = "Shift 挪面板", default = true, group = "提醒与系统" },
    { key = "LevelUp",      label = "升级提示",   default = true, group = "提醒与系统" },
    { key = "RaidIcons",    label = "团队技能图标", default = true, group = "提醒与系统" },
    { key = "KnownItems",   label = "商人已有标记", default = true, group = "提醒与系统" },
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

-- tools/harness/slash-command-probe.lua —— 斜杠命令表的离线行为探针。
-- 从 Core.lua 抽出命令表 + PrintHelp 原文在桩环境里跑，断言 /mui help 输出与迁移前逐字一致。
local root = arg and arg[1] or "."

local function read(path)
    local f = assert(io.open(path, "r"), "missing " .. path)
    local s = f:read("*a"); f:close(); return s
end

local core = read(root .. "/Core.lua"):gsub("\r\n", "\n")
local from = assert(core:find("local COMMANDS = {}", 1, true), "COMMANDS marker missing")
local to = assert(core:find("local function HandleSlash", from, true), "HandleSlash marker missing")
local chunkSrc = core:sub(from, to - 1)
    .. "\nreturn { PrintHelp = PrintHelp, COMMANDS = COMMANDS, ORDER = COMMAND_ORDER }\n"

local printed = {}
local fakeNs = { Print = function(_, line) printed[#printed + 1] = line end }
local env = setmetatable({ ns = fakeNs }, { __index = _G })
local run, runErr
if type(setfenv) == "function" then
    run, runErr = loadstring(chunkSrc, "Core.lua[slash]")
    if run then setfenv(run, env) end
else
    run, runErr = load(chunkSrc, "Core.lua[slash]", "t", env)
end
assert(run, runErr)
local M = assert(run())
M.PrintHelp()

-- P3.6 之前的 16 行原文（接收命令本体字符串，不含 ns:Print 包装）
-- 2026-12-28：按当前 RegisterCommand / RegisterHelp 注册序同步（24 行，含 undo / share 直达 / blizzard align / 小队框诊断）。
local EXPECT = {
    "命令：",
    "  |cffffd100/mui|r            打开配置面板（/mui config share 直达导出·导入）",
    "  |cffffd100/mui find|r       跨页查找设置项（可带关键字）",
    "  |cffffd100/mui status|r     显示模块与主题状态",
    "  |cffffd100/mui unlock / lock|r  临时解锁 / 锁定框架位置（默认锁着，防止左键误拖；摆完记得锁回去）",
    "  |cffffd100/mui undo [框名]|r  撤销上一次拖动（不带名字 = 退回所有还有快照的框）",
    "  |cffffd100/mui init status|r  启动前置设置：基线 / 聊天框与动作条底边 / 布局状态",
    "  |cffffd100/mui init run|r     强制重跑一次聊天框对齐（会另存编辑模式布局）",
    "  |cffffd100/mui blizzard align|r  把冷却管理器四个视图按玩家框位置摆一次（不常驻锚定）",
    "  |cffffd100/mui blizzard align meter|r  同上，另外把伤害统计框也摆一次",
    "  |cffffd100/mui blizzard align all|r    四个冷却视图 + 伤害统计一起摆",
    "  |cffffd100/mui theme|r      重算当前区域配色并重涂（mapID 查表，不采像素）",
    "  |cffffd100/mui enable|r     启用本体",
    "  |cffffd100/mui disable|r    禁用本体（需 /reload）",
    "  |cffffd100/mui <模块> on|off|r  单独开关模块",
    "  |cffffd100/mui infobar currency|r 货币自定义监控：list 看 ID / add|del <ID> / mode / max / zero / panel（右键货币格也能勾）",
    "  |cffffd100/mui bags sort|r 整理背包（与「剩余空间」标题行的「整理」钮同一入口）",
    "  |cffffd100/mui bags currency on|off|icons on|off|r 「剩余空间」标题行货币显示",
    "  |cffffd100/mui groupframes minimap|r 只把团队框贴回小地图左侧（间隔 14、垂直居中；小队保持原位）",
    "  |cffffd100/mui groupframes defaults|r 恢复默认位置：小队回屏幕原位，团队贴小地图",
    "  |cffffd100/mui groupframes auras|r 团队框的光环 / 确认 / 标记现在显示成什么样（逐人列出）",
    "  |cffffd100/mui groupframes mouse|r 鼠标错乱现场：被藏的暴雪框吃不吃鼠标 + 提示框锚点/owner 账本",
    "  |cffffd100/mui whatsnew|r  重看本版要点；/mui tweaks 看控制台优化",
    "  |cffffd100/mui reset|r      恢复默认设置（需 /reload）",
}

local bad = 0
local function ok(cond, label)
    if not cond then bad = bad + 1 end
    print((cond and "[OK]   " or "[FAIL] ") .. label)
end

ok(#printed == #EXPECT, "帮助行数 " .. #printed .. "（期望 " .. #EXPECT .. "）")
for i = 1, math.max(#printed, #EXPECT) do
    ok(printed[i] == EXPECT[i], "第 " .. i .. " 行逐字一致"
        .. (printed[i] == EXPECT[i] and "" or (" -> " .. tostring(printed[i]))))
end

for _, name in ipairs({ "", "config", "options", "find", "search", "status", "unlock", "lock", "init",
                        "theme", "enable", "disable", "reset", "help" }) do
    ok(type(M.COMMANDS[name]) == "table", "命令 " .. (name == "" and "(空)" or name) .. " 已注册")
end
ok(M.COMMANDS.unlock ~= M.COMMANDS.lock, "unlock / lock 共用刷新逻辑但各自入口独立")
ok(M.COMMANDS[""] == M.COMMANDS.config and M.COMMANDS.config == M.COMMANDS.options,
   "空输入 / config / options 同一入口")

print(bad == 0 and "slash-command-probe: 全部通过" or ("slash-command-probe: " .. bad .. " 项未通过"))
os.exit(bad == 0 and 0 or 1)

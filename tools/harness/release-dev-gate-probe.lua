-- release-dev-gate-probe.lua
-- 发布版 dev 门闸 / 启动提示 / 物理剥离链路的静态一致性回归桩。
--   lua tools/harness/release-dev-gate-probe.lua
--
-- 判据（11-10 作者指示，11-15 收紧）：dev 功能与开发期提示只在本地和仓库保留，发布包里
-- 不注册诊断命令、不打印自检提示、不含 DevTools / Report / DevCommands.lua，
-- 连 Core.lua 里的 dev 命令实现与帮助文案都不在包里（只留一份发布版拦截表）。

local function read(path)
    local f = assert(io.open(path, "rb"), "missing file: " .. path)
    local s = f:read("*a")
    f:close()
    return s
end

local passed, failed = 0, 0
local function check(name, ok, extra)
    if ok then
        passed = passed + 1
        print("PASS " .. name)
    else
        failed = failed + 1
        print("FAIL " .. name .. (extra and ("  [" .. tostring(extra) .. "]") or ""))
    end
end
local function has(s, needle) return s:find(needle, 1, true) ~= nil end
local function run(cmd)
    local h = assert(io.popen(cmd .. " 2>&1"))
    local out = h:read("*a") or ""
    local ok = h:close()
    return ok, out
end

local toc = read("MonetUI.toc")
local core = read("Core.lua")
local devcli = read("Modules/Tools/DevCommands.lua")
local config = dofile("tools/harness/config-sources.lua")()
local init = read("Init.lua")
local xml = read("Modules/Tools/Tools.xml")
local pkg = read(".pkgmeta")
local wf = read(".github/workflows/release.yml")
local strip = read("tools/strip-dev.js")
local deploy = read("tools/deploy-retail.ps1")
local sync = read("tools/sync-check.js")
local blocks = read("Modules/InfoBar/Blocks.lua")

-- ---------------------------------------------------------------------------
-- 1. dev 标记与运行期开关
-- ---------------------------------------------------------------------------
check("TOC 带 X-Dev-Build: dev（本地/仓库）", has(toc, "## X-Dev-Build: dev"))
check("TOC 不同时带 release 标记", not has(toc, "## X-Dev-Build: release"))
check("Core 从 TOC 元数据读 dev 标记",
    has(core, 'GetAddOnMetadata, ADDON_NAME, "X-Dev-Build"'))
check("取不到标记时默认关闭（fail-closed）",
    core:find("ns%.dev%s*=%s*%(ok and flag == \"dev\"%) and true or false") ~= nil)
check("DevPrint 只在 dev 版打印",
    has(core, "function ns:DevPrint(message)")
    and has(core, "if self.dev then self:Print(message) end"))
check("启动不再打印版本横幅", not has(core, 'ns:Print(string.format("v%s%s 已加载。'))
check("开发版显示 [DEV] 标识（横幅 / status / 配置副标题）",
    has(core, 'ns.dev and " |cffffa940[DEV]|r" or ""')
    and has(config, 'ns.dev and " |cffffa940[DEV]|r" or ""'))
check("发布版不显示 [DEV]（ns.dev=false 时字符串为空）",
    core:find('ns%.dev and " |cffffa940%[DEV%]|r" or ""') ~= nil)

-- ---------------------------------------------------------------------------
-- 2. 发布版拦截表 + 帮助文本分叉
-- ---------------------------------------------------------------------------
local devTable = core:match("local DEV_COMMANDS = {.-}") or ""
-- 表里每项是内嵌的 { ... }，非贪婪 `.-}` 会停在第一个内嵌表上；改按独立的收尾 `}` 行切。
local devSubTable = core:match("local DEV_SUBCOMMANDS = {(.-)\n}") or ""
check("发布版拦截表 DEV_COMMANDS 列齐顶层诊断命令",
    devTable ~= ""
    and has(devTable, "scale = true, blocks = true, restrict = true, colors = true, lost = true,")
    and has(devTable, "compat = true, perf = true, report = true, devtools = true,"))
for _, keep in ipairs({ "status", "theme", "reset", "enable", "disable", "init" }) do
    check("玩家向顶层命令 " .. keep .. " 不在 DEV_COMMANDS 里",
        not devTable:find(keep .. "%s*=%s*true"))
end
check("DEV_SUBCOMMANDS 按模块精确匹配",
    devSubTable ~= ""
    and devSubTable:find("skins%s*=") ~= nil
    and has(devSubTable, "groupframes = { status=true, auras=true, aura=true, ready=true, mouse=true }"))
check("不误伤 tweaks / bags 的玩家向子命令",
    not has(devSubTable, "tweaks") and not has(devSubTable, "bags"))
check("HandleSlash 开头有发布版拦截",
    core:find("local function HandleSlash.-if not ns%.dev then.-DEV_SUBCOMMANDS%[command%]") ~= nil)
local hookAt = core:find("if ns.DevCommands and ns.DevCommands:Handle(message) then return end", 1, true)
local guardAt2 = core:find("if not ns.dev then", 1, true)
check("HandleSlash 先问 dev 层、再走发布版拦截",
    hookAt ~= nil and guardAt2 ~= nil and hookAt < guardAt2)
check("PrintHelp 把诊断清单委托给 dev 层",
    has(core, "if ns.DevCommands then ns.DevCommands:PrintHelpTail() end"))
check("Core 里不再有 dev 帮助文案 / 提前 return",
    not has(core, "—— 开发版诊断") and not has(core, "if not ns.dev then return end"))
check("用法提示不再向发布版提 diagnose",
    has(core, 'if ns.dev and type(module.HandleCommand) == "function" then'))

-- ---------------------------------------------------------------------------
-- 2.5 dev 命令层：本地完整、发布包里连实现都没有（11-15 收紧）
-- ---------------------------------------------------------------------------
check("DevCommands.lua fail-closed（非 dev 直接 return）",
    has(devcli, 'if type(ns) ~= "table" or not ns.dev then return end'))
check("DevCommands.lua 注册 ns.DevCommands 并实现 Handle / PrintHelpTail",
    has(devcli, "ns.DevCommands = M")
    and has(devcli, "function M:Handle(message)")
    and has(devcli, "function M:PrintHelpTail()"))
check("dev 层分发表列齐 9 条实现命令",
    has(devcli, "local DISPATCH = {")
    and has(devcli, "scale = true, blocks = true, restrict = true, colors = true, lost = true,")
    and has(devcli, "compat = true, perf = true, chat = true, watch = true,"))
check("dev 帮助文案只在 dev 层", has(devcli, "—— 开发版诊断（发布版不提供）——"))
check("Core 不再含任何 dev 命令实现函数",
    not has(core, "local function PrintScale")
    and not has(core, "local function PrintBlockLedger")
    and not has(core, "local function PrintRestrictions")
    and not has(core, "local function BuildColorReport")
    and not has(core, "local function SaveColorReport")
    and not has(core, "local function PrintColorLadder"))
check("Core 不再含 dev 命令分支（scale/colors/perf/dev）",
    not has(core, 'elseif command == "scale" then')
    and not has(core, 'elseif command == "colors" then')
    and not has(core, 'elseif command == "perf" then')
    and not has(core, 'elseif command == "dev" or command == "dig" then'))
check("dev 实现确实搬进了 dev 层",
    has(devcli, "local function PrintScale")
    and has(devcli, "local function PrintColorLadder")
    and has(devcli, "local function PrintRestrictions"))
check("玩家向命令分支仍完整（status/theme/reset/unlock/help）",
    has(core, 'RegisterCommand({ "status" }')
    and has(core, 'RegisterCommand({ "theme" }')
    and has(core, 'RegisterCommand({ "reset" }')
    and has(core, 'RegisterCommand({ "help" }')
    and has(core, 'RegisterCommand({ "unlock" }')
    and has(core, 'RegisterCommand({ "lock" }'))

-- ---------------------------------------------------------------------------
-- 3. 启动日志 / 开发统计已清理（保留报错提示与玩家主动命令输出）
-- ---------------------------------------------------------------------------
local prompts = {
    { "Tweaks: CVar 空转", read("Modules/Tools/Tweaks.lua"), 'ns:DevPrint(("|cffffa940控制台优化空转' },
    { "Skin:WarnOnce 静默但账本仍记", read("Utils/Skin.lua"),
      "rememberWarn(topic, message)" },
    { "WhatsNew: 发布版不提 /mui report", read("Modules/Tools/WhatsNew.lua"),
      'ns.dev and "；出问题先跑' },
}
for _, p in ipairs(prompts) do check(p[1], has(p[2], p[3])) end
check("Skin:WarnOnce 走 DevPrint", has(read("Utils/Skin.lua"), "ns:DevPrint(message)"))
check("Init 的主动 Status 仍是 Print", has(init, 'ns:Print(string.format("|cffffd100启动设置|r'))
for _, gone in ipairs({
    { "Core: 模块加载统计", core, "已加载 %d/%d 个模块" },
    { "Core: UI 缩放日志", core, "UI 缩放：%s 高度不在固定表里" },
    { "Core: UI 缩放日志（当前值）", core, "UI 缩放：这个客户端不接受固定值" },
    { "Core: 客户端身份启动日志", core, 'ns:DevPrint("客户端：' },
    { "Core: 登录版本横幅", core, "已加载。MonetColor:" },
    { "ActionBars: 动作条就绪", read("Modules/ActionBars/ActionBars.lua"), "自绘动作条已就绪" },
    { "Skins: 美化窗口数", read("Modules/Skins/Skins.lua"), "界面美化已启用" },
    { "Nameplates: isSecure 启动提示", read("Modules/Nameplates/Nameplates.lua"), "姓名板有 %d 项设置客户端不让插件改" },
    { "Tweaks: 残留值启动提示", read("Modules/Tools/Tweaks.lua"), "控制台优化：%d 条开关是关的" },
    { "Tweaks: 默认画面对齐启动提示", read("Modules/Tools/Tweaks.lua"), "默认画面对齐|r：写入" },
    { "Init: 自动对齐提示", init, "启动设置：聊天框底边已与动作条对齐" },
}) do
    check(gone[1] .. " 已移除", not has(gone[2], gone[3]))
end

-- ---------------------------------------------------------------------------
-- 4. 发布链路：XML 标记 / .pkgmeta / workflow / 本地部署
-- ---------------------------------------------------------------------------
local devLines = 0
for line in (xml .. "\n"):gmatch("([^\n]*)\n") do
    if has(line, "<Script") and has(line, "<!-- DEV-ONLY -->") then devLines = devLines + 1 end
end
check("Tools.xml 恰好三行 DEV-ONLY Script", devLines == 3, "count=" .. devLines)
check("DEV-ONLY 标记只挂在三份 dev 文件上",
    has(xml, '<Script file="DevTools.lua"/><!-- DEV-ONLY -->')
    and has(xml, '<Script file="Report.lua"/><!-- DEV-ONLY -->')
    and has(xml, '<Script file="DevCommands.lua"/><!-- DEV-ONLY -->'))
-- XML 注释里不能再嵌 <!--：否则客户端解析直接失败。
local commentBody = xml:match("<!%-%-%s*\n%s*加载顺序：(.-)%-%->") or ""
check("Tools.xml 大注释块存在且没有嵌套 <!--",
    commentBody ~= "" and not has(commentBody, "<!--"), commentBody:sub(1, 80))
check(".pkgmeta 物理排除三份 dev 文件",
    has(pkg, "Modules/Tools/DevTools.lua") and has(pkg, "Modules/Tools/Report.lua")
    and has(pkg, "Modules/Tools/DevCommands.lua"))
check("strip-dev.js 的 DEV_FILES 含 DevCommands.lua",
    has(strip, "'DevCommands.lua'"))
check("tools/ 本身不进发布包", has(pkg, "  - tools"))
local guardAt = wf:find("Guard - TOC version must match the tag", 1, true)
local selfTestAt = wf:find("strip%-dev%.js %-%-self%-test", 1, false)
local stripAt = wf:find("node tools/strip%-dev%.js\r?\n", 1, false)
local packagerAt = wf:find("BigWigsMods/packager@v2", 1, true)
check("workflow 顺序：Guard → self-test → strip → packager",
    guardAt and selfTestAt and stripAt and packagerAt
    and guardAt < selfTestAt and selfTestAt < stripAt and stripAt < packagerAt)
local covAt = wf:find("node tools/skin%-coverage%-gate%.js", 1, false)
check("workflow 在 Guard 之后、strip 之前跑覆盖度自校验（覆盖度不足拒绝发布）",
    guardAt and covAt and stripAt and guardAt < covAt and covAt < stripAt)
check("strip 脚本有幂等防呆 / check / self-test",
    has(strip, "function verifyDevState") and has(strip, "function selfTest")
    and has(strip, "--check") and has(strip, "--self-test")
    and has(strip, "X-Dev-Build: release"))
check("本地部署仍递归复制 Modules（dev 文件留在本地）",
    has(deploy, "'Assets', 'Libs', 'Utils', 'Config', 'Modules'"))
check("deploy 脚本：本地 TOC 版号必须 >= 最新发布 tag（低于则拒绝部署）",
    has(deploy, "Get-TocValue") and has(deploy, "Compare-VersionParts")
    and has(deploy, "tag --list") and has(deploy, "lower than the latest release tag"))
check("deploy 脚本：本地部署强制 dev 标记（拒绝 release，部署副本钉死 dev）",
    has(deploy, "X-Dev-Build") and has(deploy, "expected 'dev'")
    and has(deploy, "'## X-Dev-Build: dev'"))
check("sync-check 仍覆盖 Modules 目录", has(sync, "const DIRS = ['Assets', 'Libs', 'Utils', 'Config', 'Modules']"))
check("耐久度格不注册点击（与 infobar-durability-probe 交叉验证）",
    not has(blocks, 'onClick  = BlockClick("character")'))

-- ---------------------------------------------------------------------------
-- 5. 实跑两个只读模式：命令可用、且不改写仓库文件
-- ---------------------------------------------------------------------------
local okCheck, outCheck = run("node tools/strip-dev.js --check")
check("strip-dev --check 通过", okCheck == true and has(outCheck, "CHECK OK"), outCheck:sub(1, 160))
local okSelf, outSelf = run("node tools/strip-dev.js --self-test")
check("strip-dev --self-test 通过（dev→release 变换全过）",
    okSelf == true and has(outSelf, "SELF TEST OK"), outSelf:sub(1, 160))
check("两个只读模式没把 TOC 改成 release",
    has(read("MonetUI.toc"), "## X-Dev-Build: dev"))

-- ---------------------------------------------------------------------------
-- 6. 自校验·覆盖度闸门：客户端版本 → 本地暴雪数据库（高则更新一次）→ 覆盖度必须 100%
--    实现：tools/skin-coverage-gate.js（读 Wow.exe PE FileVersion、比对 framexml-source/
--    version.txt、落后时 pull 一次、camelot 顶层窗口分档）+ tools/skin-coverage-ledger.js。
-- ---------------------------------------------------------------------------
local covGate = read("tools/skin-coverage-gate.js")
local covLedger = read("tools/skin-coverage-ledger.js")
check("覆盖度闸门：客户端版本读 PE FileVersion + 本地库 version.txt 比对",
    has(covGate, "readPeFileVersion") and has(covGate, "version.txt")
    and has(covGate, "cmpVersion"))
check("覆盖度闸门：客户端更高时只触发一次数据库更新（ff-only，最多一次）",
    has(covGate, "updateDbOnce") and has(covGate, "--ff-only")
    and has(covGate, "'--depth', '1'"))
check("覆盖度闸门：遗漏即失败（coverage-below-100 拒绝发布）",
    has(covGate, "coverage-below-100") and has(covGate, "COVERAGE OK 100%")
    and has(covGate, "COVERAGE FAIL"))
check("覆盖度闸门：豁免台账每条都要 category + 理由，非法条目直接拦截",
    has(covLedger, "CATEGORIES") and has(covLedger, "EXEMPT")
    and has(covGate, "invalidLedger"))
local okCov, outCov = run("node tools/skin-coverage-gate.js --offline")
check("覆盖度闸门离线实跑：覆盖度 100%（无遗漏）",
    okCov == true and has(outCov, "COVERAGE OK 100%"), outCov:sub(-200))
-- 6b. 字体美化覆盖（参考 Aurora 的 Blizzard_Fonts_Shared）：共享字体对象全进 FONT_OBJECTS（或 Glue 台账），
--     深墨字（QuestTitleFont / QuestFont / MailTextFontNormal 等）随统一字体改写为主题文字色并记回滚。
local skinsLua = read("Modules/Skins/Skins.lua")
check("字体覆盖：FONT_OBJECTS 补齐共享字体（左对齐 / 选项 / 状态条 / UserScaled 族）",
    has(skinsLua, '"GameFontNormalLeft"') and has(skinsLua, '"OptionsFontSmall"')
    and has(skinsLua, '"TextStatusBarText"') and has(skinsLua, '"UserScaledFontGameNormal"'))
check("字体覆盖：深墨字体改色走主题色 + 可回滚（Aurora 参照）",
    has(skinsLua, "DARK_INK_FONTS") and has(skinsLua, '"QuestTitleFont"')
    and has(skinsLua, '"MailTextFontNormal"') and has(skinsLua, "RecolorInkFont")
    and has(skinsLua, "Skin:Record(function()"))
check("字体覆盖闸门：解析 Blizzard_Fonts_Shared.toc（排 Glue）→ FONT_OBJECTS + FONT_EXEMPT，遗漏即 font-coverage-below-100",
    has(covGate, "collectSharedFonts") and has(covGate, "FONT_EXEMPT")
    and has(covGate, "font-coverage-below-100") and has(covGate, "[AllowLoad Glue]")
    and has(covLedger, "FONT_EXEMPT") and has(covLedger, "GlueFontNormal"))
check("字体覆盖闸门离线实跑：字体覆盖率 100%（无遗漏）",
    okCov == true and has(outCov, "字体覆盖率") and not has(outCov, "font-coverage-below-100"),
    outCov:sub(-200))

print(failed == 0 and "ALL PASS" or (failed .. " FAILED"))
os.exit(failed == 0 and 0 or 1)

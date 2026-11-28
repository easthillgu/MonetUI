-- tools/harness/bind-probe.lua —— Config/Widgets.lua 的离线行为探针。
-- 证明 Bind("section.key") 的读写与迁移前的内联闭包逐位一致：
--   getter: 存档有值读存档（含显式 false），没有才读 DEFAULTS；
--   setter: 写存档 + 调一次 apply，返回值不变；
--   坏路径: 不写存档、不报错，get 返回 nil。
local root = arg and arg[1] or "."

local db = { actionBars = {} }
local DEFAULTS = {
    numberFormat = "auto",
    theme = { borderKey = "edge" },
    mover = { locked = true },
    groupFrames = {
        hideBlizzard = true,
        party = { enabled = true, width = 110, healthText = "none" },
        raid  = { enabled = true, width = 48,  healthText = "none" },
    },
    actionBars = {
        ownBars = true, hideBlizzard = true, hideBagBar = true,
        buttonSize = 28, spacing = 2, barCount = 3,
        showHotkey = true, showCount = true, showMacro = true,
        petHover = true, stanceHover = true,
    },
}
local ns = {
    DEFAULTS = DEFAULTS,
    DB = function() return db end,
}
local env = setmetatable({ ns = ns }, { __index = _G })
local chunk = assert(loadfile(root .. "/Config/Widgets.lua", "t", env))
assert(chunk("MonetUI", ns) == nil)

local Bind = assert(ns.ConfigWidgets and ns.ConfigWidgets.Bind)
local bad = 0
local function ok(cond, label)
    if not cond then bad = bad + 1 end
    print((cond and "[OK]   " or "[FAIL] ") .. label)
end

-- 1) 11 条迁移路径：新装（存档无值）读数 == DEFAULTS 值
local paths = {
    "actionBars.ownBars", "actionBars.hideBlizzard", "actionBars.hideBagBar",
    "actionBars.buttonSize", "actionBars.spacing", "actionBars.barCount",
    "actionBars.showHotkey", "actionBars.showCount", "actionBars.showMacro",
    "actionBars.petHover", "actionBars.stanceHover",
}
for _, p in ipairs(paths) do
    local section, key = p:match("^(%w+)%.(%w+)$")
    local get = Bind(p)
    ok(get() == DEFAULTS[section][key], "新装 " .. p .. " 读 DEFAULTS=" .. tostring(DEFAULTS[section][key]))
end

-- 2) 显式 false 是玩家选择，不能被默认 true 顶掉（旧 `~= false` 写法的关键一档）
local getHover, setHover = Bind("actionBars.petHover")
db.actionBars.petHover = false
ok(getHover() == false, "petHover 显式 false 不被默认 true 顶回")

-- 3) setter 写存档 + apply 只调一次，且拿到同一个值
local applied, appliedValue = 0, nil
local getSize, setSize = Bind("actionBars.buttonSize", {
    apply = function(v) applied = applied + 1; appliedValue = v end,
})
setSize(36)
ok(db.actionBars.buttonSize == 36 and getSize() == 36, "setter 写存档并能读回")
ok(applied == 1 and appliedValue == 36, "apply 只调一次且收到新值")

-- 4) 数字 0（间距 0px）是合法值，不能被当成 nil 回退默认
local getGap, setGap = Bind("actionBars.spacing")
setGap(0)
ok(getGap() == 0, "spacing=0 是合法值，不回退默认 2")

-- 5) 顶层标量（numberFormat）：读默认、写 db[key]，不建分区表
local getFmt, setFmt = Bind("numberFormat")
ok(getFmt() == "auto", "顶层标量新装读 DEFAULTS")
setFmt("cn")
ok(db.numberFormat == "cn" and getFmt() == "cn", "顶层标量写 db[key] 并能读回")
ok(type(db.numberFormat) == "string", "顶层标量没有误包成表")

-- 6) get 覆盖（模块自有读取器）：仍校验路径，但读走覆盖函数
local getBorder, setBorder = Bind("theme.borderKey", {
    get = function() return "engine" end,
    apply = function() applied = applied + 1 end,
})
ok(getBorder() == "engine", "get 覆盖优先于 DB 读取")
setBorder("neutral")
ok(db.theme.borderKey == "neutral" and applied == 2, "get 覆盖不影响 set/apply")

-- 7) set 覆盖（模块自有写入器）：DB 不被直接写，apply 仍执行
local customSet = 0
local _, setLocked = Bind("mover.locked", {
    set = function() customSet = customSet + 1 end,
    apply = function() applied = applied + 1 end,
})
setLocked(false)
ok(customSet == 1 and applied == 3 and (db.mover == nil or db.mover.locked == nil), "set 覆盖时不直接写 DB，apply 照常")

-- 8) 三级路径：写进 db.section.sub.key，不是扁平键
local getParty, setParty = Bind("groupFrames.party.enabled")
ok(getParty() == true, "三级路径新装读 DEFAULTS")
setParty(false)
ok(db.groupFrames.party.enabled == false and getParty() == false, "三级路径写嵌套表并读回")
ok(db["groupFrames.party.enabled"] == nil, "三级路径没有生成扁平键")

-- 9) fallback：面板历史兜底与 DEFAULTS 不同时按 fallback 读，但仍校验路径
local getRaidWidth, setRaidWidth = Bind("groupFrames.raid.width", { fallback = 72 })
ok(getRaidWidth() == 72, "raid.width 读面板兜底 72 而非 DEFAULTS 48")
setRaidWidth(60)
ok(getRaidWidth() == 60, "raid.width 显式值盖过 fallback")

-- 10) 坏路径：get nil、set 不写存档
local badGet, badSet = Bind("actionBars.noSuchKey")
ok(badGet() == nil, "坏路径 get 返回 nil")
badSet(true)
ok(db.actionBars.noSuchKey == nil, "坏路径 set 不写存档")

print(bad == 0 and "bind-probe: 全部通过" or ("bind-probe: " .. bad .. " 项未通过"))
os.exit(bad == 0 and 0 or 1)

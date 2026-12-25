-- tools/harness/migrate-probe.lua —— 数据库迁移的离线行为探针。
-- 从 Core.lua 抽出 DEFAULTS / MergeDefaults / MIGRATIONS / ns:Migrate 原文在桩环境里跑，
-- 不照抄逻辑自己验自己。
local root = arg and arg[1] or "."

local function read(path)
    local f = assert(io.open(path, "r"), "missing " .. path)
    local s = f:read("*a"); f:close(); return s
end

local core = read(root .. "/Core.lua"):gsub("\r\n", "\n")
local from = assert(core:find("local DEFAULTS = {", 1, true), "DEFAULTS marker missing")
local to = assert(core:find("local function LoadDatabase()", from, true), "LoadDatabase marker missing")
local chunkSrc = core:sub(from, to - 1)
    .. "\nreturn { DEFAULTS = DEFAULTS, SCHEMA = SCHEMA, MIGRATIONS = MIGRATIONS, "
    .. "MergeDefaults = MergeDefaults, Migrate = ns.Migrate }\n"

local fakeNs = { MODULES = {}, Print = function() end }
local env = setmetatable({ ns = fakeNs }, { __index = _G })
local run, runErr
if type(setfenv) == "function" then
    run, runErr = loadstring(chunkSrc, "Core.lua[migrate]")
    if run then setfenv(run, env) end
else
    run, runErr = load(chunkSrc, "Core.lua[migrate]", "t", env)
end
assert(run, runErr)
local M = run()
-- ns:Migrate 是冒号方法：必须把 fakeNs 当 self 传，否则 self 会变成 db 而找不到 DB()。
local function Migrate(db, from, to) return fakeNs:Migrate(db, from, to) end

local bad = 0
local function ok(cond, label)
    if not cond then bad = bad + 1 end
    print((cond and "[OK]   " or "[FAIL] ") .. label)
end

-- 1) 全新库：MergeDefaults 填满当前默认，Migrate 直接写 schema，不跑任何旧步骤
local fresh = {}
M.MergeDefaults(fresh, M.DEFAULTS)
ok(fresh.schema == nil, "新库合并默认后还没有 schema")
ok(Migrate(fresh) == true, "新库迁移成功")
ok(fresh.schema == M.SCHEMA, "新库直接写当前 schema")
ok(fresh.combatText == nil or fresh.combatText.damage == nil, "新库没被 v6 写入旧键")
ok(fresh.minimap.shape == nil and fresh.nameplates.nameSize == 10, "新库保持当前默认值")

-- 2) 老库：老默认值要被推到新口径，玩家自己存过的位置 / 值不能被碰
local old = {
    schema = 1,
    unitFrames = {
        player = { health = 2, power = 2, fillColor = "highlight", lostColor = "black", x = 123 },
        pet    = { fillColor = "highlight", lostColor = "black" },
        targettarget = { fillColor = "class", lostColor = "danger" },
    },
    nameplates = { nameSize = 12 },
    minimap    = { shape = "mask" },
    combatText = { damage = true, combat = true, area = true },
    actionBars = { buttonSize = 32 },
    bags       = { iconSize = 34, gap = 4 },
}
M.MergeDefaults(old, M.DEFAULTS)
ok(Migrate(old) == true, "老库迁移成功")
ok(old.schema == M.SCHEMA, "老库 schema 推进到当前版本")
ok(old.unitFrames.player.health == 4 and old.unitFrames.player.power == 1, "v3 血条 / 能量条推到新尺寸")
ok(old.unitFrames.player.x == 123, "玩家拖过的位置不动")
ok(old.unitFrames.pet.fillColor == "inverse" and old.unitFrames.pet.lostColor == "weave", "v9 旧配色推到新样式")
ok(old.nameplates.nameSize == 10, "v8 名字 12 → 10")
ok(old.minimap.shape == nil, "v5 shape 键删除")
ok(old.combatText.damage == false and old.combatText.combat == nil and old.combatText.area == nil,
   "v6 / v7 战斗文字旧键清理")
ok(old.actionBars.buttonSize == 34 and old.bags.iconSize == 44 and old.bags.gap == 3,
   "v11 动作条按钮 / 背包格推到 Andromeda 尺寸")

-- 3) 单步失败：不写 schema，下次登录从原版本重试
local failing = { schema = 1 }
local savedStep = M.MIGRATIONS[2]
M.MIGRATIONS[2] = function() error("step failed") end
local okResult = Migrate(failing)
ok(okResult == false, "迁移步骤抛错时返回 false")
ok(failing.schema == 1, "失败的迁移不写 schema（下次重试）")
M.MIGRATIONS[2] = savedStep

print(bad == 0 and "migrate-probe: 全部通过" or ("migrate-probe: " .. bad .. " 项未通过"))
os.exit(bad == 0 and 0 or 1)

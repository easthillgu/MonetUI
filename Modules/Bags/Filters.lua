-- Modules/Bags/Filters.lua
-- 背包分类规则（纯数据 + 判定函数）：只负责「物品归到哪一类、窗口按什么顺序排」，
-- 不碰框体 / 事件 / 存档。Bags.lua 通过 ns.BagsFilters 读取同一张表。
-- 口径来源：RealUI 的 Filters.lua（rank 管归属、order 管显示顺序，两者解耦）。

local ADDON_NAME, ns = ...

local Secrets = ns.Secrets

-- ItemClass (manual).  Local table so a missing Enum global can never bite.
local IC = {
    Consumable      = 0,
    Container       = 1,
    Weapon          = 2,
    Gem             = 3,
    Armor           = 4,
    Reagent         = 5,
    Projectile      = 6,
    Tradegoods      = 7,
    ItemEnhancement = 8,
    Recipe          = 9,
    Questitem       = 12,
    Key             = 13,
    Miscellaneous   = 15,
    Battlepet       = 17,
}

local Q_POOR = 0

-- ============================================================================
-- 传送类物品（炉石 / 传送卷轴 / 传送器 / 传送披风戒指 / 虫洞…）
-- ============================================================================
-- classID 五花八门（消耗品 / 玩具 / 装备），推不出来，只能匹配名单。
-- 两条路都留：
--   * `TRAVEL_ITEMS[itemID]` —— 精确命中，人工维护；
--   * `TRAVEL_NAME_PATTERNS` —— 名字模式兜底（本客户端是中文，模式稳定；
--     物品 ID 会随资料片变，名字不会）。命中 ID 就不过名字。
-- ⚠️ 待实机校对：这组模式是按"传送类应该叫什么"写的，没有逐条对着 1.60 物品库核过。
local TRAVEL_ITEMS = {}                       -- [itemID] = true
local TRAVEL_NAME_PATTERNS = { "炉石", "传送", "虫洞", "传送门", "回城", "召集" }

local function IsTravelItem(it)
    if it.itemID and TRAVEL_ITEMS[it.itemID] then return true end
    -- 名字可能是**机密串**（受限环境的 GetItemInfo 同理）：机密串上
    -- `== ""` / `:find()` 都会抛，所以先过 Secrets.IsSecret，判不出来就当不匹配。
    local name = it.name
    if type(name) ~= "string" or Secrets.IsSecret(name) or name == "" then return false end
    for i = 1, #TRAVEL_NAME_PATTERNS do
        if string.contains(name, TRAVEL_NAME_PATTERNS[i]) then return true end
    end
    return false
end

-- ============================================================================
-- 分类规则
-- ============================================================================
--
-- 两个序号必须解耦（RealUI `Filters.lua:95-124` 的口径）：
--   * `rank` 决定归属，越小越优先，**与窗口顺序无关**；
--   * `order` 只决定窗口显示顺序，玩家改顺序时不动 rank。
-- 二者合一会让"任务用的消耗品"被 use 抢走（use 的 rank 排在 quest 前面）。
--
-- 判定优先级：垃圾 0 > 新物品 1 > 任务 3 > 传送 4 > 消耗品 10 > 套装 20 > 战团绑 21 >
--   装备 22 > 容器 23 > 材料 30 > 收藏 40 > 心能 50 > 其他 99
-- 显示顺序（order 由小到大 = 从上到下）：新物品 / 战团绑 / 容器 / 收藏 / 心能 /
--   垃圾 / 材料 / 传送 / 其他 / 消耗品 / 任务 / 装备 / 剩余空间。
-- 玩家拖过的窗口走 RestoreDragged 单独还原，不随 order 变。
--
local CATEGORIES = {
    -- 灰色**且有卖价**（无卖价的灰装不混进可卖垃圾，与 RealUI:Filters.lua:251 同口径）
    { key = "junk",  label = "垃圾",   rank = 0,  order = 6,
      match = function(it) return it.quality == Q_POOR and (it.sellPrice or 0) > 0 end },

    -- 新物品：C_NewItems 的标记只存在于背包格子，不能从 itemID 推
    { key = "new",   label = "新物品", rank = 1,  order = 1,
      match = function(it) return it.isNew == true end },

    -- 任务优先于消耗品/材料：任务要交的东西多数也是消耗品或材料
    { key = "quest", label = "任务",   rank = 3,  order = 11,
      match = function(it) return it.isQuest or it.classID == IC.Questitem end },

    -- 传送类 classID 五花八门（消耗品 / 玩具 / 装备），只能靠白名单 + 名字模式
    { key = "travel", label = "传送",  rank = 4,  order = 8,
      match = function(it) return IsTravelItem(it) end },

    { key = "use",   label = "消耗品", rank = 10, order = 10,
      match = function(it) return it.classID == IC.Consumable or it.classID == IC.ItemEnhancement end },

    -- 装备方案类暂不做：本客户端没有 `EquipmentManager_GetLocationData`，
    -- 解不开格子位置就只能按 itemID 匹配，会把同名装备误判成套件。
    -- 战团绑定（12.x）：能寄给小号、不能卖
    { key = "warbound", label = "战团绑", rank = 21, order = 2,
      match = function(it) return it.isWarboundUntilEquip == true end },

    -- 装备：按**装备位**判，不按 classID —— 职业工具 / 可装备法术 / 圣物都在这条路上
    { key = "gear",  label = "装备",   rank = 22, order = 12,
      match = function(it) return it.isEquippable == true end },

    -- 空背包 / 箭袋这类"容器"本身
    { key = "containers", label = "容器", rank = 23, order = 3,
      match = function(it) return it.isContainer == true end },

    { key = "goods", label = "材料",   rank = 30, order = 7,
      match = function(it) return it.classID == IC.Tradegoods or it.classID == IC.Reagent end },

    { key = "pets",  label = "收藏",   rank = 40, order = 4,
      match = function(it)
          return it.classID == IC.Battlepet
              or (it.classID == IC.Miscellaneous and (it.subClassID == 2 or it.subClassID == 5))
      end },

    { key = "anima", label = "心能",   rank = 50, order = 5,
      match = function(it) return it.isAnima == true end },

    { key = "other", label = "其他",   rank = 99, order = 9,
      match = function() return true end },
}

local CATEGORY_BY_KEY = {}
for _, cat in ipairs(CATEGORIES) do CATEGORY_BY_KEY[cat.key] = cat end

--- 「剩余空间」是伪分类，故意不进 `CATEGORIES`（那张是判定表，混进去所有物品都会被它吞掉）。
--- 它只借窗口机制：有 label 就有一扇窗、order 最大排最后。
local FREE_CAT = { key = "free", label = "剩余空间", order = 100 }
CATEGORY_BY_KEY[FREE_CAT.key] = FREE_CAT

--- 窗口显示顺序只认 `order`，与 rank 无关；列标题/排窗一律走这张表。
local ORDERED = {}
for _, cat in ipairs(CATEGORIES) do ORDERED[#ORDERED + 1] = cat end
ORDERED[#ORDERED + 1] = FREE_CAT
table.sort(ORDERED, function(a, b) return a.order < b.order end)

--- 归属判定：rank 最小的赢（与列表顺序无关）。match 用 pcall 包住，坏判定只漏一类、不炸整扫。
local function AssignCategory(it)
    local bestKey, bestRank = "other", math.huge
    for i = 1, #CATEGORIES do
        local cat = CATEGORIES[i]
        if cat.rank < bestRank then
            local ok, hit = pcall(cat.match, it)
            if ok and hit then
                bestKey, bestRank = cat.key, cat.rank
                if bestRank == 0 then break end   -- 垃圾已是最高优先，不用再比
            end
        end
    end
    return bestKey
end

ns.BagsFilters = {
    CATEGORIES = CATEGORIES,
    CATEGORY_BY_KEY = CATEGORY_BY_KEY,
    ORDERED = ORDERED,
    FREE_CAT = FREE_CAT,
    AssignCategory = AssignCategory,
    IsTravelItem = IsTravelItem,
    IC = IC,
}
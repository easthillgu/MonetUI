-- Modules/Bags/Bags.lua
-- Monet-style categorized bags & bank, drawn from scratch with Monet widgets and this client's C_Container / C_Bank APIs.
-- Ideas borrowed from common bag addons; code original (cargBags is GPL, so it is never used).
-- Client constants below were verified via wuxian api_get against the official manual, not from memory.

local ADDON_NAME, ns = ...
local Scheduler = ns.Scheduler


-- 旁表标记（见 Core.lua 的 ns:Mark）：不往暴雪的框体上写字段，
-- 否则那个框体之后跑的暴雪代码会被判成“被 MonetUI 污染”。
local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end

local Widget   = ns.Widget
local Math     = ns.Math
local Color    = ns.Color
local Media    = ns.Media
local EventBus = ns.EventBus
local Secrets  = ns.Secrets
local Skin     = ns.Skin

--- 战斗中为真。登录 / 重载落在战斗里时 `InCombatLockdown` 会短暂返回 false，
--- 所以用 `UnitAffectingCombat` 兜住这一段（否则战斗里 /reload 只剩标题、没有图标）。
--- 定义位置必须在 `local Secrets = ns.Secrets` 之后，否则 Secrets 解析成全局 nil。
local function InCombat()
    local ok, locked = pcall(InCombatLockdown)
    if ok and locked then return true end
    local ok2, fighting = pcall(UnitAffectingCombat, "player")
    if ok2 then return Secrets.Bool(fighting, false) end
    return false
end

local M = { name = "Bags" }

-- BagIndex (manual): backpack + carried bags, reagent bag, then bank tabs.
local BAGS_CARRIED = { 0, 1, 2, 3, 4 }   -- Backpack + Bag_1..Bag_4
local BAG_REAGENT  = 5                    -- ReagentBag (present only if crafted)
local BANK_TABS    = { 6, 7, 8, 9, 10, 11, 12, 13, 14 }    -- CharacterBankTab_1..9

-- 银行容器索引实测（1.60.1）：-1 是钥匙扣（32 槽，**不是银行页**，扫进来会污染空格计数）；
-- `-2` / `-3` = Character/Accountbanktab，本客户端 0 槽；真正存储 = `6..14` = CharacterBankTab_1..9，
-- 索引与物理格子 1:1。候选交给 Scan，只有 `GetContainerNumSlots > 0` 才算数。
local BANK_PAGE_CANDIDATES = { -2, -3 }

-- 「整理」按钮（背包档「剩余空间」标题行右端）：纯图标钮 20 宽（10px 图标 + 两侧 5）、
-- 右内边距 8、与货币文字间隔 6。
-- 两处必须共用一个数：`EnsureWindow` 里货币文字的右端锚，和 `UpdateCurrencyTitle`
-- 算可用宽度时的 reserve。银行档不建这颗钮，按 BANK_TOOLS_RESERVE 给两颗工具钮留位。
local SORT_BTN_W  = 20
local SORT_RESERVE = 8 + SORT_BTN_W + 6    -- 34
-- 银行两颗工具钮（各 20 宽，纯图标）的标题行留位：右 4 + 20 + 间隔 4 + 20 + 余量 8。
local BANK_TOOLS_RESERVE = 56

-- ---- 标题行货币的图标模式（§8.84）-------------------------------------------
-- 每格 = 14px 图标 + 3px 间隔 + 短数量文字，格间 8px；名称与完整数量移到悬停提示。
-- 追踪项一多，「名称 + 完整数量」会被 FittedCurrencyText 折成 +N 甚至整行隐藏，
-- 图标模式把每项从 ~100 UI 压到 ~35 UI。`icons off` 仍可切回原来的纯文字排版。
local CURRENCY_ICON    = 14
local CURRENCY_IGAP    = 3
local CURRENCY_CGAP    = 8
local CURRENCY_MAXCELL = 8

-- ---- 模式（背包 / 银行）：窗口键与存档位置都带模式前缀 --------------------------
-- `bank:` 前缀把两套窗、两份位置账、两个总控 ✕ 彻底分开（同前缀的键不会互相覆盖）。
local activeMode = "bags"

local function WinKey(catKey)
    return (activeMode == "bank") and ("bank:" .. catKey) or catKey
end

--- 从带前缀的键回到分类（`EnsureWindow` 查 `CATEGORY_BY_KEY` 用）。
local function BaseKey(key)
    local k = tostring(key or "")
    if k:sub(1, 5) == "bank:" then return k:sub(6) end
    return k
end

--- 键属于哪一套（关银行时只收银行那几扇，背包窗一张都不动）。
local function ModeOf(key)
    return tostring(key or ""):sub(1, 5) == "bank:" and "bank" or "bags"
end

local function Setting(key)
    -- 迁移：anchor 的默认值我们控制，玩家不需要手工调 anchor.x/y（那是布局内部量）。
    -- 只要 anchor 存在，**无条件覆盖成最新默认值**（玩家显式拖过的窗口 WindowPosition 不受影响）。
    if key == "anchor" and (ns:DB().bags or {}).anchor ~= nil then
        return { frame = "MonetUIQuestTracker", side = "right",
                 x = -18, y = -28 }
    end
    return ns:Setting("bags", key)
end

-- 分类规则拆在 Modules/Bags/Filters.lua（Bags.xml 先加载它）：这里只取同一张表，
-- 窗口顺序 / 归属判定 / 剩余空间伪分类都由那边单源维护。
local Filters = ns.BagsFilters
if not Filters then
    error("Bags: Modules/Bags/Filters.lua must load before Bags.lua")
end
local CATEGORIES    = Filters.CATEGORIES
local CATEGORY_BY_KEY = Filters.CATEGORY_BY_KEY
local ORDERED       = Filters.ORDERED
local FREE_CAT      = Filters.FREE_CAT
local AssignCategory = Filters.AssignCategory

--- 装备位三段判定：容器 / 箭袋 = 容器，NonEquip = 其它，其余全是装备。
--- 必须用 `Enum.InventoryType` 数字，别赌 `itemEquipLoc` 字符串 ——
--- 本客户端不可装备物品返回 `INVTYPE_NON_EQUIP_IGNORE`，字符串匹配会把炉石/材料判成装备。
local function EquipKind(invType)
    if type(invType) ~= "number" or Secrets.IsSecret(invType) then return "other" end
    if invType == Enum.InventoryType.IndexNonEquipType then return "other" end
    if invType == Enum.InventoryType.IndexBagType or invType == Enum.InventoryType.IndexQuiverType then
        return "container"
    end
    return "equipment"
end

--- One plain record for a filled (bag, slot).  GetItemInfo may return nil for uncached items, so its fields are optional and container info stays the fallback.
local function BuildItem(bag, slot, info)
    local it = {
        bag     = bag,
        slot    = slot,
        itemID  = info.itemID,
        link    = info.hyperlink,
        count   = info.stackCount,
        quality = info.quality or 0,
        locked  = info.isLocked,
        name    = info.itemName,
    }

    it.texture = info.iconFileID

    if info.hyperlink and C_Item and C_Item.GetItemInfo then
        -- 返回顺序（ItemDocumentation:GetItemInfo）：
        --   1 name 2 link 3 quality 4 ilvl 5 minLevel 6 type 7 subType
        --   8 stackCount 9 equipLoc 10 texture 11 sellPrice 12 classID 13 subClassID
        -- 占位符少一个就会整体错位（equipLoc 拿到 stackCount），分类永不命中。
        local ok, name, link, quality, ilvl, _, _, _, _, equipLoc, tex, sellPrice,
              classID, subClassID = pcall(C_Item.GetItemInfo, info.hyperlink)
        if ok then
            it.name      = name or it.name
            it.quality   = quality or it.quality
            it.texture   = tex or it.texture
            it.ilvl      = ilvl
            it.equipLoc  = equipLoc
            it.sellPrice = sellPrice
            it.classID   = classID
            it.subClassID= subClassID
        end
    end

    -- Quest detection guarded: not every build carries this namespace call.
    if C_Container and C_Container.GetContainerItemQuestInfo then
        local ok, q = pcall(C_Container.GetContainerItemQuestInfo, bag, slot)
        if ok and q then
            it.isQuest = (q.questID and q.questID > 0) or q.isQuestItem or false
        end
    end

    -- 新物品：只能从格子上读，不能从 itemID 推（RealUI:Bags.lua:1254 同口径）。
    if C_NewItems and C_NewItems.IsNewItem then
        local ok, isNew = pcall(C_NewItems.IsNewItem, bag, slot)
        if ok then it.isNew = isNew and true or false end
    end

    -- 数字枚举判定装备位（理由见 EquipKind）；拿不到退回 "other"。
    local invType
    if C_Item and C_Item.GetItemInventoryTypeByID and it.itemID then
        local okInv, t = pcall(C_Item.GetItemInventoryTypeByID, it.itemID)
        if okInv then invType = t end
    end
    local kind = EquipKind(invType)
    it.equipKind     = kind
    it.isEquippable  = (kind == "equipment")
    it.isContainer   = (kind == "container")

    -- 12.x「装备前战团绑定」：能寄给小号、不能卖，值得单独一眼看到
    if C_Item and C_Item.IsItemBindToAccountUntilEquip and it.link then
        local ok, w = pcall(C_Item.IsItemBindToAccountUntilEquip, it.link)
        if ok then it.isWarboundUntilEquip = w and true or false end
    end

    -- 心能物品（暗影国度遗留，1.60 上是否还有语义未知；有 API 就跟着走，没有就不建这一档）
    if C_Item and C_Item.IsAnimaItemByID and it.itemID then
        local ok, a = pcall(C_Item.IsAnimaItemByID, it.itemID)
        if ok then it.isAnima = a and true or false end
    end

    return it
end

--- 排序用的标量：**机密值一律退回默认值**，绝不拿它去比较（AGENTS：战斗里
--- 机密串/数字上的 `==`、`<` 会抛 `attempt to compare ... a secret value`）。
--- 品质 / 物品等级 / 名字都可能在受限环境变成机密（GetItemInfo 的返回值同理）。
local function Sortable(value, fallback)
    if value == nil then return fallback end
    if Secrets.IsSecret(value) then return fallback end
    return value
end

--- 袋内排序（照 RealUI:Bags.lua:71-111 的口径，但砍掉装备位那档：我们已经把装备分出去了）：
--- 品质降序 → 物品等级降序 → 名字升序 → 堆叠数降序。
local function SortItems(list)
    table.sort(list, function(a, b)
        local qa, qb = Sortable(a.quality, 0), Sortable(b.quality, 0)
        if qa ~= qb then return qa > qb end
        local ia, ib = Sortable(a.ilvl, 0), Sortable(b.ilvl, 0)
        if ia ~= ib then return ia > ib end
        local na, nb = Sortable(a.name, ""), Sortable(b.name, "")
        if na ~= nb then return na < nb end
        local ida, idb = Sortable(a.itemID, 0), Sortable(b.itemID, 0)
        if ida ~= idb then return ida < idb end
        return (Sortable(a.count, 1)) > (Sortable(b.count, 1))
    end)
end

--- Scan a set of bag indexes into { categoryKey = { item, ... } },
--- plus the number of **empty** slots in that same set (the 「剩余空间」 line reads it).
local function Scan(bagIndexes)
    local groups = {}
    for _, cat in ipairs(CATEGORIES) do groups[cat.key] = {} end

    local free = 0
    local empties = {}     -- 空格的**真实坐标** { bag=, slot= }：作者 11-04 要求"空格子能落东西"，
                           -- 只报数量就永远做不出落点（占位壳没有容器/格子身份）。
    for _, bag in ipairs(bagIndexes) do
        local num = Secrets.Number(C_Container.GetContainerNumSlots(bag))
        if num and num > 0 then
            for slot = 1, num do
                local info = C_Container.GetContainerItemInfo(bag, slot)
                if info and info.itemID then
                    local it = BuildItem(bag, slot, info)
                    local key = AssignCategory(it)
                    groups[key][#groups[key] + 1] = it
                else
                    -- 空槽：`info` 是空表（或 nil）。
                    -- 注意 `info.itemID` 这里只做**真值测试**（AGENTS：真值测试对机密值稳定），
                    -- 机密槽会走上面那条分支当"有物品"，不会虚报成空格。
                    free = free + 1
                    empties[#empties + 1] = { bag = bag, slot = slot }
                end
            end
        end
    end

    for _, cat in ipairs(CATEGORIES) do
        local list = groups[cat.key]
        if #list > 1 then SortItems(list) end
    end

    return groups, free, empties
end

-- 品质色唯一真值来源是 `Skin:QualityColor(q)`（Utils/Skin.lua），本文件不再维护手调表，
-- 否则背包格与商人格的品质色会分叉。返回值按品质复用同一张表，供 hover 闭包按引用透传。
local QUEST_COLOR = { r = 0.80, g = 0.80, b = 0.00 }   -- 任务琥珀色（背包自有语义，非品质色）

--- Border for an item: quest amber first, then quality hue, else nil (plain edge).
local function QualityBorder(rec)
    if not rec then return nil end
    if rec.isQuest then return QUEST_COLOR end
    return Skin:QualityColor(rec.quality or 0)
end

-- --- 模板槽层压平：模板自带暗色槽底 + IconMask 蒙版 + 默认绘制层，不解锁就把图标蒙成
-- --- "缺纹理"斜纹。幂等：建钮与每次重绘都跑（SetItemButton* 会把蒙版带回来）。
-- --- 一律方法调用，不写模板按钮属性（污染红线）。
local function FlattenSlotArt(btn)
    -- 实现已上移 Utils/Skin.lua 的 Skin:FlattenSlotArt（商人 / 交易窗同一份）。
    Skin:FlattenSlotArt(btn)
    -- 统一 8% 裁切档（与动作条 / 商人 / 交易一致）；CropIcon 的轮询账本每 0.5s 重压一次。
    if btn and btn.icon then
        Skin:CropIcon(btn.icon, 0.08, 0.92, 0.08, 0.92)
    end
end

-- ============================================================================
-- 背包物品按钮池：模板按钮（ContainerFrameItemButtonTemplate）只能在**脱战**时新建，
-- 战斗里新建出来的安全按钮会被标脏，右键使用会被 FORBIDDEN。但**复用**已经建好的
-- 模板按钮在战斗中是安全的（移动、改尺寸、换图标/数量、Show/Hide 都不污染）。
-- 所以改成：脱战时分批预热足够覆盖当前背包/银行格数的按钮池，战斗中只从池里取用；
-- 只有池真的耗尽时才暂时少画，脱战后由 PLAYER_REGEN_ENABLED 的 Rebuild 补齐。
-- ============================================================================
local buttonPool = {}
local buttonPoolCreated = 0
local buttonActive = 0
local poolPeakActive = 0
local poolShortfall = 0
local poolHolder
local warmRunning = false
local WARM_CAP = 320
local WARM_BUDGET_MS = 4

-- 收养模板按钮：手绘 OnClick 调 UseContainerItem 会被判越权（调用栈是插件上下文），
-- 所以壳 + `ContainerFrameItemButtonTemplate`，右键使用 / 拖放全原生。
-- 簿记一律进 ns:Mark 旁表，不写按钮字段。
local function CreateButton(parent)
    local shell = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    local btn = CreateFrame("ItemButton", nil, shell, "ContainerFrameItemButtonTemplate")
    -- 内缩 1px：壳的 Monet 边框要露出来（按钮全铺会把背板边线整个盖掉）。
    btn:SetPoint("TOPLEFT", shell, "TOPLEFT", 1, -1)
    btn:SetPoint("BOTTOMRIGHT", shell, "BOTTOMRIGHT", -1, 1)
    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn:RegisterForDrag("LeftButton")
    Mark(shell, "itemBtn", btn)

    -- Monet 视觉层：边框主题/材质压纹走壳（子层不吃鼠标，点击照旧落到按钮）；任务标
    -- '!' 与冷却框挂按钮。图标与计数交给模板本体（SetItemButtonTexture / SetItemButtonCount）。
    Widget:Theme(shell, { thickness = 1, bgAlpha = 0.8 })
    Widget:ButtonMaterial(shell, { alpha = 0.06, weaveAlpha = 0.10 })

    -- 模板自有美术层压平（建钮时第一遍；每次重绘还会再跑，见 UpdateButton）。
    FlattenSlotArt(btn)

    -- 任务标 '!'：像素字没有 BOLD 档，Media.emphasisFlags（THICKOUTLINE, MONOCHROME）就是它的加粗。
    local quest = Widget:Font(btn, 12, "pixel", { r = 1, g = 0.82, b = 0 }, "CENTER", nil,
                              Media.emphasisFlags)
    quest:SetPoint("CENTER", btn, "CENTER", 0, 0)
    Mark(shell, "questF", quest)

    -- 物品数量自己画：模板的 Count 被抬到 OVERLAY 7 的图标盖住。补一条 OVERLAY 9 白字，
    -- 位置与模板默认一致；white 键 = 纯白不随主题变（HUD 数字语义）。
    local count = Widget:Font(btn, 12, "pixel", "white", "RIGHT", "OVERLAY")
    count:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -2, 2)
    count:SetDrawLayer("OVERLAY", 9)
    Mark(shell, "countF", count)

    local cd = Widget:Cooldown(btn)
    Mark(shell, "cdF", cd)

    -- 物品等级：左上角点阵走主题亮色（紫装上的紫字读不出来，品质已由边框表达）。
    -- 只有 `C_Item.GetItemInfo` 第 4 返回有 ilvl；材料/布料是 0 或 nil ⇒ 不画 "0"。
    local ilvl = Skin:SlotInfoFont(btn)
    Mark(shell, "ilvlF", ilvl)

    btn:SetScript("OnEnter", function(self)
        Widget:Pulse(self, 1, 1, 1, 0.9)
        local rec = Marked(self, "bagRec")
        if not rec then return end
        -- 空格子现在也是真按钮（会收到悬停）：`SetBagItem` 对空槽会弹出一个**没有内容的提示框**。
        -- 真物品的 rec 一定带 itemID，所以拿它当门，空格子上什么都不显示。
        if not rec.itemID then return end
        local qc = QualityBorder(rec)
        if qc then Widget:Pulse(self, qc.r, qc.g, qc.b, 1) end
        local tip = _G.GameTooltip
        if tip then
            pcall(tip.SetOwner, tip, self, "ANCHOR_RIGHT")
            pcall(tip.SetBagItem, tip, rec.bag, rec.slot)
            pcall(tip.Show, tip)
            if qc and tip.SetBackdropBorderColor then
                -- 原色只有四个数全部读得出才存。GameTooltip 的 getter 可能返回机密值，
                -- `type()` 判不出机密字符串，装进 tipPrev 就是一次受限调用。
                -- 读不出 = "我们没改过它"：不存也不还原；拿不到 alpha 时不存 0（那会把边框抹掉）。
                local prev
                if tip.GetBackdropBorderColor then
                    local okC, r0, g0, b0, a0 = pcall(tip.GetBackdropBorderColor, tip)
                    local nr, ng, nb, na
                    if okC then
                        nr, ng, nb = Secrets.Number(r0), Secrets.Number(g0), Secrets.Number(b0)
                        na = Secrets.Number(a0)
                        -- 客户端只给三个值（a0 == nil）时补满 alpha：`Secrets.Number(nil)` 也返回 nil，
                        -- 不补就会被当成"读不出"整条放弃；旧写法这时存的是 0 = 还原后边框整个消失。
                        -- 注意只补 `a0 == nil`：false / 机密值仍然算读不出。
                        if na == nil and a0 == nil then na = 1 end
                    end
                    if nr and ng and nb and na then
                        prev = { nr, ng, nb, na }   -- 旁表里只放普通数字
                    end
                else
                    prev = { 0, 0, 0, 0 }   -- 没有 getter 的老模板：维持改动前的写法（四个纯数字）
                end
                Mark(self, "tipPrev", prev)
                pcall(tip.SetBackdropBorderColor, tip, qc.r, qc.g, qc.b, 0.6)
            end
        end
    end)
    btn:SetScript("OnLeave", function(self)
        Widget:UnPulse(self)
        local tip = _G.GameTooltip
        if tip then
            local prev = Marked(self, "tipPrev")
            if tip.SetBackdropBorderColor and prev then
                pcall(tip.SetBackdropBorderColor, tip, prev[1], prev[2], prev[3], prev[4])
                Mark(self, "tipPrev", nil)
            end
            pcall(tip.Hide, tip)
        end
    end)

    -- 新建的池件先藏起来：真正要用时由 UpdateButton 统一 Show。
    btn:Hide()
    shell:Hide()
    return shell
end

--- 从池里取一件并挂到目标窗口；战斗中池空才返回 nil（绝不新建模板按钮）。
--- 活跃/峰值账只用于 `/mui bags pool` 诊断与自适应预热目标，不影响绘制路径。
local function NoteActive(delta)
    buttonActive = math.max(0, buttonActive + delta)
    if buttonActive > poolPeakActive then poolPeakActive = buttonActive end
end

local function AcquireButton(parent)
    local shell = table.remove(buttonPool)
    if shell then
        if poolHolder and shell:GetParent() == poolHolder then
            shell:SetParent(parent)
        end
        NoteActive(1)
        return shell
    end
    if InCombat() then
        poolShortfall = poolShortfall + 1
        return nil
    end
    buttonPoolCreated = buttonPoolCreated + 1
    NoteActive(1)
    return CreateButton(parent)
end

--- 预热目标：当前所有背包 + 银行标签页的实际格数，再给背包/银行各留一排「剩余空间」
--- 的列数（两个模式可能同时开着）；另把**实际观测到的活跃峰值**纳入下限，
--- 避免槽位数读不到/少报时池子仍按小目标预热。读不到格数按 0 处理，宁少勿多。
local function WarmTarget()
    local total = 0
    local function addSlots(bag)
        local ok, n = pcall(function()
            return Secrets.Number(C_Container.GetContainerNumSlots(bag))
        end)
        if ok and type(n) == "number" and n > 0 then total = total + n end
    end
    for bag = 0, 5 do addSlots(bag) end
    for _, bag in ipairs(BANK_TABS) do addSlots(bag) end
    local cols = tonumber(Setting("columns")) or 10
    total = total + cols * 2 + 4
    local adaptive = poolPeakActive + cols + 2
    if adaptive > total then total = adaptive end
    if total > WARM_CAP then total = WARM_CAP end
    return total
end

--- 分批预热：每次最多花 WARM_BUDGET_MS，用 C_Timer.After(0) 续下一批，避免登录卡顿。
--- 只在脱战时建；战斗中直接停，等 PLAYER_REGEN_ENABLED 再续。
local function WarmPool(msBudget)
    if InCombat() or not poolHolder then return true end
    local target = WarmTarget()
    if buttonPoolCreated >= target then return true end
    local t0 = type(debugprofilestop) == "function" and debugprofilestop() or nil
    while buttonPoolCreated < target do
        local shell = CreateButton(poolHolder)
        buttonPoolCreated = buttonPoolCreated + 1
        buttonPool[#buttonPool + 1] = shell
        if t0 and debugprofilestop() - t0 >= msBudget then return false end
    end
    return true
end

local function EnsureWarmPool()
    if warmRunning then return end
    if InCombat() then return end
    if buttonPoolCreated >= WarmTarget() then return end
    warmRunning = true
    local function step()
        if not ns:IsModuleEnabled("Bags") then warmRunning = false; return end
        if InCombat() then warmRunning = false; return end
        if WarmPool(WARM_BUDGET_MS) then
            warmRunning = false
        else
            C_Timer.After(0, step)
        end
    end
    step()
end

local function UpdateButton(shell, rec)
    local btn = Marked(shell, "itemBtn")
    if not btn then return end
    Mark(btn, "bagRec", rec)
    local quest = Marked(shell, "questF")
    local count = Marked(shell, "countF")
    local cd = Marked(shell, "cdF")
    local ilvlFs = Marked(shell, "ilvlF")

    if not rec then
        shell:SetID(0)
        btn:SetID(0)
        pcall(SetItemButtonTexture, btn, nil)
        pcall(SetItemButtonCount, btn, 0)
        -- `SetItemButtonTexture(btn, nil)` 不会清 icon 上已有的贴图，必须显式置 nil。
        if btn.icon then pcall(btn.icon.SetTexture, btn.icon, nil) end
        if quest then quest:SetText("") end
        if count then count:SetText("") end
        if ilvlFs then ilvlFs:SetText("") end
        if cd then cd:Hide() end
        Widget:SetBorderState(shell, nil)
        btn:Hide() -- 模板按钮出生即隐藏；空槽连钮带壳一起藏
        shell:Hide()
        return
    end

    -- 模板点击链的身份：slot 在按钮上，bag 在父壳上（模板 OnClick 的取法）。
    shell:SetID(rec.bag or 0)
    btn:SetID(rec.slot or 0)
    -- 身份照暴雪建格子的那套喂全：`SetBagID` 写的是 `bagid` 属性，由 OnAttributeChanged
    -- 回填 `self.bagID`；只 SetID 时 `GetBagID()` 只能走父壳兜底。方法不在就跳过。
    if type(btn.SetBagID) == "function" then pcall(btn.SetBagID, btn, rec.bag or 0) end
    if type(btn.UpdateExtended) == "function" then pcall(btn.UpdateExtended, btn) end
    pcall(SetItemButtonTexture, btn, rec.texture)
    -- 空格子：模板自带的默认图标（fileID 8187737，“缺贴图”斜纹）不会被
    -- `SetItemButtonTexture(btn, nil)` 清掉，必须显式 SetTexture(nil)；
    -- 不能靠 Hide —— `Skin:FlattenSlotArt` 里无条件 `icon.Show()`。
    if rec.texture == nil and btn.icon then
        pcall(btn.icon.SetTexture, btn.icon, nil)
    end
    pcall(SetItemButtonCount, btn, (rec.count and rec.count > 1) and rec.count or 0)
    -- 数量：我们自己的白字（模板那条被图标盖住，见 AcquireButton）。1 个不写数字。
    -- 走 Secrets.Number：机密/非数字一律当"读不到"（同一行下面的冷却代码就是这个口径）。
    if count then
        local n = Secrets.Number(rec.count)
        if n and n > 1 then
            count:SetText((n > 999) and "999+" or tostring(n))
        else
            count:SetText("")
        end
    end
    -- 等级：取词口径（过 Secrets.Number、>0 才写、floor、<=0 或读不到清空不写 0）与
    -- CharacterFrame / 交易格共用 `Skin:SlotInfoText`；这里 `rec.ilvl` 已是权威值。
    if ilvlFs then
        ilvlFs:SetText(Skin:SlotInfoText(rec.ilvl))
    end
    pcall(SetItemButtonDesaturated, btn, rec.locked and true or false)
    -- SetItemButton* 会把蒙版/槽底美术重新带上，每次重绘后再平一次（幂等，几十格）。
    FlattenSlotArt(btn)
    -- 去饱和再补一次：SetItemButtonDesaturated 走 shader 层，白顶点色覆盖不掉；
    -- SetItemButtonTexture 内部可能重置，所以在它之后再补（幂等）。
    if btn.icon and btn.icon.SetDesaturated then
        pcall(btn.icon.SetDesaturated, btn.icon, rec.locked and true or false)
    end
    shell:SetAlpha(rec.locked and 0.4 or 1)
    if quest then quest:SetText(rec.isQuest and "!" or "") end

    local qc = QualityBorder(rec)
    if qc then Widget:SetBorderState(shell, qc.r, qc.g, qc.b, 1)
    else Widget:SetBorderState(shell, nil) end

    -- 冷却走共享原语 `Skin:ApplySlotCooldown`：`GetItemCooldown` 返回值可能是机密值，
    -- 原语内部全过 Secrets.Number，拿不到明文就不画；空格子（无 itemID）显式清 ——
    -- 按钮是复用池，上一位的遮罩不清就会画在空位上。
    Skin:ApplySlotCooldown(cd, rec.itemID)

    -- 模板按钮**出生即隐藏**（icon 几何/贴图全通但按钮藏着，OnEnter 也不触发），
    -- 壳 Show 不带上按钮，必须显式 Show；自建按钮不受战斗 lockdown 限制。
    btn:Show()
    shell:Show()
end

--- 把不用的旧格退回池子：不占着窗口，别的分类缺格时能立刻拿去用。
local function ReleaseButton(shell)
    if not shell then return end
    UpdateButton(shell, nil)
    if poolHolder then
        shell:SetParent(poolHolder)
        shell:Hide()
    end
    NoteActive(-1)
    buttonPool[#buttonPool + 1] = shell
end

-- Each category with items gets its own framed, movable window holding a grid; windows the user dragged keep their spot, the rest tile from the saved anchor.

local windows = {}   -- key -> window frame
--- 前向声明：`LayoutWindows` 的补扫闭包要读它，真正赋值在文件后半「暴雪背包框」一节；
--- 声明晚于使用会被编译成全局 nil，补扫永远不触发。
local shown
--- 当前带 ✕ 的「总控分类窗」键，**按模式各一份**（`bags` / `bank`）。黏性：它只要还显示就继续当
--- 总控，物品在不同分类之间挪动时 ✕ 不会到处跳；它消失了才顺延到下一扇（见 DesignateMaster）。
local masterKey = { bags = nil, bank = nil }
--- ✕ 的实际动作。**前向声明**在这里（EnsureWindow 的 OnClick 闭包要引用它），函数体排在
--- BlizzardBagFrames 之后 —— 那函数依赖它，写在依赖之前会变成全局 nil（AGENTS）。
local CloseAllBags

local function WindowPosition(key)
    return (ns:DB().bags and ns:DB().bags.positions or {})[key]
end

local function SaveWindowPosition(win)
    local db = ns:DB()
    db.bags = db.bags or {}
    db.bags.positions = db.bags.positions or {}
    local point, _, relativePoint, x, y = win:GetPoint()
    db.bags.positions[win.catKey] = {
        point = point, relativePoint = relativePoint,
        x = Math:Round(x, 0), y = Math:Round(y, 0),
    }
end

local function EnsureWindow(key)
    local win = windows[key]
    if win then return win end

    local cat = CATEGORY_BY_KEY[BaseKey(key)]
    local isBank = ModeOf(key) == "bank"
    -- 框名里不用冒号（键用 `bank:` 前缀，名字里换成 `bank_`）。
    local name = "MonetUIBagWindow_" .. tostring(key):gsub("bank:", "bank_")
    win = Widget:CreateFrame(name, UIParent, 120, 60)
    -- 建框当场登记：排在函数末尾时，中间抛错会留下"名已占、表里没记"，
    -- 下一次重绘同名 CreateFrame 直接报 already exists。
    windows[key] = win
    win.catKey = key
    Widget:Theme(win, { thickness = 1, bgAlpha = 0.92 })

    win.title = Widget:Font(win, 15, "pixel", "edge", "LEFT")
    Skin:TextTier(win.title, "title") -- title 档（15/edge）：背包/银行窗题字短，原散写 12 收进档位
    win.title:SetPoint("TOPLEFT", win, "TOPLEFT", 18, -5)  -- clear of the TL ornament
    -- 两套窗同屏，标题必须分得开：银行那几扇挂"银行 · "前缀。
    win.title:SetText((isBank and "银行 · " or "") .. (cat and cat.label or BaseKey(key)))

    Widget:Shadow(win, { size = 6, alpha = 0.5 })
    Widget:Corners(win)
    Widget:Rule(win, win.title)

    -- 「剩余空间」标题行右端的货币文字。银行那扇的右端挂着"一键存入 / 栏位管理"两颗钮，
    -- 背包那扇挂着「整理」钮（都是 Rebuild 里懒建）—— 所以这里按模式**先**把位置留出来，
    -- 不依赖按钮是否已经存在：银行 BANK_TOOLS_RESERVE，背包 SORT_RESERVE（44 宽的钮 + 右侧 8 + 间隔 6）。
    if BaseKey(key) == FREE_CAT.key then
        local currency = Widget:Font(win, 12, "pixel", "bright", "RIGHT")
        currency:SetPoint("TOPRIGHT", win, "TOPRIGHT", isBank and -BANK_TOOLS_RESERVE or -SORT_RESERVE, -5)
        currency:SetJustifyH("RIGHT")
        currency:SetWordWrap(false)
        currency:Hide()
        win.currencyText = currency
        -- 图标模式用它实测短数量文字宽度：隐藏、不设锚点、不占布局，只借字体度量。
        -- 字号必须与 EnsureCurrencyCell 的 cell.text 同档（caption 10），不同步会量错宽。
        local measure = Widget:Font(win, 10, "pixel", "bright", "LEFT")
        measure:SetWordWrap(false)
        measure:Hide()
        win.currencyMeasure = measure
    end

    -- 总控窗的 ✕：模板自带 UIPanelCloseButton 外观，OnClick 覆盖成"收整套分类背包"
    -- （等同再按一次 B）。默认隐藏 —— DesignateMaster 只让当前总控窗亮它，屏幕上一个 ✕
    -- 都不多，也不会因为某扇窗临时有货就自己冒出来。
    local close = Widget:CloseButton(win, 18)
    close:SetPoint("TOPRIGHT", win, "TOPRIGHT", -3, 3)
    close:SetScript("OnClick", function() CloseAllBags(ModeOf(key)) end)
    close:Hide()
    win.close = close
    -- 材质统一：走换皮层同一个入口 `Skin:CloseButton`，把暴雪的 normal/pushed/highlight
    -- 三态原皮换成我们的 monet_close_{normal,push,hover}（描边色随主题，OnTheme 里跟着重染），
    -- 和所有被美化的暴雪窗口右上角那枚 ✕ 是同一种东西。我们的框体，不涉及暴雪对象，无污染风险。
    Skin:CloseButton(close)

    win.buttons = {}
    win:SetMovable(true)
    win:SetClampedToScreen(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", function(self) self:StartMoving() end)
    win:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SaveWindowPosition(self)
    end)

    return win
end

-- TITLE_H covers the label + brush underline; PAD keeps the first item row clear of the stroke.
local TITLE_H = 30
local PAD     = 5

-- ---- 「剩余空间」标题行的货币文字 -------------------------------------------
-- 数据源就是信息栏那套自定义监控（Modules/InfoBar/Currency.lua）：清单、模式、上限、
-- 0 值开关全部共用，玩家在信息栏勾了什么，背包标题行就显示什么，不另造第二份口径。
-- Bags.xml 比 InfoBar.xml **先**加载，所以 `ns.InfoBar.Currency` 只能在运行期取（进游戏后
-- 所有文件都已加载完）。数据层不存在 / 模块被关掉时静默不显示，绝不让背包建窗失败。
local function CurrencyData()
    local infoBar = ns.InfoBar
    return infoBar and infoBar.Currency or nil
end

--- n 项明细 + 剩余折成 `+N`，和信息栏 `C:BarText` 是同一种写法。
--- §8.82：Snapshot 首位是金币基线，它的 display 已经是 g/s/c，不能走万/亿缩写。
local function BuildCurrencyText(entries, C, n)
    local parts = {}
    for i = 1, n do
        parts[#parts + 1] = string.format("%s %s",
            entries[i].name, entries[i].display or C:FormatQuantity(entries[i].quantity))
    end
    if #entries > n then parts[#parts + 1] = "+" .. (#entries - n) end
    return table.concat(parts, " · ")
end

--- 图标模式的缓存签名：短数量 / 图标 / 名称任一变化都要重排（轮询每 0.5s 走到）。
local function CurrencyIconSignature(entries, C)
    local parts = { "n=" .. #entries }
    for i = 1, math.min(#entries, CURRENCY_MAXCELL) do
        local e = entries[i]
        parts[#parts + 1] = string.format("%s|%s|%s",
            tostring(C:IconOf(e)), C:ShortQuantity(e), tostring(e.name))
    end
    return table.concat(parts, ";")
end

local function CurrencyCell(entry, C)
    return {
        icon        = C:IconOf(entry),
        text        = C:ShortQuantity(entry),
        label       = tostring(entry.name or "?"),
        full        = entry.display or C:FormatQuantity(entry.quantity),
        maxQuantity = entry.maxQuantity,
    }
end

--- 按可用宽度挑能放下的格数。measure(text) 由渲染方用 FontString 实测；
--- 量不到（受限窗口返回机密值）当 0 ⇒ 当作放得下，宁可显示全也别因测量失败清空。
--- 返回 n, cells, widths, tail（tail = 折成 "+N" 的项数）。
local function FitCurrencyIcons(entries, C, avail, measure)
    local cells = {}
    for i = 1, math.min(#entries, CURRENCY_MAXCELL) do
        cells[i] = CurrencyCell(entries[i], C)
    end
    local more = #entries - #cells
    for n = #cells, 1, -1 do
        local widths, total = {}, 0
        for i = 1, n do
            local w = CURRENCY_ICON + CURRENCY_IGAP + (measure(cells[i].text) or 0)
            widths[i] = w
            total = total + w + (i > 1 and CURRENCY_CGAP or 0)
        end
        local tail = more + (#cells - n)
        if tail > 0 then
            local w = measure("+" .. tail) or 0
            widths[n + 1] = w
            total = total + CURRENCY_CGAP + w
        end
        if total <= avail then return n, cells, widths, tail end
    end
    return 0, cells, {}, more + #cells
end

--- 懒建一格。Button 才收得到 OnEnter；拖动转发给窗口，标题行仍整条可拖。
local function EnsureCurrencyCell(win, index)
    win.currencyCells = win.currencyCells or {}
    local cell = win.currencyCells[index]
    if cell then return cell end

    cell = Widget:CreateFrame(nil, win, 1, CURRENCY_ICON, nil, "Button")
    cell:EnableMouse(true)
    cell:RegisterForDrag("LeftButton")
    cell:SetScript("OnDragStart", function() win:StartMoving() end)
    cell:SetScript("OnDragStop", function()
        win:StopMovingOrSizing()
        SaveWindowPosition(win)
    end)

    cell.icon = Widget:Icon(cell, CURRENCY_ICON)
    cell.icon:SetPoint("LEFT", cell, "LEFT", 0, 0)
    cell.text = Widget:Font(cell, 10, "pixel", "bright", "LEFT")
    Skin:TextTier(cell.text, "caption") -- caption 档（10）：货币计数是小字，原 11 是禁档
    Skin:ColorText(cell.text, "bright") -- 深底亮字：caption 的 neutral 会压暗，保留 bright 覆盖
    cell.text:SetPoint("LEFT", cell.icon, "RIGHT", CURRENCY_IGAP, 0)
    cell.text:SetWordWrap(false)

    cell:SetScript("OnEnter", function(self)
        local tip, data = _G.GameTooltip, self.currencyData
        if not tip or not data then return end
        pcall(tip.SetOwner, tip, self, "ANCHOR_TOP")
        pcall(tip.ClearLines, tip)
        pcall(tip.AddLine, tip, data.label, 1, 1, 1)
        local value = data.full
        if type(data.maxQuantity) == "number" and data.maxQuantity > 0 then
            value = value .. " / " .. tostring(data.maxQuantity)
        end
        pcall(tip.AddLine, tip, value, 0.7, 0.9, 1)
        pcall(tip.Show, tip)
    end)
    cell:SetScript("OnLeave", function()
        local tip = _G.GameTooltip
        if tip then pcall(tip.Hide, tip) end
    end)

    win.currencyCells[index] = cell
    return cell
end

local function HideCurrencyCells(win)
    if not win.currencyCells then return end
    for _, cell in ipairs(win.currencyCells) do cell:Hide() end
end

local function RenderCurrencyIcons(win, entries, C, avail, rightX)
    local measureFS = win.currencyMeasure
    local function measure(text)
        if not measureFS then return #tostring(text) * 7 end
        pcall(measureFS.SetText, measureFS, text)
        local ok, w = pcall(measureFS.GetStringWidth, measureFS)
        w = ok and Secrets.Number(w) or nil
        -- 隐藏的 FontString 在个别客户端可能量不出宽度；按 10px 点阵字保守估算，
        -- 宁可少放一格，也不能让数字画出格外跟下一格叠在一起。
        if not w or w <= 0 then return #tostring(text) * 7 end
        return w
    end

    local n, cells, widths, tail = FitCurrencyIcons(entries, C, avail, measure)
    local total = n + (tail > 0 and 1 or 0)
    for i = 1, total do EnsureCurrencyCell(win, i) end
    HideCurrencyCells(win)                 -- 下面按本次算出的格数逐个扶正
    win.currencyRendered = total

    local cursor = rightX
    for i = 1, n do
        local cell, data = win.currencyCells[i], cells[i]
        local w = widths[i] or (CURRENCY_ICON + CURRENCY_IGAP)
        cell:SetSize(w, CURRENCY_ICON)
        cell:SetPoint("TOPRIGHT", win, "TOPRIGHT", cursor, -5)
        if data.icon then
            pcall(cell.icon.SetTexture, cell.icon, data.icon)
            cell.icon:Show()
            cell.text:SetPoint("LEFT", cell.icon, "RIGHT", CURRENCY_IGAP, 0)
        else
            -- 货币页还没给出 iconFileID：隐藏图标只留数字，名称仍在 tooltip 里。
            cell.icon:Hide()
            cell.text:SetPoint("LEFT", cell, "LEFT", 0, 0)
        end
        cell.text:SetText(data.text)
        cell.currencyData = data
        cell:Show()
        cursor = cursor - w - CURRENCY_CGAP
    end
    if tail > 0 then
        local cell = win.currencyCells[n + 1]
        local w = widths[n + 1] or 20
        cell:SetSize(w, CURRENCY_ICON)
        cell:SetPoint("TOPRIGHT", win, "TOPRIGHT", cursor, -5)
        cell.icon:Hide()
        cell.text:SetPoint("LEFT", cell, "LEFT", 0, 0)
        cell.text:SetText("+" .. tail)
        cell.currencyData = {
            label = "还有 " .. tail .. " 项",
            full  = "完整清单：悬停信息栏货币格",
        }
        cell:Show()
    end
end

--- 标题行宽度有限：从"全部"往下减项，用 FontString 实测宽度挑第一个放得下的版本。
--- `GetStringWidth` 在受限窗口可能返回机密值（UnitFrames/Auras.lua:434 同款判例）⇒
--- pcall + Secrets.Number，量不到就当"放得下"，宁可显示全也别因测量失败清空。
local function FittedCurrencyText(fs, entries, C, avail)
    for n = math.min(#entries, 8), 1, -1 do
        local text = BuildCurrencyText(entries, C, n)
        fs:SetText(text)
        local ok, width = pcall(fs.GetStringWidth, fs)
        width = ok and Secrets.Number(width) or nil
        if not width or width <= avail then return text end
    end
    fs:SetText("")
    return ""
end

--- 两套排版共用一次「清空」：窗口隐藏 / 配置关掉 / 清单为空时都收干净并作废缓存。
local function ClearCurrencyTitle(win)
    win.currencyKey = nil
    if win.currencyText then win.currencyText:Hide() end
    HideCurrencyCells(win)
end

local function UpdateCurrencyTitle(win)
    local fs = win and win.currencyText
    if not fs then return end

    local C = CurrencyData()
    if not C or Setting("currencyTitle") == false or not win:IsShown() then
        ClearCurrencyTitle(win)
        return
    end

    local ok, entries = pcall(C.Snapshot, C)
    if not ok or type(entries) ~= "table" or #entries == 0 then
        ClearCurrencyTitle(win)
        return
    end

    local isBank = ModeOf(win.catKey) == "bank"
    local reserve = isBank and BANK_TOOLS_RESERVE or SORT_RESERVE   -- 银行两颗工具钮 / 背包一颗「整理」钮
    local okW, winW = pcall(win.GetWidth, win)
    winW = (okW and Secrets.Number(winW)) or 300
    local titleW = 0
    if win.title and win.title.GetStringWidth then
        local okT, w = pcall(win.title.GetStringWidth, win.title)
        titleW = (okT and Secrets.Number(w)) or 0
    end
    if titleW <= 0 then titleW = isBank and 96 or 52 end
    local avail = math.max(40, winW - reserve - 18 - titleW - 12)

    -- 轮询每 0.5s 会走到这里：内容 / 模式 / 可用宽度都没变就别重排（SetText 触发布局）。
    -- key 里带模式前缀，`icons on|off` 切换后即使内容相同也会重画。
    local useIcons = Setting("currencyIcons") ~= false
    local signature = useIcons and CurrencyIconSignature(entries, C)
        or BuildCurrencyText(entries, C, math.min(#entries, 8))
    local key = (useIcons and "i|" or "t|") .. signature .. "|" .. avail
    if win.currencyKey == key then
        if useIcons then
            for i = 1, win.currencyRendered or 0 do
                if win.currencyCells and win.currencyCells[i] then
                    win.currencyCells[i]:Show()
                end
            end
        elseif not fs:IsShown() then
            fs:Show()
        end
        return
    end
    win.currencyKey = key

    if useIcons then
        fs:Hide()
        RenderCurrencyIcons(win, entries, C, avail, -reserve)
    else
        HideCurrencyCells(win)
        win.currencyRendered = 0
        fs:SetWidth(avail)
        if FittedCurrencyText(fs, entries, C, avail) ~= "" then
            fs:Show()
        else
            fs:Hide()
        end
    end
end

local function RefreshCurrencyTitles()
    for _, win in pairs(windows) do
        if win.currencyText then UpdateCurrencyTitle(win) end
    end
end

local function FillWindow(win, items)
    local size     = Setting("iconSize")
    local gap      = Setting("gap")
    local columns  = Setting("columns")

    for i, rec in ipairs(items) do
        local shell = win.buttons[i]
        if not shell then
            -- 战斗里不能新建模板按钮；脱战预热池通常够用，池真的空了才少画这一格，
            -- 脱战后 PLAYER_REGEN_ENABLED 的 Rebuild 会补齐。
            shell = AcquireButton(win)
            if not shell then break end
            win.buttons[i] = shell
        end
        local col = (i - 1) % columns
        local row = math.floor((i - 1) / columns)
        shell:ClearAllPoints()
        shell:SetSize(size, size)
        shell:SetPoint("TOPLEFT", win, "TOPLEFT",
            PAD + col * (size + gap),
            -(TITLE_H + row * (size + gap)))
        UpdateButton(shell, rec)
    end
    for i = #win.buttons, #items + 1, -1 do
        local shell = win.buttons[i]
        win.buttons[i] = nil
        ReleaseButton(shell)
    end

    local rows = math.max(1, math.ceil(#items / columns))
    local w = PAD * 2 + columns * size + (columns - 1) * gap
    local h = TITLE_H + rows * size + (rows - 1) * gap + PAD
    win:SetSize(w, h)
    win:SetShown(#items > 0)
end


--- 画「剩余空间」：格子里是真 ItemButton（绑 bag/slot），不是占位壳 —— 占位壳没有
--- 容器身份，拖放没有落点。只画一行 + `+N`：第 N+1 个之后的空位看不见也够不到，
--- 这是作者接受的代价（多行会把银行窗撑得比分类窗高一大截）。
local FREE_ROWS = 1

--- 身份为什么够：`GetBagID()` 读 `self.bagID or self:GetParent():GetID()`，
--- 壳是父级，`UpdateButton` 里的 shell:SetID(bag) + btn:SetID(slot) 正好喂到。
--- 兼容旧调用：empties 传数字 = 全清；keepTitle = 零空格时仍留标题行（那行挂动作钮）。
local function FillFreeWindow(win, empties, keepTitle)
    local size    = Setting("iconSize")
    local gap     = Setting("gap")
    local columns = Setting("columns")

    local list
    if type(empties) == "table" then list = empties else list = {} end
    local total = #list
    local draw = math.min(total, columns * FREE_ROWS)
    local hidden = total - draw

    for i = 1, draw do
        local shell = win.buttons[i]
        if not shell then
            -- 池耗尽且正在战斗：这一格暂时不画，脱战后重建补齐
            shell = AcquireButton(win)
            if not shell then
                draw = i - 1
                break
            end
            win.buttons[i] = shell
        end
        local col = (i - 1) % columns
        local row = math.floor((i - 1) / columns)
        shell:ClearAllPoints()
        shell:SetSize(size, size)
        shell:SetPoint("TOPLEFT", win, "TOPLEFT",
            PAD + col * (size + gap), -(TITLE_H + row * (size + gap)))
        -- 空 rec：只有坐标。texture / count / quality / ilvl 全 nil ⇒ UpdateButton 走"清空那一套"，
        -- 但壳与按钮都是真的、ID 是对的 ⇒ 它就是一个可落东西的空位。
        UpdateButton(shell, { bag = list[i].bag, slot = list[i].slot })
        local count = Marked(shell, "countF")
        if count then
            -- 溢出提示写在最后一格正中（我们没有 markF 了，countF 在空格上没人用）。
            -- 这一格仍是真槽位，`+N` 只是说明文字，拖进去照样落到它绑的 bag/slot。
            -- N = total - draw（没画出来的空位数，最后一格本身不算指示器）。
            count:SetPoint("CENTER", shell, "CENTER", 0, 0)
            count:SetText((i == draw and hidden > 0) and ("+" .. tostring(hidden)) or "")
        end
        shell:Show()
    end
    for i = #win.buttons, draw + 1, -1 do
        local shell = win.buttons[i]
        win.buttons[i] = nil
        ReleaseButton(shell)
    end

    local rows = draw > 0 and math.ceil(draw / columns) or 0
    local perRow = math.min(draw, columns)
    local w = PAD * 2 + perRow * size + math.max(0, perRow - 1) * gap
    local h = TITLE_H + rows * size + math.max(0, rows - 1) * gap + PAD
    if keepTitle then
        -- 宽度按**满一行**算（空/不空之间不跳），没有空格时高度只留标题行，
        -- 标题行上的动作钮（整理 / 一键存入 / 栏位管理）因此一直在。
        local fullW = PAD * 2 + columns * size + math.max(0, columns - 1) * gap
        w = math.max(w, fullW)
        if rows == 0 then h = TITLE_H + PAD end
        win:SetSize(w, h)
        win:SetShown(true)
        UpdateCurrencyTitle(win)   -- 尺寸定了才有正确的可用宽度
        return
    end
    win:SetSize(w, h)
    win:SetShown(draw > 0)
    UpdateCurrencyTitle(win)
end

--- Place windows the user has dragged back where they left them.
--- 定义在 LayoutWindows 之前：后者的补扫闭包要调用它，晚声明会解析成全局 nil，
--- 而报错还会被 PollWatch 的 pcall 吞掉。
local function RestoreDragged()
    for key, win in pairs(windows) do
        local pos = WindowPosition(key)
        if pos and win:IsShown() then
            win:ClearAllPoints()
            win:SetPoint(pos.point or "TOPLEFT", UIParent, pos.relativePoint or "TOPLEFT",
                pos.x or 0, pos.y or 0)
        end
    end
end

--- 选总控窗（唯一带 ✕ 的那扇）。黏性：当前总控还显示就继续当，空了才顺延到
--- ORDERED 里第一个显示的；「剩余空间」永远不当总控。在 Rebuild 末尾调用。
local function DesignateMaster()
    -- 每个模式各选各的总控：背包和银行同屏时屏幕上两个 ✕（各收各的一套），
    -- 而不是银行一开就把背包那枚 ✕ 抢走。
    local visible = {}
    for _, cat in ipairs(ORDERED) do
        for _, mode in ipairs({ "bags", "bank" }) do
            local key = (mode == "bank") and ("bank:" .. cat.key) or cat.key
            local win = windows[key]
            if cat.key ~= FREE_CAT.key and win and win:IsShown() then
                visible[key] = mode
            end
        end
    end
    for _, mode in ipairs({ "bags", "bank" }) do
        local keep = masterKey[mode] and windows[masterKey[mode]]
        if not (keep and keep:IsShown()) then
            masterKey[mode] = nil
            for _, cat in ipairs(ORDERED) do
                local key = (mode == "bank") and ("bank:" .. cat.key) or cat.key
                if visible[key] then masterKey[mode] = key break end
            end
        end
    end
    for key, win in pairs(windows) do
        if win.close then
            local m = masterKey[ModeOf(key)]
            if key == m then win.close:Show() else win.close:Hide() end
        end
    end
end

--- 锚框「在」≠「能用」：QuestTracker 关掉时只是 Hide，全局框仍在 _G 里；
--- 模块没建框时则没有这个名字。隐藏/无矩形的框会把整列算到屏幕边缘。
--- 口径与 Utils/Mover.lua 的 AnchorUsable 一致：有效矩形 + 落在屏幕内；**IsShown 分两类**：
---   ① 具名全局框（MonetUIMinimapPanel）模块关掉是真不可用 ⇒ 仍要求 IsShown；
---   ② 自绘 MonetUIQuestTracker 在「追踪栏没有内容」时也会 Hide
---      （QuestTracker.lua ApplyGeometry：`#display == 0 ⇒ tracker:Hide()`），但模块还开着、
---      外壳已 SetHeight + 锚点都在 ⇒ GetRect 仍有效，属 Mover 说的「隐藏是常态」那一类。
---      只看矩形即可，否则每次追踪栏清空，背包就从「贴追踪框左边」跳到屏幕右侧降级落点
---      （2026-12-22 报障「任务追踪栏没有内容后，背包停靠位置又不对了」）。
--- 模块状态用 ns:IsModuleEnabled 单源，关模块仍走降级（保住 2026-11-10 判例）。
local function TrackerUsable(frame, frameName)
    if not frame or type(frame.GetRect) ~= "function"
        or type(frame.IsShown) ~= "function" then return false end
    local ok, left, bottom, width, height = pcall(frame.GetRect, frame)
    if not ok or type(left) ~= "number" or type(bottom) ~= "number"
        or type(width) ~= "number" or type(height) ~= "number"
        or width <= 0 or height <= 0 then return false end
    local ui = _G.UIParent
    local sw = (ui and ui.GetWidth and ui:GetWidth()) or 0
    local sh = (ui and ui.GetHeight and ui:GetHeight()) or 0
    if sw > 0 and sh > 0
        and (left + width < 0 or left > sw or bottom + height < 0 or bottom > sh) then
        return false
    end
    local okShown, shownNow = pcall(frame.IsShown, frame)
    if okShown and shownNow then return true end
    if frameName == "MonetUIQuestTracker" and ns.IsModuleEnabled then
        local okMod, on = pcall(ns.IsModuleEnabled, ns, "QuestTracker")
        if okMod and on then return true end
    end
    return false
end

--- 最近一次排版的分支账（`/mui bags anchor` 用）：报障要能一眼看出是「贴追踪框左边」
--- 还是「降级到屏幕右侧」，以及隐藏锚框是不是被判成可用。
local lastLayout = {}

--- 锚框可用时返回它的屏幕左边缘，用于把「相对偏移」钳到屏幕内。
--- **先过合理性门**：隐藏（但几何有效）的框偶尔会给离谱的 GetLeft，用它去算
--- `16 + 列宽 - baseLeft` 会把整列推到屏幕右缘外；宁可不钳，也不要钳飞。
local function TrackerLeft(frame)
    if not frame or type(frame.GetLeft) ~= "function" then return nil end
    local ok, left = pcall(frame.GetLeft, frame)
    if not ok or type(left) ~= "number" then return nil end
    local ui = _G.UIParent
    local sw = (ui and ui.GetWidth and ui:GetWidth()) or 0
    if left < 0 or (sw > 0 and left > sw) then return nil end
    return left
end

--- Tile the visible, not-yet-dragged windows in category order from the anchor.
--- 首选布局：side="right" —— 分类背包的 RIGHT 对齐 QuestTracker 的 LEFT，
--- 间隔 anchor.x（负数 = QuestTracker 左边），垂直从 anchor.y 起一列堆下来。
--- 锚框不存在 / 被隐藏 / 未布局时降级到屏幕右侧一列，并把 x/y 钳在屏幕内 ——
--- 保证关掉任务追踪、小地图，或读图后锚框还没出生，背包都不会跑到边缘外。
local function LayoutWindows(mode)
    local anchor = Setting("anchor") or {}
    local spacing = 14
    mode = mode or activeMode

    --- 背包那一列现在占多宽（取还显示着、且没被玩家拖过的最宽一扇）。
    --- 银行列要贴在它**再往左**一格，所以这个宽度必须在排版当场量，不能写死常数。
    local function bagsColumnWidth()
        local widest = 0
        for _, cat in ipairs(ORDERED) do
            local win = windows[cat.key]
            if win and win:IsShown() then
                local w = (win:GetWidth() or 0)
                if w > widest then widest = w end
            end
        end
        return widest
    end

    local base = _G[anchor.frame]
    local sideRight = (anchor.side == "right" and TrackerUsable(base, anchor.frame))
    local okShown, baseShown = false, nil
    if base and type(base.IsShown) == "function" then okShown, baseShown = pcall(base.IsShown, base) end
    lastLayout = {
        frame = tostring(anchor.frame), side = tostring(anchor.side),
        branch = sideRight and "贴锚框左边" or "降级：屏幕右侧一列",
        baseExists = base ~= nil,
        baseShown = okShown and tostring(baseShown) or "读不出",
        hiddenUsable = (sideRight and okShown and not baseShown) and true or false,
        mode = mode,
    }

    if sideRight then
        -- 贴 base 左边，垂直一列。锚框可用时也要防「列往左顶出屏幕」：
        -- 窗口是 TOPRIGHT 锚 base 的 TOPLEFT，最宽那扇的左边缘须留 16px。
        local x = anchor.x or -18
        if mode == "bank" then
            x = x - bagsColumnWidth() - spacing
        end
        local baseLeft = TrackerLeft(base)
        if baseLeft then
            x = math.max(x, 16 + bagsColumnWidth() - baseLeft)
        end
        local y = anchor.y or -28
        local rowH = 0
        for _, cat in ipairs(ORDERED) do
            local key = (mode == "bank") and ("bank:" .. cat.key) or cat.key
            local win = windows[key]
            if win and win:IsShown() and not WindowPosition(key) then
                local w, h = win:GetWidth(), win:GetHeight()
                win:ClearAllPoints()
                win:SetPoint("TOPRIGHT", base, "TOPLEFT", x, y - rowH)
                rowH = rowH + h + spacing
            end
        end
        return
    end

    -- 降级：锚框不可用（模块关掉 / 还没出生 / 没布局），屏幕右侧一列。
    local UIParent = _G.UIParent
    local screenW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1920
    local columnW = bagsColumnWidth()
    local margin = 16
    local originX = screenW - 300   -- 屏幕右边往里 300px（约 Minimap 列 + 一点）
    if mode == "bank" then
        originX = originX - columnW - spacing
    end
    -- 整列右边界 = originX + columnW：钳到屏幕内，左边界至少留 margin。
    local maxX = math.max(margin, screenW - columnW - margin)
    originX = math.clamp(originX, margin, maxX)
    local originY = math.min(anchor.y or -28, -margin)
    local rowH = 0
    for _, cat in ipairs(ORDERED) do
        local key = (mode == "bank") and ("bank:" .. cat.key) or cat.key
        local win = windows[key]
        if win and win:IsShown() and not WindowPosition(key) then
            local w, h = win:GetWidth(), win:GetHeight()
            win:ClearAllPoints()
            win:SetPoint("TOPLEFT", UIParent, "TOPLEFT", originX, originY - rowH)
            rowH = rowH + h + spacing
        end
    end

    -- 补扫：这次是降级落点就等锚框重新可用（模块重开 / 面板重建 / 首帧布局完成）
    -- 再贴回首选布局并自我注销。必须按 IsShown 判，不能只看全局名是否存在。
    -- 最多等 30 次（低频 2s = 1 分钟），模块一直关着就不空转；开关本身走
    -- MONETUI_MODULE_STATE_CHANGED 即时重排。
    if not Marked(_G.UIParent, "bagsRetry") then
        Mark(_G.UIParent, "bagsRetry", true)
        local retry, tries = nil, 0
        retry = function()
            if not shown then return end
            tries = tries + 1
            local ready = TrackerUsable(_G[anchor.frame], anchor.frame)
            if ready or tries >= 30 then
                Widget:Unwatch(_G.UIParent, retry)
                Mark(_G.UIParent, "bagsRetry", nil)
                if ready then
                    LayoutWindows("bags")
                    LayoutWindows("bank")
                    RestoreDragged()
                end
            end
        end
        Widget:PollWatch(_G.UIParent, retry, 2)
    end
end

--- 两列都重排（背包在前、银行在后）：银行列的 x 依赖背包列当场的真实宽度，
--- 只重排当前模式会让背包变宽后银行列没人重算 ⇒ 两列横向重叠。
local function LayoutBothModes()
    LayoutWindows("bags")
    LayoutWindows("bank")
end

--- 最近一次银行重绘的实际条数：为 0 时绝不收暴雪银行框（宁可见两套，不可看不见）。
local bankDrawn = 0
-- 前向声明区：这些都必须排在 Rebuild 之前，否则 Rebuild 的赋值会落到全局上。
-- 后面一律用**赋值**写（写成 `local function` 等于另建同名局部，Rebuild 抓到的仍是 nil）。
local bankFree = 0
local ParkBlizzardBank
local EnsureBankTitleTools
-- 「整理」钮同理：函数体排在银行工具件那一段（要复用 BankHeadButton），
-- Rebuild 在上面就得调，所以先占位，后面用赋值写。
local EnsureSortButton

--- 关掉某一模式的全部窗口（银行关闭只收银行那几扇，背包窗一张都不动）。
local function HideModeWindows(mode)
    for key, win in pairs(windows) do
        if ModeOf(key) == mode then
            -- 「剩余空间」那扇只吃 FillFreeWindow（它画的是空格子，不是物品），别拿物品路径清它。
            if BaseKey(key) == FREE_CAT.key then
                FillFreeWindow(win, 0)
            else
                FillWindow(win, {})
            end
            win:Hide()
        end
    end
end

local function Rebuild(bagType)
    activeMode = (bagType == "bank") and "bank" or "bags"
    local indexes = nil
    if activeMode == "bank" then
        -- 主页候选在前（哪个索引真有货由 Scan 的 `GetContainerNumSlots > 0` 判定），标签页在后。
        indexes = {}
        for _, i in ipairs(BANK_PAGE_CANDIDATES) do indexes[#indexes + 1] = i end
        for _, i in ipairs(BANK_TABS) do indexes[#indexes + 1] = i end
    else
        indexes = BAGS_CARRIED
        if Setting("showReagentBag") then
            indexes = { 0, 1, 2, 3, 4, BAG_REAGENT }
        end
    end

    local groups, free, empties = Scan(indexes)
    local drawn = 0
    for key, items in pairs(groups) do
        drawn = drawn + #items
        local wkey = WinKey(key)
        if #items > 0 then
            local win = EnsureWindow(wkey)
            FillWindow(win, items)
        elseif windows[wkey] then
            FillWindow(windows[wkey], {})
        end
    end
    if activeMode == "bank" then
        bankDrawn = drawn
        bankFree = free
    end
    -- 「剩余空间」排在最后（order 最大），传真实坐标表而不是数量：格子要能落东西。
    -- 银行侧与背包同口径。
    local freeWin = EnsureWindow(WinKey(FREE_CAT.key))
    FillFreeWindow(freeWin, empties, true)
    if activeMode ~= "bank" then EnsureSortButton(freeWin) end

    LayoutBothModes()
    RestoreDragged()
    DesignateMaster()

    if activeMode == "bank" then
        EnsureBankTitleTools(freeWin)
        -- 接管默认 on：只在**真画出银行物品**时停车，零物品绝不接管（否则等于藏了个空框）。
        ParkBlizzardBank((Setting("hideBlizzardBank") and true or false) and bankDrawn > 0)
    end
    -- 格数变化（买了新包/开了银行页）后把池的备用件补齐，下一趟进战斗也有得用。
    EnsureWarmPool()
end

-- ---- 暴雪背包框：常驻停车 -----------------------------------------------------
-- 本客户端按 B 开背包时 BAG_OPEN / BAG_CLOSED / BAG_UPDATE 都不发，"开"在事件层是静默的，
-- 只有 IsShown 边沿可作信号。所以模块开着就常驻停车：alpha 0 + 全子树禁鼠标。
-- 不用 Hide：暴雪自己的更新会再 Show 回来，形成拉锯和可见闪帧。
-- SetAlpha / EnableMouse 不是受保护调用，战斗中也可用；记账走弱键旁表。
local parked = setmetatable({}, { __mode = "k" })
local bagsVisualOpen = false    -- 上次扫描：暴雪框是否有任何一个在显示（边沿检测）
shown = false                   -- 我们的分类窗口开没开（**local 声明在窗口那一节**，见上文前向声明）

--- 暴雪背包框里有受保护子按钮，战斗中对其 EnableMouse 会被拦；鼠标那半跳战斗、脱战补做。
--- 判定用文件顶部的 InCombat()。零售 12.x 是合并背包（ContainerFrameCombinedBags），
--- 老客户端是 ContainerFrame1..N，两种都管；BackpackTokenFrame 跟随背包出现。
local function BlizzardBagFrames()
    local frames = {}
    for index = 1, 13 do
        local frame = _G["ContainerFrame" .. index]
        if frame then frames[#frames + 1] = frame end
    end
    local combined = _G.ContainerFrameCombinedBags
    if combined then frames[#frames + 1] = combined end
    local tokens = _G.BackpackTokenFrame
    if tokens then frames[#frames + 1] = tokens end
    return frames
end

--- 开关边沿的信号源：只认真容器框，不认货币条。BackpackTokenFrame 在玩家勾过
--- 「货币 → 在背包显示」后常驻 IsShown=true（父框 Hide 不改变它），算进来会让下降沿
--- 永远不来（症状：勾了货币显示后按 B 关不掉背包）。它仍参与停车，否则代币按钮会浮着收鼠标。
local function IsBagSignalFrame(frame)
    return frame ~= nil and frame ~= _G.BackpackTokenFrame
end

--- ✕ 的实际动作：收整套。停车只压 alpha 不 Hide，此刻暴雪框仍 IsShown，
--- 不先收它守卫边沿会停在"开"（玩家要按两下 B）。战斗中不能 Hide 暴雪框，只收我们的窗。
CloseAllBags = function(mode)
    if mode == "bank" then
        HideModeWindows("bank")
        ParkBlizzardBank(false)
        -- 暴雪银行交互本身交给客户端：`C_Bank.CloseBankFrame` 文档无限制标记。
        if C_Bank and C_Bank.CloseBankFrame then pcall(C_Bank.CloseBankFrame) end
        return
    end
    if not InCombat() then
        -- 只收真容器框：BackpackTokenFrame 的显隐归暴雪（玩家勾的「在背包显示」），
        -- 我们替它 Hide 既没必要，还会被暴雪自己 Show 回来制造额外抖动。
        for _, frame in ipairs(BlizzardBagFrames()) do
            if IsBagSignalFrame(frame) and frame.IsShown and frame:IsShown() then
                pcall(frame.Hide, frame)
            end
        end
    end
    M:Toggle(false)
end

--- 收集 frame 及其全部 Frame 子代（ItemButton 等收鼠标事件的东西都在里面；
--- alpha 0 的框其子框照样收 OnEnter，所以必须整棵树关）。
local function CollectTree(frame, into)
    into[#into + 1] = frame
    local kids = { frame:GetChildren() }
    for _, child in ipairs(kids) do
        if child and child.GetChildren then CollectTree(child, into) end
    end
    return into
end

--- 停车 / 取回。取回按记账把鼠标还回去、alpha 拉回 1（模块关闭后玩家还要用原生背包）。
local function ParkBlizzardBags(park)
    -- 停车要整树关鼠标（受保护子按钮）—— 战斗中这一半做不了，排队到脱战再补。
    -- alpha 0 本身不受保护，但一起跳过更简单，且停车只在装载 / 脱战时发生。
    if park and InCombat() then
        ns:AfterCombat("bags-park", function()
            -- **脱战当拍别急着判断**：PLAYER_REGEN_ENABLED 派发时 InCombatLockdown /
            -- UnitAffectingCombat 可能还是旧值 true（HANDOFF 3.26 的老毛病），于是这里会
            -- 二次延后到"下一次脱战" —— 实际上等于永远不 park，玩家按 B 会看到暴雪背包
            -- 和我们那套同屏。换个新 tick 再判断，标志这时才是新的。
            C_Timer.After(0, function() ParkBlizzardBags(true) end)
        end)
        return
    end
    for _, frame in ipairs(BlizzardBagFrames()) do
        if frame then
            if park then
                if not parked[frame] then
                    local rec = { mouse = {}, mouseSet = {} }
                    for _, f in ipairs(CollectTree(frame, {})) do
                        if f.EnableMouse and f.IsMouseEnabled and f:IsMouseEnabled() then
                            pcall(f.EnableMouse, f, false)
                            rec.mouseSet[f] = true
                            rec.mouse[#rec.mouse + 1] = f
                        end
                    end
                    parked[frame] = rec
                end
                pcall(frame.SetAlpha, frame, 0)
            elseif parked[frame] then
                local rec = parked[frame]
                parked[frame] = nil
                for _, f in ipairs(rec.mouse) do pcall(f.EnableMouse, f, true) end
                pcall(frame.SetAlpha, frame, 1)
            end
        end
    end
end

--- 扫一遍暴雪背包框：把漂移的停车状态按回去（暴雪重设 alpha / 重开鼠标就补一刀），
--- 返回"是否有框在显示"。只读 IsShown / GetAlpha，**不 Hide** —— 显示状态归暴雪管，我们只看。
local blizzardSubId, lastToggle = nil, 0
local bankOpen = false          -- 银行开合也会 Show/Hide 背包框：那段时间的边沿让给银行路径
local GUARD_INTERVAL = 0.2
local TOGGLE_DEBOUNCE = 0.12

-- 停车扫查的复用工作台（避免每拍建表）。
local sweepScratch = {}

local function SweepBlizzardBags(allowMouse)
    local anyShown = false
    for _, frame in ipairs(BlizzardBagFrames()) do
        if frame and frame.IsShown then
            local isShown = frame:IsShown()
            -- 边沿只认真容器框：货币条常驻 IsShown 时不能顶住下降沿（见 IsBagSignalFrame）。
            if isShown and IsBagSignalFrame(frame) then anyShown = true end
            local rec = parked[frame]
            if rec then
                if frame.GetAlpha and frame:GetAlpha() ~= 0 then
                    pcall(frame.SetAlpha, frame, 0)
                end
                -- 晚生/重开的子框（开背包时暴雪现建 ItemButton）鼠标默认是开的：
                -- alpha 沿树继承所以看不见，但鼠标状态不继承 → tooltip 会冒出来。
                -- 只在框显示着时才需要管（不显示收不到鼠标事件），整树补禁。
                if isShown and allowMouse then
                    for i = #sweepScratch, 1, -1 do sweepScratch[i] = nil end
                    CollectTree(frame, sweepScratch)
                    for _, f in ipairs(sweepScratch) do
                        if f.EnableMouse and f.IsMouseEnabled and f:IsMouseEnabled() then
                            pcall(f.EnableMouse, f, false)
                            if not rec.mouseSet[f] then
                                rec.mouseSet[f] = true
                                rec.mouse[#rec.mouse + 1] = f
                            end
                        end
                    end
                end
            end
        end
    end
    return anyShown
end

-- ---- 暴雪银行框：条件停车（作者 11-04 拍的 ②A） ----------------------------------
-- 收的**唯一判据**是我们真画出了银行物品（`bankDrawn > 0`）。候选容器索引在本客户端还没核过
-- （`Enum.BagIndex` 在这台机器上是 -1 Keyring / -2 Characterbanktab / -3 Accountbanktab，
-- 正式服"−1 = 银行主页"那套写法在这里不成立），扫不到货就说明索引错 / GameRule 关了银行 /
-- LoD 没到位 —— 那一刻一个字节都不许动暴雪的框：**宁可屏幕上两套并存，也不能让玩家打不开银行**。
-- 手法沿用背包：alpha 0 + 整树关鼠标，绝不 `Hide`（Hide 会被暴雪自己的 Show 顶回来，见 AGENTS）。
-- ⚠ 放开（`park = false`）就是"把暴雪那块管理区还给你"的通道：买栏位与背包↔银行包互换都只能
--   （2026-11-06 起：`bank:free` 标题行上的「栏位管理」钮就是这条通道，原来那个「包裹管理」面板已删）。
local function BankFrameCandidates()
    local out = {}
    -- 名字只走 Skin:Need 这一个漏斗（取不到 = 账本里一行 ✗，不静默跳过）。
    local bank = Skin:Need("BankFrame")
    if bank then out[#out + 1] = bank end
    local warband = Skin:Need("WarbandBankFrame")
    if warband then out[#out + 1] = warband end
    return out
end

ParkBlizzardBank = function(park)
    local frames = BankFrameCandidates()
    if #frames == 0 then return end
    -- 战斗中关鼠标这一半做不了（受保护子按钮）—— 排队到脱战补做（同 ParkBlizzardBags）。
    if park and InCombat() then
        ns:AfterCombat("bags-park-bank", function() ParkBlizzardBank(true) end)
        return
    end
    for _, frame in ipairs(frames) do
        if park then
            Widget:Mute(frame, { depth = 2 })
        else
            Widget:Unmute(frame, { depth = 2 })
        end
    end
end

-- ---- 银行标题行工具件 ----------------------------------------------------------
-- 两颗钮挂在「银行 · 剩余空间」窗标题行右端：
--   ① 一键存入（`C_Bank.AutoDepositItemsIntoBank`，文档无受限标记）；
--   ② 栏位管理 —— 只把暴雪银行框还给玩家，**不代调 `C_Bank.PurchaseBankTab`**（受限）。
local bankFreeWin, bankDepositBtn, bankTabBtn
--- 标题行工具钮（银行两颗 / 背包「整理」共用）。有图标就只画图标：18px 高的钮里
--- 图标 + 像素字会把字挤成竖排，图标本身够表意。
local function BankHeadButton(parent, label, width, onClick, iconKey, iconSize)
    -- kind 必须是 "Button"：`Widget:CreateFrame` 不传 kind 默认建 Frame，Frame 没有
    -- RegisterForClicks / OnClick（建出来那一刻就 attempt to call nil）。
    local button = Widget:CreateFrame(nil, parent, width, 18, nil, "Button")
    Widget:Theme(button, { thickness = 1, bgAlpha = 0.9 })
    -- 纯图标功能钮不铺织纹底：0.25 的斜纹会在图标边缘露出来，喧宾夺主。
    Widget:ButtonMaterial(button, { alpha = 0, weaveAlpha = 0 })
    button:EnableMouse(true)
    button:RegisterForClicks("AnyUp")
    local iconPath = iconKey and Media:Texture(iconKey)
    if iconPath then
        local icon = button:CreateTexture(nil, "ARTWORK", nil, 2)
        -- 默认 10px；「整理」的 monet_tool_sort 覆盖率只有 3.7%，缩到 10px 笔画糊成
        -- 看不清（玩家 11-17 报），单独给 14px。其余工具钮维持原尺寸。
        local isz = iconSize or 10
        icon:SetSize(isz, isz)
        icon:SetPoint("CENTER")
        icon:SetTexture(iconPath)
        -- 色键是 bright：`edge` 摆在 bgAlpha 0.9 的深底板上会读成"禁用"（11-04 的实测判例）。
        local ir, ig, ib = Widget:PaletteColor("bright")
        if ir then icon:SetVertexColor(ir, ig, ib) end
        Mark(icon, "art", true)   -- 自建贴图打标：认脸探针只信标记与字符串路径（#44/#45）
    else
        local text = Widget:Font(button, 10, "pixel", "bright", "CENTER")
        text:SetAllPoints()
        text:SetText(label)
    end
    button:SetScript("OnClick", onClick)
    return button
end

--- 一键存入。必须留回执：玩家点了没反应时，"钮没接上鼠标"和"API 静默无操作"分不出来。
--- 正式服语义 = 只存"打了自动存入标记"的物品；一个标记都没有时静默不动，不报错。
local function DepositAllBank()
    local bt = (Enum and Enum.BankType and Enum.BankType.Character) or 0
    if not (C_Bank and C_Bank.AutoDepositItemsIntoBank) then
        -- api-audit:ok 运行时兜底文案：API 真缺才打印（快照里有 ⇒ 正常路径根本走不到这句）
        ns:Print("[mui bags] 一键存入：本客户端没有 C_Bank.AutoDepositItemsIntoBank —— 这颗钮在此无效")
        return
    end
    local support = "?"
    if C_Bank.DoesBankTypeSupportAutoDeposit then
        local okS, v = pcall(C_Bank.DoesBankTypeSupportAutoDeposit, bt)
        support = okS and tostring(v) or "读不出"
    end
    local before = bankDrawn or 0
    local ok, err = pcall(C_Bank.AutoDepositItemsIntoBank, bt)
    M:Refresh()
    ns:Print(("[mui bags] 一键存入：调用=%s · 支持自动存入=%s · 画出 %d → %d 件%s")
        :format(ok and "成功" or ("失败（" .. tostring(err) .. "）"), support,
            before, bankDrawn or 0,
            (ok and before == (bankDrawn or 0))
                and "｜数量没变 = 客户端只存「打了自动存入标记」的物品，没标记就是这种静默无操作（不是被拦）"
                or ""))
end

--- 栏位管理 = 把暴雪银行框还回去（买栏位 / 换银行包只能在它那块面上做）。
--- 只动 alpha / 鼠标（AGENTS 允许的隐藏路子），不写暴雪框字段、不代调受保护 API。
local function ReleaseBlizzardBank()
    ParkBlizzardBank(false)
    Skin:WarnOnce("bankToolsRelease",
        "暴雪银行框已放开：栏位与换包请在那块上操作；重新开银行即恢复接管。")
end

--- 在「银行 · 剩余空间」的标题行右端懒建两颗钮（幂等；窗是复用对象，只建一次）。
--- **赋值不是 `local function`**：上面第 ~1000 行有前置声明，Rebuild 抓的是那个上值。
EnsureBankTitleTools = function(win)
    if not win then return end
    if bankFreeWin == win and bankDepositBtn then return end
    bankFreeWin = win
    if not bankDepositBtn then
        bankTabBtn = BankHeadButton(win, "栏位管理", 20, ReleaseBlizzardBank, "monet_tool_slots")
        bankTabBtn:SetPoint("TOPRIGHT", win, "TOPRIGHT", -4, -6)
        bankDepositBtn = BankHeadButton(win, "一键存入", 20, DepositAllBank, "monet_tool_deposit")
        bankDepositBtn:SetPoint("TOPRIGHT", bankTabBtn, "TOPLEFT", -4, 0)
    end
    -- 标题文字别伸到钮底下：标题是 FontString，限宽即可（Rule 仍按标题宽度画）。
    if win.title then win.title:SetWidth(math.max(60, win:GetWidth() - BANK_TOOLS_RESERVE)) end
end

local SetBankToolsSetting = function(key, value)
    local db = ns:DB()
    db.bags = db.bags or {}
    db.bags[key] = value
end

-- ---- 背包「整理」钮 ------------------------------------------------------------
-- 只用 `C_Container.SortBags()`（快照无受限标记，暴雪自己的清理钮也是直调）。
-- 银行档不建这颗钮：那边语义是 `C_Container.SortBank(bankType)`，本客户端未实机验过。
local sortBtn

--- 受限窗口里不整理（会搬物品，硬调可能吃 ADDON_ACTION_BLOCKED），留一句回执照。
local function RestrictedNow()
    if type(ns.IsRestricted) == "function" then return ns:IsRestricted() end
    return InCombat()
end

local function SortBagsNow()
    if RestrictedNow() then
        ns:Print("[mui bags] 整理：当前处于受限窗口（战斗 / 地图 / 聊天锁定等），结束后再点")
        return false
    end
    local api = _G.C_Container
    if not (api and type(api.SortBags) == "function") then
        -- api-audit:ok 运行时兜底文案：快照（docs/api/FUNCTIONS.md）里 SortBags 是有的
        ns:Print("[mui bags] 整理：本客户端没有 C_Container.SortBags —— 这颗钮在此无效")
        return false
    end
    local ok, err = pcall(api.SortBags)
    M:Refresh()   -- 客户端可能下一帧才发 BAG_UPDATE；先重扫一次，后续事件再兜
    ns:Print(ok and "[mui bags] 整理：已调用 C_Container.SortBags"
        or ("[mui bags] 整理：调用失败（" .. tostring(err) .. "）"))
    return ok and true or false
end

--- 挂在背包档「剩余空间」标题行最右端，懒建、幂等（窗是复用对象，只建一次）。
--- 与银行工具钮共用同一个样式工厂；货币文字的右端锚在 EnsureWindow 里已按
--- SORT_RESERVE 让位，不依赖这颗钮是否建好。
EnsureSortButton = function(win)
    if not win or sortBtn then return end
    sortBtn = BankHeadButton(win, "整理", SORT_BTN_W, SortBagsNow, "monet_tool_sort", 14)
    sortBtn:SetPoint("TOPRIGHT", win, "TOPRIGHT", -8, -6)
end



--- 玩家又按了 B（关我们的窗）。一次开背包暴雪会 Show 好几个框，边沿天然合并成一次；
--- TOGGLE_DEBOUNCE 挡掉重载瞬间的抖动。开/关都显式，不做 toggle。
local function StartBlizzardGuard()
    if blizzardSubId then return end
    blizzardSubId = Scheduler:Every(GUARD_INTERVAL * 1000, function()
        if not ns:IsModuleEnabled("Bags") then return end
        local anyShown = SweepBlizzardBags(not InCombat())
        if anyShown == bagsVisualOpen then return end
        bagsVisualOpen = anyShown
        local now = GetTime()
        if bankOpen or (now - lastToggle) < TOGGLE_DEBOUNCE then return end
        lastToggle = now
        if anyShown then
            if not shown then M:Toggle(true) end
        elseif shown then
            M:Toggle(false)
        end
    end, "背包:暴雪窗口看守")
    -- 脱战后补一刀：战斗中跳过的鼠标屏蔽在这里补做（受保护子按钮在战斗里动不得）。
    EventBus:Register("PLAYER_REGEN_ENABLED", function()
        if not ns:IsModuleEnabled("Bags") then return end
        SweepBlizzardBags(true)
    end)
end

-- ---- 更新触发 -------------------------------------------------------------------
-- 本客户端 BAG_UPDATE 覆盖不全（邮件取件 / 商人购买后窗口停在旧内容）。三层保险：
--   ① 事件（EventBus 对本客户端不认识的事件名静默跳过，零成本）；
--   ② 公开入口 M:Refresh()；
--   ③ 开窗期间每 0.5s 对一次"槽位 = itemID x 数量"指纹，变了才重建 ——
--      不赌事件派发（本客户端事件缺口不止一次，见 HANDOFF 3.26）。
local POLL_INTERVAL = 0.5

--- 轻量指纹：一组背包槽位的 itemID+数量串。只读数量字段，不碰贴图/链接。
--- 每个袋子还要记**自己的格数**（`bag<N>=<格数>`）：买了新背包时新格子是空的，
--- 物品串一个都不变，只靠物品指纹就永远不重扫 —— 而「剩余空间」那一行的数字正是
--- 由格数决定的，必须让它动一下。
local function BagSignature(indexes)
    local parts = {}
    for _, bag in ipairs(indexes) do
        local num = Secrets.Number(C_Container.GetContainerNumSlots(bag))
        if num and num > 0 then
            parts[#parts + 1] = "bag" .. tostring(bag) .. "=" .. tostring(num)
            for slot = 1, num do
                local info = C_Container.GetContainerItemInfo(bag, slot)
                if info and info.itemID then
                    parts[#parts + 1] = bag .. ":" .. slot .. "="
                        .. tostring(info.itemID) .. "x" .. tostring(info.stackCount)
                end
            end
        end
    end
    return table.concat(parts, ",")
end

local pollSubId, bagSig, bankSig

-- 战斗里 reload 的收尾：模板按钮不能出生，窗口只剩标题；而空窗口与满窗口的指纹一样，
-- 脱战后不会自己补 —— 这里强制清指纹重建一次，并把战斗中可能耗尽的按钮池续满。
EventBus:Register("PLAYER_REGEN_ENABLED", function()
    if not ns:IsModuleEnabled("Bags") then return end
    bagSig, bankSig = nil, nil
    if shown then Rebuild("bags") end
    if bankOpen then Rebuild("bank") end
    EnsureWarmPool()
end)

local function StartPolling()
    bagSig, bankSig = nil, nil      -- 重开窗口先强制对一次
    if not pollSubId then
        pollSubId = Scheduler:Every(POLL_INTERVAL * 1000, function()
            if not shown then return end
            -- 玩家在角色面板改「背包显示」没有 WoW 事件（信息栏同款问题）；
            -- 顺带刷一次标题行，文字/宽度没变时 UpdateCurrencyTitle 会自己短路。
            RefreshCurrencyTitles()
            local indexes = Setting("showReagentBag")
                and { 0, 1, 2, 3, 4, BAG_REAGENT } or BAGS_CARRIED
            local sig = BagSignature(indexes)
            if sig ~= bagSig then
                bagSig = sig
                Rebuild("bags")
            end
            if bankOpen then
                local bSig = BagSignature(BANK_TABS)
                if bSig ~= bankSig then
                    bankSig = bSig
                    Rebuild("bank")
                end
            end
        end, "背包:格数轮询")
    end
end

local function StopPolling()
    if pollSubId then Scheduler:Unregister(pollSubId); pollSubId = nil end
    bagSig, bankSig = nil, nil
end

--- 打开 / 关闭分类背包。force = true / false 显式开关（给守卫边沿那条路用，不 toggle）。
function M:Toggle(force)
    if force == nil then
        shown = not shown
    elseif force then
        shown = true
    else
        shown = false
    end

    if shown then
        -- 暴雪框已在 Initialize 停车（alpha 0 + 禁鼠标），这里不用再藏；
        -- 就算它此刻被 Show 着（边沿路径来的），停车状态让它在屏幕上不可见。
        Rebuild("bags")
        StartPolling()
    else
        StopPolling()
        for _, win in pairs(windows) do win:Hide() end
        -- 整套关掉后总控作废：下一次打开重选（哪一类先有货谁当）。
        -- **必须是表**：masterKey 现在按模式各一份，写成 nil 会让下一次
        -- DesignateMaster 索引 nil 直接抛 —— 症状就是"按 B 没反应"（11-04 实机报的这条）。
        masterKey = { bags = nil, bank = nil }
        -- 暴雪框的显隐归暴雪管（停车不碰它），关我们的窗就够了。
    end
end

function M:Initialize()
    if not ns:DB().bags then ns:DB().bags = {} end

    -- 物品按钮池的隐藏宿主：池里的壳挂在这里藏着，取用时再 SetParent 到目标窗口。
    -- 自己建的普通 Frame，不碰任何暴雪对象；建一次就复用。
    if not poolHolder then
        poolHolder = CreateFrame("Frame", nil, UIParent)
        poolHolder:SetSize(1, 1)
        poolHolder:Hide()
    end
    EnsureWarmPool()

    -- 只要模块开着，暴雪的背包框一律常驻停车（alpha 0 + 全子树禁鼠标，见上文的模型注释）。
    ParkBlizzardBags(true)

    -- **分类背包不要默认打开**（玩家 2026-10-31 报：每次进游戏都是开着的）。
    -- 原因：客户端会把"上次退出时开着的"暴雪背包在登录后恢复成 shown，守卫的边沿检测就把它
    -- 当成"玩家按了 B"，直接把我们的窗口弹出来。这里登录时先把它们关掉（停车让它们本来也
    -- 不可见，这一步是为了让**状态**也回到关），再把守卫基线设成"关" —— 这样第一次按 B
    -- 才是真正的"从关到开"的边沿。
    -- 战斗中不动暴雪背包（父框里是受保护子按钮）：robust 见 bagsVisualOpen 那行。
    local restoredOpen = false
    for _, frame in ipairs(BlizzardBagFrames()) do
        -- 登录复位同样只认真容器框：勾了货币显示后 BackpackTokenFrame 会常驻 shown，
        -- 若算进来会被误判成「上次开着背包退出」，还会白 Hide 一次玩家勾的显示。
        if IsBagSignalFrame(frame) and frame.IsShown and frame:IsShown() then
            restoredOpen = true
            if not InCombat() then pcall(frame.Hide, frame) end
        end
    end
    -- 关掉了 → 基线"关"（第一次 B 是边沿）；战斗里关不掉 → 基线"开"，避免一登录就弹我们的窗。
    bagsVisualOpen = restoredOpen and InCombat() or false
    StartBlizzardGuard()

    -- BAG_UPDATE fires often and for every bag: the handler only marks a rebuild, coalesced to one frame by the flag.
    -- 资源口径（2026-10-28 探针实测）：帧级合并比 0.1s timer 更紧（突发一帧只重建一次，
    -- 空闲时驱动器自 Hide 零开销）；CURSOR_CHANGED 本客户端 ×298 高频刷，挂上它等于
    -- 窗口开着时每次光标变化都全量重建 —— 不注册，兜底交给签名轮询。
    local pending, pendingBank = false, false
    local coalesceSubId

    local function FlushMarks()
        if not pending and not pendingBank then return end
        local doBags, doBank = pending, pendingBank
        pending, pendingBank = false, false
        if doBags and shown then Rebuild("bags") end
        if doBank and shown and bankOpen then Rebuild("bank") end
    end

    -- 帧级合并：标脏后注册一个每帧订阅，下一拍合并重建一次即注销（主帧随之自 Hide）。
    local function EnsureCoalesce()
        if coalesceSubId then return end
        coalesceSubId = Scheduler:EveryFrame(function()
            FlushMarks()
            if coalesceSubId then Scheduler:Unregister(coalesceSubId); coalesceSubId = nil end
        end, "背包:重建合并")
    end

    local function Mark()
        if not shown then return end
        pending = true
        EnsureCoalesce()
    end

    local function MarkBank()
        if not shown or not bankOpen then return end
        pendingBank = true
        EnsureCoalesce()
    end

    -- ① 事件层：BAG_UPDATE 是主路径，再补几条本客户端可能单独发的（EventBus 对
    --    不认识的事件名静默跳过，注册多余事件零成本）。
    EventBus:Register("BAG_UPDATE", Mark)
    EventBus:Register("BAG_UPDATE_DELAYED", Mark)
    EventBus:Register("ITEM_LOCK_CHANGED", Mark)
    EventBus:Register("ITEM_COUNT_CHANGED", Mark)   -- 部分客户端堆叠变化只发这条（去重事件，精准）
    EventBus:Register("LOOT_READY", Mark)           -- 拾取结算（一次拾取发多条，帧级合并吸收）
    EventBus:RegisterUnit("UNIT_INVENTORY_CHANGED", "player", Mark)
    EventBus:Register("PLAYERBANKSLOTS_CHANGED", MarkBank)  -- 银行格子变化（快照有，载荷 slot）
    -- 货币变化不带 BAG_UPDATE：只重画「剩余空间」标题行那一行字，别为几个数字全量 Rebuild。
    EventBus:Register("CURRENCY_DISPLAY_UPDATE", RefreshCurrencyTitles)
    EventBus:Register("CHAT_MSG_CURRENCY", RefreshCurrencyTitles)
    -- 金币是标题行首项，但它走 GetMoney() 不走货币页事件：捡钱 / 花 money 要立刻更新，
    -- 不能等 0.5s 轮询（信息栏的「金钱」块同款口径）。
    EventBus:Register("PLAYER_MONEY", RefreshCurrencyTitles)
    -- 模块开关会隐藏/重建具名锚框：关掉任务追踪时分类背包必须**立刻**改用
    -- 屏幕内降级落点，重开时贴回追踪框左边（2026-11-10 判例）。只重排，
    -- RestoreDragged 会在之后把玩家拖过的窗口放回原处。
    EventBus:Register("MONETUI_MODULE_STATE_CHANGED", function(_, name)
        if name ~= "QuestTracker" and name ~= "Minimap" then return end
        if not shown then return end
        LayoutWindows("bags")
        LayoutWindows("bank")
        RestoreDragged()
    end)
    -- 读图回来缓存可能失效：开着窗就强制重扫（事件不补发，InfoBar 同款教训）。
    EventBus:Register("PLAYER_ENTERING_WORLD", function()
        EnsureWarmPool()
        if shown then
            bagSig, bankSig = nil, nil
            Rebuild("bags")
            if bankOpen then Rebuild("bank") end
        end
    end)

    -- Bank: only while the bank is open.
    EventBus:Register("BANKFRAME_OPENED", function()
        bankOpen = true
        if Setting("showBank") then
            shown = true
            Rebuild("bank")
            StartPolling()
        end
    end)
    EventBus:Register("BANKFRAME_CLOSED", function()
        bankOpen = false
        -- 银行关了：只收银行那几扇，并把暴雪框放开（停车是"我们接管"的那半边，
        -- 接管结束就该还回去 —— 留着 alpha 0 的框下次进银行前没人能看见它）。
        HideModeWindows("bank")
        ParkBlizzardBank(false)
        -- 背包那几扇窗放回去（原来这里一关就再也不回来了）。
        -- 暴雪框的显隐归暴雪管（停车不碰它），这里只管我们自己的窗口。
        if shown then
            Rebuild("bags")
        else
            for _, win in pairs(windows) do
                if ModeOf(win.catKey) == "bags" then win:Hide() end
            end
        end
    end)
end

function M:HandleCommand(rest)
    if rest == "pool" or rest == "pool reset" then
        -- 物品按钮池诊断：只读账本，不触发建钮。`pool reset` 清空峰值/跳过计数，
        -- 用于「清一轮 → 进战斗开背包 → 回城看账」这种复测。
        if rest == "pool reset" then
            poolShortfall = 0
            poolPeakActive = buttonActive
            ns:Print("[mui bags pool] 计数已清零（峰值=当前活跃，池空跳过=0）")
        end
        local target = WarmTarget()
        local idle = #buttonPool
        local combat = InCombat()
        ns:Print(("[mui bags pool] 已建=%d｜空闲=%d｜活跃=%d｜峰值=%d｜目标=%d（上限 %d）｜池空跳过=%d｜预热中=%s｜战斗中=%s")
            :format(buttonPoolCreated, idle, buttonActive, poolPeakActive, target, WARM_CAP,
                poolShortfall, tostring(warmRunning), tostring(combat)))
        local verdict
        if combat and idle == 0 then
            verdict = "战斗中且池里没有空闲件：此时任何新取件都会少画，脱战后自动补齐"
        elseif poolShortfall > 0 then
            verdict = ("池曾跳过 %d 次：若当时在战斗，说明预热未完成或池上限不足；脱战后会按当前格数重算补齐"):format(poolShortfall)
        elseif buttonPoolCreated < target then
            verdict = "预热尚未完成（分批进行中），脱战/当前帧结束后会继续"
        elseif target >= WARM_CAP then
            verdict = "状态正常，但目标已触顶 WARM_CAP：实际格数超过上限时不会继续预热"
        else
            verdict = "状态正常：空闲件可覆盖下一次取用"
        end
        ns:Print("[mui bags pool] 判读：" .. verdict)
        return true
    end
    if rest == "anchor" then
        -- 报障「追踪栏没有内容后背包停靠位置不对」的实机判据：分支 + 锚框几何 + 首扇窗锚点回读。
        local a = Setting("anchor") or {}
        local f = _G[a.frame]
        local shownNow = "读不出"
        if f and type(f.IsShown) == "function" then
            local ok, v = pcall(f.IsShown, f)
            if ok and Secrets.CanRead(v) then shownNow = tostring(Secrets.Bool(v, false)) end
        end
        local rect = "读不出"
        if f and type(f.GetRect) == "function" then
            local ok, l, b, w, h = pcall(f.GetRect, f)
            if ok then
                l, b, w, h = Secrets.Number(l), Secrets.Number(b), Secrets.Number(w), Secrets.Number(h)
                if l and b and w and h then rect = ("%.0f,%.0f %.0fx%.0f"):format(l, b, w, h) end
            end
        end
        local modOn = "读不出"
        if ns.IsModuleEnabled then
            local ok, v = pcall(ns.IsModuleEnabled, ns, "QuestTracker")
            if ok then modOn = tostring(v) end
        end
        local ui = _G.UIParent
        local sw = (ui and ui.GetWidth and ui:GetWidth()) or 0
        local sh = (ui and ui.GetHeight and ui:GetHeight()) or 0
        ns:Print(("[mui bags anchor] 锚框=%s｜side=%s｜x=%s y=%s｜框=%s｜IsShown=%s｜模块(QuestTracker)=%s")
            :format(tostring(a.frame), tostring(a.side), tostring(a.x or -18), tostring(a.y or -28),
                f and "有" or "无", shownNow, modOn))
        ns:Print(("[mui bags anchor] rect=%s｜屏幕=%.0fx%.0f｜判可用=%s｜上次排版=%s%s")
            :format(rect, sw, sh, tostring(TrackerUsable(f, a.frame)),
                lastLayout.branch or "还没排过",
                lastLayout.hiddenUsable and "（隐藏但几何有效）" or ""))
        for _, cat in ipairs(ORDERED) do
            local win = windows[cat.key]
            if win and win:IsShown() then
                local okp, p, r, rp, x, y = pcall(win.GetPoint, win, 1)
                local nm = "?"
                if r and type(r.GetName) == "function" then
                    local okn, n = pcall(r.GetName, r)
                    if okn and type(n) == "string" then nm = n end
                end
                if okp then
                    ns:Print(("[mui bags anchor] 首扇窗=%s｜锚点=%s→%s:%s 偏移=%s,%s｜拖过存档=%s")
                        :format(cat.key, tostring(p), nm, tostring(rp),
                            tostring(Secrets.Number(x) or "?"), tostring(Secrets.Number(y) or "?"),
                            WindowPosition(cat.key) and "是" or "否"))
                end
                break
            end
        end
        return true
    end
    if rest == "sort" then
        SortBagsNow()   -- 与标题行「整理」钮同一条路径；键盘/宏也能用
        return true
    end
    if rest == "currency" then
        ns:Print("[mui bags currency] 标题行货币显示 = "
            .. (Setting("currencyTitle") ~= false and "on" or "off") .. "（on|off 可切换）")
        ns:Print("[mui bags currency] 标题行图标模式 = "
            .. (Setting("currencyIcons") ~= false and "on" or "off")
            .. "（icons on|off 可切换；on = 图标 + 短数量，名称悬停可见）")
        return true
    end
    -- 两套排版各自一个开关，都写作废 key 后强制重画（key 带模式前缀，切换必生效）。
    if rest == "currency icons on" or rest == "currency icons off" then
        local on = (rest == "currency icons on")
        local db = ns:DB()
        db.bags = db.bags or {}
        db.bags.currencyIcons = on
        for _, win in pairs(windows) do win.currencyKey = nil end
        RefreshCurrencyTitles()
        ns:Print("[mui bags currency] 标题行图标模式 = " .. (on and "on" or "off")
            .. "（" .. (on and "图标 + 短数量，名称悬停可见" or "名称 + 完整数量") .. "）")
        return true
    end
    if rest == "currency on" or rest == "currency off" then
        local on = (rest == "currency on")
        local db = ns:DB()
        db.bags = db.bags or {}
        db.bags.currencyTitle = on
        for _, win in pairs(windows) do
            win.currencyKey = nil
            if not on then
                if win.currencyText then win.currencyText:Hide() end
                HideCurrencyCells(win)
            end
        end
        if on then RefreshCurrencyTitles() end
        ns:Print("[mui bags currency] 标题行货币显示 = " .. (on and "on" or "off"))
        return true
    end
    if rest == "hidebliz on" or rest == "hidebliz off" then
        -- 接管暴雪银行框的开关，**默认 on**（2026-11-06 作者拍板；依据 HANDOFF §8.57：空格已是
        -- 真 ItemButton、三向拖放逐格实测通过）。关掉的理由仍然是"要买栏位 / 换银行包"——
        -- 那两件事必须回到暴雪那块面（`C_Bank.PurchaseBankTab` 受限，我们不做）。
        -- ⚠ 写的是**显式布尔**：写 nil 等于删键，而默认值是 true，`off` 会被默认顶回来。
        local on = (rest == "hidebliz on")
        SetBankToolsSetting("hideBlizzardBank", on)
        if on then
            ParkBlizzardBank(bankDrawn > 0)
        else
            ParkBlizzardBank(false)
        end
        ns:Print(("[mui bags hidebliz] 接管暴雪银行框 = %s（画出 %d 件）%s")
            :format(tostring(on), bankDrawn or 0,
                on and "｜空格子已是真槽位（11-06），但**银行侧拖放未实机验证**；先拖一次再当结论"
                    or "｜暴雪银行框已放开，拖放可用（观感上两套并存）"))
        return true
    end
    if rest == "bank off" then
        -- 放开暴雪银行框（买栏位 / 换包要在它上面做），同时收我们的银行窗。
        CloseAllBags("bank")
        return true
    end
    if rest == "bank" then
        shown = true
        Rebuild("bank")
        StartPolling()
        return true
    end
    if rest == "probe" then
        -- ④：把"银行到底该扫哪个容器索引"这件事变成一条命令能打全的账。
        -- 逐索引只打**槽数**（读不出 = `-`），一行一个组，别刷长文（聊天框只留十几行）。
        local function slotsOf(index)
            local ok, v = pcall(C_Container.GetContainerNumSlots, index)
            local n = ok and Secrets.Number(v) or nil
            return n and tostring(n) or "-"
        end
        local groups = {
            "主页候选 " .. table.concat((function()
                local out = {}
                for _, i in ipairs(BANK_PAGE_CANDIDATES) do out[#out + 1] = i .. ":" .. slotsOf(i) end
                return out
            end)(), " "),
            "随身包 " .. table.concat((function()
                local out = {}
                for _, i in ipairs(BAGS_CARRIED) do out[#out + 1] = i .. ":" .. slotsOf(i) end
                out[#out + 1] = "5:" .. slotsOf(BAG_REAGENT)
                return out
            end)(), " "),
            "标签页 " .. table.concat((function()
                local out = {}
                for _, i in ipairs(BANK_TABS) do out[#out + 1] = i .. ":" .. slotsOf(i) end
                return out
            end)(), " "),
        }
        for _, line in ipairs(groups) do ns:Print("[bags.probe] " .. line) end

        -- 逐索引明细。11-04 在 12.1.5 实测出现不自洽：`标签页 6:98 7:98 …` 每格都报 98 槽，
        -- 可同一趟里"画出 136 件 · 空格 0"（7×98=686 格，空格该有 ~550）。光看槽数分不清
        -- `GetContainerNumSlots` 报的是不是这个索引自己的数据 ⇒ 同一趟里再把每个索引
        -- **实际取到的件数 / 空格数 / 拿不到表的格数**打出来，谁在说谎一眼可见。
        local detail = {}
        for _, bag in ipairs({ -1, -2, -3, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14 }) do
            local okN, n = pcall(C_Container.GetContainerNumSlots, bag)
            local slots = (okN and Secrets.Number(n)) or 0
            local items, empties, noInfo = 0, 0, 0
            local cap = slots > 120 and 120 or slots
            for slot = 1, cap do
                local okI, info = pcall(C_Container.GetContainerItemInfo, bag, slot)
                if not okI or type(info) ~= "table" then noInfo = noInfo + 1
                elseif info.itemID then items = items + 1
                else empties = empties + 1 end
            end
            detail[#detail + 1] = ("%d|槽%d 件%d 空%d 无表%d"):format(bag, slots, items, empties, noInfo)
        end
        ns:Print("[bags.probe] 逐索引（各截前 120 格）：" .. table.concat(detail, "  "))

        local bt = (Enum and Enum.BankType and Enum.BankType.Character) or 0
        local function num(fn, arg)
            if not (C_Bank and C_Bank[fn]) then return "无API" end
            local ok, v = pcall(C_Bank[fn], arg)
            local n = ok and Secrets.Number(v) or nil
            return n and tostring(n) or "-"
        end
        ns:Print(("[bags.probe] C_Bank(Character): 已购 %s / 上限 %s · 能用 %s · 能看 %s")
            :format(num("FetchNumPurchasedBankTabs", bt), num("FetchMaxNumBankTabs", bt),
                tostring(C_Bank and C_Bank.CanUseBank and pcall(C_Bank.CanUseBank, bt)),
                tostring(C_Bank and C_Bank.CanViewBank and pcall(C_Bank.CanViewBank, bt))))
        ns:Print(("[bags.probe] Enum.BankType=%s · Enum.BagIndex=%s · 暴雪框 BankFrame=%s / Warband=%s")
            :format(tostring(Enum and Enum.BankType ~= nil), tostring(Enum and Enum.BagIndex ~= nil),
                Skin:Need("BankFrame") and "有" or "✗",
                Skin:Need("WarbandBankFrame") and "有" or "✗"))
        ns:Print(("[bags.probe] 我们这侧：mode=%s · bankOpen=%s · shown=%s · 上次银行重绘：画出 %d 件 / 空格 %d")
            :format(tostring(activeMode), tostring(bankOpen), tostring(shown),
                bankDrawn or 0, bankFree or 0))

        -- P2.4（②A 保险）的**判据**，不看肉眼：我们的决定 + 暴雪框的实际状态。
        -- 决定 = bankDrawn>0 才接管；状态 = 每个框的 muted / alpha / 鼠标三件事。
        -- 真客户端上正确的组合只有两种：
        --   画出 0 件 → muted=false · alpha=1 · 鼠标开   （暴雪银行照旧能用）
        --   画出 >0 件 → muted=true · alpha=0 · 鼠标关   （我们的窗顶上，且必须看得见东西）
        -- 出现「画出 0 件 + muted=true」就是 P0：我们把一个空框藏起来了。
        for _, frame in ipairs(BankFrameCandidates()) do
            local label = Widget:FrameLabel(frame)
            local muted = (type(Widget.IsMuted) == "function") and Widget:IsMuted(frame) or false
            local okA, alpha = pcall(function() return frame:GetAlpha() end)
            local okM, mouse = pcall(function() return frame:IsMouseEnabled() end)
            local okS, vis = pcall(function() return frame:IsShown() end)
            ns:Print(("[bags.probe]   %s：接管=%s · alpha=%s · 鼠标=%s · IsShown=%s")
                :format(label, tostring(muted),
                    okA and tostring(alpha) or "读不出",
                    okM and tostring(mouse) or "读不出",
                    okS and tostring(vis) or "读不出"))
        end
        local verdict
        -- 第一分叉必须是"接管开关 + 银行现在开没开"，不是上一次重绘的计数：11-04 实测就是
        -- 拿陈旧的 `bankDrawn>0` 当现状，印出"应当接管"而同一行观测写着 `接管=false`。
        -- 开关**默认 on**（11-06 作者拍板）；这一支覆盖的是"玩家显式关掉"。
        if not (Setting("hideBlizzardBank") and true or false) then
            verdict = "接管开关被**显式关掉**（默认是 on）→ 不该接管：暴雪银行框照旧可见可用，"
                .. "买栏位 / 换银行包就在它上面做。想要单套观感：`/mui bags hidebliz on`"
                .. "（11-06 起空格已是真槽位，三条拖放已实测通过）。"
        elseif not bankOpen then
            verdict = "接管开着但银行没开 → 不该接管：每行都该是 接管=false · alpha=1"
                .. "（IsShown 归暴雪自己，不是判据）"
        elseif (bankDrawn or 0) > 0 then
            verdict = "银行开着且画出物品 → 应当接管（暴雪框 alpha 0 + 关鼠标）；"
                .. "若我们的窗里没东西 = 索引对了但渲染断了"
        else
            verdict = "银行开着但一件都没画出 → **不该接管**：每行都该是 接管=false · alpha=1；"
                .. "若开着 hidebliz 却写着 接管=true 就是 P0（空框被藏起来），当场 `/mui bags hidebliz off`"
        end
        ns:Print("[bags.probe] 判读：" .. verdict)
        return true
    end
    if rest == "layout" then
        -- 重叠 / 面板看不见的报告器：几何全部实测，不靠肉眼推断。
        -- 每扇窗打 `左右上下 + 是否显示 + 是否被拖过`，再两两判横竖重叠；
        -- 折叠面板单独一行（显示状态 + 矩形 + 子控件数量 —— "按钮看不到"要分清是没建、
        -- 还是建了但被别的窗压住/在屏外）。
        local rects = {}
        for key, win in pairs(windows) do
            if win:IsShown() then
                -- ⚠ `GetRect()` 返回的是 **left, bottom, width, height**，不是 L/R/T/B。
                -- 第一版当四角来打，于是"同一列 14 扇窗 left 全等于 1032"看着像 bug、
                -- 其实那是正常的列 x，而"R"是 bottom —— 报告自己在骗人。这里换算成真四角。
                local ok, l, btm, w, h = pcall(function() return win:GetRect() end)
                if ok and type(l) == "number" then
                    rects[#rects + 1] = { key = key, l = l, r = l + (w or 0),
                        b = btm, t = btm + (h or 0), w = w, h = h,
                        dragged = WindowPosition(key) and true or false,
                        strata = select(2, pcall(function() return win:GetFrameStrata() end)) }
                end
            end
        end
        table.sort(rects, function(a, b) return a.key < b.key end)
        ns:Print(("[bags.layout] mode=%s bankOpen=%s shown=%s · 显示中的窗 %d 扇")
            :format(tostring(activeMode), tostring(bankOpen), tostring(shown), #rects))
        for _, a in ipairs(rects) do
            ns:Print(("  %-16s 左%.0f 右%.0f 下%.0f 上%.0f（%.0fx%.0f）拖过=%s strata=%s")
                :format(a.key, a.l, a.r, a.b, a.t, a.w or 0, a.h or 0,
                    tostring(a.dragged), tostring(a.strata)))
        end
        for i = 1, #rects do
            for j = i + 1, #rects do
                local a, b = rects[i], rects[j]
                -- 纵向重叠 = "a 的底在 b 的顶之下" **且** "b 的底在 a 的顶之下"。
                -- 上一版写成 `a.b > b.t`（那是"分离"的条件），于是把 14px 的合法间距
                -- 全报成重叠，打出来的纵向数是负数 —— 负数就是间隙，一眼该识别出来。
                local hz = a.l < b.r and b.l < a.r
                local vt = a.b < b.t and b.b < a.t
                local ox = hz and (math.min(a.r, b.r) - math.max(a.l, b.l)) or 0
                local oy = vt and (math.min(a.t, b.t) - math.max(a.b, b.b)) or 0
                if hz and vt and ox > 0 and oy > 0 then
                    ns:Print(("  ⚠ 重叠 %s × %s：横向 %.0fpx · 纵向 %.0fpx"):format(
                        a.key, b.key, ox, oy))
                end
            end
        end
        -- 「剩余空间」那一行的自检（11-04 作者实测：拾取正常、光标能带物品、落进暴雪框能成，
        -- 只有我们自己的空位不收货）。三种可能各有各的证据，光看"落不下去"分不出来：
        --   ① 空位根本没建出来（Scan 没收到坐标 / free 窗没显示）；
        --   ② 建出来了但身份没喂对（GetBagID / GetID 不是那个 (bag,slot)）；
        --   ③ 建出来也对了，但模板的 OnReceiveDrag 没挂上（被我们的脚本覆盖掉）。
        local function try(obj, method)
            -- 注意取方法要用**点号**（`fb:GetBagID and ...` 是语法错，上一笔就是这么炸的）。
            -- 也不能写 `return ok and v or nil`：**v=false 会被吞成 nil**（11-04 第三次同类错，
            -- 窗明明关着却报"显示=nil"，读的人以为方法没实现）。只有 pcall 失败才返回 nil。
            if not obj or type(obj[method]) ~= "function" then return nil end
            local ok, v = pcall(obj[method], obj)
            if not ok then return nil end
            return v
        end
        for _, key in ipairs({ FREE_CAT.key, "bank:" .. FREE_CAT.key }) do
            local fw = windows[key]
            if fw then
                local first = fw.buttons and fw.buttons[1]
                local fb = first and Marked(first, "itemBtn")
                local recv
                if fb and type(fb.GetScript) == "function" then
                    local okS, f = pcall(fb.GetScript, fb, "OnReceiveDrag")
                    recv = okS and f or nil
                end
                ns:Print(("  空位窗[%s] 显示=%s · 按钮 %d 个 · 首格 bag=%s slot=%s 鼠标=%s 显示=%s OnReceiveDrag=%s · bagID字段=%s")
                    :format(key, tostring(try(fw, "IsShown")), (fw.buttons and #fw.buttons) or 0,
                        tostring(try(fb, "GetBagID")), tostring(try(fb, "GetID")),
                        tostring(try(fb, "IsMouseEnabled")), tostring(try(fb, "IsShown")),
                        recv and "挂了" or "无",
                        -- nil = 还在靠 `GetParent():GetID()` 兜底；有值 = SetBagID 的属性链走通了
                        fb and tostring(rawget(fb, "bagID")) or "无按钮"))
            else
                ns:Print(("  空位窗[%s]：没建过（本会话没进过这一侧）"):format(key))
            end
        end
        -- 标题行动作钮（2026-11-06 起：原「包裹管理」面板已删，两个动作搬到这里）。
        -- 判据 = 钮在、显、可点、且挂在 `bank:free` 这扇窗上（不是别处）。
        if bankDepositBtn and bankTabBtn then
            local function btnLine(label, b)
                local okR, l2, btm2, w2, h2 = pcall(function() return b:GetRect() end)
                return ("  %s：显示=%s · 鼠标=%s · 父=%s · 左%.0f 右%.0f 下%.0f 上%.0f")
                    :format(label, tostring(try(b, "IsShown")), tostring(try(b, "IsMouseEnabled")),
                        tostring(b:GetParent() == bankFreeWin and "bank:free" or "别处"),
                        okR and l2 or 0, okR and (l2 + (w2 or 0)) or 0,
                        okR and btm2 or 0, okR and (btm2 + (h2 or 0)) or 0)
            end
            ns:Print(btnLine("标题钮「一键存入」", bankDepositBtn))
            ns:Print(btnLine("标题钮「栏位管理」", bankTabBtn))
        else
            ns:Print("  标题行动作钮：还没创建（本会话没进过银行侧）")
        end
        return true
    end
    if rest == "refresh" then
        -- 显式刷新：事件缺口时的手动兜底（也供其它模块调用 M:Refresh()）。
        self:Refresh()
        return true
    end
    self:Toggle()
    return true
end

--- 公开刷新入口：显式触发重扫（② 层）。窗口没开时是 no-op。
function M:Refresh()
    if not shown then return end
    bagSig, bankSig = nil, nil
    Rebuild("bags")
    if bankOpen then Rebuild("bank") end
end

--- 只重画标题行（配置面板 / 命令切图标模式时用），不碰格子布局。
function M:RefreshCurrencyTitles()
    for _, win in pairs(windows) do win.currencyKey = nil end
    RefreshCurrencyTitles()
end

function M:SetEnabled(enabled)
    if not enabled then
        StopPolling()
        for _, win in pairs(windows) do win:Hide() end
        shown = false
        bagsVisualOpen = false
        -- 模块关掉：取回停车（alpha 1 + 鼠标还回去），玩家继续用原生背包 / 银行。
        -- 守卫这时会因为 IsModuleEnabled 为假而停手。
        ParkBlizzardBags(false)
        ParkBlizzardBank(false)
    else
        ParkBlizzardBags(true)
        StartBlizzardGuard()
        EnsureWarmPool()
    end
end

ns:Register("Bags", M)

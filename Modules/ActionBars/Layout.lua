-- Modules/ActionBars/Layout.lua
-- P4.5c：条体排版 / 锚点 / 姿态默认锚 / 收养判定 / 内容重画。
-- 必须排在所有 ActionBars 子文件之前：Bindings/Range/Stance/Create/PetBar 在加载期接走这些函数。
local ADDON_NAME, ns = ...
local AB = ns.AB
if not AB then return end
local Locked = AB.ProtectedLocked
local ButtonSize = AB.ButtonSize
local Spacing = AB.Spacing
local BUTTONS_PER_BAR = AB.BUTTONS_PER_BAR
local Anchor = AB.Anchor
local StoredPosition = AB.StoredPosition
local BarCount = AB.BarCount
local bars = AB.bars
local UpdateButtonContent = AB.UpdateButtonContent
local SlotOf = AB.SlotOf

local function LayoutBar(bar)
    if Locked() then return end

    local size    = ButtonSize()
    local spacing = Spacing()
    local perRow  = bar.def.perRow or BUTTONS_PER_BAR
    local count   = #bar.buttons
    if count == 0 then return end

    local columns = math.min(count, perRow)
    local rows    = math.ceil(count / perRow)

    for index, button in ipairs(bar.buttons) do
        local column = (index - 1) % perRow
        local row    = math.floor((index - 1) / perRow)
        button:ClearAllPoints()
        button:SetSize(size, size)
        button:SetPoint("TOPLEFT", bar.frame, "TOPLEFT",
            column * (size + spacing), -row * (size + spacing))
    end

    bar.frame:SetSize(
        columns * size + math.max(columns - 1, 0) * spacing,
        rows * size + math.max(rows - 1, 0) * spacing)
end

local function PositionBar(bar)
    Anchor(bar.frame, StoredPosition(bar.def, bar.def.key), bar.def)
end

--- 姿态条贴在"当前最上面那条"的顶边。
--- 默认锚在 `Bar3`，但玩家把「显示动作条数量」开到 4 组以上时，`Bar4` 会长在**同一个 y** ——
--- 两条直接叠在一起。实机症状（2026-10-26）：点在姿态格上，命中的却是 bar4 的拖放接住器
--- （level 70，压在姿态条 67 之上），于是"点姿态放出动作条第 1 格"。条数是活的，所以每次排布
--- 都按当前最高的一条重算一次默认锚点；玩家自己拖过的位置存在 `positions` 里，优先级更高，不受影响。
local function SyncStanceAnchor()
    local bar = bars.BarStance
    if not bar or not bar.def then return end
    bar.def.relativeTo = "Bar" .. math.max(1, math.min(BarCount(), 8))
end

--- 这条是不是"收养暴雪按钮"的条（宠物 / 姿态）：图标、冷却、选中态全由暴雪自己刷，
--- 我们的图标/冷却/绑定/翻页那几套循环必须绕开它们（否则会读到错的槽位，把原生冷却清掉）。
local function IsAdopted(bar)
    return bar and bar.def and (bar.def.pet or bar.def.stance) or false
end

local function RefreshBar(bar)
    -- 宠物条 / 姿态条是收养来的暴雪按钮：图标/冷却/自动施法提示/选中态由暴雪自己刷新，我们不碰。
    if IsAdopted(bar) then return end
    for index, button in ipairs(bar.buttons) do
        UpdateButtonContent(button, SlotOf(button, bar, index))
    end
end

AB.LayoutBar = LayoutBar
AB.PositionBar = PositionBar
AB.SyncStanceAnchor = SyncStanceAnchor
AB.IsAdopted = IsAdopted
AB.RefreshBar = RefreshBar

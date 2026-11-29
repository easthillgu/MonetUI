-- Modules/ActionBars/Range.lua
-- P4.3：从 ActionBars.lua 原样搬出的距离检测与翻页看守。排在 ActionBars.lua 之后，靠 ns.AB 取共享件。
local ADDON_NAME, ns = ...
local AB = ns.AB
if not AB then return end

local GetFFD      = AB.GetFFD
local bars        = AB.bars
local IsAdopted   = AB.IsAdopted
local RefreshBar  = AB.RefreshBar
local Secrets     = ns.Secrets
local Scheduler   = ns.Scheduler
local EventBus    = ns.EventBus

-- ---------------------------------------------------------------------------
-- 目标距离检测：超出施法距离的按钮变暗（2026-10-30 玩家要求）
--
-- 答案优先用 ACTION_RANGE_CHECK_UPDATE 的**载荷**（slot, isInRange, checksRange ——
-- 本地快照 docs/api 里这条事件就带这三个参数）：受限环境里 C_ActionBar.IsActionInRange
-- 回给我们的是机密布尔，只能"保留上次"，客户端都把结果推到门口了再不接，这一层等于
-- 在战斗里从不生效。载荷也是机密 → 同样保留上次（不猜）。
-- checksRange 为假 = 这个动作本来就不检查距离（buff / 无目标技能）→ 按"在范围内"处理。
-- 槽位来自我们自己画的 slot（`Marked(button,"slot")`），**不读**安全属性 action。
-- 收养来的宠物/姿态按钮不参与：暴雪自己的按钮本来就会做距离着色。
-- ---------------------------------------------------------------------------
-- 超出距离时图标的顶点色（灰色压暗，不上色相）。
-- 0.45 → 0.20（2026-11-02 玩家定 C 档）：按图标亮度算落点，亮图标 115→51、中 80→36、
-- 暗 52→25、很暗 29→13（8bit）。再往下到 0.12 时最暗那档只剩 8/255，和空槽那块纯黑 well
-- 分不开，读起来会变成"这格没放东西"而不是"够不着"——0.20 是还留得住形状的下限。
local RANGE_DIM = 0.20

-- EnableActionRangeCheck 一开就是整场，客户端每帧多算一格，所以两条纪律：
--   * 只给**我们真正画出来的槽**开（EnsureRangeCheck 只在遍历到已登记的 slot 时调）；
--   * 模块停用时整批归还（ReleaseRangeChecks，由 SetEnabled(false) 调）。
local rangeCheckEnabled = {}

local function SetClientRangeCheck(slot, enable)
    local api = _G.C_ActionBar
    if not api or type(api.EnableActionRangeCheck) ~= "function" then return end
    pcall(api.EnableActionRangeCheck, slot, enable)
end

--- 让客户端把这一格的进出距离推给我们（ACTION_RANGE_CHECK_UPDATE）。
local function EnsureRangeCheck(slot)
    if rangeCheckEnabled[slot] then return end
    rangeCheckEnabled[slot] = true
    SetClientRangeCheck(slot, true)
end

local function ReleaseRangeChecks()
    for slot in pairs(rangeCheckEnabled) do
        rangeCheckEnabled[slot] = nil
        SetClientRangeCheck(slot, false)
    end
end

--- 把某个按钮的变暗状态写成 outOfRange。只在状态真的变了时才动顶点色。
local function ApplyRangeTint(button, outOfRange)
    local icon = button and button.icon
    if not icon or not icon.SetVertexColor then return end
    if GetFFD(button).rangeDim == outOfRange then return end
    GetFFD(button).rangeDim = outOfRange
    if outOfRange then
        pcall(icon.SetVertexColor, icon, RANGE_DIM, RANGE_DIM, RANGE_DIM)
    else
        pcall(icon.SetVertexColor, icon, 1, 1, 1)
    end
end

--- 读一次距离：true = 超出距离；nil = 读不到（机密 / 没有 API），调用方保留上次。
--- **IsSecret 必须排在任何比较之前**（AGENTS：机密值一律不比较）：`raw == nil` 写在
--- `issecretvalue` 前面，受限环境里这一句本身就是一次被拦的比较 →
--- `ADDON_ACTION_BLOCKED MonetUI UNKNOWN()`（2026-10-30 实机 ×8 的嫌疑点）。
local function IsOutOfRange(slot)
    local api = _G.C_ActionBar
    if not api or type(api.IsActionInRange) ~= "function" then return nil end
    local ok, raw = pcall(api.IsActionInRange, slot)
    if not ok then return nil end
    if Secrets.IsSecret(raw) then return nil end        -- 机密：保留上次
    if raw == nil then return false end                 -- 不检查距离
    if raw == false or raw == 0 then return true end
    return false
end

--- 把一个判定落到所有画上这个槽的按钮（同槽位可能出现在多条条上：各条页号不同）。
local function ApplyRangeToSlot(slot, outOfRange)
    for _, bar in pairs(bars) do
        if not IsAdopted(bar) then
            for _, button in ipairs(bar.buttons) do
                if GetFFD(button).slot == slot then
                    ApplyRangeTint(button, outOfRange)
                end
            end
        end
    end
end

--- 全量重算：目标变化 / 可用性变化 / 换区域时用（事件驱动，不是每帧）。
local function RefreshRanges()
    local api = _G.C_ActionBar
    if not api or type(api.IsActionInRange) ~= "function" then return end

    -- 没有目标时不动：这时敌对技能普遍报"不在范围"，一律变暗会把整条压灰
    -- （暴雪自己的表现也不是这样）。
    local okExists, exists = pcall(_G.UnitExists, "target")
    local hasTarget = okExists and Secrets.Bool(exists, true) or false

    for _, bar in pairs(bars) do
        if not IsAdopted(bar) then
            for _, button in ipairs(bar.buttons) do
                local slot = GetFFD(button).slot
                if slot then
                    EnsureRangeCheck(slot)
                    if not hasTarget then
                        ApplyRangeTint(button, false)
                    else
                        local out = IsOutOfRange(slot)
                        if out ~= nil then ApplyRangeTint(button, out) end
                    end
                end
            end
        end
    end
end

-- 一次换目标能推几十条事件，所以都攒到 0.1 秒后一起结算：逐槽的判定记在 rangeSlots，
-- 需要整条重算的置 rangeAll（它本来就会把每一格重新读一遍，逐槽的可以作废）。
local rangeQueued = false
local rangeAll = false
local rangeSlots = {}

local function FlushRanges()
    rangeQueued = false
    local all, slots = rangeAll, rangeSlots
    rangeAll, rangeSlots = false, {}
    if all then
        RefreshRanges()
        return
    end
    for slot, out in pairs(slots) do
        ApplyRangeToSlot(slot, out)
    end
end

local function ScheduleRanges()
    if rangeQueued then return end
    rangeQueued = true
    if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
        C_Timer.After(0.1, FlushRanges)
    else
        FlushRanges()
    end
end

--- 整条重算：目标变化 / 可用性变化 / 槽位内容变化 / 换区域时用。
local function QueueRanges()
    rangeAll = true
    ScheduleRanges()
end

--- 单槽更新：判定直接用事件载荷，不再回头读 API（读了在受限环境也是机密值）。
local function QueueRangeFor(slot, outOfRange)
    if rangeAll then return end
    rangeSlots[slot] = outOfRange
    ScheduleRanges()
end

-- 页号是**客户端**写的：状态驱动每 0.2 秒才结算一次，然后 _onstate-page 片段把
-- 新页号写进条自己的 "actionpage" 属性。我们的事件（翻页 / 槽位变化）发生在
-- 结算之前或之后都说不准，中间那一小段时间按钮显示的还是旧页的图标。
-- 所以这里盯一次 actionpage：变了就重画（每 0.2 秒读 8 个属性，很便宜）。
local pageSubId

local function WatchPages(show)
    if show then
        if not pageSubId then
            pageSubId = Scheduler:Every(200, function()
                for _, bar in pairs(bars) do
                    local page = tonumber(bar.frame:GetAttribute("actionpage")) or bar.def.page
                    if page ~= bar.page then
                        bar.page = page
                        RefreshBar(bar)
                    end
                end
            end, "动作条:翻页看守")
        end
    else
        if pageSubId then Scheduler:Unregister(pageSubId); pageSubId = nil end
    end
end

--- 距离事件注册：整段留在 Range.lua，ActionBars.lua 只调一次入口。
--- ACTION_RANGE_CHECK_UPDATE 的载荷就是答案（slot, isInRange, checksRange），
--- 直接结算这一格；重读 API 在受限环境只会拿到机密值（等于战斗里永不更新）。
function AB.RegisterRangeEvents()
    EventBus:Register("ACTION_RANGE_CHECK_UPDATE", function(_, slot, isInRange, checksRange)
        if type(slot) ~= "number" then return end
        if Secrets.IsSecret(slot) then return end       -- 先挡机密：下面要用它当表键、要比较
        if not rangeCheckEnabled[slot] then return end        -- 不是我们开的，忽略
        if Secrets.IsSecret(isInRange) or Secrets.IsSecret(checksRange) then return end
        -- checks=false = 这一格现在**不**检查距离（换目标 / 无目标技能最常见）→ 必须回白。
        -- 以前这里是 return，实机载荷 `slot=1 inRange=false checks=false` 就是一次"说清
        -- 楚了不检查、我们却没退暗"，上一次的超距状态会一直挂着。
        if checksRange == false then QueueRangeFor(slot, false) return end
        if isInRange == nil then QueueRanges() return end      -- 载荷没有这一项：退回整条重算
        QueueRangeFor(slot, not isInRange)
    end)
    -- 这几个事件没有逐槽载荷（或压根没有槽位参数），整条重算一次；
    -- ACTIONBAR_UPDATE_USABLE / PLAYER_ENTERING_WORLD 不在这儿，它们走 SLOT_EVENTS →
    -- UpdateAll，UpdateAll 末尾已经排了一次重算，别登记三遍。
    for _, event in ipairs({
        "SPELL_UPDATE_USABLE", "UPDATE_BONUS_ACTIONBAR", "PLAYER_TARGET_CHANGED",
    }) do
        EventBus:Register(event, QueueRanges)
    end
end

--- 模块停用：客户端那侧一开整场，这里整批归还并清掉攒批状态，
--- 免得排队中的 0.1 秒回调在关条之后还去改图标顶点色。
function AB.ClearRangeQueue()
    ReleaseRangeChecks()
    rangeAll, rangeSlots = false, {}
end

AB.QueueRanges        = QueueRanges
AB.QueueRangeFor      = QueueRangeFor
AB.WatchPages         = WatchPages
AB.ReleaseRangeChecks = ReleaseRangeChecks

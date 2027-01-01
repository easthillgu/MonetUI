-- Utils/Skin.lua -- Blizzard-panel skinning primitives: fade the original art, hang a Monet backplate under the frame, restyle the controls.
-- Two rules: defensive (a missing frame / method / template skips that step, nothing raises) and reversible (every
-- mutation is recorded for Skin:Rollback; our own objects are only hidden).
-- Never SetScript / SetParent / SetShown / Hide on a Blizzard frame -- that taints protected UI and breaks Edit Mode; all hover handling is polled (Widget:HoverWatch / PollWatch).

local ADDON_NAME, ns = ...


-- 旁表标记：**绝不往暴雪的框体 / 贴图 / 字体串上写字段** —— 本客户端把“插件写过字段的对象”判成脏的（issecurevariable 为 false 后暴雪自己的 OnUpdate 就报 secret value / anchor family），一律走 ns:Mark / ns:Marked。
local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end

local Color    = ns.Color
local Media    = ns.Media
local Widget   = ns.Widget
local EventBus = ns.EventBus
local Scheduler = ns.Scheduler
local Secrets  = ns.Secrets

local Skin = {}
ns.Skin = Skin

Skin.undo      = {}    -- ordered list of restore closures
Skin.recording = false

--- Record a closure that undoes one mutation (only while recording).
function Skin:Record(restore)
    if self.recording and type(restore) == "function" then
        self.undo[#self.undo + 1] = restore
    end
end

function Skin:BeginRecord()
    self.undo = {}
    self.recording = true
end

--- 给 MonetUI 自己的控件换肤时临时退出录制：否则我们的勾贴图 / 底衬会被记进 undo 与 added，关掉 Skins 时被 Rollback / HideAdded 藏掉。
function Skin:WithoutRecording(fn)
    local was = self.recording
    self.recording = false
    local ok, err = pcall(fn)
    self.recording = was
    if not ok then error(err, 0) end
end

--- Replay every recorded undo, newest first, then stop recording.
function Skin:Rollback()
    for i = #self.undo, 1, -1 do
        pcall(self.undo[i])
    end
    self.undo = {}
    self.recording = false
end

-- Frames/textures we created: hidden on rollback, shown again on re-apply -- the skin code caches them on the Blizzard frame, so they are built once and merely toggled.
-- 弱键集合：暴雪换掉 LoD 窗口后旧子件不该继续把整棵子树钉在内存里（也不留数字键哨兵，曾堆到几万项）。
Skin.added = setmetatable({}, { __mode = "k" })
-- 同一个对象反复 Track 不能进两遍；撤销时按对象销账。弱键不拦住垃圾回收。
local trackedFrames = setmetatable({}, { __mode = "k" })

-- Only while recording: things built for a Blizzard window belong to the skin and hide with it, while helpers called
-- for the addon's own frames (the config panel) must not join that rollback list.
function Skin:Track(frame)
    if frame and self.recording and not trackedFrames[frame] then
        trackedFrames[frame] = true
        self.added[frame] = true
    end
    return frame
end

--- 从名册里摘掉一个对象（Rollback 的 undo 里用）。
function Skin:Untrack(frame)
    if not frame then return end
    trackedFrames[frame] = nil
    self.added[frame] = nil
end

function Skin:ShowAdded()
    for frame in pairs(self.added) do
        if frame.SetShown then pcall(frame.SetShown, frame, true) end
    end
end

function Skin:HideAdded()
    for frame in pairs(self.added) do
        if frame.SetShown then pcall(frame.SetShown, frame, false) end
    end
end

-- Colour changes the Widget theme registration cannot see (a Blizzard texture we recoloured, a thumb we drew ourselves):
-- panels push a refresh closure and the Skins module runs them whenever the theme changes.
Skin.tinters = {}
-- 有 owner 的回调按对象去重：同一扇窗反复开关不会在 RefreshThemes 里堆旧闭包。
local tinterOwners = setmetatable({}, { __mode = "k" })
local TINTER_CLEARED = function() end

--- owner 可选：传了按对象登记（返回带 Cancel 的句柄），撤销只清 fn 保留槽号，数组长度不随开关次数增长。
function Skin:OnTheme(fn, owner)
    if type(fn) ~= "function" then return fn end
    local index = #self.tinters + 1
    if owner then
        local previous = tinterOwners[owner]
        if previous and previous.index and self.tinters[previous.index] then index = previous.index end
        tinterOwners[owner] = { index = index, fn = fn }
    end
    self.tinters[index] = fn
    if not owner then return fn end
    return {
        Cancel = function()
            if self.tinters[index] == fn then self.tinters[index] = TINTER_CLEARED end
            local rec = tinterOwners[owner]
            if rec and rec.fn == fn then tinterOwners[owner] = { index = index } end
        end,
    }
end

--- Rollback 的 undo 里调用：摘掉某个对象名下的主题回调（留空槽哨兵，数组仍连续）。
function Skin:ClearTintersFor(owner)
    local rec = owner and tinterOwners[owner]
    if not rec then return end
    if self.tinters[rec.index] == rec.fn then self.tinters[rec.index] = TINTER_CLEARED end
    tinterOwners[owner] = { index = rec.index }   -- 保留槽位，等下次 Apply 复用
end

function Skin:RefreshThemes()
    for i = 1, #self.tinters do
        pcall(self.tinters[i])
    end
end

EventBus:Register("MONETUI_THEME_CHANGED", function()
    Skin:RefreshThemes()
    Skin:RefreshSheens()
    Skin:RefreshWellRules()
end)

-- --------------------------------------------------------------------------- 美化对象确认：每次"找一个暴雪对象"都走 `Skin:Need`（
-- 解析与记账同一次动作），账本记**实际发生过的查找**，名字写错从"静默跳过"变成"一行 ✗"。只存字符串和计数、**不存对象引用**（缓存旧对象就是"美化没生效"）。
-- ---------------------------------------------------------------------------

Skin.targets = {}   -- [scope] = { [path] = { hits = n, misses = n } }
Skin.scope  = nil   -- 当前作用域（一张面板 / 一个模块），没有就记在 "_" 名下

--- 某作用域某条路径的账本行（没有就建）。
function Skin:Ledger(scope, path)
    local byPath = self.targets[scope]
    if not byPath then
        byPath = {}
        self.targets[scope] = byPath
    end
    local led = byPath[path]
    if not led then
        led = { hits = 0, misses = 0 }
        byPath[path] = led
    end
    return led
end

--- 在 scope 名下跑 fn，fn 里的 Need 全记到它那里；出错原样抛回调用方（谁 pcall 谁负责报）。
function Skin.With(scope, fn, ...)
    if type(fn) ~= "function" then return nil end
    local outer = Skin.scope
    Skin.scope = scope
    local ok, a, b = pcall(fn, ...)
    Skin.scope = outer
    if not ok then error(a, 0) end
    return a, b
end

--- 是不是"能挂子件"的 ScriptObject：`Need` 命中的不一定是框体（老窗口名可能已变成表 / 函数，交给 CreateFrame 会抛 `Usage: CreateFrame(...)`，一个名字带走整面板）。判定用 GetObjectType 而非 type()。
function Skin:IsScriptObject(obj)
    if obj == nil then return false end
    if type(obj) ~= "table" and type(obj) ~= "userdata" then return false end
    if type(obj.GetObjectType) ~= "function" then return false end
    local ok, kind = pcall(obj.GetObjectType, obj)
    return ok and kind ~= nil
end

--- 一次性提示（同一 topic 只打一次）：Apply 会被三个事件反复触发，不打一次就是几十条同文案。
local warned = {}
-- 提示历史（`/mui report` 用）：有界环 12 条，只存字符串不存对象引用（聊天框会滚掉、DB 里没有）。
local warnRing, WARN_RING_MAX = {}, 12
local function rememberWarn(topic, message)
    warnRing[#warnRing + 1] = { topic = topic, message = message }
    if #warnRing > WARN_RING_MAX then table.remove(warnRing, 1) end
end

--- 本会话打过的所有一次性提示（副本，调用方随便读；`/mui report` 用它）。
function Skin:WarnRing()
    local out = {}
    for i = 1, #warnRing do out[i] = { topic = warnRing[i].topic, message = warnRing[i].message } end
    return out
end

function Skin:WarnOnce(topic, message)
    if warned[topic] then return end
    warned[topic] = true
    rememberWarn(topic, message)
    -- 发布版静默：这些是开发期的名单/换皮自检提示，账本照样记、/mui report 在本地仍能读。
    ns:DevPrint(message)
end

--- 确认并取回一个美化对象：`"CharacterFrame"`，或 `"Minimap.Buttons.DragonkinComp"` 这样的点路径。
--- 取不到就记一次 miss 并返回 nil —— 调用方照旧"缺了就跳过那一步"，但缺什么从此可查。
function Skin:Need(path)
    local obj = ns.ResolveObject(path)
    local led = self:Ledger(Skin.scope or "_", path)
    if obj == nil then
        led.misses = led.misses + 1
        return nil
    end
    led.hits = led.hits + 1
    -- 顺手记下它**到底是什么**（函数 / 表 / Mixin 表）：只写"不是框体"会让读者分不清"本来就在探函数"和"真名写错了"。
    if led.shape == nil then
        if not self:IsScriptObject(obj) then
            local kind = type(obj)
            if kind == "table" and type(obj.GetName) == "function" and type(obj.GetObjectType) == "function" then
                kind = "Mixin 表"
            end
            led.shape = "notObject:" .. kind
        else
            led.shape = "frame"
        end
    end
    return obj
end

--- 把"对象 / 对象名 / 它们的列表"统一成列表，名字一律过 Need（取不到的直接不进列表）。
function Skin:AsList(spec)
    if spec == nil then return {} end
    if type(spec) == "string" then return { self:Need(spec) } end
    if type(spec) == "table" then
        if spec[1] ~= nil then
            -- 紧凑追加：按原下标会留空洞，Lua 的 `#` 遇空洞可能截断 —— 一个错名字会带走后面全部控件。
            local out = {}
            for i = 1, #spec do
                local item = spec[i]
                local obj = type(item) == "string" and self:Need(item) or item
                if obj then out[#out + 1] = obj end
            end
            return out
        end
        return { spec }     -- 单个对象（框体在 Lua 眼里就是 table）
    end
    return {}
end

--- 这个作用域跑过查找吗？（诊断用它决定是读账本还是退回声明名单）
function Skin:HasScope(scope)
    local byPath = self.targets[scope]
    if not byPath then return false end
    for _, led in pairs(byPath) do
        if led.hits > 0 or led.misses > 0 then return true end
    end
    return false
end

--- 打印一个作用域的账本行，返回（存在数, 缺失数）。
--- 缺失名单**分行打**：`print` 一行只吃 255 字符，塞满会被截掉尾巴、看着像"这个名字不存在"。
--- 账本里的怪形状标记是 `notObject:<类型>`，按前缀认（兼容只写 "notObject" 的旧记录）。
local function OddShape(led)
    return type(led.shape) == "string" and led.shape:find("^notObject") ~= nil
end

--- 报名字时带上它到底是什么：`…（函数）` = 我们本来就在探函数，`…（Mixin 表）` = 真名写错、框体另有其名。
local function OddLabel(path, led)
    local kind = type(led.shape) == "string" and led.shape:match("^notObject:(.+)$") or nil
    if not kind then return path end
    if kind == "function" then kind = "函数"
    elseif kind == "table" then kind = "表" end
    return ("%s（%s）"):format(path, kind)
end

function Skin:ReportScope(scope)
    local byPath = self.targets[scope]
    if not byPath then return 0, 0 end
    local missing, found, odd = {}, 0, {}
    for path, led in pairs(byPath) do
        if led.hits > 0 then
            found = found + 1
            -- 命中了但不是框体：这类不会 miss 却会让 CreateFrame / GetRegions 抛，必须单独列出，否则只报"全绿"。
            if OddShape(led) then odd[#odd + 1] = OddLabel(path, led) end
        else
            missing[#missing + 1] = path
        end
    end
    if found == 0 and #missing == 0 then return 0, 0 end
    if #missing == 0 then
        ns:Print(("|cffffb75c⚠|r [%s] %d 个对象存在，其中 %d 个不是框体"):format(scope, found, #odd))
    else
        table.sort(missing)
        -- 「缺失」= ① 本客户端确实没这个名字 **或** ② 属 LoD 包 / 还没被造出来，别当缺陷数读。
        -- 11-04 实机：登录当拍 227 缺失里，对撞 1.60 FrameXML 后一半以上有名字能对上。
        ns:Print(("|cffff6b6b✗|r [%s] %d 存在 / %d 缺失（缺失 = 没这名字 **或** LoD/未出生，开窗后重跑再看）")
            :format(scope, found, #missing))
        local LINE_MAX = 200
        local chunk, count = "", 0
        for i = 1, #missing do
            local piece = (count > 0) and (", " .. missing[i]) or missing[i]
            if #chunk + #piece > LINE_MAX then
                ns:Print("    " .. chunk)
                chunk, count = missing[i], 1
            else
                chunk = chunk .. piece
                count = count + 1
            end
        end
        if chunk ~= "" then ns:Print("    " .. chunk) end
    end
    if #odd > 0 then
        table.sort(odd)
        ns:Print(("    |cffffb75c命中但不是框体|r：%s"):format(table.concat(odd, ", ")))
    end
    return found, #missing
end

--- 只看"命中但不是框体"这一类（`/mui skins diagnose bad`）：全量有几百行，这一类会被聊天框顶掉。
function Skin:ReportBad()
    local scopes = {}
    for key in pairs(self.targets) do scopes[#scopes + 1] = key end
    table.sort(scopes)
    local n = 0
    for _, scope in ipairs(scopes) do
        local odd = {}
        for path, led in pairs(self.targets[scope]) do
            if led.hits > 0 and OddShape(led) then odd[#odd + 1] = OddLabel(path, led) end
        end
        if #odd > 0 then
            n = n + #odd
            table.sort(odd)
            ns:Print(("|cffffb75c⚠|r [%s] %s"):format(scope, table.concat(odd, ", ")))
        end
    end
    if n == 0 then ns:Print("（没有）：命中的对象全都能当框体用。") end
    return n
end

--- 打印所有作用域的账本，返回（存在数, 缺失数）。
function Skin:Report(header)
    if header then ns:Print(header) end

    local scopes = {}
    for key in pairs(self.targets) do scopes[#scopes + 1] = key end
    table.sort(scopes)

    local totalFound, totalMissing = 0, 0
    for _, scope in ipairs(scopes) do
        local found, missing = self:ReportScope(scope)
        totalFound = totalFound + found
        totalMissing = totalMissing + missing
    end
    if #scopes == 0 then
        ns:Print("|cff808080账本为空|r：还没有任何美化真正跑过（模块关闭？LoD 未加载？）。")
    end
    return totalFound, totalMissing
end

--- 非皮肤模块也用同一本账：把"假设存在的名字"逐条确认记在 scope 名下并打印（各模块不必自抄 ✓/✗ 循环）。
-- @return 存在数, 缺失数
function Skin:Verify(scope, names, header)
    if header then ns:Print(header) end
    Skin.With(scope, function()
        for i = 1, #names do Skin:Need(names[i]) end
    end)
    return self:ReportScope(scope)
end

local function IsTexture(region)
    return region and type(region.IsObjectType) == "function" and region:IsObjectType("Texture")
end

--- The FontString of a button (Blizzard stores it in .Text or via GetFontString).
function Skin:GetText(button)
    if not button then return nil end
    local text = button.Text
    if not text and type(button.GetFontString) == "function" then
        text = button:GetFontString()
    end
    return text
end

--- Fade any region (texture) to invisible without moving it, remembering the old alpha.  Hidden once per region.
function Skin:Fade(region)
    if not region or type(region.SetAlpha) ~= "function" then return region end
    if Marked(region, "hidden") then return region end
    -- Our own art (Skin:SwapArt) is never faded: a later pass restyling the same control must not hide the glyph we just put on it.
    if Marked(region, "art") then return region end
    Mark(region, "hidden", true)

    local old = region.GetAlpha and region:GetAlpha() or 1
    self:Record(function()
        if region.SetAlpha then region:SetAlpha(old) end
        Mark(region, "hidden", nil)
    end)

    region:SetAlpha(0)
    return region
end

--- `Skin:Fade` 的**每趟复检**版：第一次压 + 记 `hidden`，之后每趟补写 α0（幂等）—— `Fade` 是"隐藏一次 + 标记"，暴雪抬回 alpha 后再调它见标记就早退、永远纠不回去。只压一次的地方仍用 `Fade`；语义与 rollback 一致。
function Skin:FadeHold(region)
    if not region or type(region.SetAlpha) ~= "function" then return region end
    if Marked(region, "hidden") then
        -- 已经压过：不重复 `Fade`（那会早退），只把被抬回来的 α 写回去。
        local okA, a = pcall(region.GetAlpha, region)
        if not okA or a ~= 0 then pcall(region.SetAlpha, region, 0) end
        return region
    end
    return self:Fade(region)
end

--- 一张贴图的"身份串"：**atlas 名优先，其次是 SetTexture 的文件路径**（都小写、分隔符统一成反斜杠）。
--- **数字文件 ID 返回 nil**：我们自己的 BLP 与一部分暴雪图标走数字 ID，不该被任何路径判据命中。
--- 只读 `GetAtlas` 会把 `file="Interface\Icons\…"` 型老贴图当窗体装饰剥掉（商人铁槌判例），故两者都认。
local function ArtIdentity(tex)
    if not tex then return nil end
    if type(tex.GetAtlas) == "function" then
        local okA, atlas = pcall(tex.GetAtlas, tex)
        -- 游戏返回值 → CanRead 前置：GetAtlas 在受限环境可能给机密串；先看可读再 `~= ""`。
        local secrets = ns.Secrets   -- 调用时取（本文件加载期早于 Secrets.lua）
        if okA and type(atlas) == "string" and secrets and secrets.CanRead
            and secrets.CanRead(atlas) and atlas ~= "" then return (string.lower(atlas)) end
    end
    if type(tex.GetTexture) == "function" then
        local okT, path = pcall(tex.GetTexture, tex)
        -- 游戏返回值 → CanRead 前置：GetTexture 在受限环境可能给机密串；gsub 之前先看可读。
        local secrets = ns.Secrets
        if okT and type(path) == "string" and secrets and secrets.CanRead
            and secrets.CanRead(path) and path ~= "" then
            return (string.lower(path):gsub("/", "\\"))
        end
    end
    return nil
end

--- **内容图标类 atlas / 图标路径**画的是"这个按钮是什么功能"，不是窗体装饰 —— 压掉等于删功能图标。
--- 11-05 玩家判例：商人窗修理 / 修全部（`SpellIcon-256x256-Repair` / `-RepairAll`）被连 normal 贴图一起压成 α0。
local CONTENT_ICON_ATLAS = {
    "^spellicon%-", "^spell%-icon%-", "^inv%-", "^ability_", "^spell_", "^item_",
    "^coin%-", "^class%-icon", "^pet%-", "^icons\\", "^interface\\icons\\",
    -- 外观页部位导航钮（WardrobeSlotButtonTemplate）：图标就是 NormalTexture，引擎设成 `transmog-nav-slot-<部位>`（Blizzard_Wardrobe.lua:337），不在名单里就被当装饰压成 α0。
    "^transmog%-nav%-slot%-",
    -- 拍卖行的功能图标（1.60 实装文案）：收藏星 NormalTexture 是 `auctionhouse-icon-favorite(-off)`，
    -- 表头勾选是 `auctionhouse-icon-checkmark`，排序方向是 `auctionhouse-ui-sortarrow`。
    -- 它们不在 `.Icon` 字段上（`IsOwnIconField` 豁免不到），压掉等于删掉"已收藏 / 已选中 / 升序降序"。
    "^auctionhouse%-icon%-",
    "^auctionhouse%-ui%-sortarrow",
}

--- 排除项：带 `-selected` 的是状态美术（`transmog-nav-slot-selected` 会撞上面的前缀），照旧压掉、不跟内容图标豁免。
local CONTENT_ICON_EXCLUDE = {
    "%-selected",
}

local function IsContentIcon(tex)
    -- 走 ArtIdentity：atlas 与 file= 路径都认，名单里的 `^icons\\` 这类路径前缀因此真的生效。方向严格安全：只多豁免，绝不多剥。
    local low = ArtIdentity(tex)
    if not low then return false end
    for i = 1, #CONTENT_ICON_EXCLUDE do
        if low:find(CONTENT_ICON_EXCLUDE[i]) then return false end
    end
    for i = 1, #CONTENT_ICON_ATLAS do
        if low:find(CONTENT_ICON_ATLAS[i]) then return true end
    end
    return false
end

--- 对外暴露同一判据（`Modules/Skins/Skins.lua` 的铺平档要看 `NormalTexture` 是不是内容图标）：分类器只有一份。
Skin.IsContentIcon = IsContentIcon

--- 框体**自己的内容图标字段**：`Icon` / `icon` 指向的 region 就是"这颗按钮是什么"本身。
--- 按结构而不按贴图认（2026-11-16 判例：收藏窗侧页签的图标是数字文件 ID，挂在 `tab.Icon` 上， `ArtIdentity` 刻意返回 nil ⇒ 被通用剥图循环压成 α0）。只豁免字段指向的那一个 region。
local function IsOwnIconField(frame, region)
    if not frame or not region then return false end
    local ok1, icon = pcall(function() return frame.Icon end)
    if ok1 and icon ~= nil and icon == region then return true end
    local ok2, icon2 = pcall(function() return frame.icon end)
    if ok2 and icon2 ~= nil and icon2 == region then return true end
    return false
end

function Skin:FadeButtonArt(button)
    if not button then return end
    local getters = { "GetNormalTexture", "GetPushedTexture", "GetDisabledTexture", "GetHighlightTexture" }
    for i = 1, #getters do
        local getter = button[getters[i]]
        if type(getter) == "function" then
            local tex = getter(button)
            -- 功能图标留着，只换它底下的那层板（Strip / ControlBg 负责）
            if tex and not IsContentIcon(tex) then self:Fade(tex) end
        end
    end
end

--- 暴雪给彩色数字/文字拼多层描边时会造"黑色下层副本"：同父框、同文本、同位置、图层更低（典型是 4 个
--- ARTWORK 纯黑副本四向 ±1 围住 1 个 OVERLAY 彩色字）。这些黑层不是"深色正文"，提亮会在彩字背后
--- 多出一层白字（2026-12-29 天赋节点 `5` 双层数字判例；2026-12-31 部分节点仍重影：机密文本/坐标时
--- 旧文本相等判据失效且提亮后不可逆）。
local DRAW_LAYER_RANK = { BACKGROUND = 1, BORDER = 2, ARTWORK = 3, OVERLAY = 4, HIGHLIGHT = 5 }
local SPEND_SHADOW_KEYS = { "SpendTextShadow1", "SpendTextShadow2", "SpendTextShadow3", "SpendTextShadow4" }

--- 对象身份认脸天赋点数阴影副本：spendTextShadows 数组、SpendTextShadow1..4 字段或名称后缀。
--- 对象引用和字段名不受机密文本影响，读不出 GetText / GetCenter 时也认得准。
local function IsSpendShadowCopy(reg, owner)
    if not reg then return false end
    local sk = ns.Secrets
    local function ReadableStr(v)
        return type(v) == "string" and not (sk and type(sk.CanRead) == "function" and not sk.CanRead(v))
    end
    if owner then
        local okT, arr = pcall(function() return owner.spendTextShadows end)
        if okT and type(arr) == "table" then
            for _, s in ipairs(arr) do
                if s == reg then return true end
            end
        end
        for _, k in ipairs(SPEND_SHADOW_KEYS) do
            local okK, v = pcall(function() return owner[k] end)
            if okK and v == reg then return true end
        end
    end
    local okN, nm = pcall(function() return reg:GetName() end)
    if okN and ReadableStr(nm) and nm:match("SpendTextShadow%d+$") then return true end
    return false
end

local function IsLayeredShadowText(reg, text, regions, owner)
    if IsSpendShadowCopy(reg, owner) then return true end
    local okL, layer = pcall(reg.GetDrawLayer, reg)
    if not okL or type(layer) ~= "string" then return false end
    local myRank = DRAW_LAYER_RANK[layer]
    if not myRank then return false end
    local sk = ns.Secrets
    local function ReadableNum(v)
        return type(v) == "number" and not (sk and type(sk.CanRead) == "function" and not sk.CanRead(v))
    end

    -- 锚点判据优先：XML 里的阴影副本通常锚在 SpendText 上（relativeTo 是对象引用、x/y 是静态 ±1 偏移，
    -- 都不是机密值），不需要读文本或屏幕中心坐标，同层/跨层都能认。
    local okP, _pt, rel, _relPt, xOfs, yOfs = pcall(reg.GetPoint, reg, 1)
    if okP and type(rel) ~= "nil" and ReadableNum(xOfs) and ReadableNum(yOfs)
        and math.abs(xOfs) <= 4 and math.abs(yOfs) <= 4 then
        for _, other in ipairs(regions) do
            if other == rel and other.GetObjectType and other.GetDrawLayer then
                local okT, kind = pcall(other.GetObjectType, other)
                local okL2, layer2 = pcall(other.GetDrawLayer, other)
                local rank2 = okL2 and DRAW_LAYER_RANK[layer2] or nil
                if okT and kind == "FontString" and rank2 and rank2 >= myRank then
                    return true
                end
            end
        end
    end

    local okC, cx, cy = pcall(reg.GetCenter, reg)
    if not okC or not ReadableNum(cx) or not ReadableNum(cy) then return false end
    for _, other in ipairs(regions) do
        if other ~= reg and other.GetObjectType and other.GetText
            and other.GetDrawLayer and other.GetCenter then
            local okT, kind = pcall(other.GetObjectType, other)
            if okT and kind == "FontString" then
                local okX, t2 = pcall(other.GetText, other)
                local same = okX and type(t2) == "string"
                    and not (sk and type(sk.CanRead) == "function" and not sk.CanRead(t2))
                    and t2 == text
                if same then
                    local okL2, layer2 = pcall(other.GetDrawLayer, other)
                    local rank2 = okL2 and DRAW_LAYER_RANK[layer2] or nil
                    if rank2 and rank2 > myRank then
                        local okC2, ox, oy = pcall(other.GetCenter, other)
                        if okC2 and ReadableNum(ox) and ReadableNum(oy)
                            and math.abs(ox - cx) <= 4 and math.abs(oy - cy) <= 4 then
                            return true
                        end
                    end
                end
            end
        end
    end
    return false
end

--- 把"为浅底设计的深色字"提亮（剥掉羊皮纸后暴雪给的 `0.18,0.11,0.06` 压在 0.96 深底上等于看不见）。
--- **判据是颜色不是文字**：只提亮暗且接近中性的字（`max < 0.5` 且 `max-min < 0.18`，后者放过职业色 / 品质色）。
--- `等级 N` 这类次级行 → `neutral`，其余 → `bright`；提亮后不再"暗"，下一遍自然跳过（幂等）。
--- 多层描边的黑色下层副本（IsLayeredShadowText）与机密/读不出正文的字一律跳过：它们不是普通正文，
--- 盲提后颜色已亮不可逆（且羊皮纸正文本来就是普通可读字符串，不受此豁免影响）。
function Skin:BrightenDarkText(frame, depth)
    if not frame or (depth or 0) > 8 or type(frame.GetRegions) ~= "function" then return end
    depth = depth or 0
    local okR, regions = pcall(function() return { frame:GetRegions() } end)
    if okR then
        for _, reg in ipairs(regions) do
            local okT, kind = pcall(function() return reg:GetObjectType() end)
            if okT and kind == "FontString" and reg.GetTextColor and reg.SetTextColor then
                local okC, r, g, b = pcall(function() return reg:GetTextColor() end)
                if okC and type(r) == "number" then
                    local hi = math.max(r, g, b)
                    if hi < 0.5 and (hi - math.min(r, g, b)) < 0.18 then
                        local okX, txt = pcall(function() return reg:GetText() end)
                        -- 受限窗口里 GetText 可能是机密串：先过 CanRead 再 find（否则直接抛）；读不出就不猜、不碰。
                        local sk = ns.Secrets
                        local readable = okX and type(txt) == "string"
                            and not (sk and type(sk.CanRead) == "function" and not sk.CanRead(txt))
                        if readable and not IsLayeredShadowText(reg, txt, regions, frame) then
                            local key = txt:find("^等级") and "neutral" or "bright"
                            local nr, ng, nb = Widget:PaletteColor(key)
                            if nr then
                                local okA, a = pcall(function() return reg:GetTextAlpha() end)
                                pcall(reg.SetTextColor, reg, nr, ng, nb, (okA and a) or 1)
                            end
                        end
                    end
                end
            end
        end
    end
    local okC, kids = ns.Widget:ChildrenOf(frame)
    if okC then
        for _, k in ipairs(kids) do self:BrightenDarkText(k, depth + 1) end
    end
end

--- 认领"挂在匿名子帧上的窗口标题"（`Dress` 的标题通道只认 TitleContainer.TitleText / TitleText / Title）。
--- 按**几何**认领（宽 ≥ 窗宽 55%、顶边贴窗口顶 26px 内），不按文本猜；锚点写入受保护框在战斗里会被拒 ⇒ 只做非战斗。
function Skin:AdoptTopTitle(frame)
    if not frame or type(frame.GetRegions) ~= "function" then return nil end
    -- 战斗中/受限窗口里 GetText / 几何会返回机密值（type 仍为 string / number）：先问 CanRead，
    -- 机密值不能做任何比较（12-27 实机 `Skin.lua:547 attempt to compare local 'txt' (a secret string value)`）。
    local secrets = ns.Secrets
    local function Readable(v, wantType)
        if type(v) ~= wantType then return false end
        if secrets and type(secrets.CanRead) == "function" and not secrets.CanRead(v) then return false end
        return true
    end
    local fs = Marked(frame, "topTitle")
    if not fs or not fs.GetTop then
        local fTop = select(2, pcall(function() return frame:GetTop() end))
        local fW = select(2, pcall(function() return frame:GetWidth() end))
        if not Readable(fTop, "number") or not Readable(fW, "number") then return nil end
        local best, bestW = nil, 0
        local function scan(o, depth)
            if depth > 4 then return end
            for _, reg in ipairs({ o:GetRegions() }) do
                local okT, kind = pcall(function() return reg:GetObjectType() end)
                if okT and kind == "FontString" then
                    local okX, txt = pcall(function() return reg:GetText() end)
                    local okW, w = pcall(function() return reg:GetWidth() end)
                    local okTop, top = pcall(function() return reg:GetTop() end)
                    local textOk = okX and Readable(txt, "string") and txt ~= ""
                    local geomOk = okW and okTop and Readable(w, "number") and Readable(top, "number")
                    if textOk and geomOk and w >= fW * 0.55
                        and top <= fTop + 2 and top >= fTop - 26 then
                        if w > bestW then best, bestW = reg, w end
                    end
                end
            end
            for _, c in ipairs({ o:GetChildren() }) do scan(c, depth + 1) end
        end
        scan(frame, 0)
        fs = best
        if not fs then return nil end
        Mark(frame, "topTitle", fs)
    end
    -- 与 Dress 主路径同走 TextTier("title")（15px + edge）；LEFT 对齐由下方非战斗分支负责。
    self:TextTier(fs, "title")
    if not InCombatLockdown() then
        local fW = select(2, pcall(function() return frame:GetWidth() end))
        pcall(fs.ClearAllPoints, fs)
        pcall(fs.SetPoint, fs, "TOPLEFT", frame, "TOPLEFT", 18, -5)
        if Readable(fW, "number") then pcall(fs.SetWidth, fs, fW - 36) end
        pcall(fs.SetJustifyH, fs, "LEFT")
    end
    return fs
end

--- 递归剥"按 atlas 认得出的窗体背景"。
--- `alpha` 省略 = 压成 0；给数值 = 压到那个值（EUI 对 `BookBGLeft/Right/Halved` 用 0.1：全 0 会失去"书"的感觉）。
function Skin:FadeAtlasBackdrop(frame, patterns, depth, alpha, collect)
    if not frame or (depth or 0) > 8 or type(frame.GetRegions) ~= "function" then return end
    depth = depth or 0
    local okR, regions = pcall(function() return { frame:GetRegions() } end)
    if okR then
        for _, reg in ipairs(regions) do
            local okA, atlas = pcall(reg.GetAtlas, reg)
            -- 游戏返回值 → CanRead 前置：GetAtlas 在受限环境可能给机密串；先看可读再 `~= ""`。
            local secrets = ns.Secrets
            if okA and type(atlas) == "string" and secrets and secrets.CanRead
                and secrets.CanRead(atlas) and atlas ~= "" then
                local low = string.lower(atlas)
                for i = 1, #patterns do
                    if low:find(patterns[i]) then
                        if alpha then
                            -- 指定值：不复用 Fade 的 "hidden" 标记（那标记的含义是"归零"），直接写 alpha；每次重涂都写一遍，幂等。
                            pcall(reg.SetAlpha, reg, alpha)
                            if collect then collect[#collect + 1] = { reg = reg, kind = "fadeN", alpha = alpha } end
                        else
                            self:Fade(reg)
                            if collect then collect[#collect + 1] = { reg = reg, kind = "fade0" } end
                        end
                        break
                    end
                end
            end
        end
    end
    local okC, kids = ns.Widget:ChildrenOf(frame)
    if okC then
        for _, k in ipairs(kids) do self:FadeAtlasBackdrop(k, patterns, depth + 1, alpha, collect) end
    end
end

--- 受控剥「按名字认不出来的大块背景」：只收 `ArtIdentity` 返回 nil 的贴图（数字 fileID 且没有 atlas）。
--- 四道门：BACKGROUND / BORDER 层才收；宽或高 > minSize；不带 `art` 标记、跳过 `skinPlate`；只写 α0 且每趟都写。
--- opts = { depth=1, minSize=120, hosts={frame,...}, collect={...} }；hosts 给了就只扫这些具名装饰容器。
--- `collect`（2026-12-22 补，口径同 `FadeAtlasBackdrop` 的第 6 参）：把命中件记进这张表，
--- 调用方之后用 `Skin:ReassertCollected` 只重写这几张，不必每秒重扫整棵树。
function Skin:FadePlainBackdrops(frame, opts)
    if not frame or type(frame.GetRegions) ~= "function" then return end
    opts = opts or {}
    local maxDepth = opts.depth or 1
    local minSize  = opts.minSize or 120
    local collect = opts.collect

    local function sweep(f, depth)
        if not f or depth > maxDepth then return end
        -- 我们自己的背板 / 控件整棵跳过：别把 Theme 画在它上面的 regions 当成暴雪残留。
        if Marked(f, "skinPlate") or Marked(f, "art") then return end
        local okR, regions = pcall(function() return { f:GetRegions() } end)
        if okR then
            for _, reg in ipairs(regions) do
                local okT, ty = pcall(reg.GetObjectType, reg)
                if okT and ty == "Texture" and not Marked(reg, "art") then
                    local okL, layer = pcall(reg.GetDrawLayer, reg)
                    if okL and (layer == "BACKGROUND" or layer == "BORDER") then
                        local okW, w = pcall(reg.GetWidth, reg)
                        local okH, h = pcall(reg.GetHeight, reg)
                        if (okW and w and w > minSize) or (okH and h and h > minSize) then
                            -- 有 atlas 或有 file= 路径的交给名单处理，这里只收「认不出名字」的。
                            if not ArtIdentity(reg) then
                                if pcall(reg.SetAlpha, reg, 0) and collect then
                                    collect[#collect + 1] = { reg = reg, kind = "fade0" }
                                end
                            end
                        end
                    end
                end
            end
        end
        if depth < maxDepth then
            local okC, kids = ns.Widget:ChildrenOf(f)
            if okC then
                for _, k in ipairs(kids) do sweep(k, depth + 1) end
            end
        end
    end

    if opts.hosts then
        for _, host in ipairs(opts.hosts) do sweep(host, 0) end
    else
        sweep(frame, 0)
    end
end

--- 按旁表 `hidden` 标记把已压过的贴图重新写回 α0（**每趟都写**，幂等）—— 与 `FadeAtlasBackdrop(..., alpha)` 分工：
--- 那条按 **atlas 名字**点名，这条按 **标记**点名（飞行点 19 张边框件）。@return 这次真正写了几个
function Skin:ReassertHidden(frame, depth)
    if not frame or type(frame.GetRegions) ~= "function" then return 0 end
    depth = depth or 0
    if depth > 8 then return 0 end
    local writes = 0
    local okR, regions = pcall(function() return { frame:GetRegions() } end)
    if okR then
        for _, reg in ipairs(regions) do
            if Marked(reg, "hidden") then
                local okA, a = pcall(reg.GetAlpha, reg)
                if not okA or a ~= 0 then
                    if pcall(reg.SetAlpha, reg, 0) then writes = writes + 1 end
                end
            end
        end
    end
    local okC, kids = ns.Widget:ChildrenOf(frame)
    if okC then
        for _, k in ipairs(kids) do writes = writes + self:ReassertHidden(k, depth + 1) end
    end
    return writes
end

--- 按"发现期"收集到的清单重写 alpha（2026-12-22）：每次只碰命中的那几张，**不再递归扫树**。
--- 收集口径两种：`kind="fade0"`（压成 0）与 `kind="fadeN"`（压到 `alpha`）。清单由
--- `FadeAtlasBackdrop(..., collect)` / `FadePlainBackdrops{ collect = }` / `StyleAtlasBackdrop(..., collect)` 产出。
--- 幂等：alpha 已经对就不写（暴雪抬回 alpha 的那一拍才真正落一次写）。
--- @param list table { { reg = region, kind = "fade0"|"fadeN", alpha = 0.1 }, ... }
--- @return number 这次真正写了几张
function Skin:ReassertCollected(list)
    if type(list) ~= "table" then return 0 end
    local writes = 0
    for i = 1, #list do
        local it = list[i]
        local reg = it and it.reg
        if reg then
            local want
            if it.kind == "fade0" then want = 0
            elseif it.kind == "fadeN" then want = it.alpha end
            if type(want) == "number" then
                -- alpha 可能是机密值：读、比、判真值一律裹在一个 pcall 里（任一环被拦就按"要写"处理，
                -- 写一次本身是幂等的）。AGENTS「机密值只有 ==nil / 真值 / tostring 稳定」的同一口径。
                local okSame, same = pcall(function()
                    if reg:GetAlpha() == want then return true end
                    return false
                end)
                if not (okSame and same) then
                    if pcall(reg.SetAlpha, reg, want) then writes = writes + 1 end
                end
            end
        end
    end
    return writes
end

--- 法术格的美术口径（照 EUI FadeSpellItem）：`Backplate` / `Border` / `BorderSheen` / `IconHighlight` 一律归零（暴雪 `UpdateVisuals` 会抬回来，要反复跑）。**图标必须自己裁**：带 `IconMask` 的贴图 `SetTexCoord` 会被
--- 客户端拒绝 ⇒ 走 `CropIcon`（先 `StripMasks` 再裁），0.5s 驱动帧补摘。天赋节点压 `talents-node-square-*`。
function Skin:TalentNodeArt(frame, depth)
    if not frame or (depth or 0) > 10 or type(frame.GetChildren) ~= "function" then return end
    depth = depth or 0
    if frame.IsForbidden then
        local okF, forbidden = pcall(function() return frame:IsForbidden() end)
        if okF and forbidden then return end
    end
    local okKind, kind = pcall(frame.GetObjectType, frame)
    if okKind and kind == "Button" then
        local okI, icon = pcall(function() return frame.Icon end)
        if okI and icon then
            local okR, regs = pcall(function() return { frame:GetRegions() } end)
            if okR and type(regs) == "table" then
                for i = 1, #regs do
                    local reg = regs[i]
                    if reg ~= icon and IsTexture(reg) then
                        local low = ArtIdentity(reg)
                        if low and low:find("^talents%-node%-square") then
                            self:FadeHold(reg)
                        end
                    end
                end
            end
            -- 点数粗描边的 4 个纯黑下层副本（XML 写死 r=g=b=0，暴雪从不改色）：一旦被提亮成亮色，
            -- 会在 SpendText 四向 ±1px 处叠出多重数字；这里按对象身份幂等压回纯黑（Mark 去重只写一次），
            -- 不动显隐（Legacy 分支靠 SetShown(false) 关阴影）也不改主数字 SpendText 自己的颜色。
            local okA, shadows = pcall(function() return frame.spendTextShadows end)
            if okA and type(shadows) == "table" then
                for _, fs in ipairs(shadows) do
                    if fs and fs.SetTextColor and not Marked(fs, "spendShadowBlack") then
                        Mark(fs, "spendShadowBlack", true)
                        pcall(fs.SetTextColor, fs, 0, 0, 0, 1)
                    end
                end
            end
            for _, k in ipairs(SPEND_SHADOW_KEYS) do
                local okS, fs = pcall(function() return frame[k] end)
                if okS and fs and fs.SetTextColor and not Marked(fs, "spendShadowBlack") then
                    Mark(fs, "spendShadowBlack", true)
                    pcall(fs.SetTextColor, fs, 0, 0, 0, 1)
                end
            end
        end
    end
    local okC, kids = ns.Widget:ChildrenOf(frame)
    if okC and type(kids) == "table" then
        for i = 1, #kids do self:TalentNodeArt(kids[i], depth + 1) end
    end
end

--- 法术书翻页钮（"1/1页" 旁的 ◄ ►，32×32 老式多状态按钮）：按钮的 4 张暴雪贴图是数字 fileID （`ScrollArrowButton` 的 atlas 判据认不出），所以按尺寸 + "无 atlas 的 Texture 数 ≥3"认脸：
--- ① 每趟 FadeHold 压掉全部暴雪贴图；② 首次补主题色箭头，左/右按屏幕 x 排序，不硬编码 fileID。
local function LooksLikePageArrow(btn)
    if not btn or type(btn.GetObjectType) ~= "function" then return false end
    local okK, kind = pcall(btn.GetObjectType, btn)
    if not (okK and kind == "Button") then return false end
    local w, h = 0, 0
    pcall(function() w, h = btn:GetWidth() or 0, btn:GetHeight() or 0 end)
    if not (Secrets.CanRead(w) and Secrets.CanRead(h))
        or w < 24 or w > 40 or math.abs(w - h) > 8 then return false end
    local okR, regs = pcall(function() return { btn:GetRegions() } end)
    if not (okR and type(regs) == "table") then return false end
    local n = 0
    for i = 1, #regs do
        local reg = regs[i]
        local okT, kind2 = pcall(reg.GetObjectType, reg)
        if okT and kind2 == "Texture" then
            if ArtIdentity(reg) then return false end  -- 有 atlas / 路径 ⇒ 不是老式数字贴图钮
            n = n + 1
        end
    end
    return n >= 3
end

local function PageArrowDirection(btn)
    -- PagingControls 模板把两颗钮暴露成父框的 PrevPageButton / NextPageButton；
    -- 优先认这个语义字段。旧实现只按 GetLeft 排序，受限/未布局时读数可能是保密值或 nil，
    -- 两颗都落成 0 后 table.sort 对相等项不保序，左右箭头会被互换。
    local okP, parent = pcall(btn.GetParent, btn)
    if okP and parent then
        local okPrev, prev = pcall(function() return parent.PrevPageButton end)
        if okPrev and prev == btn then return "left" end
        local okNext, next = pcall(function() return parent.NextPageButton end)
        if okNext and next == btn then return "right" end
    end
    local okN, name = pcall(btn.GetName, btn)
    if okN and type(name) == "string" then
        local low = string.lower(name)
        if string.contains(low, "prev") or string.contains(low, "left") then return "left" end
        if string.contains(low, "next") or string.contains(low, "right") then return "right" end
    end
    return nil
end

function Skin:SpellbookPageArrows(root)
    if not root or type(root.GetChildren) ~= "function" then return end
    local hits, seq = {}, 0
    local function walk(f, d)
        if d > 8 or not Widget:Readable(f) then return end
        local okC, kids = ns.Widget:ChildrenOf(f)
        if not (okC and type(kids) == "table") then return end
        for i = 1, #kids do
            local c = kids[i]
            if LooksLikePageArrow(c) then
                seq = seq + 1
                local okL, left = pcall(c.GetLeft, c)
                hits[#hits + 1] = {
                    btn = c,
                    idx = seq,
                    dir = PageArrowDirection(c),
                    x = (okL and Secrets.CanRead(left) and type(left) == "number") and left or nil,
                }
            end
            walk(c, d + 1)
        end
    end
    walk(root, 0)
    table.sort(hits, function(a, b)
        if a.x and b.x and a.x ~= b.x then return a.x < b.x end
        return a.idx < b.idx
    end)
    for i = 1, math.min(2, #hits) do
        local btn = hits[i].btn
        local dir = hits[i].dir or ((i == 1) and "left" or "right")
        local okR, regs = pcall(function() return { btn:GetRegions() } end)
        if okR and type(regs) == "table" then
            for j = 1, #regs do
                local reg = regs[j]
                -- 功能图标与自建字形豁免；FontString 不是 Texture，不会被这里压掉。
                if not Marked(reg, "art") and IsTexture(reg)
                    and not ArtIdentity(reg) and not IsContentIcon(reg) then
                    self:FadeHold(reg)
                end
            end
        end
        -- 与商人/任务文本翻页钮共用同一套 MonetIcons 折线字形（left/right = chevron_left/right）。
        self:PageArrow(btn, dir)
    end
end

function Skin:SpellbookItemArt(frame, depth)
    if not frame or (depth or 0) > 10 or type(frame.GetChildren) ~= "function" then return end
    depth = depth or 0
    if frame.IsForbidden then
        local okF, forbidden = pcall(function() return frame:IsForbidden() end)
        if okF and forbidden then return end
    end
    local okB, backplate = pcall(function() return frame.Backplate end)
    local okBtn, btn = pcall(function() return frame.Button end)
    if okB and okBtn and backplate and btn then
        -- 每个字段按自己的当前值结算，不做"backplate 压过就整组跳过"的前置：暴雪 `UpdateVisuals` 会**单独**把金环抬回 α1，而 backplate 还是 0 —— 整组前置会让金环永远停在 α1。
        local function press(tex, want)
            if not tex or not tex.GetAlpha then return end
            local ok, a = pcall(function() return tex:GetAlpha() end)
            if ok and type(a) == "number" and math.abs(a - want) < 0.02 then return end
            pcall(tex.SetAlpha, tex, want)
        end
        press(backplate, 0)
        -- 金环整圈归零（圆角美术，压方角图标四角）；去饱和不再需要（alpha 0 没有颜色可谈）。
        press(btn.Border, 0)
        press(btn.BorderSheen, 0)
        press(btn.IconHighlight, 0)
        -- 图标裁切只负责"第一次登记"：暴雪 `UpdateVisuals` 会把 `IconMask` 挂回来，补摘由 CropIcon 的驱动帧做。
        local okIcon, icon = pcall(function() return btn.Icon end)
        if okIcon and icon and type(icon.SetTexCoord) == "function" and not Marked(icon, "spellCrop") then
            self:CropIcon(icon, 0.08, 0.92, 0.08, 0.92)
            Mark(icon, "spellCrop", true)
            self:Record(function() Mark(icon, "spellCrop", nil) end)
        end
    end
    local okC, kids = ns.Widget:ChildrenOf(frame)
    if okC then
        for _, k in ipairs(kids) do self:SpellbookItemArt(k, depth + 1) end
    end
end

--- 页签：**不搬位置**，只把暴雪 TabSystem 的按钮换皮（照 EUI `WSkin.Tab`）：清掉全部贴图与 `Left/Middle/Right` 三段图，自画底板 + 自建文案；暴雪那条文字只设透明（不删），文案每次从它读回来镜像；选中态读 `tab.isSelected`。
function Skin:TabSystemArt(tsys)
    if not tsys or type(tsys.GetChildren) ~= "function" then return end
    local okF, forbidden = pcall(function() return tsys:IsForbidden() end)
    if okF and forbidden then return end
    local okC, kids = ns.Widget:ChildrenOf(tsys)
    if not okC then return end
    for _, tab in ipairs(kids) do
        local okT, kind = pcall(function() return tab:GetObjectType() end)
        -- **带图标的页签整组跳过**（`Icon + IconMask + SquareTextures + SquareBackground` 四家并存，任何换皮都可能压掉图标）：判据只看 `Icon` 上有没有贴图，不看名字。
        local hasIcon = false
        if okT and kind == "Button" and tab.Icon and tab.Icon.GetTexture then
            local okX, v = pcall(function() return tab.Icon:GetTexture() end)
            if okX and v ~= nil then hasIcon = true end
        end
        if okT and kind == "Button" and not hasIcon then
            local done = Marked(tab, "tabArt")
            if not done then
                Mark(tab, "tabArt", true)
                -- 1) **清贴图，不压 alpha**（EUI `WSkin.Tab` 判据）：`IconMask` 是 MaskTexture，    alpha 置 0 会让被遮的图标整块不画；清贴图则暴雪重 Show 时也没东西可显示。
                local okR, regions = pcall(function() return { tab:GetRegions() } end)
                if okR then
                    for _, reg in ipairs(regions) do
                        if reg ~= tab.Icon and reg ~= tab.IconMask then
                            local okK, k2 = pcall(function() return reg:GetObjectType() end)
                            if okK and k2 == "Texture" then
                                pcall(reg.SetTexture, reg, nil)
                                pcall(reg.SetAtlas, reg, "")
                            end
                        end
                    end
                end
                for _, key in ipairs({ "Left", "Middle", "Right", "LeftActive", "MiddleActive",
                                       "RightActive", "LeftHighlight", "MiddleHighlight", "RightHighlight" }) do
                    local piece = rawget(tab, key)
                    if piece and piece.SetTexture then pcall(piece.SetTexture, piece, nil) end
                end
                local hl = tab.GetHighlightTexture and select(2, pcall(function() return tab:GetHighlightTexture() end))
                if hl and hl.SetTexture then pcall(hl.SetTexture, hl, nil) end
                -- 2) 我们的底板：BACKGROUND 子层 -8（永远垫在暴雪 BACKGROUND 美术之下）。
                local bg = tab:CreateTexture(nil, "BACKGROUND", nil, -8)
                bg:SetAllPoints()
                pcall(bg.SetDrawLayer, bg, "BACKGROUND", -8)
                Mark(tab, "tabBg", bg)
                -- 3) 暴雪文案只变透明，不删（要读它的文字）。
                local bliz = tab.Text or (tab.GetFontString and tab:GetFontString())
                if bliz and bliz.SetTextColor then pcall(bliz.SetTextColor, bliz, 0, 0, 0, 0) end
                Mark(tab, "tabBliz", bliz)
                -- 4) 我们自己的居中文案（12px 像素字，跟随主题）。
                -- 清单#3：11 是禁档（字号阶梯只有 15/12/10），归到正文档 12；颜色不变。
                local label = Widget:Font(tab, 12, "pixel", "neutral", "CENTER")
                label:SetPoint("CENTER", tab, "CENTER", 0, 0)
                Mark(tab, "tabLabel", label)
            end
            -- 每次重涂：文案镜像 + 选中态（幂等、便宜）。
            local bliz = Marked(tab, "tabBliz")
            local label = Marked(tab, "tabLabel")
            local bg = Marked(tab, "tabBg")
            -- 图标方模式（窗口"收回"时切换）：背景板必须整个让位，否则会和图标抢同一块视觉区域。
            local iconMode = false
            if tab.SquareBackground then
                local okS, sh = pcall(function() return tab.SquareBackground:IsShown() end)
                iconMode = okS and sh and true or false
            end
            local text
            if bliz and bliz.GetText then
                local okX, v = pcall(function() return bliz:GetText() end)
                if okX and type(v) == "string" then text = v end
            end
            if not text then
                local okX, v = pcall(function() return tab.tabText end)
                if okX and type(v) == "string" then text = v end
            end
            if label then
                if text then pcall(label.SetText, label, text) end
                local sel = rawget(tab, "isSelected") and true or false
                pcall(label.SetTextColor, label, Widget:PaletteColor(sel and "bright" or "neutral"))
            end
            if bg then
                local sel = rawget(tab, "isSelected") and true or false
                local r, g, b = Widget:PaletteColor(sel and "edge" or "ambient")
                if r then
                    bg:SetAlpha(1)
                    bg:SetColorTexture(r * 0.35, g * 0.35, b * 0.35, sel and 0.95 or 0.45)
                end
            end
        end
    end
end

--- 通用版：递归一趟，**三类处理** —— fadePatterns → `Fade`；swapPatterns → `SwapArt` 成 monet_barfill 并染边框色（实心选中条，压没会丢反馈）；tintPatterns → 只 `SetVertexColor` 保留原形状。幂等靠 `hidden` / `art` 标记。
--- `collect`（可选，第 6 参）给了就**顺手把命中件记进这张表**（照常执行，所以首扫即完整效果）。
--- 用途：让调用方拿到"命中集合"，之后每拍只重刷这几件，不必再遍历整棵树（Ellesmere 的 Restrip 双注册表思路）。
function Skin:StyleAtlasBackdrop(frame, fadePatterns, swapPatterns, tintPatterns, depth, collect)
    if not frame or (depth or 0) > 8 or type(frame.GetRegions) ~= "function" then return end
    depth = depth or 0
    local r, g, b = Color:GetBorder()
    local okR, regions = pcall(function() return { frame:GetRegions() } end)
    if okR then
        for _, reg in ipairs(regions) do
            local okA, atlas = pcall(reg.GetAtlas, reg)
            -- 游戏返回值 → CanRead 前置：GetAtlas 在受限环境可能给机密串；先看可读再 `~= ""`。
            local secrets = ns.Secrets
            if okA and type(atlas) == "string" and secrets and secrets.CanRead
                and secrets.CanRead(atlas) and atlas ~= "" then
                local low = string.lower(atlas)
                local handled = false
                if tintPatterns and r then
                    for i = 1, #tintPatterns do
                        if low:find(tintPatterns[i]) then
                            pcall(reg.SetVertexColor, reg, r, g, b, 1)
                            if collect then collect[#collect + 1] = { reg = reg, kind = "tint" } end
                            handled = true
                            break
                        end
                    end
                end
                if not handled and swapPatterns then
                    for i = 1, #swapPatterns do
                        if low:find(swapPatterns[i]) then
                            handled = true
                            if self:SwapArt(reg, "monet_barfill") and r then
                                pcall(reg.SetVertexColor, reg, r, g, b, 0.6)
                                -- 选中态原是 OVERLAY 的圈高亮：压到内容之下当底色，图标才不被糊白（SwapArt 回滚不记 layer）。
                                pcall(reg.SetDrawLayer, reg, "BACKGROUND", -6)
                            end
                            if collect then collect[#collect + 1] = { reg = reg, kind = "swap" } end
                            break
                        end
                    end
                end
                if not handled and fadePatterns then
                    for i = 1, #fadePatterns do
                        if low:find(fadePatterns[i]) then
                            self:Fade(reg)
                            if collect then collect[#collect + 1] = { reg = reg, kind = "fade0" } end
                            break
                        end
                    end
                end
            end
        end
    end
    local okC, kids = ns.Widget:ChildrenOf(frame)
    if okC then
        for _, k in ipairs(kids) do self:StyleAtlasBackdrop(k, fadePatterns, swapPatterns, tintPatterns, depth + 1, collect) end
    end
end

-- Named background pieces Blizzard keeps on its panels.
-- 2027-01-01 深度对齐：把 Aurora `blizzTextures`（api.lua）里对得上、我们原先缺的那批装饰件补齐 ——
-- 左右凹槽 / 底部凹槽 / 卷轴边框三兄弟 / 花纹与肖像覆盖层 / ArtOverlayFrame / 小写 inset·border。
-- （`Portrait` / `portrait` 不入表：那是内容，由 Skin:HidePortraits 按三种取法单独压，混进来会被当成底衬剥掉。）
local BACKDROP_PIECES = {
    "NineSlice", "Bg", "Background", "Border", "BorderFrame", "Inset", "InsetFrame", "inset", "border",
    "LeftInset", "RightInset", "bottomInset", "BottomInset",
    "TopBorder", "BottomBorder", "LeftBorder", "RightBorder", "TitleBg", "TitleBG",
    "BgTop", "BgBottom", "BgLeft", "BgRight", "bgLeft", "bgRight", "BG", "Backdrop",
    "FilligreeOverlay", "PortraitOverlay", "ArtOverlayFrame",
    "ScrollFrameBorder", "ScrollUpBorder", "ScrollDownBorder",
}

--- Fade the original art of a frame. @param opts { regions=false, backdrops=false, keep=fn, keepTexture=tex, art=true }
function Skin:Strip(frame, opts)
    if not frame or not self:IsScriptObject(frame) then return frame end
    opts = opts or {}

    -- 受限对象上读字段 / 区域会被拒（`Attempt to access forbidden object ... Usage: self:GetRegions()`）：
    -- 读不到就别读，保持暴雪原样 —— 少剥一层美术，比整面板 Apply 失败好得多。
    if opts.backdrops ~= false then
        pcall(function()
            -- 2027-01-01 深度对齐（Aurora StripBlizzardTextures 同款兜底）：一批老窗口的底衬件是
            -- `name="$parentXxx"` 生成的**全局名**（不是 parentKey 字段），只查 frame[key] 会漏。
            -- 字段没有就按 `<帧名>..<key>` 去 _G 找一次（取不到不记：那是常见形状，不是缺件）。
            local frameName
            if type(frame.GetName) == "function" then
                local okN, nm = pcall(frame.GetName, frame)
                if okN and type(nm) == "string" and nm ~= "" then frameName = nm end
            end
            for i = 1, #BACKDROP_PIECES do
                local key = BACKDROP_PIECES[i]
                local piece = frame[key]
                if piece == nil and frameName then piece = _G[frameName .. key] end
                if piece and type(piece.SetAlpha) == "function" then
                    -- 容器型 BorderFrame **绝不整层 Fade**：WorldMapFrame.BorderFrame 是 1035x534 全窗 Frame，α0 会连 11 个子控件（含关闭 X）一起吞掉；只压它自己的 Texture regions。
                    if key == "BorderFrame" and type(piece.GetRegions) == "function" then
                        pcall(function()
                            local regs = { piece:GetRegions() }
                            for j = 1, #regs do
                                local region = regs[j]
                                if IsTexture(region) and not IsContentIcon(region) then
                                    self:Fade(region)
                                end
                            end
                        end)
                    else
                        self:Fade(piece)
                    end
                end
            end
        end)
    end

    if opts.regions ~= false and type(frame.GetRegions) == "function" then
        local keep = opts.keep
        local ok, regions = pcall(function() return { frame:GetRegions() } end)
        if ok then
            for i = 1, #regions do
                local region = regions[i]
                if IsTexture(region) and region ~= opts.keepTexture then
                    if not (keep and keep(region)) then
                        -- 功能图标不剥（剥掉等于删"这按钮干什么"）：atlas / 路径豁免之外， `frame.Icon` / `frame.icon` 字段指向的那一个 region 按角色也算内容。
                        if not IsContentIcon(region) and not IsOwnIconField(frame, region) then
                            self:Fade(region)
                        end
                    end
                end
            end
        end
    end

    -- 9-slice 边框（InsetFrameTemplate 的 UI-Frame-Inner 系）是挂在 `frame.NineSlice` 上的**独立 Frame**，既不在 GetRegions 也不在 GetChildren（MerchantMoneyInset 判例）；走 Fade 记原始值。
    if opts.nineSlice ~= false then
        local ns9 = frame.NineSlice
        if ns9 and type(ns9.SetAlpha) == "function" then
            self:Fade(ns9)
        end
    end

    if opts.art then
        self:FadeButtonArt(frame)
    end

    return frame
end

--- 文字层级：四档字号 + 颜色角色收成**一个入口**（面板大标题 / 标题 / 分区 / 正文 / 小字，避免全写 12px 把层级压平）。
--- 颜色纪律：标题 `edge`（`neutral` 禁止当标题）、正文 `neutral`、大字 `bright`（neutral 读成"禁用"）、 `ambient` 是环境底色、不许当文字。
Skin.TEXT = {
    -- 面板大标题：24px（§4 的"面板大标题"档）= 大字轨（Nowar 无描边 + 2,-2 阴影）
    display = { size = 24, color = "edge" },
    -- 窗口标题：结构线的签名色 + 15px（§4 的"分区大字"档）
    title   = { size = 15, color = "edge" },
    -- 分区头（列表上方的"队伍 / 俱乐部"这类）：同色但小一档，避免和标题抢
    section = { size = 12, color = "edge" },
    -- 正文 / 行 / 按钮字
    body    = { size = 12, color = "neutral" },
    -- 小字：等级 / 计时 / 计数 / 次要说明
    caption = { size = 10, color = "neutral" },
}

--- 按层级设字体。`size` 可覆盖（个别窄窗的标题要塞回 12）。
function Skin:TextTier(fs, tier, size)
    if not fs then return fs end
    local t = self.TEXT[tier or "body"] or self.TEXT.body
    return self:Font(fs, size or t.size, "pixel", nil, t.color)
end

--- Restyle a FontString with one of the addon fonts and (optionally) a theme colour.  Records the old font so a rollback restores it.
function Skin:Font(fs, size, key, flags, colorKey)
    if not fs or type(fs.SetFont) ~= "function" then return fs end

    if not Marked(fs, "font") then
        Mark(fs, "font", true)
        local path, oldSize, oldFlags = fs:GetFont()
        local okSC, oldSR, oldSG, oldSB, oldSA = false
        local okSO, oldSX, oldSY = false
        if fs.GetShadowColor then okSC, oldSR, oldSG, oldSB, oldSA = pcall(fs.GetShadowColor, fs) end
        if fs.GetShadowOffset then okSO, oldSX, oldSY = pcall(fs.GetShadowOffset, fs) end
        if path then
            self:Record(function()
                if fs.SetFont then pcall(fs.SetFont, fs, path, oldSize, oldFlags) end
                if okSC and fs.SetShadowColor then pcall(fs.SetShadowColor, fs, oldSR, oldSG, oldSB, oldSA) end
                if okSO and fs.SetShadowOffset then pcall(fs.SetShadowOffset, fs, oldSX, oldSY) end
                Mark(fs, "autoShadow", nil)
                Mark(fs, "font", nil)
            end)
        end
    end

    -- 默认口径由 Media 双轨漏斗解析：≤13px 点阵硬边；>13px 大字轨无描边 + 2,-2 阴影（Widget:ApplyFontShadow 落地）。
    pcall(Widget.SetFont, Widget, fs, size or 12, key or "pixel", flags)
    if colorKey then
        self:ColorText(fs, colorKey)
    end
    return fs
end

--- Recolour a FontString to a theme slot, remembering the old colour.
--- 阴影不再在这里一刀清零：大字轨的 2,-2 阴影是字体政策的一部分，硬边轨的清阴影由 Widget:ApplyFontShadow 负责。
function Skin:ColorText(fs, colorKey)
    if not fs or type(fs.SetTextColor) ~= "function" then return fs end

    -- 走 Widget:PaletteColor 这唯一一份键表：Color:Get 的未知键会静默落成 edge，两层颜色就对不上。
    local r, g, b, a = Widget:PaletteColor(colorKey or "neutral")
    if not r then
        r, g, b, a = Color:GetNeutral()
    end

    if not Marked(fs, "color") then
        Mark(fs, "color", true)
        local oldR, oldG, oldB, oldA = fs:GetTextColor()
        self:Record(function()
            if fs.SetTextColor then fs:SetTextColor(oldR, oldG, oldB, oldA) end
            Mark(fs, "color", nil)
        end)
    end

    fs:SetTextColor(r, g, b, a or 1)
    return fs
end

--- 造一块挂底衬用的空框：parent 不是 ScriptObject（老窗口名现在是表 / 函数）→ 返回 nil，否则交给 CreateFrame 会抛 `Usage: CreateFrame(...)`；模板不存在 → 退回不带模板的框。
local function NewBackdropFrame(parent, levelOffset)
    if not Skin:IsScriptObject(parent) then return nil end
    local ok, frame = pcall(CreateFrame, "Frame", nil, parent, "BackdropTemplate")
    if not ok or not frame then
        ok, frame = pcall(CreateFrame, "Frame", nil, parent)
    end
    if not ok or not frame then return nil end
    -- 自建框白名单（Widget:Own）：我们造的框引用是脏的，不登记就会被"帧归属"判成别家插件，
    -- 之后任何递归扫描都会把自己刚挂的底衬连带子树整棵摘掉。
    Widget:Own(frame)
    local level = (parent.GetFrameLevel and parent:GetFrameLevel() or 1) + (levelOffset or -1)
    pcall(frame.SetFrameLevel, frame, math.max(0, level))
    pcall(frame.EnableMouse, frame, false)
    return frame
end

--- A themed backplate behind a Blizzard frame.  Built once, cached on the frame. `opts.host`：把背板挂到**另一个框**（这台客户端对"中间层容器里 level 0 的子框"不渲染，挂 Inset 下会整块隐形）。
-- @param opts { thickness=, bgAlpha=, borderAlpha=, borderKey=, inset=, bgSurface=, host=, levelOffset= }
function Skin:Panel(frame, opts)
    if not frame or not self:IsScriptObject(frame) then return nil end
    opts = opts or {}

    local inset = opts.inset or 0
    -- `topExtend`：把背板上沿向外多撑一段（聊天框用它扩出输入区）。**不能改默认 inset**，否则所有皮肤窗口一起上移。
    local topExtend = opts.topExtend or 0
    local bg = Marked(frame, "skinBg")
    local function AnchorPanel()
        pcall(bg.SetPoint, bg, "TOPLEFT", frame, "TOPLEFT", inset, -inset + topExtend)
        pcall(bg.SetPoint, bg, "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -inset, inset)
    end

    if not bg then
        bg = NewBackdropFrame(opts.host or frame, opts.levelOffset or -1)
        if not bg then return nil end
        AnchorPanel()
        Widget:Theme(bg, {
            thickness   = opts.thickness or 1,
            bgAlpha     = opts.bgAlpha or 0.85,
            borderAlpha = opts.borderAlpha,
            borderKey   = opts.borderKey,
            bgSurface   = opts.bgSurface,
        })
        self:PanelSheen(bg)
        Mark(bg, "skinPlate", true)
        Mark(bg, "panelTopExtend", topExtend)
        Mark(frame, "skinBg", bg)
        self:Track(bg)
    elseif (Marked(bg, "panelTopExtend") or 0) ~= topExtend then
        -- 背板是缓存的，opts 变了不能只靠 /reload；这两个点写在**我们自己的**背板上，不产生 taint。
        pcall(bg.ClearAllPoints, bg)
        AnchorPanel()
        Mark(bg, "panelTopExtend", topExtend)
    end

    -- 装饰斜纹：挂在**我们自己的**背板上，走 Widget:BarWeave（REPEAT + 1 texel/物理像素）。数字 = alpha。
    -- 织纹走 ADD 而非血条的 BLEND —— BLEND 在亮地图上增益塌到 3/255，ADD 的增益与底色无关（0.10 ≈ Δ10）。
    if opts.weave and Widget and Widget.BarWeave then
        pcall(Widget.BarWeave, Widget, bg, {
            alpha = type(opts.weave) == "number" and opts.weave or 0.05,
            blend = "ADD",
        })
    end

    pcall(bg.Show, bg)
    return bg
end

--- 找出一个窗口"正文凹槽"那个子框：优先 `frame.Inset`，没有就退回同名全局 `<窗口名>Inset`；不猜别的帧名。
function Skin:FindInset(frame)
    if not frame then return nil end
    local ok, inset = pcall(function() return frame.Inset end)
    if ok and inset and Widget:Readable(inset) then return inset end
    if type(frame.GetName) == "function" then
        local okN, name = pcall(frame.GetName, frame)
        if okN and name then
            local g = rawget(_G, name .. "Inset")
            if g and Widget:Readable(g) then return g end
        end
    end
    return nil
end

--- 给一个窗口补"正文凹槽"底色：先剥掉暴雪 inset 自带的美术件，再挂我们自己的背板（surface `lost` + 主题边框）。
--- **没有 inset 的窗口返回 nil、什么都不画**；**容器 alpha 必须亮回 1**（根窗 Strip 会把 `frame["Inset"]` 整框 Fade 成 α0）。
-- @param opts { bgSurface = "lost", bgAlpha = 0.96, borderKey =, thickness = }
--- 找一个窗口的内容区：`frame[suffix]` → 全局 `<frameName>..suffix` → **精确全局名**（三种命名暴雪都在用）；读不到返回 nil。
function Skin:FindRegion(frame, suffix)
    if not frame or type(suffix) ~= "string" or suffix == "" then return nil end
    local ok, region = pcall(function() return frame[suffix] end)
    if ok and region and Widget:Readable(region) then return region end
    if type(frame.GetName) == "function" then
        local okN, name = pcall(frame.GetName, frame)
        if okN and name then
            local g = rawget(_G, name .. suffix)
            if g and Widget:Readable(g) then return g end
        end
    end
    local exact = rawget(_G, suffix)
    if exact and Widget:Readable(exact) then return exact end
    return nil
end

--- 这个内容区是不是真的**在窗口里面**？@return true / false / nil（读不出来：还没排版）
--- 1.60 反例：`SocialUIFrame.Inset` 340×256 却摆在窗口外（L=499，窗口 16..426），照它铺底衬就浮出一块灰板。
--- 读几何可能拿到**机密数字**（比较会抛 `attempt to compare … secret number`）⇒ 一律 CanRead 之后再比。
local function RegionInsideWindow(region, frame)
    local function read(obj, m)
        if not obj or type(obj[m]) ~= "function" then return nil end
        local ok, v = pcall(obj[m], obj)
        if not ok or type(v) ~= "number" then return nil end
        local secrets = ns.Secrets
        if secrets and secrets.IsSecret and secrets.IsSecret(v) then return nil end
        return v
    end
    local rl, rr = read(region, "GetLeft"), read(region, "GetRight")
    local fl, fr = read(frame, "GetLeft"), read(frame, "GetRight")
    if not rl or not rr or not fl or not fr then return nil end
    if rl >= rr or fl >= fr then return nil end          -- 没排版（宽 0）⇒ 未知
    return not (rr < fl or rl > fr)
end

--- **玻璃边**：底衬内侧顶部 1px 极淡亮线 + 底部 1px 极淡暗线（纯平涂永远像灰板，内沿才有厚度）。
--- 1 **物理像素**走 `Media:SnapUnit(1)` + texel snapping；颜色跟环境走（顶 `edge` / 底 surface `panel`），RefreshSheens 重涂。
local sheens = setmetatable({}, { __mode = "k" })

local function PaintSheen(bg, top, bot)
    -- 2027-01-01 简洁化精修：顶沿亮线 0.05→0.10、底沿暗线 0.11→0.20 —— 平板本身不提亮，
    -- 只把「内沿 1px 玻璃边」画实一点，让纯平涂读得出厚度（Aurora 式安静面 + Andromeda 式利落收口）。
    local r, g, b = Color:GetEdge()
    pcall(top.SetVertexColor, top, r, g, b, 0.10)
    if bot then
        r, g, b = Color:GetSurface("panel")
        pcall(bot.SetVertexColor, bot, r, g, b, 0.20)
    end
    sheens[bg] = { top, bot }
end

--- 主题换了要重涂：单独一张弱表（背板被回收就自动摘掉，不必逐个登记回调；关皮肤时背板本身会被 Track 收走）。
function Skin:RefreshSheens()
    for bg, pair in pairs(sheens) do
        if bg and pair then PaintSheen(bg, pair[1], pair[2]) end
    end
end

function Skin:PanelSheen(bg)
    if not bg or Marked(bg, "sheen") then return end
    Mark(bg, "sheen", true)
    local px = Media and Media.SnapUnit and Media:SnapUnit(1) or 1
    local top = bg:CreateTexture(nil, "BORDER")
    if not top then return end
    top:SetColorTexture(1, 1, 1, 0.10)
    top:SetPoint("TOPLEFT", bg, "TOPLEFT", px, -px)
    top:SetPoint("TOPRIGHT", bg, "TOPRIGHT", -px, -px)
    top:SetHeight(px)
    if top.SetSnapToPixelGrid then pcall(top.SetSnapToPixelGrid, top, true) end
    if top.SetTexelSnappingBias then pcall(top.SetTexelSnappingBias, top, 0) end
    Mark(top, "art", true)
    local bot = bg:CreateTexture(nil, "BORDER")
    if bot then
        bot:SetColorTexture(0, 0, 0, 0.20)
        bot:SetPoint("BOTTOMLEFT", bg, "BOTTOMLEFT", px, px)
        bot:SetPoint("BOTTOMRIGHT", bg, "BOTTOMRIGHT", -px, px)
        bot:SetHeight(px)
        if bot.SetSnapToPixelGrid then pcall(bot.SetSnapToPixelGrid, bot, true) end
        if bot.SetTexelSnappingBias then pcall(bot.SetTexelSnappingBias, bot, 0) end
        Mark(bot, "art", true)
    end
    PaintSheen(bg, top, bot)
end

--- 内容区织纹默认档：2027-01-01 简洁化精修，0.14→0.06 —— 织纹只留一点布面底噪，不再抢内容。
--- ADD 混合后增益与底色无关；0.06 ≈ 6/255，近看有纹、远看是纯平面。已有显式 weave 的调用点原样保留；要关掉某处传 weave = false，绝不在 Well 内部改参数表。
local WELL_WEAVE_ALPHA = 0.06

--- 凹槽内沿发丝线：凹槽的 Skin:Panel 已有一圈主题边框（edge，0.65），这里在**内侧**再压一圈更淡的同色细线（0.28），构成「外沿强 / 内沿弱」的双线层次。零新增材质、零新增层（背板自己的 ARTWORK）。
--- **四边全部两点锚定，绝不读 frame 尺寸** —— 拿保护框的机密尺寸做算术会污染执行环境。
local wellRules = setmetatable({}, { __mode = "k" })

local function PaintWellRule(bg)
    local lines = wellRules[bg]
    if not lines then return end
    local r, g, b = Color:GetEdge()
    for i = 1, #lines do
        pcall(lines[i].SetVertexColor, lines[i], r, g, b, 0.16)
    end
end

function Skin:RefreshWellRules()
    for bg in pairs(wellRules) do
        PaintWellRule(bg)
    end
end

--- @param bg 我们自己的凹槽背板（Marked skinPlate）
function Skin:WellInsetRule(bg)
    if not bg or Marked(bg, "wellRule") or type(bg.CreateTexture) ~= "function" then return end
    local px = Media and Media.SnapUnit and Media:SnapUnit(1) or 1
    local gap = px * 2   -- 与外沿主题边框之间留一条缝，双线才读得出是两笔
    local lines = {}
    -- { 起点, 终点, 起点偏移x, 起点偏移y, 终点偏移x, 终点偏移y, 是横线 }
    local specs = {
        { "TOPLEFT",     "TOPRIGHT",     gap,  -gap, -gap, -gap, true  },
        { "BOTTOMLEFT",  "BOTTOMRIGHT",  gap,   gap, -gap,  gap, true  },
        { "TOPLEFT",     "BOTTOMLEFT",   gap,  -gap,  gap,  gap, false },
        { "TOPRIGHT",    "BOTTOMRIGHT", -gap,  -gap, -gap,  gap, false },
    }
    for i = 1, #specs do
        local s = specs[i]
        local tex = bg:CreateTexture(nil, "ARTWORK")
        if tex then
            tex:SetColorTexture(1, 1, 1, 1)
            tex:ClearAllPoints()
            tex:SetPoint(s[1], bg, s[1], s[3], s[4])
            tex:SetPoint(s[2], bg, s[2], s[5], s[6])
            if s[7] then tex:SetHeight(px) else tex:SetWidth(px) end
            if tex.SetSnapToPixelGrid then pcall(tex.SetSnapToPixelGrid, tex, true) end
            if tex.SetTexelSnappingBias then pcall(tex.SetTexelSnappingBias, tex, 0) end
            -- 不标 art 会被 SweepDeep 当暴雪美术压成 α0（HeaderRule 判例）
            Mark(tex, "art", true)
            lines[#lines + 1] = tex
        end
    end
    if #lines > 0 then
        wellRules[bg] = lines
        Mark(bg, "wellRule", lines)
        PaintWellRule(bg)
    end
end

--- 正文凹槽那一档（insetFrame.bg）—— 泛化版见 Skin:Well；这里是主凹槽的便捷入口。
function Skin:InsetWell(frame, opts)
    local inset = self:FindInset(frame)
    if not inset then return nil end
    return self:Well(frame, inset, opts)
end

--- 给窗口的**任意内容区**补「凹槽」底色（Skin:InsetWell 的泛化）。region 可传对象或名字后缀，解析不到且 `opts.lazy ~= false` 时挂 Widget:PollWatch 等懒建。@return 背板对象，或 nil（区不存在且尚未懒建）。
function Skin:Well(frame, region, opts)
    if not frame then return nil end
    opts = opts or {}
    if type(region) == "string" then
        local suffix = region
        region = self:FindRegion(frame, suffix)
        if not region then
            -- 懒建区有两种：随窗口建的，和**翻页 / 切页时才建**的（ShowWatch 只在显示时补一次、赶不上切页）
            -- ⇒ 自注销 PollWatch（0.5s，找到即 Unwatch）；FindRegion 只是两次表查，空转代价可忽略。
            if opts.lazy ~= false and Widget and Widget.PollWatch and Widget.Unwatch then
                local fn
                fn = function(f)
                    local found = self:FindRegion(f, suffix)
                    if found then
                        Widget:Unwatch(f, fn) -- 按值匹配注销（PollWatch 的 entry 不认）
                        self:Well(f, found, opts)
                    end
                end
                Widget:PollWatch(frame, fn, 0.5)
            end
            return nil
        end
    end
    if not region or not self:IsScriptObject(region) then return nil end
    -- 内容区不在窗口里 ⇒ 不铺底衬（1.60 合并社交窗的 inset 摆在窗口外，铺了就在屏幕中间浮出灰板）；
    -- **已经铺过的要收掉**：Apply 时宽 0 会被判成"在里面"，窗口打开后这块区才挪到窗外。
    local inside = RegionInsideWindow(region, frame)
    if inside == false then
        local bg = Marked(region, "skinBg")
        if bg then
            pcall(bg.Hide, bg)
            Mark(region, "skinBg", nil)
        end
        return nil
    end
    if inside == nil then
        -- 几何还读不出来（窗口没排版）⇒ 先不铺，等它显示时补一趟。
        -- 与上面那段"后缀解析不到"的兜底同一套写法：PollWatch 0.5 秒找到即自注销。
        if opts.lazy ~= false and Widget and Widget.PollWatch and Widget.Unwatch then
            if not Marked(region, "wellPending") then
                Mark(region, "wellPending", true)
                local fn
                fn = function(f)
                    if not Marked(region, "wellPending") then return end
                    local v = RegionInsideWindow(region, f)
                    if v == true then
                        Widget:Unwatch(f, fn)
                        Mark(region, "wellPending", nil)
                        self:Well(f, region, opts)
                    elseif v == false then
                        -- 确定在窗口外面 ⇒ 不用再等了（自注销，别挂一条永远失败的轮询）
                        Widget:Unwatch(f, fn)
                        Mark(region, "wellPending", nil)
                    end
                end
                Widget:PollWatch(frame, fn, 0.5)
            end
        end
        return nil
    end
    self:Strip(region)
    local okA, a = pcall(region.GetAlpha, region)
    if okA and a and a <= 0.001 then
        pcall(region.SetAlpha, region, 1)
    end
    -- 背板挂到窗口本体（host = frame）而不是 region 名下：本客户端对"中间层容器里 level 0 的子框"不渲染。
    -- opts.panel == false 时纯剥离（Bg 类原生承托美术身后已有背板）；仍可单独要装饰斜纹，织纹直接挂 region。
    if opts.panel == false then
        if opts.weave and Widget and Widget.BarWeave then
            local ok, weave = pcall(Widget.BarWeave, Widget, region, {
                alpha = type(opts.weave) == "number" and opts.weave or 0.05,
                blend = "ADD",   -- 面板装饰织纹与 Skin:Panel 同口径（血条仍 BLEND）
            })
            if ok and weave then Mark(weave, "art", true) end  -- 防后续的 Strip 把它当暴雪美术压掉
        end
        return region
    end
    local bg = self:Panel(region, {
        host        = frame,
        bgSurface   = opts.bgSurface or "lost",
        bgAlpha     = opts.bgAlpha or 0.96,
        borderKey   = opts.borderKey,
        borderAlpha = opts.borderAlpha,
        thickness   = opts.thickness or 1,
        -- 织纹：显式值（含 false 关闭）优先，没传走默认档；只写我们自己的背板上的 texture
        weave       = opts.weave == nil and WELL_WEAVE_ALPHA or opts.weave,
        -- **留白**（作者口径 11-14）：凹槽的板往里退 2 —— 内容区与窗框之间留一条缝，面板才有"呼吸"。只退我们自己的板，暴雪的布局一动不动。
        inset       = opts.inset or 4,
    })
    if bg then self:WellInsetRule(bg) end
    return bg
end

--- A backplate for a control that already sits inside a panel, drawn *under* the control (buttons / drop-downs / edit boxes).
function Skin:ControlBg(frame, opts)
    if not frame or not self:IsScriptObject(frame) then return nil end
    opts = opts or {}

    local bg = Marked(frame, "controlBg")
    if not bg then
        bg = NewBackdropFrame(frame, -1)
        if not bg then return nil end
        -- **留白**：`opts.inset > 0` 时板往里退这么多（相邻的行 / 手牌之间就出现缝）；
        -- 默认 0 = 贴满（小控件贴满才像"按钮"，退缝会显碎）。
        local pad = opts.inset
        if pad and pad > 0 then
            pcall(bg.SetPoint, bg, "TOPLEFT", frame, "TOPLEFT", pad, -pad)
            pcall(bg.SetPoint, bg, "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -pad, pad)
        else
            pcall(bg.SetAllPoints, bg, frame)
        end
        Widget:Theme(bg, {
            thickness   = opts.thickness or 1,
            bgAlpha     = opts.bgAlpha or 0.9,
            borderAlpha = opts.borderAlpha,
            borderKey   = opts.borderKey,
        })
        Mark(frame, "controlBg", bg)
        self:Track(bg)
    end

    pcall(bg.Show, bg)
    return bg
end

--- Hover feedback on a Blizzard control: lift the plate we own under it. **不 HookScript**（那会往暴雪框的脚本槽写我们的函数、把框标脏），改用轮询 `Widget:HoverWatch`。
--- 悬停时背板抬一档命名亮度（surface `hover`）+ 边框换 highlight；只写我们自己的背板，暴雪 region 一个不碰。
function Skin:HoverHighlight(control, opts)
    if not control or type(control) ~= "table" then return end
    if Marked(control, "hover") then return end
    Mark(control, "hover", true)
    opts = opts or {}

    local function plate()
        local bg = Marked(control, "skinBg") or Marked(control, "controlBg")
        -- 悬停短过渡（美术提升 ⑦）：只给我们自己 Theme 过的背板登记，暴雪框的背板拿不到条目、保持瞬时切档；登记一次即可（Widget:EnableHoverFade 幂等）。
        if bg then Widget:EnableHoverFade(bg) end
        return bg
    end

    Widget:HoverWatch(control, function()
        local bg = plate()
        if not bg then return end
        if not Widget:SetHoverLift(bg, true) then
            -- 边框写入统一走 Widget:BorderColor：接过轻量底衬的框写我们那张描边贴图，
            -- 没有底衬的（暴雪自己带背板的控件）它内部仍调原方法 —— 与以前逐字节一致。
            local r, g, b = Color:GetHighlight()
            Widget:BorderColor(bg, r, g, b, opts.alpha or 1)
        end
    end, function()
        local bg = plate()
        if not bg then return end
        if not Widget:SetHoverLift(bg, false) then
            Widget:Refresh(bg)
        end
    end)
end

--- Give a restyled control its pressed and disabled states back: 背板按下变暗、禁用压暗一档（按明度读）。
--- HoverHighlight 负责悬停；apply() 在按下后自己重算悬停色，抬起时不丢 hover tint。
function Skin:ControlState(control, opts)
    if not control or type(control) ~= "table" then return end
    if Marked(control, "state") then return end
    Mark(control, "state", true)
    opts = opts or {}

    local pressed = false

    local function apply()
        local bg = Marked(control, "controlBg") or Marked(control, "skinBg")
        if not bg then return end

        local enabled = true
        if type(control.IsEnabled) == "function" then
            local ok, value = pcall(control.IsEnabled, control)
            if ok then enabled = value and true or false end
        end

        if not enabled then
            -- 禁用靠**明度**读出来（美术提升 ⑤/⑥）：底色走命名 surface `disabled` （比 panel 低一档、neutral 色相），边框 neutral 保留可见 alpha，不再把底压成纯黑 0.25、也不靠 alpha 0.3 把整块抹成透明残片。
            local r, g, b = Color:GetSurface("disabled")
            Widget:BackdropColor(bg, r, g, b, opts.disabledBgAlpha or opts.bgAlpha or 0.9)
            r, g, b = Color:GetNeutral()
            Widget:BorderColor(bg, r, g, b, opts.disabledAlpha or opts.alpha or 1)
            return
        end

        if pressed then
            local r, g, b = Color:GetBorder()
            Widget:BorderColor(bg, r, g, b, 0.35)
            Widget:BackdropColor(bg, 0, 0, 0, (opts.bgAlpha or 0.9) * 0.6)
            return
        end

        -- Widget:IsMouseOver, not a bare IsMouseOver: this client can return a SECRET boolean from it (SecretWhenAnchoringSecret), and `value and true` on a secret raises.
        if Widget:IsMouseOver(control) then
            local r, g, b = Color:GetHighlight()
            Widget:BorderColor(bg, r, g, b, opts.alpha or 1)
            return
        end

        Widget:Refresh(bg)
    end

    -- **暴雪控件绝不 HookScript / hooksecurefunc**：两个都会往暴雪框体的脚本/方法槽里写东西，把框体标脏（法术书图标那条 OnIconEnter → ClearOnBarHighlightMarks 就是这么被污染的）。
    -- 自建控件（opts.stateHooks）走 Widget:StateHooks 的三入口覆盖：Enable / Disable / SetEnabled 都回调，
    -- 免掉 0.2s 轮询；钩不上就留轮询兜底。hover/down/up 仍走 HoverWatch（那三个入口没有可钩的方法）。
    local lastEnabled = nil
    local function checkState()
        local enabled = true
        if type(control.IsEnabled) == "function" then
            local ok, value = pcall(control.IsEnabled, control)
            if ok then enabled = value and true or false end
        end
        if enabled ~= lastEnabled then
            lastEnabled = enabled
            apply()
        end
    end
    Widget:HoverWatch(control, apply, apply, function()
        pressed = true; apply()
    end, function()
        pressed = false; apply()
    end)
    if not (opts.stateHooks and Widget:StateHooks(control, checkState)) then
        Widget:PollWatch(control, checkState)
    end

    apply()
end

-- The control helpers below are *re-appliable*: fades are idempotent through the side-table mark "hidden" (cleared
-- by Rollback) and created objects (backplate, tab underline, thumb fill) are cached on the frame and only toggled,
-- so no helper short-circuits the whole visual pass.

--- Restyle a Blizzard button (flat Monet plate + themed border + font). 列表行 / 按钮底这一类**新式 atlas**（11-05 子帧探针：社交窗 `friends-card-* ×12`、
--- `common-button-list/tertiary ×22` 全是 `α1.00 暴雪原样`，宿主是 ScrollBox 下第 4 层的匿名 Button）。
local ROW_ART_PATTERNS = {
    "friends%-card%-",
    "common%-button%-list",
    "common%-button%-tertiary",
    -- 拍卖行（AuctionHouseFrame）的列表行与左侧分类行：条纹 / 底图是装饰，`-highlight` / `-select`
    -- 是悬停和选中态（画在 OVERLAY + ADD 混合上，不是 HIGHLIGHT 层 —— 判层会漏掉它们）。
    "auctionhouse%-ui%-row%-",
    "auctionhouse%-nav%-button%-",
}

--- 只压**认得出来的那几个** region：行里还有职业图标与名字，整框 `regions = true` 会把图标一起压掉；
--- 选中态（HIGHLIGHT 层）换成我们的 barfill 染边框色 —— 列表必须看得出选中。
function Skin:FadeRowArt(button)
    local okRegions, regions = pcall(function() return { button:GetRegions() } end)
    if not okRegions or type(regions) ~= "table" then return false end
    local touched = 0
    for _, reg in ipairs(regions) do
        -- 与 IsContentIcon 共用 ArtIdentity：atlas 与 file= 路径都认（P1-9）。
        -- 现有三条判据都是 atlas 专名，不会误命中路径；机制统一后补 file= 装饰判据即可生效。
        local low = ArtIdentity(reg)
        if low then
            for i = 1, #ROW_ART_PATTERNS do
                if low:find(ROW_ART_PATTERNS[i]) then
                    local isHighlight = false
                    local tintAlpha = 0.45
                    if type(reg.GetDrawLayer) == "function" then
                        local okL, layer = pcall(reg.GetDrawLayer, reg)
                        isHighlight = okL and layer == "HIGHLIGHT"
                    end
                    -- 拍卖行把状态图放在 OVERLAY（ADD）上：按图名收口，否则"选中 / 悬停"会被当装饰压掉。
                    if low:find("%-select$") then
                        isHighlight, tintAlpha = true, 0.5
                    elseif low:find("%-highlight$") then
                        isHighlight, tintAlpha = true, 0.28
                    end
                    if isHighlight then
                        if self:SwapArt(reg, "monet_barfill") then
                            local okC, r, g, b = pcall(Color.GetBorder, Color)
                            if okC and r and type(reg.SetVertexColor) == "function" then
                                reg:SetVertexColor(r, g, b, tintAlpha)
                            end
                            touched = touched + 1
                        end
                    else
                        self:Fade(reg)
                        touched = touched + 1
                    end
                    break
                end
            end
        end
    end
    return touched > 0
end

function Skin:Button(button, opts)
    if not button then return button end

    -- **滚动条步进钮走专门那条路**：通用档只压图不补图 ⇒ `minimal-scrollbar-arrow-*` 被压成 α0 却没放 V 形。
    -- 步进钮有**两条腿**：① 图在按钮自己的 region 上（`ScrollArrowButton` 按 atlas 认脸）；
    -- ② 图在子件 `button.Texture`、方向记在 `upTexture` 字段 / 安全属性（只有 `Skin:Stepper` 认）。
    if self:ScrollArrowButton(button) then return button end
    if self:Stepper(button) then return button end

    opts = opts or {}

    self:Strip(button, { keep = opts.keep })
    self:FadeButtonArt(button)
    -- 行底 / 按钮底的 atlas 家族（`friends-card-*`、`common-button-*`）：通用档压不到它们（那些图在 region 上，不是 NormalTexture），所以在这里单独认脸换掉。
    pcall(self.FadeRowArt, self, button)
    self:ControlBg(button, {
        thickness   = opts.thickness or 1,
        bgAlpha     = opts.bgAlpha or 0.9,
        borderAlpha = opts.borderAlpha,
        borderKey   = opts.borderKey,
        -- 透传"留白"：`Skin:Button(..., { inset = 1 })` 让列表行之间出现缝（默认 0 = 贴满）。
        inset       = opts.inset,
    })

    local text = self:GetText(button)
    if text then
        self:Font(text, opts.size or 12, opts.fontKey or "pixel", opts.flags, opts.textKey or "neutral")
    end

    self:HoverHighlight(button, { alpha = opts.borderAlpha or 1 })
    self:ControlState(button, { alpha = opts.borderAlpha or 1, bgAlpha = opts.bgAlpha or 0.9,
                                stateHooks = opts.stateHooks })
    return button
end

-- 折叠 / 展开钮（角色声望、技能的分组头与子头，任务列表头，右栏开关）：暴雪在 RefreshIcon /
-- UpdateCollapsedState 里**运行期** SetAtlas / SetTexture 切 +/- 方向 ⇒ 不能改它的 atlas（会被
-- 下一趟顶回，§8.99 邮箱判例）。只做两件互不冲突的事：把金色整行底图 / 高亮每趟压 α0；
-- 方向图标保留可见、染主题 edge。顶点色 alpha 与 SetAlpha 共用存储（AGENTS）⇒ 图标只走
-- SetVertexColor，绝不再对它 FadeHold（否则把 α1 顶回 0，折叠语义就没了）。
local DISCLOSURE_ICON_PAT = {
    "campaign%-headericon", "common%-button%-list%-plus", "common%-button%-list%-minus",
    "ui%-spellbookicon", "ui%-plusbutton",
}
local function IsDisclosureIcon(tex)
    local low = ArtIdentity(tex)
    if not low then return false end
    for i = 1, #DISCLOSURE_ICON_PAT do
        if low:find(DISCLOSURE_ICON_PAT[i]) then return true end
    end
    return false
end

local function TintDisclosureIcon(tex, icons)
    if not tex or type(tex.SetVertexColor) ~= "function" then return end
    local r, g, b = Widget:PaletteColor("edge")
    if not r then return end
    pcall(tex.SetVertexColor, tex, r, g, b, 1)
    icons[#icons + 1] = tex
end

function Skin:DisclosureButton(button, opts)
    if not button or not self:IsScriptObject(button) then return button end
    opts = opts or {}

    -- 图标表是旁表（不往暴雪框上写字段）；暴雪换 atlas 不换顶点色，但要防行对象回收后换件 ⇒ 每趟重收。
    local icons = Marked(button, "disclosureIcons")
    if not icons then
        icons = {}
        Mark(button, "disclosureIcons", icons)
        self:Record(function() self:ClearTintersFor(button) end)
        self:OnTheme(function()
            local r, g, b = Widget:PaletteColor("edge")
            if not r then return end
            for i = 1, #icons do
                local tex = icons[i]
                if tex and type(tex.SetVertexColor) == "function" then
                    pcall(tex.SetVertexColor, tex, r, g, b, 1)
                end
            end
        end, button)
    else
        for i = #icons, 1, -1 do icons[i] = nil end
    end

    -- 暴雪换向靠 SetAtlas / SetTexture（我们只染顶点色、不碰 atlas）。给认出来的方向贴图挂一条
    -- 受控 post-hook：下一拍重涂本钮，省得等 1s 轮询才跟着变色。钩子入口自己守非保护框 + 受限期。
    local repaint = Marked(button, "disclosureRepaint")
    if not repaint then
        repaint = function()
            local saved = Marked(button, "disclosureOpts")
            if saved then pcall(self.DisclosureButton, self, button, saved) end
        end
        Mark(button, "disclosureRepaint", repaint)
    end
    Mark(button, "disclosureOpts", opts or {})

    -- 小钮（右栏折叠开关 22×22 那类）：整颗钮只装得下一张方向图，NormalTexture 就是它本身 ——
    -- 按图案认脸认不出（右栏箭头是 file 贴图，名字不在 DISCLOSURE_ICON_PAT 里）就会把它当底图压成
    -- α0，实机表现为「按钮还在、框里空白」。所以 ≤40px 的钮不认名字，Normal 一律按方向图标待。
    -- opts.ownArrow：调用方自己画了方向图（角色窗右栏开关），这时暴雪那张图整张让位、也不染色，
    -- 否则两份箭头会叠在一起。
    local ownArrow = opts.ownArrow == true
    local smallButton = false
    if type(button.GetWidth) == "function" then
        local okW, w = pcall(button.GetWidth, button)
        if okW and type(w) == "number" and w > 0 and w <= 40 then smallButton = true end
    end

    -- ① 装饰（整行 collapseExpand 底图、暴雪高亮）每趟压回 α0；方向图标不能压。
    for _, getter in ipairs({ "GetNormalTexture", "GetPushedTexture", "GetDisabledTexture", "GetHighlightTexture" }) do
        local fn = button[getter]
        if type(fn) == "function" then
            local tex = fn(button)
            if tex and not IsDisclosureIcon(tex)
               and not (smallButton and not ownArrow and getter == "GetNormalTexture") then
                self:FadeHold(tex)
            end
        end
    end
    -- ①b `ReputationHeaderTemplate` 这类分组头的整行金底图 / 高亮是 **BACKGROUND / HIGHLIGHT 层的匿名
    --    region**（没有 GetNormalTexture getter，§header XML 实证），上面那条循环一个都摸不到 ⇒
    --    直接扫自己的 regions，按 atlas 认脸压回；带 parentKey 的方向图标（StateIcon / Icon / 名单里的
    --    campaign-headericon、plus/minus）一律豁免，压了就等于删掉"展开还是收起"的语义。
    local okR, regions = pcall(function() return { button:GetRegions() } end)
    if okR then
        for _, reg in ipairs(regions) do
            if not IsDisclosureIcon(reg) then
                local low = ArtIdentity(reg)
                if low and (low:find("common%-button%-list%-collapseexpand")
                            or low:find("ui%-plusbutton%-hilight")) then
                    self:FadeHold(reg)
                end
            end
        end
    end
    -- ② 方向图标：Normal/Pushed（campaign 图标 / 右栏箭头）+ .Icon（CollapseButtonTemplate）
    --    + .StateIcon（分组头 plus/minus，Strip 会把它压成 α0，这里一并用顶点色抬回）。
    for _, getter in ipairs({ "GetNormalTexture", "GetPushedTexture" }) do
        local fn = button[getter]
        if type(fn) == "function" then
            local tex = fn(button)
            if tex and not ownArrow
               and (IsDisclosureIcon(tex) or (smallButton and getter == "GetNormalTexture")) then
                TintDisclosureIcon(tex, icons)
                if Widget.HookAppearance then
                    pcall(Widget.HookAppearance, Widget, tex, { "SetAtlas", "SetTexture" }, repaint)
                end
            end
        end
    end
    for _, key in ipairs({ "Icon", "StateIcon" }) do
        local ok, tex = pcall(function() return button[key] end)
        if ok and tex and type(tex.SetVertexColor) == "function" and not ownArrow then
            TintDisclosureIcon(tex, icons)
            if Widget.HookAppearance then
                pcall(Widget.HookAppearance, Widget, tex, { "SetAtlas", "SetTexture" }, repaint)
            end
        end
    end

    -- ③ 底板 + 悬停 / 按下反馈：与全仓其他控制件同一套（Skin:Button 的薄底板档）。
    local bgAlpha = opts.bgAlpha or 0.55
    self:ControlBg(button, { thickness = opts.thickness or 1, bgAlpha = bgAlpha, borderAlpha = opts.borderAlpha })
    self:HoverHighlight(button, { alpha = opts.borderAlpha or 1 })
    self:ControlState(button, { alpha = opts.borderAlpha or 1, bgAlpha = bgAlpha })
    return button
end

--- §8.90 把 "#rrggbb" 解成 0..1 的 r,g,b；非法返回 nil（调用点走兜底）。
--- 解析实现在 `Math:HexToRGB`（配置面板的色板共用同一个漏斗）。
local function HexToRGB(hex)
    return ns.Math:HexToRGB(hex)
end

--- §8.90 读聊天页签三态配置色（Normal / Selected / Flash）。DB 没配或非法时走兜底：
--- 普通→主题边色（贴近旧观感），选中→白，未读→警示红。
local function TabColor(state)
    local db = (type(ns.DB) == "function") and ns:DB() or nil
    local cfg = db and db.skins
    local hex = cfg and cfg["tabColor" .. state]
    local r, g, b = HexToRGB(hex)
    if r then return r, g, b end
    if state == "Selected" then return 1, 1, 1 end
    if state == "Flash" then return 1, 0.42, 0.42 end
    local er, eg, eb = Color:GetBorder(); return er, eg, eb
end

--- §8.90 页签是否处于「未读闪烁」：暴雪把未读指示画在 `ChatFrameNTabFlash` 上，其 FlashAnim 在播放即代表未读。读不到 / 异常一律按「非闪烁」处理（保守，不误染）。
local function TabIsFlashing(tab)
    if type(tab.GetName) ~= "function" then return false end
    local ok, nm = pcall(tab.GetName, tab)
    if not ok or type(nm) ~= "string" or nm == "" then return false end
    local flash = _G[nm .. "TabFlash"]
    if not flash then return false end
    local okP, playing = pcall(function()
        return flash.FlashAnim and type(flash.FlashAnim.IsPlaying) == "function"
            and flash.FlashAnim:IsPlaying()
    end)
    return okP and playing or false
end

--- Reflect the selection state on a tab's Monet underline (Button -> Strip fades SelectedTexture too, so
--- the underline has to carry the state; a panel swaps tabs with no per-tab event we can subscribe to).
function Skin:UpdateTabState(tab)
    local underline = tab and Marked(tab, "tabBar")
    if not underline then return end

    local selected = false
    if type(tab.IsSelected) == "function" then
        local ok, value = pcall(tab.IsSelected, tab)
        if ok then selected = value and true or false end
    elseif type(tab.Selected) == "table" and type(tab.Selected.GetAlpha) == "function" then
        -- No IsSelected on this template (SettingsPanel's own tabs, for one): fall back to the stock selected art,
        -- which Skin:Fade has already driven to alpha 0 -- so read what the tab wants,
        -- not what we left on screen.
        local ok, alpha = pcall(tab.Selected.GetAlpha, tab.Selected)
        if ok then selected = (alpha or 0) > 0 end
    end

    -- §8.90 三态色：未读闪烁 > 选中 > 普通。普通保持 0.25 弱显（旧观感），选中 / 未读抬满。
    local flashing = TabIsFlashing(tab)
    local state = flashing and "Flash" or (selected and "Selected" or "Normal")
    local r, g, b = TabColor(state)
    local a = (selected or flashing) and 1 or 0.25
    underline:SetVertexColor(r, g, b, a)
    underline:Show()

    -- **整框 alpha 的鬼影**：暴雪按"未读 / 非活动"把整个页签框淡到 `0.4` / `0.2`，我们的贴图与文字挂在同一个框上会跟着消失。登记过 `tabFullAlpha` 的页签把整框抬回 1（空闲时它不会自己顶回来）。
    if Marked(tab, "tabFullAlpha") then
        local S = ns.Secrets   -- 不能用文件末尾那个 `local Secrets`（它在下面 2200+ 行才声明，这里会是全局 nil）
        local ok, a = pcall(tab.GetAlpha, tab)
        local num = ok and type(a) == "number" and (not S or not S.IsSecret(a)) and a or nil
        if num and num < 0.99 then pcall(tab.SetAlpha, tab, 1) end
    end
end

--- 页签选中态的跟随：**不 hooksecurefunc(PanelTemplates_SelectTab/DeselectTab)** —— 全局函数钩子会让切页签的调用链被记成 "tainted by MonetUI"（实机：进编辑模式时暴雪小队框 setup 抛 compare 'oldR' (secret)）。
--- 2026-12-04 起补一条**对象方法**通道（照 EUI 的 `SetTabVisuallySelected` 钩法，但收窄到每颗 tab 自己）：
--- `tab:SetTabVisuallySelected(selected)` 一变就重涂这一颗；轮询驱动保留但降频到 1 秒当兜底
--- （有些模板没有这个方法，或选中态由别处（Selected 贴图淡出）驱动）。
local tabWatch = setmetatable({}, { __mode = "k" })
local tabHooked = setmetatable({}, { __mode = "k" })
local tabId

local function RepaintTab(tab)
    local S = ns.Skin
    if S then pcall(S.UpdateTabState, S, tab) end
end

local function EnsureTabDriver(Skin)
    if tabId then return end
    tabId = Scheduler:Every(1000, function()
        for tab in pairs(tabWatch) do
            pcall(Skin.UpdateTabState, Skin, tab)
        end
    end, "皮肤:Tab指示")
end

local function WatchTab(Skin, tab)
    if not tab then return end
    tabWatch[tab] = true
    if not tabHooked[tab] and type(tab.SetTabVisuallySelected) == "function" then
        local ok = pcall(_G.hooksecurefunc, tab, "SetTabVisuallySelected", RepaintTab)
        if ok then tabHooked[tab] = true end
    end
    EnsureTabDriver(Skin)
end

--- Restyle a tab button (square, themed, accent underline that follows the selection state).
function Skin:Tab(tab, opts)
    if not tab then return tab end
    -- 1.60 实测：QuestLogFrameTab1/2 与 InspectFrameTab1/2 是**一张表**（页签系统换成 TabInfo），不是框体。
    -- Need 已把它记成 notObject:table，这里必须自己收口，否则 tab:CreateTexture 抛 nil value。
    if not self:IsScriptObject(tab) then return tab end
    -- 调用点传 `fullAlpha = true` ⇒ 这条页签不吃暴雪的"未读 / 非活动"整框淡化（判据与代价见 `UpdateTabState` 末段；聊天页签实测被压到 0.2~0.4）。
    -- 走 `ns:Mark` 的旁表，不往暴雪框上写字段。
    if opts and opts.fullAlpha then Mark(tab, "tabFullAlpha", true) end
    self:Button(tab, opts)

    if not Marked(tab, "tab") then
        Mark(tab, "tab", true)
        local underline = tab:CreateTexture(nil, "OVERLAY")
        -- Height and offsets go through SnapUnit.  At uiScale 0.71 a raw 2-unit underline is 1.42 physical px and
        -- the raw 1-unit offset sits on a half pixel, so it goes soft while every flat
        -- border beside it stays exact -- the failure mode Media:SnapUnit exists to prevent.
        underline:SetPoint("BOTTOMLEFT", tab, "BOTTOMLEFT", Media:SnapUnit(4), Media:SnapUnit(1))
        underline:SetPoint("BOTTOMRIGHT", tab, "BOTTOMRIGHT", -Media:SnapUnit(4), Media:SnapUnit(1))
        underline:SetHeight(Media:SnapUnit(2))
        underline:SetColorTexture(1, 1, 1, 1)
        Mark(tab, "tabBar", underline)
        self:Track(underline)
        WatchTab(self, tab)
        self:Record(function() self:ClearTintersFor(underline) end)
        self:OnTheme(function()
            -- §8.90 下划线颜色由 UpdateTabState 按三态统一上色（不再硬编码主题边色）。
            Skin:UpdateTabState(tab)
        end, underline)
    end
    self:UpdateTabState(tab)
    return tab
end

--- 新式滚动条步进钮（`MinimalScrollBar` / `WowTrimScrollBar`）：箭头画在**一个** `button.Texture` 上， mixin 每次状态变化都 `SetAtlas` 重设 ⇒ 只能把原图压 α0、自己叠一层（它只 SetAtlas、不碰 alpha）。
--- 方向**不猜几何**，读它自己的图键（`upTexture` / `normalTexture`）—— `Back` / `Forward` 看不出横向纵向。
local STEPPER_ATLAS_DIR = {
    ["UI-ScrollBar-ScrollUpButton-Up"]          = "up",
    ["UI-ScrollBar-ScrollDownButton-Up"]        = "down",
    ["UI-ScrollBar-ScrollLeftButton-Up"]        = "left",
    ["UI-ScrollBar-ScrollRightButton-Up"]       = "right",
    ["UI-ScrollBar-ClassicScrollUpButton-Up"]   = "up",
    ["UI-ScrollBar-ClassicScrollDownButton-Up"] = "down",
    ["minimal-scrollbar-arrow-top"]             = "up",
    ["minimal-scrollbar-arrow-bottom"]          = "down",
    ["minimal-scrollbar-arrow-left"]            = "left",
    ["minimal-scrollbar-arrow-right"]           = "right",
}

--- 给一只**新式**步进钮换箭头。老式（图在 GetNormalTexture 上的）直接返回 false，交给 `Skin:ScrollBar` 的 SwapArt 那条。幂等：`Marked(button, "scrollArrow")` 去重，和 `Skin:ScrollArrowButton` 共用一个标记，谁先到谁做。
function Skin:Stepper(button)
    if not button or Marked(button, "scrollArrow") then return false end
    local tex = button.Texture
    if not tex or type(tex.SetAlpha) ~= "function" then return false end
    if self:TexOf(button, "GetNormalTexture") then return false end
    -- 方向键有**两个来源**：老写法是 Lua 字段（`button.upTexture`），而 `CharacterStatsPaneScrollBox` / `ChatFrame1` 那批 MinimalScrollBar 只存在**安全属性**上（`frame:GetAttribute("upTexture")`）。
    -- 只读字段 ⇒ 原图被压成 α0、V 形却没放上去（`arrows` 探针的"无我们的图"就是这一批）。
    local key = button.upTexture or button.normalTexture
    if type(key) ~= "string" and type(button.GetAttribute) == "function" then
        for _, attr in ipairs({ "upTexture", "normalTexture", "downTexture" }) do
            local okA, v = pcall(button.GetAttribute, button, attr)
            if okA and type(v) == "string" and v ~= "" and Secrets.CanRead(v) then
                key = v
                break
            end
        end
    end
    local dir = key and STEPPER_ATLAS_DIR[key]
    if not dir then return false end
    -- 步进钮是 18×16 这种非正方形，用统一折线字形：字号按短边折算，保持与翻页箭头的空心 V 形一致。
    local s = math.min(button:GetWidth() or 16, button:GetHeight() or 16)
    local px = math.clamp(math.round(s * 1.3), 12, 22)
    local glyph = Widget:IconGlyph(button, "chevron_" .. dir, px, "border")
    if not glyph then return false end
    Mark(button, "scrollArrow", true)
    glyph:SetPoint("CENTER", button, "CENTER", 0, 0)
    Mark(button, "scrollArrowGlyph", glyph)

    -- 压原图 + 它自己的 hover 高亮层（Overlay）：两层都是暴雪的图。
    self:Fade(tex)
    if button.Overlay and type(button.Overlay.SetAlpha) == "function" then
        self:Fade(button.Overlay)
    end
    return true
end

--- 窗口肖像的候选件（字段优先，字段都没有再看同名全局）。1.60 里肖像有三种放法，只认 `frame.Portrait` 会漏一半：
--- `PortraitFrameTemplate` 一族（`frame.Portrait` + `<窗口名>Portrait`）；`PortraitContainer`（1×1 宿主框，里面挂 62×62 徽记，**没有** `.Portrait`）；`PortraitOverlay`（814×426 覆盖层，里面 4 张 60×60 徽记）。
local PORTRAIT_FIELDS = { "Portrait", "PortraitContainer", "PortraitOverlay" }

local function IsButtonObject(obj)
    if type(obj) ~= "table" or type(obj.IsObjectType) ~= "function" then return false end
    local ok, v = pcall(obj.IsObjectType, obj, "Button")
    return (ok and v) or false
end

local function PortraitHosts(frame)
    local out = {}
    local hosts = { frame }
    local border = frame.BorderFrame
    if type(border) == "table" then hosts[#hosts + 1] = border end
    for _, host in ipairs(hosts) do
        for _, key in ipairs(PORTRAIT_FIELDS) do
            local obj = host[key]
            -- **按钮身上的 `Portrait` 不是肖像**：1.60 实测 `CharacterMicroButton.Portrait` 是颗 18×26 的 `RTPortrait1` 小图，那其实是微菜单按钮的脸（压掉就成了空白按钮）。
            -- 窗口肖像都挂在窗口 / BorderFrame 这类普通框上，所以按"宿主是不是按钮"就能分开。
            if type(obj) == "table" and key == "Portrait" and IsButtonObject(host) then obj = nil end
            if type(obj) == "table" then out[#out + 1] = obj end
        end
    end
    local okN, name = pcall(frame.GetName, frame)
    if okN and type(name) == "string" then
        local g = rawget(_G, name .. "Portrait")
        if type(g) == "table" then out[#out + 1] = g end
    end
    return out
end

--- 把一个肖像件压掉：贴图 → α0 + `SetShown(false)`；宿主框 → 递归它的贴图（深度 2）。
--- **3D 模型一律不碰**（`PlayerModel` / `DressUpModel`）：有些窗口的"肖像"是角色模型，那不是暴雪贴上去的美术，压不掉也不该压（角色窗 / 试衣间的模型要留着）。
local function HidePortraitTree(self, host, depth)
    if type(host) ~= "table" then return 0 end
    local okK, kind = pcall(host.GetObjectType, host)
    if not okK or type(kind) ~= "string" then return 0 end
    if kind == "Texture" then
        -- 直挂的"肖像"必须真有肖像那么大（窗口肖像 60–64px）。18×26 那类小图是按钮图标，不进这层判据就会被当肖像压掉（`CharacterMicroButton` 判例）。
        if depth == 0 then
            local okW, w = pcall(host.GetWidth, host)
            local okH, h = pcall(host.GetHeight, host)
            if okW and okH and type(w) == "number" and type(h) == "number"
                and (w < 30 or h < 30) then
                return 0
            end
        end
        self:FadeHold(host)
        return 1
    end
    if (kind ~= "Frame" and kind ~= "Button") or depth > 2 then return 0 end
    local n = 0
    local okR, regs = pcall(function() return { host:GetRegions() } end)
    if okR then
        for _, reg in ipairs(regs) do
            local okT, t = pcall(reg.GetObjectType, reg)
            if okT and t == "Texture" then
                self:FadeHold(reg)
                n = n + 1
            end
        end
    end
    -- 子件也收（`CircleMask` 圆形遮罩 / 肖像外那圈金属边都在这一层）。
    local okC, kids = ns.Widget:ChildrenOf(host)
    if okC then
        for _, kid in ipairs(kids) do n = n + HidePortraitTree(self, kid, depth + 1) end
    end
    return n
end

--- 剥掉一个窗口的肖像：一律**压 α0 + `SetShown(false)`**，不 `Hide()`（暴雪一 Show 就顶回来），每次显示补一刀。
--- 全局那一路走 `rawget(_G, …)` 而不走 `Skin:Need`：对每个美化窗口都跑，走 Need 会把真缺失淹掉。
function Skin:HidePortraits(frame)
    if not frame or type(frame.GetRegions) ~= "function" then return 0 end
    local hosts = PortraitHosts(frame)
    local function pass()
        local n = 0
        for _, obj in ipairs(PortraitHosts(frame)) do
            n = n + HidePortraitTree(Skin, obj, 0)
        end
        return n
    end
    local n = pass()
    -- 没有肖像件的框**不挂轮询**：`M:Dress` 会给每个美化过的控件都调这里（窗口里成百颗按钮 / 行 / 格子），每个都进 ShowWatch 表纯属浪费。LoD 窗口里"显示时才建出肖像"的情况由 `WindowShowPass` 每趟补，那时 `PortraitHosts` 已经能认到，再挂也不迟。
    if #hosts > 0 and not Marked(frame, "portraitApply") then
        Mark(frame, "portraitApply", pass)
        if Widget and Widget.ShowWatch then Widget:ShowWatch(frame, pass) end
    end
    return n
end

--- 旧名（历史调用点仍用）：语义已并入 `Skin:HidePortraits`（以前叫"压成方形"，实为隐藏）。
function Skin:SquarePortrait(frame)
    return self:HidePortraits(frame) > 0
end

--- 侧边钮统一档：基准就是 `Skin:Tab`（收藏窗 `tabs =` 那条路）。① 金框 / 悬停框 / 圆形遮罩 / 选中框→ 每趟写 α0；② 页签本身涂 `Skin:Tab`（点名档直接涂；整窗档按 `SidetabFingerprint` 子树认脸）。
--- @param depth 递归深度（页签自己的贴图在 0~1 层）；指纹 = `Background` atlas 是 `common-sidetab` 且带 `Icon`。
local function SidetabFingerprint(button)
    if not button then return false end
    local okB, bg = pcall(function() return button.Background end)
    if not (okB and bg and type(bg.GetAtlas) == "function") then return false end
    local okA, atlas = pcall(bg.GetAtlas, bg)
    if not (okA and type(atlas) == "string" and atlas:lower():find("common%-sidetab$")) then return false end
    local okI, icon = pcall(function() return button.Icon end)
    return (okI and icon ~= nil) or false
end

function Skin:SideTabArt(frame, depth, collect)
    if not frame then return end
    depth = depth or 1
    -- ① 金框 / 悬停框 / 圆形遮罩 / 选中框 → 每趟写 α0（选中态改由 Skin:Tab 的下划线表达；
    --    `common-sidetab-selected` 本来就是"选中才画"，压掉后与收藏窗同观感）。
    self:FadeAtlasBackdrop(frame, {
        "common%-sidetab$", "common%-sidetab%-hover", "common%-sidetab%-mask",
        "common%-sidetab%-selected",
    }, depth, 0, collect)
    -- ② 点名档：frame 就是页签本身 → 直接涂；整窗档（Social 传 SocialUIFrame）→ 子树扫按指纹认脸。
    if SidetabFingerprint(frame) then
        if collect then collect[#collect + 1] = { btn = frame, kind = "tab" } end
        return self:Tab(frame)
    end
    --    ⚠ 整窗档**不许按 GetObjectType()=="Button" 过滤**：LargeSideTabButtonTemplate 本体是 <Frame>    （SharedUIPanelTemplates.xml:1008），专业窗 / 角色窗 / 传承 / 任务图全是 Frame 族 —— 按类型过滤
    --    只有社交窗能命中。一律用 SidetabFingerprint（Background atlas + Icon 字段），与对象类型无关。
    self:WalkFrames(frame, { depth = depth }, function(h)
        if SidetabFingerprint(h) then
            if collect then collect[#collect + 1] = { btn = h, kind = "tab" } end
            self:Tab(h)
            return "stop"
        end
    end)
end

-- ============================================================================ 方形书页签（法术书 / 天赋页，spellbook-Tab-Frame 家，2026-11-17）
-- ============================================================================

--- 暴雪三层框：TabSystem 矩形底、spellbook 金框、glow / 渐变。
--- ⚠ 全小写：ArtIdentity 返回小写身份串，Lua 模式大小写敏感（写大写 T/F 会静默失配）。
local BOOKTAB_SUPPRESS = {
    "spellbook%-tab%-frame", "^uiframe%-activetab", "^uiframe%-tab",
}

--- 单颗书页签：**方的美化** = 剥暴雪方金框 + `Skin:Tab`（原始材质确认是**方形**金页签框，所以不用圆形件 —— 那会造成"圆图标 + 方边框"混搭）。每趟可重入：压制走 FadeHold，Skin:Tab 自带标记早退。
function Skin:BookTabArt(button)
    if not button or not self:IsScriptObject(button) then return button end
    -- ① 按 atlas 精确压制（不会误伤我们的 tabBar / 图标：它们没有这些 atlas）
    local okR, regs = pcall(function() return { button:GetRegions() } end)
    if okR and type(regs) == "table" then
        for i = 1, #regs do
            local reg = regs[i]
            if IsTexture(reg) then
                local low = ArtIdentity(reg)
                if low then
                    for j = 1, #BOOKTAB_SUPPRESS do
                        if low:find(BOOKTAB_SUPPRESS[j]) then
                            self:FadeHold(reg)
                            break
                        end
                    end
                end
            end
        end
    end
    -- ② 47×34 的 NineSlice 子框（9 张数字 fileID 边框贴图，没有 atlas、也不在    GetRegions 里）：整框压 α0。我们的 controlBg 是另一个子框，豁免。
    local okK, kids = ns.Widget:ChildrenOf(button)
    if okK and type(kids) == "table" then
        local ownBg = Marked(button, "controlBg")
        for i = 1, #kids do
            local kid = kids[i]
            if kid and kid ~= ownBg then pcall(kid.SetAlpha, kid, 0) end
        end
    end
    -- ③ 方的美化（只首次）：Strip 清掉剩余暴雪贴图并保住 Icon 字段，ControlBg 画方底板、Tab 挂下划线。
    --    随后把底板 / 下划线**按图标边长收成正方形**（按钮 44×32 横长条、图标 36×35 方图，    默认 SetAllPoints 会画成矩形框 ⇒ "icon 尺寸和边框不匹配"）。收方后底板、图标、下划线同宽。
    if not Marked(button, "tab") then
        self:Tab(button)
        local side
        local okI, ic = pcall(function() return button.Icon end)
        if okI and ic then
            local okw, iw = pcall(ic.GetWidth, ic)
            local okh, ih = pcall(ic.GetHeight, ic)
            if okw and okh and Secrets.CanRead(iw) and Secrets.CanRead(ih)
                and math.max(iw, ih) > 0 then
                side = math.max(iw, ih)
            end
        end
        local iconHost = (okI and ic) or button
        if not side then
            local okw, bw = pcall(button.GetWidth, button)
            local okh, bh = pcall(button.GetHeight, button)
            if okw and okh and Secrets.CanRead(bw) and Secrets.CanRead(bh)
                and math.min(bw, bh) > 0 then
                side = math.min(bw, bh)
            end
        end
        if side then
            local bg = Marked(button, "controlBg")
            if bg then
                pcall(bg.ClearAllPoints, bg)
                pcall(bg.SetSize, bg, side, side)
                -- ⚠ 锚到 **Icon** 而不是按钮：实机图标中心比按钮中心高 1.5px （按钮 44×32 / 图标 36×35，图标还凸出按钮上沿 3px），锚按钮 CENTER 会让方底板与方图标错开，看起来"尺寸不匹配"。
                pcall(bg.SetPoint, bg, "CENTER", iconHost, "CENTER", 0, 0)
            end
            local bar = Marked(button, "tabBar")
            if bar then
                pcall(bar.ClearAllPoints, bar)
                -- 下沿**之外** 1px：贴着方底板 / 图标的最底部，而不是落在图标内部（2026-11-17 作者"下划线不是在最底部"判例：原来锚按钮 BOTTOM+1，  实测下划线 1013~1015、图标下沿 1012 —— 整条在图标里面）。
                local host = bg or button
                pcall(bar.SetPoint, bar, "TOPLEFT", host, "BOTTOMLEFT", 0, -Media:SnapUnit(1))
                pcall(bar.SetPoint, bar, "TOPRIGHT", host, "BOTTOMRIGHT", 0, -Media:SnapUnit(1))
            end
        end
    end
    return button
end

--- 子树扫：页签匿名、切页懒建，点名办不到。认脸 = 自身 region 有 `spellbook-Tab-Frame` 图集且带 `Icon` 字段。幂等（BookTabArt 可重入）。
function Skin:BookTabsIn(root, opts)
    opts = opts or {}
    return self:WalkFrames(root, { depth = opts.depth or 4 }, function(h, atlases)
        if self:AtlasMatch(atlases, { "spellbook%-tab%-frame" }) then
            local okI, icon = pcall(function() return h.Icon end)
            if okI and icon then
                self:BookTabArt(h)
                return "stop"
            end
        end
    end)
end

-- ============================================================================ 圆形内容按钮（2026-11-16，"圆形保留"那档）
-- ============================================================================

--- 两族圆形按钮的压制名单：这些暴雪状态美术由我们的圆环替代表达，每趟补写 α0（暴雪换页 / 换装会抬回来，FadeHold 语义）。
local ROUND_SUPPRESS = {
    -- 部位导航的选中环（transmog-nav-slot-selected）：同"状态美术继续剥"口径。
    navslot = { "transmog%-nav%-slot%-selected" },
    -- 专精徽章（48×48 Frame）：暴雪金环 Talents-Main-Ring-c60 / -Box-c60 由我们的圆环替代。`Talents-small-divider-c60` 是列分隔线，前缀不同，不压。
    specring = { "^talents%-main%-ring" },
    -- ~~booktab~~（2026-11-17 退役）：作者关掉美化确认过原始材质是**方形**金页签框，按"方的按方的美化"改走 Skin:BookTabArt → Skin:Tab，不再进圆形件。
}

--- 按钮属于哪一族圆形内容钮，nil = 不是。指纹从严（宁漏勿错）：
---   navslot = WardrobeSlotButtonTemplate：`GetNormalTexture` 的 atlas 命中**内容图集** + `SelectedTexture`；
---   specring = 天赋页专精徽章（48×48 **Frame**）：自家 region 有 `Talents-Main-Ring-c60` 金环 + `Icon` 字段。
local function RoundButtonMode(button)
    if not button then return nil end
    local okN, nt
    if type(button.GetNormalTexture) == "function" then
        okN, nt = pcall(button.GetNormalTexture, button)
        if okN and nt and IsContentIcon(nt) then
            local okS, sel = pcall(function() return button.SelectedTexture end)
            if okS and sel then return "navslot" end
        end
    end
    -- 专精徽章（48×48 **Frame**，不是 Button）：自家 region 挂 `Talents-Main-Ring-c60` 金环 + `Icon` 字段 + 圆 MaskTexture。作者 11-17 指认"中间偏上一排 3 个圆形图标"，按形状分流归圆形件。
    local okR, regs = pcall(function() return { button:GetRegions() } end)
    if okR and type(regs) == "table" then
        for i = 1, #regs do
            local low = ArtIdentity(regs[i])
            if low and low:find("^talents%-main%-ring") then
                local okI, icon = pcall(function() return button.Icon end)
                if okI and icon then return "specring" end
            end
        end
    end
    -- 2026-11-17：书页签（spellbook-Tab-Frame 家）不再认作圆钮 —— 关掉美化后实机确认原始是**方形**金页签框，按作者口径归 Skin:BookTabArt（方的）。
    return nil
end

--- 单颗圆形钮的每趟复检（PollWatch 0.25s，登记一次）。
--- 稳定引用：闭包只在 RoundIconButton 首次建件时造一次，不在 Apply 里现造。
--- selRegions = 暴雪的 SelectedTexture（只读 IsShown；booktab 退役后只剩这一路）。
local function RoundIconTick(button, ring, well, patterns, selRegions)
    -- 模块关掉就停手：轮询不在面板 Apply 的 pcall 保护下，自己不抛。
    local SM = ns.Skins
    if SM and not SM.active then return end
    -- ① 压制名单每趟补写（可见期补扫 / 换装 / 换页都会把 alpha 抬回来）。
    local okR, regs = pcall(function() return { button:GetRegions() } end)
    if okR and type(regs) == "table" then
        for i = 1, #regs do
            local reg = regs[i]
            if IsTexture(reg) then
                local low = ArtIdentity(reg)
                if low then
                    for j = 1, #patterns do
                        if low:find(patterns[j]) then
                            Skin:FadeHold(reg)
                            break
                        end
                    end
                end
            end
        end
    end
    -- ② 环色三态：选中（主色）> 悬停（bright）> 默认（border 槽色）。可见性可能是**机密布尔**，真值测试会拦成 UNKNOWN() ⇒ 一律过 `Secrets.Bool`（也不写 `or false` 这种收尾，`or` 同样会拦）。
    local selected = false
    for i = 1, #selRegions do
        local okS, sv = pcall(selRegions[i].IsShown, selRegions[i])
        if okS and Secrets.Bool(sv, false) then
            selected = true
            break
        end
    end
    local okH, hv = pcall(button.IsMouseOver, button)
    local hover = okH and Secrets.Bool(hv, false) or false
    local r, g, b
    if selected then
        r, g, b = Color:GetPrimary()
    elseif hover then
        r, g, b = Widget:PaletteColor("bright")
    else
        r, g, b = Widget:PaletteColor("border")
    end
    if r then pcall(ring.SetVertexColor, ring, r, g, b, 1) end
    -- 井随悬停微抬一档，给"这颗能按"的反馈（同一只旋钮，不另开 alpha 源）。
    pcall(well.SetAlpha, well, hover and 0.42 or 0.30)
end

--- 圆形内容按钮：**圆井 + 圆环**，只覆盖真正圆的两族（navslot / specring；方形的归 BookTabArt / SideTabArt）。
--- 圆盘（monet_round_well）垫在图标下染近黑、细环（monet_round_ring）叠在图标上染主题色；不 HookScript / 不写暴雪字段：环色由 PollWatch 轮询，选中态只读 `SelectedTexture:IsShown()`。
function Skin:RoundIconButton(button, opts)
    if not button or not self:IsScriptObject(button) then return button end
    opts = opts or {}
    -- 已建过件：直接早退（幂等；复检由已登记的 PollWatch 负责，不用调用方操心）。
    if Marked(button, "roundIcon") then return button end
    local mode = opts.mode or RoundButtonMode(button)
    if not mode then return button end
    -- **指纹复核**：显式传 mode 的调用点（SideTabArt 整窗档的旧语义）可能途经 "根本不是圆钮"的框体 —— 不复核就会把井/环盖到窗口或普通按钮上（2026-11-16 好友窗判例：Social 传整窗，窗口被盖了口大井、四颗页签反而没人管）。
    if RoundButtonMode(button) ~= mode then return button end
    local patterns = ROUND_SUPPRESS[mode]
    if not patterns then return button end

    -- 井/环按**正方形**放：SetAllPoints 在非方形按钮上会把圆拉成椭圆。
    -- 侧边 = min(按钮宽, 高)；31×31 的导航钮算出来与 SetAllPoints 等价。
    local bw, bh = 0, 0
    pcall(function() bw, bh = button:GetWidth() or 0, button:GetHeight() or 0 end)
    local side = (Secrets.CanRead(bw) and Secrets.CanRead(bh) and math.min(bw, bh) > 0)
        and math.min(bw, bh) or nil
    -- specring：按钮 48×48，但圆图标只有 40（40×40 圆 MaskTexture 把 36×36 方贴图裁成圆），按按钮尺寸铺井/环会多出一圈深色空隙 ⇒ 按圆 mask 的尺寸取方、贴紧图标；找不到 mask 就保留按钮尺寸兜底。
    if mode == "specring" then
        local okMR, mregs = pcall(function() return { button:GetRegions() } end)
        if okMR and type(mregs) == "table" then
            for i = 1, #mregs do
                local reg = mregs[i]
                local hit = false
                pcall(function()
                    if reg:GetObjectType() ~= "MaskTexture" then return end
                    local mw, mh = reg:GetWidth() or 0, reg:GetHeight() or 0
                    if Secrets.CanRead(mw) and Secrets.CanRead(mh) and math.max(mw, mh) > 0 then
                        side = math.max(mw, mh)
                        hit = true
                    end
                end)
                if hit then break end
            end
        end
    end
    local function PlaceSquare(tex)
        if side then
            tex:SetSize(side, side)
            tex:ClearAllPoints()
            tex:SetPoint("CENTER", button, "CENTER", 0, 0)
        else
            tex:SetAllPoints(button)
        end
    end

    -- 选中态信号区：暴雪的 SelectedTexture（只读 IsShown，过 Secrets.Bool）。
    local selRegions = {}
    local okS, st = pcall(function() return button.SelectedTexture end)
    if okS and st then selRegions[#selRegions + 1] = st end

    -- 井：BACKGROUND/-8（垫在暴雪 BACKGROUND/0 的图标之下，宠物条 well 同款层位）。
    local okW, well = pcall(button.CreateTexture, button, nil, "BACKGROUND", nil, -8)
    if okW and well then
        well:SetTexture(Media:Texture("monet_round_well"))
        PlaceSquare(well)
        -- 模具是纯白，近黑由顶点色给（贴图 × 顶点色）；整体深浅走 SetAlpha。
        well:SetVertexColor(0, 0, 0, 1)
        well:SetAlpha(0.30)
    else
        well = nil
    end
    -- 环：OVERLAY/7（图标是 ARTWORK，环压在图标上沿；7 = 图标抬层同款层号）。
    local okR, ring = pcall(button.CreateTexture, button, nil, "OVERLAY", nil, 7)
    if okR and ring then
        ring:SetTexture(Media:Texture("monet_round_ring"))
        PlaceSquare(ring)
    else
        ring = nil
    end
    if not ring then
        -- 环建不出来（受限对象 / 受限窗口）：不落标记，留给可见期补扫下一趟；
        -- 井如果建出来了先退掉，避免半套（"借来的东西要连事件一起收"同一纪律）。
        if well then pcall(well.SetAlpha, well, 0) end
        return button
    end

    -- ===== specring 两层处理（2026-11-17 作者：图标处理完，数值再处理一次）=====
    if mode == "specring" then
        -- ① 图标层：暴雪把圆图标往左上挪了约 2px 给右下"投入点数"腾位置，    按钮 CENTER 与 Icon 中心并不重合；井/环改锚 Icon CENTER，圆环才真贴紧。
        local okI, ic = pcall(function() return button.Icon end)
        if okI and ic then
            for _, tex in ipairs({ well, ring }) do
                if tex then
                    pcall(tex.ClearAllPoints, tex)
                    pcall(tex.SetPoint, tex, "CENTER", ic, "CENTER", 0, 0)
                end
            end
        end
        -- ② 数值层：右下角点数自带 24×20 的暴雪底框（压制名单已压 α0）⇒ 补一块带 1px 主题边框的小底板    （`ControlBg` 跟主题重涂）；子框层级压到按钮之下，不会盖住数字 FontString。按底框自身矩形定位。
        if not Marked(button, "specPointPlate") then
            local pw, ph, px, py = 24, 20, 2, 2
            local okSR, sregs = pcall(function() return { button:GetRegions() } end)
            if okSR and type(sregs) == "table" then
                for i = 1, #sregs do
                    local reg = sregs[i]
                    pcall(function()
                        local low = ArtIdentity(reg)
                        if low and low:find("talents%-main%-ring%-box") then
                            local bw, bh = reg:GetWidth() or 0, reg:GetHeight() or 0
                            local bl, bb = reg:GetLeft() or 0, reg:GetBottom() or 0
                            local fr, fb = button:GetRight() or 0, button:GetBottom() or 0
                            if Secrets.CanRead(bw) and Secrets.CanRead(bh)
                                and Secrets.CanRead(bl) and Secrets.CanRead(bb)
                                and Secrets.CanRead(fr) and Secrets.CanRead(fb)
                                and bw > 0 and bh > 0 then
                                pw, ph = bw, bh
                                px = bl + bw - fr
                                py = bb - fb
                            end
                        end
                    end)
                end
            end
            local okPF, pf = pcall(CreateFrame, "Frame", nil, button, "BackdropTemplate")
            if not (okPF and pf) then
                okPF, pf = pcall(CreateFrame, "Frame", nil, button)
            end
            if okPF and pf then
                local okLv, lv = pcall(button.GetFrameLevel, button)
                pcall(pf.SetFrameLevel, pf, math.max(0, (okLv and lv or 1) - 1))
                pcall(pf.EnableMouse, pf, false)
                pcall(pf.SetSize, pf, pw, ph)
                pcall(pf.ClearAllPoints, pf)
                pcall(pf.SetPoint, pf, "BOTTOMRIGHT", button, "BOTTOMRIGHT", px, py)
                self:ControlBg(pf, { bgAlpha = 0.55, thickness = 1 })
                Mark(button, "specPointPlate", pf)
                self:Track(pf)
            end
        end
    end

    Mark(button, "roundIcon", true)
    Mark(button, "roundWell", well)
    Mark(button, "roundRing", ring)
    -- Apply 期登记进"我们建的件"名册：面板关掉时随 Rollback 一起藏、重开时 ShowAdded 拉回来（轮询复涂路径 recording=false 时 Track 自动 no-op，不重复登记）。
    if well then self:Track(well) end
    self:Track(ring)
    Widget:PollWatch(button, function()
        RoundIconTick(button, ring, well, patterns, selRegions)
    end, 0.25)
    -- 首趟立即结算一次，不等 0.25 秒的第一拍。
    RoundIconTick(button, ring, well, patterns, selRegions)
    return button
end

--- 子树里把"圆形内容按钮"逐颗接上（幂等）；给"按钮懒建 / 匿名"的窗口用（点名 Need 办不到的那批）。
--- 指纹从严见 RoundButtonMode：认不出就整颗跳过，绝不把普通按钮误圆化。
--- @param opts { depth = 4, mode = nil }  @return 这一趟在册的颗数（含之前已建过件的）
function Skin:RoundButtonsIn(root, opts)
    if not root or type(root.GetChildren) ~= "function" then return 0 end
    opts = opts or {}
    local maxDepth = opts.depth or 4
    local count = 0
    local function walk(f, d)
        if d > maxDepth or not Widget:Readable(f) then return end
        local okC, kids = ns.Widget:ChildrenOf(f)
        if not okC or type(kids) ~= "table" then return end
        for i = 1, #kids do
            local c = kids[i]
            local okT, kind = pcall(c.GetObjectType, c)
            -- 2026-11-17：专精徽章是 **Frame** 不是 Button（同模板在不同窗口类型不同，与 §8.132 "按结构字段认脸、不按 GetObjectType" 同一条教训）。
            -- 放宽到 Frame 由 RoundButtonMode 的指纹从严兜底，普通 Frame 一律认不出。
            if okT and (kind == "Button" or kind == "Frame") then
                self:RoundIconButton(c, { mode = opts.mode })
                if Marked(c, "roundIcon") then count = count + 1 end
            end
            walk(c, d + 1)
        end
    end
    walk(root, 0)
    return count
end

--- 通用 **chrome** 图集族（金属框 / 内框 / 顶栏流光 / 分隔线 / 里面板框 / 手柄提示 …）：全量普查发现几乎每个窗的子帧都带同一整套，而逐窗名单只覆盖一部分 ⇒ 每个窗都留着一圈暴雪金框。收成共享名单统一褪掉。
--- ⚠ 刻意**不含** `Tooltip-NineSlice-*` 与 `minimal-scrollbar-*`（滚动条要换图而不是压掉）。
Skin.CHROME_ATLAS = {
    "ui%-frame%-inner",
    "ui%-frame%-metal",
    "ui%-frame%-portraitmetal",
    "ui%-frame%-diamondmetal",
    "ui%-frame%-toptilestreaks",
    "common%-insideframe",
    "common%-framedivider",
    "common%-stat%-bar%-bg",
    "gamepad%-uiframemetal",
    "gamepad%-press&hold",
    -- 2027-01-01 深度对齐：角色信息族（Stat-BG / Stat-StoneBG3 / ScrollLine）。Character.lua 的
    -- FADE_CHARACTER_ATLAS 早就在压这一族；PVPMatch（战场计分 / 结算）里同一套 atlas 也在用，
    -- 收进共享名单后凡带它的窗口子帧都被 chrome 趟扫到（Character 那一档集合一致，按幂等无副作用）。
    "ui%-character%-info",
}

-- 2027-01-01 性能对齐：chrome 趟每 2 秒扫整棵窗子树，原来每个节点
-- `pcall(function() return { h:GetRegions() } end)` + `Widget:ChildrenOf(h)` 各造一个闭包 + 一张表。
-- 改成按深度复用的缓冲（零闭包、零新表）：`n` 记有效条数，多出来的槽由 *Into 清掉，不留框体引用。
-- 池子每次调用现建（两张小表），所以可重入、也不跨调用持有任何框体。
local function ScratchAt(pool, d)
    local t = pool[d]
    if not t then t = { n = 0 }; pool[d] = t end
    return t
end

--- 褪掉一棵子树里的 chrome 美术（每趟写 alpha 0：暴雪换页会把 alpha 抬回来）。
--- @param opts { depth = 4, alpha = 0 }
--- @return 这次压掉的贴图数
function Skin:FadeChrome(frame, opts)
    if not frame or type(frame.GetRegions) ~= "function" then return 0 end
    opts = opts or {}
    local maxDepth = opts.depth or 4
    local alpha = opts.alpha or 0
    local list = self.CHROME_ATLAS
    local nlist = #list
    local Secrets = ns.Secrets   -- 加载期可能还没赋上 ⇒ 这里每次调用取，不用文件头那个缓存
    local regPool, kidPool = {}, {}
    local n = 0
    local function walk(h, d)
        if d > maxDepth then return end
        local regs = ScratchAt(regPool, d)
        local rn = Widget.RegionsInto and Widget:RegionsInto(h, regs) or 0
        for i = 1, rn do
            local reg = regs[i]
            local okA, atlas = pcall(reg.GetAtlas, reg)
            if okA and type(atlas) == "string" then
                local low
                -- 游戏返回值 → CanRead 前置：GetAtlas 在受限环境可能是机密串，type() 判不出来。
                if not Secrets or not Secrets.CanRead or Secrets.CanRead(atlas) then
                    low = atlas:lower()
                end
                if low then
                    for j = 1, nlist do
                        if low:find(list[j]) then
                            pcall(reg.SetAlpha, reg, alpha)
                            n = n + 1
                            break
                        end
                    end
                end
            end
        end
        local kids = ScratchAt(kidPool, d)
        local kn = Widget.ChildrenInto and Widget:ChildrenInto(h, kids) or 0
        for i = 1, kn do walk(kids[i], d + 1) end
    end
    walk(frame, 0)
    return n
end

--- 子树遍历公共件：深度受限、只走可读的框、逐帧收集 region 的 atlas；**只做遍历与收集，判断留在回调里**。
--- 回调 `fn(frame, atlases, name, carry)`：atlases = 小写去重的 atlas 名；name = 帧名（匿名 nil）；
--- carry = 从父帧继承的状态。返回 `"stop"` 不再下钻、其它非 nil 值作为子件的 carry、nil 沿用父 carry。
--- @param opts { depth = 4, visibleOnly = false }  @return 访问过的帧数
function Skin:WalkFrames(root, opts, fn)
    if not root or type(root.GetRegions) ~= "function" then return 0 end
    opts = opts or {}
    local maxDepth = opts.depth or 4
    local visibleOnly = opts.visibleOnly
    local visited = 0
    -- 2027-01-01 性能对齐：节点循环同样改走 Widget 的复用缓冲（原来每节点 `{ h:GetRegions() }` 闭包 + 表
    -- 和 `ChildrenOf` 的表各一份）。池子每次调用现建，回调里重入 WalkFrames 也不会互相踩。
    local regPool, kidPool = {}, {}
    local function walk(h, d, carry)
        if d > maxDepth then return end
        if not Widget:Readable(h) then return end
        if visibleOnly then
            -- 可见性可能是**机密布尔**，真值测试会被拦成 UNKNOWN() ⇒ 过 Secrets.Bool。
            -- ⚠ 本文件加载期早于 Utils/Secrets.lua，所以这里**调用时**取（不能缓存）。
            local okV, v = pcall(h.IsVisible, h)
            local secrets = ns.Secrets
            local vis = false
            if okV and secrets and secrets.Bool then vis = secrets.Bool(v, false) end
            if not vis then return end
        end
        visited = visited + 1
        local atlases, seen = {}, {}
        local regs = ScratchAt(regPool, d)
        local rn = Widget.RegionsInto and Widget:RegionsInto(h, regs) or 0
        for i = 1, rn do
            local r = regs[i]
            local okA, a = pcall(r.GetAtlas, r)
            -- 游戏返回值 → CanRead 前置：GetAtlas 在受限环境可能给机密串，type() 判不出来；
            -- 必须先看可读再 `~= ""`（本文件加载期早于 Secrets.lua，调用时取，不缓存）。
            local secrets = ns.Secrets
            if okA and type(a) == "string" and secrets and secrets.CanRead
                and secrets.CanRead(a) and a ~= "" then
                local low = a:lower()
                if not seen[low] then
                    seen[low] = true
                    atlases[#atlases + 1] = low
                end
            end
        end
        local okName, name = pcall(h.GetName, h)
        -- 游戏返回值 → CanRead 前置：GetName 在受限环境可能给机密串，type() 判不出来。
        local secretsN = ns.Secrets
        if not okName or type(name) ~= "string" or not secretsN or not secretsN.CanRead
            or not secretsN.CanRead(name) or name == "" then name = nil end
        local nextCarry = fn and fn(h, atlases, name, carry)
        if nextCarry == "stop" then return end
        if nextCarry == nil then nextCarry = carry end
        local kids = ScratchAt(kidPool, d)
        local kn = Widget.ChildrenInto and Widget:ChildrenInto(h, kids) or 0
        for i = 1, kn do walk(kids[i], d + 1, nextCarry) end
    end
    walk(root, 0, nil)
    return visited
end

--- atlas 集合里有没有命中任一模式（Lua 模式）。命中返回 true + 那个 atlas。
function Skin:AtlasMatch(atlases, patterns)
    if not atlases or not patterns then return false end
    for i = 1, #atlases do
        local low = atlases[i]
        for j = 1, #patterns do
            if low:find(patterns[j]) then return true, low end
        end
    end
    return false
end

--- Restyle a scroll bar (track + arrows + thumb).
function Skin:ScrollBar(scrollbar)
    if not scrollbar then return scrollbar end

    self:Strip(scrollbar, { regions = true })

    -- 一张朝上的图 + `Widget:Arrow` 转向（理由见 Widget.lua 头注）：横向变体（拍卖排序条）同一套，只登记**方向**。
    local arrowMap = {
        ScrollUpButton    = "up",
        ScrollUp          = "up",
        ScrollDownButton  = "down",
        ScrollDown        = "down",
        ScrollLeftButton  = "left",
        ScrollLeft        = "left",
        ScrollRightButton = "right",
        ScrollRight       = "right",
    }
    for member, dir in pairs(arrowMap) do
        local button = scrollbar[member]
        -- 只管**老式**步进钮（图在 GetNormalTexture 上）。新式那批的图在 `button.Texture` 上、 mixin 每次状态变化都 SetAtlas 重设，走下面的 Skin:Stepper —— 在这里 Strip 会把它的图压掉却没有东西补上（箭头直接消失）。
        if button and self:TexOf(button, "GetNormalTexture") then
            self:Strip(button, { regions = true })
            -- FadeButtonArt zeros every art; then SwapArt puts our glyph back.
            self:FadeButtonArt(button)
            local normal = self:SwapArt(self:TexOf(button, "GetNormalTexture"), "monet_chevron_up")
            local pushed = self:SwapArt(self:TexOf(button, "GetPushedTexture"), "monet_chevron_up")
            Widget:Arrow(normal, dir)
            Widget:Arrow(pushed, dir)
            -- Run the same border tint cycle Skin:CloseButton uses -- the glyph sits on a strip of Monet plate, so it reads as a control belonging to this skin.
            if normal and normal.SetVertexColor then
                local r, g, b = Color:GetBorder()
                normal:SetVertexColor(r, g, b)
                if pushed and pushed.SetVertexColor then pushed:SetVertexColor(r, g, b) end
                if not Marked(button, "arrowTint") then
                    Mark(button, "arrowTint", true)
                    self:Record(function() self:ClearTintersFor(normal) end)
                    self:OnTheme(function()
                        local nr, ng, nb = Color:GetBorder()
                        if normal.SetVertexColor then normal:SetVertexColor(nr, ng, nb) end
                        if pushed and pushed.SetVertexColor then pushed:SetVertexColor(nr, ng, nb) end
                    end, normal)
                end
            end
        end
    end

    -- 新式步进钮：`MinimalScrollBar` / `WowTrimScrollBar` 的 Back / Forward（有的沿用旧成员名）。
    -- 老式那几只在这里会被 Skin:Stepper 判掉（它们的图在 GetNormalTexture 上）。
    for _, member in ipairs({ "Back", "Forward", "ScrollUpButton", "ScrollDownButton",
                              "ScrollLeftButton", "ScrollRightButton" }) do
        self:Stepper(scrollbar[member])
    end

    local thumb = scrollbar.Thumb
    if thumb then
        self:ScrollThumb(thumb)
    end

    -- **新式滚动条的轨**（`Track.Begin/End/Middle` 三张 ARTWORK atlas）：剥掉暴雪三张（ScrollBox 复用前后不重设，不需轮询），再画一条**居中 1px 细线**（monet_hairline，横向拉伸），颜色走边框色 + 主题回调。
    local track = scrollbar.Track
    if track and type(track.GetRegions) == "function" and not Marked(track, "scrollTrack") then
        self:Strip(track, { regions = true })
        Mark(track, "scrollTrack", true)
        local line = track:CreateTexture(nil, "ARTWORK")
        line:SetColorTexture(1, 1, 1, 1)
        line:SetHeight(1)
        line:SetPoint("TOPLEFT", track, "TOPLEFT", 0, 0)
        line:SetPoint("BOTTOMRIGHT", track, "BOTTOMRIGHT", 0, 0)
        local function tintLine(k, a)
            local r, g, b = Color:GetBorder()
            if line.SetVertexColor then line:SetVertexColor(r * k, g * k, b * k, a) end
        end
        tintLine(1, 0.35)
        self:Record(function() self:ClearTintersFor(line) end)
        self:OnTheme(function() tintLine(1, 0.35) end, line)
        -- 悬停在把手上时把轨提亮一点：滚动条是个整体，只亮把手会让轨像没换皮。
        if thumb then
            Widget:HoverWatch(thumb, function() tintLine(1.25, 0.6) end, function() tintLine(1, 0.35) end)
        end
    end

    return scrollbar
end

--- 滚动条把手（thumb）统一换肤：barfill 材质 + 主题色 + 悬停提亮。
--- 本体铺一块窄一点的"细把手"（居中留边），读起来是细条而不是整块亮条 —— 2026-10-29 细线风。
--- 经典 Slider（Skin:ScrollBar）和 ScrollBox 的无名滚动条共用这一套。
function Skin:ScrollThumb(thumb)
    if not thumb then return end
    self:Strip(thumb, { regions = true })
    if Marked(thumb, "thumbFill") then return end

    local fill = thumb:CreateTexture(nil, "ARTWORK")
    fill:SetTexture(Media.texture["monet_barfill"])
    Widget:TopLight(fill)
    -- 细条：比 thumb 本体窄（居中留边），别做成铺满整格的实心亮块。
    local w = thumb:GetWidth() or 8
    local bar = math.max(3, math.floor(w * 0.55))
    local inset = math.max(0, math.floor((w - bar) / 2))
    fill:SetPoint("TOPLEFT", thumb, "TOPLEFT", inset, 0)
    fill:SetPoint("BOTTOMRIGHT", thumb, "BOTTOMRIGHT", -inset, 0)
    Mark(thumb, "thumbFill", fill)
    self:Track(fill)

    local function tint(k)
        local r, g, b = Color:GetBorder()
        fill:SetVertexColor(r * k, g * k, b * k, 0.95)
    end
    tint(1)
    self:Record(function() self:ClearTintersFor(fill) end)
    self:OnTheme(function() tint(1) end, fill)
    -- 轮询代替 HookScript（滑块手柄是暴雪的贴图，写脚本槽会污染）。
    Widget:HoverWatch(thumb, function() tint(1.35) end, function() tint(1) end)
end

--- ScrollBox 的上下箭头按钮：无名 17×11 Button，贴图是 region 上的 atlas `minimal-scrollbar-arrow-*` （没有 NormalTexture）。**暴雪每次滚动会重设这张 atlas** ⇒ ① 把它的 α 压 0；② 另建独立纹理的箭头；
--- ③ 驱动每 0.3s 把被顶回 1 的 alpha 重新压回 0。
local SCROLL_ARROW_ATLAS = {
    ["minimal-scrollbar-arrow-top"]    = "up",
    ["minimal-scrollbar-arrow-bottom"] = "down",
    ["minimal-scrollbar-arrow-left"]   = "left",
    ["minimal-scrollbar-arrow-right"]  = "right",
    -- 12.x 的 WowTrimScrollBar 步进钮（Back / Forward）：图也是 atlas，名字里写着方向。
    -- Skin:Stepper 从按钮的 upTexture 键走同一条路；这里是全量扫描的兜底。
    ["UI-ScrollBar-ScrollUpButton-Up"]    = "up",
    ["UI-ScrollBar-ScrollDownButton-Up"]  = "down",
    ["UI-ScrollBar-ScrollLeftButton-Up"]  = "left",
    ["UI-ScrollBar-ScrollRightButton-Up"] = "right",
    ["UI-ScrollBar-ClassicScrollUpButton-Up"]   = "up",
    ["UI-ScrollBar-ClassicScrollDownButton-Up"] = "down",
}
local arrowRegions = setmetatable({}, { __mode = "k" })  -- [blizzardRegion] = true
local arrowId

local function EnsureArrowDriver()
    if arrowId then return end
    arrowId = Scheduler:Every(300, function()
        for reg in pairs(arrowRegions) do
            if type(reg.GetAlpha) == "function" and type(reg.SetAlpha) == "function" then
                local ok, a = pcall(reg.GetAlpha, reg)
                if ok and type(a) == "number" and a > 0 then pcall(reg.SetAlpha, reg, 0) end
            end
        end
    end, "皮肤:箭头")
end

function Skin:ScrollArrowButton(button)
    if not button or Marked(button, "scrollArrow") then return false end
    if type(button.GetRegions) ~= "function" then return false end
    -- GetRegions 返回**多返回值**，必须用 { } 包成 table（直接 pcall 只会拿到第一个 region）。
    local okRegions, regions = pcall(function() return { button:GetRegions() } end)
    if not okRegions or type(regions) ~= "table" then return false end
    for _, reg in ipairs(regions) do
        if type(reg.GetAtlas) == "function" then
            local ok, atlas = pcall(reg.GetAtlas, reg)
            local dir = ok and atlas and SCROLL_ARROW_ATLAS[atlas]
            if dir then
                -- 与 `Skin:Stepper` / 翻页钮同一套 MonetIcons 折线箭头，不再画实心顶点三角。
                local s = math.min(button:GetWidth() or 16, button:GetHeight() or 16)
                local px = math.clamp(math.round(s * 1.3), 12, 22)
                local glyph = Widget:IconGlyph(button, "chevron_" .. dir, px, "border")
                if not glyph then return false end
                glyph:SetPoint("CENTER", button, "CENTER", 0, 0)
                Mark(button, "scrollArrow", true)
                Mark(button, "scrollArrowGlyph", glyph)
                -- ① 藏掉暴雪 atlas（它每次滚动会重设贴图，但 alpha 由驱动持续压回 0）
                pcall(reg.SetAlpha, reg, 0)
                arrowRegions[reg] = true
                EnsureArrowDriver()
                return true
            end
        end
    end
    return false
end

--- 逐帧处理一个候选：ScrollBox 细把手 + 步进/关闭按钮。
--- 从 ScanScrollArrows 抽出来，让同步整扫与 Async 切片走同一份逻辑（一处判据，不抄两遍）。
local function ScanArrowFrame(self, frame)
    if not Widget:Readable(frame) then return end
    pcall(function()
        if frame.Thumb and Widget:Readable(frame.Thumb) then
            self:ScrollThumb(frame.Thumb)
        end
        -- ⚠ `MinimalScrollBar` 的步进钮是 **`EventButton`**（MinimalScrollBar.xml:101/120）， `GetObjectType()` 返回最派生类型名 ⇒ 精确比较 `== "Button"` 一条都不命中（箭头被压掉却没人补图），
        -- 必须用 `IsObjectType("Button")`（它认 Button 与 EventButton 两支），老式 `ScrollUpButton` 照旧命中。
        local isButton = false
        if frame.IsObjectType then
            local okT, t = pcall(frame.IsObjectType, frame, "Button")
            isButton = (okT and t) or false
        elseif frame.GetObjectType then
            local okK, kind = pcall(frame.GetObjectType, frame)
            isButton = okK and kind == "Button" or false
        end
        if isButton then
            self:ScrollArrowButton(frame)
            -- 关闭按钮按**美术签名**兜底：名字不可靠（12.x 有匿名的、也有不叫 CloseButton 的）， 12.1.5 实测 53 只里 32 只还是暴雪原样（历史证据，5bc814e 正文）；
            -- 1.60 上这个数要重数才算，待 1.60 复验。见 Skin:CloseButtonByArt。
            self:CloseButtonByArt(frame)
            -- 右上角的两颗斜箭头（`RedButton-Expand*` / `RedButton-Condense*`）同一条口径：
            -- 它们也是匿名按钮、也铺在没被点名美化的窗口上（世界地图 / 公会 / 日历 / 转服提示…）。
            self:MaximizeMinimizeByArt(frame)
        end
        -- 滑条兜底：deep 窗口的滑条由 SweepDeep → SkinSlidersIn 接住，但懒建 / 没美化过的窗口里的滑条（设置面板子页、编辑模式对话框这类）会漏 —— 与关闭按钮同一条口径（"全部统一"），全量扫碰上 Slider 就穿上。Skin:Slider 全链幂等，重复扫零成本。
        local isSlider = false
        if frame.IsObjectType then
            local okS, s = pcall(frame.IsObjectType, frame, "Slider")
            isSlider = (okS and s) or false
        elseif frame.GetObjectType then
            local okK, kind = pcall(frame.GetObjectType, frame)
            isSlider = okK and kind == "Slider" or false
        end
        if isSlider then
            self:Slider(frame)
        end
    end)
end

-- 当前在跑的切片句柄：ScanScrollArrows 重触发时先取消它，绝不让两片重叠（§8.56 的 cancel 守卫）。
local scrollScanJob = nil

--- 全局兜底：扫一遍所有帧，把 ScrollBox 的细把手 + 上下箭头都换上（滚动条匿名且懒建，逐帧换肤常赶不上）。
--- **必须跳过读不了的帧**：`EnumerateFrames` 会把 forbidden 对象也交给我们，读它们直接抛（曾连 HoverWatch 都挂在 forbidden 上，每拍一条噪声）。
--- **切片跑**：全量 ~1.5 万框，有 Async 时每 64 框 Checkpoint 一次（重触发先 Cancel 上一片）；没有就同步整扫。
function Skin:ScanScrollArrows()
    if type(EnumerateFrames) ~= "function" then return end

    -- 防两次切片重叠：先取消还在跑的上一片（Cancel 只摘句柄、不触发 onDone）。
    if scrollScanJob then
        pcall(scrollScanJob.Cancel)
        scrollScanJob = nil
    end

    local Async = ns.Async
    if not (Async and type(Async.Run) == "function") then
        local frame = EnumerateFrames()
        local guard = 0
        while frame and guard < 200000 do
            guard = guard + 1
            ScanArrowFrame(self, frame)
            frame = EnumerateFrames(frame)
        end
        return
    end

    local self_ref = self
    local job
    job = Async:Run(function()
        local frame = EnumerateFrames()
        local guard = 0
        while frame and guard < 200000 do
            guard = guard + 1
            ScanArrowFrame(self_ref, frame)
            frame = EnumerateFrames(frame)
            if guard % 64 == 0 then Async.Checkpoint() end
        end
    end, function()
        -- 只清自己这片：若期间已被重触发换成了新句柄，别把新的误清掉。
        if scrollScanJob == job then scrollScanJob = nil end
    end, "ScanScrollArrows")
    scrollScanJob = job
end

--- 按**美术签名**（`RedButton-Exit*`）找关闭按钮并换肤，给全游戏一个统一的 ✕。
--- **`RedButton-MiniCondense` 千万别碰**：那是最小化 / 隐藏按钮（减号），换成 ✕ 会把"收起"变成"关闭"。
--- 幂等：换过后 normal 贴图不再有 atlas（SwapArt 走 SetTexture），下一趟自然跳过。
function Skin:CloseButtonByArt(button)
    if not button then return false end
    -- 已经换上我们的 ✕：atlas 判据必然落空（SwapArt 走 SetTexture），但钮外面那层装饰框会被暴雪抬回 α0.80 ⇒ 每趟补扫都要再压一次，不能跟着签名一起早退。
    -- （11-13 实机：SocialUIFrame / CommunitiesFrame 的 9 张 `hidden=Y` 而 α=0.80。）
    if Marked(button, "closeArt") then
        self:FadeChildBoxArt(button)
        return true
    end
    local tex = self:TexOf(button, "GetNormalTexture")
    if not tex then return false end
    local ok, atlas = pcall(tex.GetAtlas, tex)
    if not ok or type(atlas) ~= "string" then return false end
    if not atlas:lower():find("redbutton%-exit") then return false end
    self:CloseButton(button)
    return true
end

--- 标题栏按钮（关闭 / 最大化 / 最小化）共用 MonetIcons 字形：同一轮廓字体、同一尺寸公式
--- （按钮高度 ×0.62，夹 10–20；图标墨迹约占 0.63em，和旧像素 × 的光学大小一致），
--- 悬停抬 highlight 色。旁表去重，重入不重建也不把正悬停的颜色压回边框色。
--- @param iconName "close" | "maximize" | "minimize"
local function WindowButtonGlyph(skin, button, iconName, markKey)
    local glyph = Marked(button, markKey)
    if not glyph then
        glyph = Widget:IconGlyph(button, iconName, 12, "border")
        if not glyph then return nil end
        glyph:SetPoint("CENTER", button, "CENTER", 0, 0)
        Mark(button, markKey, glyph)
        skin:Record(function() Mark(button, markKey, nil); glyph:Hide() end)
        Widget:HoverWatch(button, function()
            local r, g, b = Color:GetHighlight()
            if glyph.SetTextColor then glyph:SetTextColor(r, g, b, 1) end
        end, function()
            local r, g, b = Color:GetBorder()
            if glyph.SetTextColor then glyph:SetTextColor(r, g, b, 1) end
        end)
    end
    local okH, h = pcall(button.GetHeight, button)
    if okH and type(h) == "number" and Secrets.CanRead(h) and h > 0 then
        local size = math.clamp(math.round(h * 0.62), 10, 20)
        if Marked(button, markKey .. "Size") ~= size then
            Widget:SetIconGlyphSize(glyph, size)
            Mark(button, markKey .. "Size", size)
        end
    end
    return glyph
end

--- 窗口右上角"最大化 / 最小化"的**方向判据**：两族都是 24–28px 圆钮，每颗挂 4 张同尺寸 region （normal / pressed / disabled / `RedButton-Highlight` 红环）—— 只能靠 atlas 名分：`RedButton-Expand*` = max，
--- `RedButton-Condense*` = min。⚠ **`RedButton-MiniCondense` 必须排除**：那是"收起"的 20px 小圆钮。
--- @return "max" | "min" | nil
function Skin:MaximizeMinimizeKind(button)
    local tex = self:TexOf(button, "GetNormalTexture")
    if not tex then return nil end
    -- **尺寸与族名是两道硬门**：① 这批钮都是 24–28px 方形圆钮（`Options_ListExpand_Left` 344×22、 `BagSlotFrame_Expanded_Default` 37×37 名字里也带 Expand，靠尺寸挡掉）；② 只认 `RedButton-` 前缀。
    local w, h = 0, 0
    if type(button.GetWidth) == "function" then
        local okW, ww = pcall(button.GetWidth, button)
        if okW and type(ww) == "number" then w = ww end
    end
    if type(button.GetHeight) == "function" then
        local okH, hh = pcall(button.GetHeight, button)
        if okH and type(hh) == "number" then h = hh end
    end
    if w == 0 or h == 0 or w > 40 or h > 40 then return nil end
    local ok, atlas = pcall(tex.GetAtlas, tex)
    if not ok or type(atlas) ~= "string" then return nil end
    local low = atlas:lower()
    if not low:find("^redbutton%-") then return nil end
    if string.contains(low, "minicondense") then return nil end
    if string.contains(low, "expand") then return "max" end
    if string.contains(low, "condense") or string.contains(low, "minimize") then return "min" end
    return nil
end

--- 稳定引用的"一次 Show 就补一刀"回调（`Widget:ShowWatch` 按函数身份去重，不能现造闭包）。
local function FadeChildBoxOnShow(button)
    Skin:FadeChildBoxArt(button)
end

--- 标题栏按钮（✕ / ↗ / ↙）下垫着一层装饰框（8 条 1px `UI-Frame-Inner*` 边线 α0.80 + α0 底），按层压：只压 BORDER / BACKGROUND，留 ARTWORK / HIGHLIGHT（我们的字形就在 ARTWORK）。
--- **必须每趟都跑、且不能排在"认没认出来"的早退之后**：SwapArt 换过 atlas 后签名判据必落空，排在后面边线就永远压不掉。子帧还是**显示时才建**的、模板会在 OnShow 后把边线抬回 α0.80 ⇒ 每次压完登记 `Widget:ShowWatch`，下次显示的那一拍补一刀（走轮询，不写脚本槽）。
--- @return 这次真正走过的 region 数（0 = 这颗钮身上没有那层装饰框）
function Skin:FadeChildBoxArt(button)
    if not button then return 0 end
    local okKids, kids = ns.Widget:ChildrenOf(button)
    if not okKids then return 0 end
    local n = 0
    for _, kid in ipairs(kids) do
        local okR, regs = pcall(function() return { kid:GetRegions() } end)
        if okR then
            for _, reg in ipairs(regs) do
                local layer = select(2, pcall(reg.GetDrawLayer, reg))
                if layer == "BORDER" or layer == "BACKGROUND" then
                    self:FadeHold(reg)
                    n = n + 1
                end
            end
        end
    end
    -- 只有"真走过装饰框"或"这会儿还没有子帧（可能是显示时才建的）"才挂 ShowWatch ——我们自建的按钮（Widget:CloseButton 工厂）身上没有这层，没必要进显示轮询表。
    if (n > 0 or #kids == 0) and Widget and Widget.ShowWatch and not Marked(button, "boxWatch") then
        Mark(button, "boxWatch", true)
        Widget:ShowWatch(button, FadeChildBoxOnShow)
    end
--- 第三种时序：皮肤跑的那一拍**窗口已经显示着**（LoD 包一打开就建、建完就是 shown），`ShowWatch` 的初值直接记成"显示着"、不会再触发 ⇒ 补一次**一次性**延迟复检（`boxRetry` 标记保证每个钮最多补一刀）。
    if #kids == 0 and C_Timer and C_Timer.After and not Marked(button, "boxRetry") then
        Mark(button, "boxRetry", true)
        C_Timer.After(1, function() Skin:FadeChildBoxArt(button) end)
    end
    return n
end

--- 把一颗暴雪圆钮换成与关闭钮同字体的像素字形：最大化 `↗`、最小化 `↙`。
--- 四张原生状态贴图全部压 α0（不再用实心三角：面积/重量与细笔画的 ✕ 不协调），字形统一跟主题色、悬停抬 highlight。
--- 幂等且**可重入**：方向认过之后记在旁表 `mmKind` 上（atlas 已被换掉，第二次再也读不出来）。
function Skin:MaximizeMinimize(button, kind)
    if not button then return false end

    self:FadeChildBoxArt(button)

    kind = kind or Marked(button, "mmKind") or self:MaximizeMinimizeKind(button)
    if not kind then return false end
    Mark(button, "mmKind", kind)

    self:Fade(self:TexOf(button, "GetNormalTexture"))
    self:Fade(self:TexOf(button, "GetPushedTexture"))
    self:Fade(self:TexOf(button, "GetDisabledTexture"))
    self:Fade(self:TexOf(button, "GetHighlightTexture"))

    WindowButtonGlyph(self, button, (kind == "max") and "maximize" or "minimize", "mmGlyph")
    return true
end

--- 按美术签名兜底（配合 `Skin:ScanScrollArrows` 的全量扫描，覆盖没被点名美化的窗口）。
function Skin:MaximizeMinimizeByArt(button)
    if not button then return false end
    -- 全量扫描会拿上万颗按钮来问：先走便宜的旁表 / atlas 判据，不是方向钮就直接走人（否则每颗按钮都要 GetChildren + GetRegions 扫一遍，纯浪费）。
    if not Marked(button, "mmKind") and not self:MaximizeMinimizeKind(button) then return false end
    -- 直接交给 `MaximizeMinimize`：它认旁表里的 `mmKind`，重入（atlas 已换）也照样把子件补齐。
    return self:MaximizeMinimize(button)
end

--- 稳定引用：容器每次显示再扫一遍（`Widget:ShowWatch` 按函数身份去重，不能现造闭包）。
local function MaximizeMinimizeFrameOnShow(host)
    Skin:MaximizeMinimizeFrame(host)
end

--- 一个 `MaximizeMinimizeFrame` 里全是方向钮。**必须给容器登记显示轮询**：世界地图 / 试衣间那两颗在登录那一拍是 **0x0**（窗口还藏着），尺寸门判 nil；而浅层扫只走 2 层、够不到第 3 层 ⇒ 少了这条永远是暴雪红钮。显示那一拍尺寸落地，重扫即命中。
function Skin:MaximizeMinimizeFrame(host)
    if not host then return 0 end
    local ok, kids = ns.Widget:ChildrenOf(host)
    if not ok then return 0 end
    local n = 0
    for _, btn in ipairs(kids) do
        if self:MaximizeMinimizeByArt(btn) then n = n + 1 end
    end
    if not Marked(host, "mmFrameWatch") then
        Mark(host, "mmFrameWatch", true)
        if Widget and Widget.ShowWatch then Widget:ShowWatch(host, MaximizeMinimizeFrameOnShow) end
    end
    return n
end

--- 方向钮的"浅层扫"：1.60 实测**法术书的 ↗ / ↙ 直接挂在窗口下**（没有 `MaximizeMinimizeFrame` 容器），且是 `Blizzard_PlayerSpells` LoD 包**打开时才建**的 —— 登录后的全局扫描根本扫不到。
--- 做法：从窗口往下走 `depth` 层，每颗按钮仍交给 `MaximizeMinimizeByArt` 认签名（尺寸 + `RedButton-` 前缀）。
function Skin:MaximizeMinimizeSweep(root, depth)
    if not root then return 0 end
    depth = depth or 2
    local self_ref = self
    local n = 0
    local function walk(host, d)
        local ok, kids = ns.Widget:ChildrenOf(host)
        if not ok then return end
        for _, kid in ipairs(kids) do
            local isBtn = false
            if type(kid.IsObjectType) == "function" then
                local okB, v = pcall(kid.IsObjectType, kid, "Button")
                isBtn = (okB and v) or false
            end
            if isBtn then
                if self_ref:MaximizeMinimizeByArt(kid) then n = n + 1 end
            elseif d < depth then
                walk(kid, d + 1)
            end
        end
    end
    walk(root, 1)
    return n
end

--- 稳定引用：`Widget:ShowWatch` 按函数身份去重，不能现造闭包。
local function MaximizeMinimizeOnShow(frame)
    Skin:MaximizeMinimizeSweep(frame, 2)
end

--- 给一个窗口登记"每次显示扫一遍方向钮"（幂等：旁表标记只挂一次）。
function Skin:WatchMaximizeMinimize(frame)
    if not frame then return end
    self:MaximizeMinimizeSweep(frame, 2)
    if Marked(frame, "mmSweep") then return end
    Mark(frame, "mmSweep", true)
    if Widget and Widget.ShowWatch then Widget:ShowWatch(frame, MaximizeMinimizeOnShow) end
end

--- 翻页按钮的左右箭头（商人 / 邮件 / 拾取 / 任务文本）：换 Normal/Pushed 贴图 + 主题色。
function Skin:PageArrow(button, dir)
    if not button then return button end
    -- 原生四态贴图全部压掉，箭头改用统一的 MonetIcons 字形（与标题栏按钮同一套轮廓）：
    -- 直接给按钮原贴图做顶点三角会沿用旧按钮/贴图的非方形尺寸，商人页 32×32 上容易被拉变形。
    for _, getter in ipairs({ "GetNormalTexture", "GetPushedTexture", "GetDisabledTexture", "GetHighlightTexture" }) do
        local tex = self:TexOf(button, getter)
        if tex then self:FadeHold(tex) end
    end

    local glyph = Marked(button, "pageGlyph")
    if not glyph then
        local h = 32
        local okH, raw = pcall(button.GetHeight, button)
        if okH and type(raw) == "number" and Secrets.CanRead(raw) and raw > 0 then h = raw end
        local size = math.clamp(math.round(h * 0.62), 12, 20)
        glyph = Widget:IconGlyph(button, dir, size, "border")
        if not glyph then return button end
        glyph:SetPoint("CENTER", button, "CENTER", 0, 0)
        Mark(button, "pageGlyph", glyph)
        self:Record(function() Mark(button, "pageGlyph", nil); glyph:Hide() end)
    end
    local text = Media:GlyphText(dir)
    if text and glyph.SetText then pcall(glyph.SetText, glyph, text) end
    return button
end

--- 聊天窗"滚回底部"提示箭头（17×15）。**只能换皮，不能藏**：窗口上滚期间暴雪用**alpha 动画**逐帧重放它的 `.Flash`，压 α0 + 驱动的做法会被动画顶回去（静止时 `.Flash` 隐藏，扫描一条都抓不到）。
--- **五层都要换**：Normal / Highlight / Pushed / Disabled + `.Flash`，少一层就还剩一层原样。
function Skin:ChatScrollAlert(button)
    if not button or Marked(button, "chatScrollAlert") then return false end
    local swapped = 0
    local function one(tex)
        if not tex then return end
        local ours = self:SwapArt(tex, "monet_chevron_up")
        if ours then
            Widget:Arrow(ours, "down")
            swapped = swapped + 1
        end
        return ours
    end
    local normal = one(self:TexOf(button, "GetNormalTexture"))
    one(self:TexOf(button, "GetHighlightTexture"))
    one(self:TexOf(button, "GetPushedTexture"))
    one(self:TexOf(button, "GetDisabledTexture"))
    -- Flash 是字段而不是贴图槽，而且它是 ADD 混合：换成我们的白色模具后 ADD 会烧成一团白光，所以连混合模式一起改成 BLEND（Aurora 同一处理，`flash:SetBlendMode("BLEND")`）。
    local flash = button.Flash
    if flash and type(flash.GetAtlas) == "function" then
        local ours = self:SwapArt(flash, "monet_chevron_up")
        if ours then
            Widget:Arrow(ours, "down")
            pcall(ours.SetBlendMode, ours, "BLEND")
            swapped = swapped + 1
        end
    end
    if swapped == 0 then return false end
    Mark(button, "chatScrollAlert", true)
    if normal and normal.SetVertexColor then
        local r, g, b = Color:GetBorder()
        normal:SetVertexColor(r, g, b)
        self:Record(function() self:ClearTintersFor(normal) end)
        self:OnTheme(function()
            local nr, ng, nb = Color:GetBorder()
            if normal.SetVertexColor then normal:SetVertexColor(nr, ng, nb) end
        end, normal)
    end
    return true
end

--- Walk a scroll frame's scroll bar (Blizzard names differ across builds).
function Skin:ScrollFrame(scrollFrame)
    if not scrollFrame then return end
    local bar = scrollFrame.ScrollBar or scrollFrame.Scrollbar
    if not bar and type(scrollFrame.GetScrollBar) == "function" then
        bar = scrollFrame:GetScrollBar()
    end
    if bar then self:ScrollBar(bar) end
    return scrollFrame
end

--- Restyle a slider: a Monet plate under the trough and the same barfill material on the thumb the scroll bars use.
-- Only the documented Slider member is trusted (GetThumbTexture); child names differ across clients and this must never throw, so whatever is missing is simply skipped.
function Skin:Slider(slider)
    if not slider then return slider end

    -- Thumb FIRST: Skin:Strip fades every texture region of the slider, the thumb included, and UIPanelSliderTemplate
    -- draws its trough as Left/Middle/Right textures on the slider itself.
    -- 拇指是这唯一从不调 Strip 的控件帮手的例外：Skin:EditBox 对同样三张是显式 Fade 的。
    local thumb
    if type(slider.GetThumbTexture) == "function" then
        local ok, tex = pcall(slider.GetThumbTexture, slider)
        if ok and tex then thumb = tex end
    end
    if not thumb then thumb = slider.Slider or slider.Thumb end

    self:Strip(slider, { keepTexture = thumb })
    self:ControlBg(slider, { thickness = 1, bgAlpha = 0.7 })

    if thumb then
        if type(thumb.CreateTexture) == "function" then
            if not Marked(thumb, "thumbFill") then
                self:ControlBg(thumb, { thickness = 1, bgAlpha = 0.9 })
                local fill = thumb:CreateTexture(nil, "ARTWORK")
                fill:SetAllPoints(thumb)
                fill:SetTexture(Media.texture["monet_barfill"])
                Widget:TopLight(fill)
                Mark(thumb, "thumbFill", fill)
                self:Track(fill)
                local function tint()
                    local r, g, b = Color:GetBorder()
                    fill:SetVertexColor(r, g, b, 0.95)
                end
                tint()
                self:Record(function() self:ClearTintersFor(thumb) end)
                self:OnTheme(tint, thumb)
            end
        elseif thumb.SetTexture then
            -- Go through SwapArt, not a raw SetTexture: SwapArt records the old art and sets the mark "art", so
            -- Rollback can put Blizzard's thumb back (a bare SetTexture leaves a half-rolled-back skin).
            self:SwapArt(thumb, "monet_barfill")
            Widget:TopLight(thumb)
            local function tint()
                local r, g, b = Color:GetBorder()
                pcall(thumb.SetVertexColor, thumb, r, g, b, 0.95)
            end
            tint()
            if not Marked(slider, "sliderTint") then
                Mark(slider, "sliderTint", true)
                self:Record(function() self:ClearTintersFor(slider) end)
                self:OnTheme(tint, slider)
            end
        end
    end

    -- Low / High / Value captions, when the template has them.
    for _, fs in ipairs({ slider.Low, slider.High, slider.Text }) do
        if type(fs) == "table" and fs.IsObjectType
            and fs:IsObjectType("FontString") then
            self:Font(fs, 12, "pixel", nil, "neutral")
        end
    end
    return slider
end

--- 复选框的勾选字形：读取引擎的 GetChecked 同步显隐（CheckedTexture 只负责让引擎维护状态，本身 α0）。
--- 设置窗自建复选框在 OnClick / RefreshCheckboxes 里主动调 `Skin:SyncCheckGlyph`，零轮询；其他来源的
--- 暴雪复选框由 ShowWatch + 0.25s PollWatch 兜底。字号按控件高度换算，居中，颜色跟随主题 border。
local function ApplyCheckGlyph(check)
    local glyph = Marked(check, "checkGlyph")
    if not glyph then return end

    local h = 0
    if type(check.GetHeight) == "function" then
        local okH, hh = pcall(check.GetHeight, check)
        if okH and type(hh) == "number" and hh > 0 then h = hh end
    end
    if h <= 0 and type(check.GetCheckedTexture) == "function" then
        local okT, tex = pcall(check.GetCheckedTexture, check)
        if okT and tex and type(tex.GetHeight) == "function" then
            local okH, hh = pcall(tex.GetHeight, tex)
            if okH and type(hh) == "number" and hh > 0 then h = hh end
        end
    end
    if h > 0 and Secrets.CanRead(h) then
        local size = math.clamp(math.round(h * 0.78), 14, 24)
        if Marked(check, "checkGlyphSize") ~= size then
            Widget:SetIconGlyphSize(glyph, size)
            Mark(check, "checkGlyphSize", size)
        end
    end

    local shown = false
    if type(check.GetChecked) == "function" then
        local ok, v = pcall(check.GetChecked, check)
        if ok then shown = Secrets.Bool(v, false) end
    end
    if glyph.SetShown then glyph:SetShown(shown) else
        if shown then glyph:Show() else glyph:Hide() end
    end
end

function Skin:SyncCheckGlyph(check)
    ApplyCheckGlyph(check)
end

local function CheckGlyphOnShow(check) ApplyCheckGlyph(check) end
local function CheckGlyphPoll(check) ApplyCheckGlyph(check) end

--- Restyle a check button: fade the box art, draw a Monet box, and draw the check as a MonetIcons glyph.
function Skin:CheckButton(check, opts)
    if not check then return check end

    -- Fade the box art and the native CheckedTexture (the engine still toggles its Shown state for us).
    if check.GetNormalTexture   then self:Fade(check:GetNormalTexture()) end
    if check.GetPushedTexture   then self:Fade(check:GetPushedTexture()) end
    if check.GetDisabledTexture then self:Fade(check:GetDisabledTexture()) end
    if check.GetHighlightTexture then self:Fade(check:GetHighlightTexture()) end

    self:ControlBg(check, { thickness = 1, bgAlpha = (opts and opts.bgAlpha) or 0.55 })

    local checked = check.GetCheckedTexture and check:GetCheckedTexture()
    if checked then self:Fade(checked) end

    local glyph = Marked(check, "checkGlyph")
    if not glyph then
        glyph = Widget:IconGlyph(check, "check", 18, "border")
        if glyph then
            glyph:SetPoint("CENTER", check, "CENTER", 0, 0)
            Mark(check, "checkGlyph", glyph)
            self:Record(function() Mark(check, "checkGlyph", nil); glyph:Hide() end)
        end
    end
    if glyph then
        ApplyCheckGlyph(check)
        if not Marked(check, "checkGlyphWatch") then
            Mark(check, "checkGlyphWatch", true)
            Widget:ShowWatch(check, CheckGlyphOnShow)
            if not (opts and opts.stateHooks) then
                Widget:PollWatch(check, CheckGlyphPoll, 0.25)
            end
        end
    end

    -- The stock highlight is gone, so hover feedback rides on the plate border.
    self:HoverHighlight(check, { alpha = (opts and opts.borderAlpha) or 1 })
    self:ControlState(check, { alpha = (opts and opts.borderAlpha) or 1, bgAlpha = (opts and opts.bgAlpha) or 0.55,
                               stateHooks = opts and opts.stateHooks })

    local text = self:GetText(check) or check.Text
    if text then self:Font(text, (opts and opts.size) or 12, "pixel", nil, "neutral") end
    return check
end

--- Restyle a radio button.  Deliberately NOT a CheckButton alias: a radio's glyph is a dot, and M:Buttons/SkinButtonsIn
--- dispatch on GetObjectType(), so skinning it as a check gave every radio a tick.
function Skin:RadioButton(radio, opts)
    if not radio then return radio end

    if radio.GetNormalTexture   then self:Fade(radio:GetNormalTexture()) end
    if radio.GetPushedTexture   then self:Fade(radio:GetPushedTexture()) end
    if radio.GetDisabledTexture then self:Fade(radio:GetDisabledTexture()) end
    if radio.GetHighlightTexture then self:Fade(radio:GetHighlightTexture()) end

    self:ControlBg(radio, { thickness = 1, bgAlpha = (opts and opts.bgAlpha) or 0.55 })

    local checked = radio.GetCheckedTexture and radio:GetCheckedTexture()
    if checked then
        checked = self:SwapArt(checked, "monet_radio") or checked
        if checked.SetVertexColor then
            local r, g, b = Color:GetBorder()
            pcall(checked.SetVertexColor, checked, r, g, b)
            if not Marked(radio, "radioTint") then
                Mark(radio, "radioTint", true)
                self:Record(function() self:ClearTintersFor(checked) end)
                self:OnTheme(function()
                    local nr, ng, nb = Color:GetBorder()
                    if checked.SetVertexColor then checked:SetVertexColor(nr, ng, nb) end
                end, checked)
            end
        end
    end

    self:HoverHighlight(radio, { alpha = (opts and opts.borderAlpha) or 1 })
    self:ControlState(radio, { alpha = (opts and opts.borderAlpha) or 1, bgAlpha = (opts and opts.bgAlpha) or 0.55,
                               stateHooks = opts and opts.stateHooks })

    local text = self:GetText(radio) or radio.Text
    if text then self:Font(text, (opts and opts.size) or 12, "pixel", nil, "neutral") end
    return radio
end

--- Restyle a drop-down button (Blizzard UIDropDownMenuButtonTemplate).
function Skin:Dropdown(button, opts)
    if not button then return button end
    return self:Button(button, opts or { size = 12 })
end

--- 现代 DropdownButton（`DropdownButtonMixin`，匿名 + LoD 懒建，箭头是 `common-dropdown-a-button`）：
--- `Skin:Dropdown` 走 Strip + ControlBg + hover 但**不补箭头** ⇒ 这里在 Strip 之后挂自建 chevron。
--- 幂等靠 `muiDropdownBtn`；展开后的菜单本体归 System.lua 的 WatchModernMenus。
-- 已换肤的按钮（弱键旁表）：展开菜单时暴雪会**新建**一张 ARTWORK 箭头（alpha 1），面板 0.5s 轮询会漏出一段，由 System.lua 的 0.1s 菜单看守每拍复压。
local dressedDropdowns = setmetatable({}, { __mode = "k" })

--- 展开菜单时暴雪新建的 `common-dropdown*` 箭头 α1：对**同一张**贴图后续 SetAlpha / SetAtlas
--- 挂 post-hook，下一拍只压这一张；新建对象仍由 SweepDeep / 菜单看守兜底。
local function RepaintDropdownArrow(tex)
    if not tex then return end
    local okA, atlas = pcall(tex.GetAtlas, tex)
    if not okA or type(atlas) ~= "string" or not string.contains(atlas:lower(), "common%-dropdown") then return end
    local okAl, a = pcall(tex.GetAlpha, tex)
    if okAl and a ~= 0 then pcall(tex.SetAlpha, tex, 0) end
end

local function HookDropdownArrow(tex)
    if not tex or not Widget.HookAppearance then return end
    pcall(Widget.HookAppearance, Widget, tex, { "SetAlpha", "SetAtlas" }, RepaintDropdownArrow)
end

function Skin:ReassertDropdowns()
    for btn in pairs(dressedDropdowns) do
        local okR, regions = pcall(function() return { btn:GetRegions() } end)
        if okR then
            for _, r in ipairs(regions) do
                local okA, atlas = pcall(r.GetAtlas, r)
                if okA and type(atlas) == "string" and string.contains(atlas:lower(), "common-dropdown") then
                    HookDropdownArrow(r)
                    -- 直写 α0，不走 FadeHold：展开态那张是暴雪**新建**的无标记 region， FadeHold 见的还是旧对象 → 顶不住；这里按 atlas 无条件压当前这张。
                    local okAl, al = pcall(r.GetAlpha, r)
                    if okAl and al ~= 0 then pcall(r.SetAlpha, r, 0) end
                end
            end
        end
    end
end

function Skin:DropdownButtonArt(button, opts)
    if not button or not self:IsScriptObject(button) then return button end
    if Widget.Readable and not Widget:Readable(button) then return button end
    opts = opts or {}

    self:Dropdown(button, opts.control)

    -- 原生箭头**每趟全数复压**：一张按钮上挂了**两张** `common-dropdown-a-button`，Strip 只压掉一张，另一张 alpha=1 叠在我们的 chevron 上 ⇒ 看着仍像暴雪原样。`FadeHold` 对已压过的零成本早退。
    local okR, regions = pcall(function() return { button:GetRegions() } end)
    if okR then
        for _, r in ipairs(regions) do
            local okA, atlas = pcall(r.GetAtlas, r)
            if okA and type(atlas) == "string" and string.contains(atlas:lower(), "common-dropdown") then
                self:FadeHold(r)
                HookDropdownArrow(r)
            end
        end
    end
    dressedDropdowns[button] = true

    if not Marked(button, "muiDropdownBtn") then
        Mark(button, "muiDropdownBtn", true)
        local ok, tex = pcall(button.CreateTexture, button, nil, "OVERLAY", nil, 7)
        if ok and tex then
            -- 零材质路径：纯色 + 顶点三角（Widget:Shape）画下拉三角，不再依赖 BLP 文件索引
            -- （也省掉旧注释里 GetFileIDFromPath 探测 / 新贴图要重启才认的那套兼容）。
            -- 按按钮高度自适应：高 = min(高/2, 8)，宽 = 高×2。
            local okH, bh = pcall(button.GetHeight, button)
            local h = math.clamp(math.floor((okH and bh or 24) / 2), 6, 8)
            local w = h * 2
            pcall(tex.SetSize, tex, w, h)
            -- 锚点分两类（1.60 实机）：带 `common-dropdown-textholder` 的是文字下拉，箭头靠右（RIGHT/-6）；纯箭头钮（地图 31×31 / 法术书 14×15）必须居中，否则 14px 的钮上偏左 6px，看着「左右不居中」，天赋那颗 25×24 只偏 1.5px 才显得正常。
            local hasText = false
            local okt2, regs2 = pcall(function() return { button:GetRegions() } end)
            if okt2 then
                for _, r in ipairs(regs2) do
                    local okA, atlas = pcall(r.GetAtlas, r)
                    if okA and type(atlas) == "string" and string.contains(atlas:lower(), "common-dropdown-textholder") then
                        hasText = true
                        break
                    end
                end
            end
            if hasText then
                pcall(tex.SetPoint, tex, "RIGHT", button, "RIGHT", opts.arrowOffset or -6, 0)
            else
                pcall(tex.SetPoint, tex, "CENTER", button, "CENTER", 0, 0)
            end
            Widget:Shape(tex, "down", { span = 0.9, color = "border" })
            Mark(tex, "art", true)   -- Strip 的认脸探针只信标记与字符串路径（#44/#45）
            local function tint()
                local r, g, b = Color:GetBorder()
                if r then pcall(tex.SetVertexColor, tex, r, g, b) end
            end
            tint()
            self:Record(function() self:ClearTintersFor(tex) end)
            self:OnTheme(tint, tex)
        end
    end
    return button
end

--- 按 atlas 认脸扫一棵子树里的下拉按钮并逐个换肤（匿名 + 懒建控件通用入口）。
--- 只认 `common%-dropdown` 且是 Button；`WalkFrames` 自带 Readable 守卫，不碰 forbidden 框。
--- 调用点把返回数写进账本；0.5 秒轮询补扫切页/下拉重建时新生的按钮。
--- `opts.collect`（可选表）：命中件顺手记进去，调用方之后可以只重刷这几颗，不必再走深度 8 的整树扫。
function Skin:DropdownsIn(root, opts)
    if not root then return 0 end
    opts = opts or {}
    local collect = opts.collect
    return self:WalkFrames(root, { depth = opts.depth or 8 }, function(frame, atlases)
        local ok, kind = pcall(frame.GetObjectType, frame)
        if ok and kind == "Button" and self:AtlasMatch(atlases, { "common%-dropdown" }) then
            if collect then collect[#collect + 1] = frame end
            pcall(self.DropdownButtonArt, self, frame, opts)
        end
    end)
end

--- 输入框里哪些贴图**不是** chrome：搜索框的放大镜（`common-search-magnifyingglass`）和边框用同一批 region，一律 Strip 会把放大镜也压成 α0（1.60 探针：19 个输入框全是 `@0.00`）。现在只淡"边框 / 无名底图"。
local function KeepEditBoxArt(region)
    local ok, atlas = pcall(function() return region.GetAtlas and region:GetAtlas() end)
    if not ok or not atlas then return false end   -- 无名贴图 = 底 / 边框那一类，照旧淡掉
    if atlas:find("border") then return false end
    return true
end

--- Restyle an edit box. 输入框换皮：`opts` 可传 `bgAlpha` / `borderAlpha`（§8.94 聊天窗用它对齐底板与边框浓度）。
--- 不传时维持历史默认 0.9/主题边 —— 其他窗口的搜索框/输入框行为不变。
function Skin:EditBox(editBox, opts)
    if not editBox then return editBox end
    opts = opts or {}

    self:Fade(editBox.Left)
    self:Fade(editBox.Middle)
    self:Fade(editBox.Right)
    self:Strip(editBox, { regions = true, keep = KeepEditBoxArt })
    self:ControlBg(editBox, { bgAlpha = opts.bgAlpha or 0.9, borderAlpha = opts.borderAlpha })
    return editBox
end

--- 取一张控件的贴图 region：**必须带 self 调用**。点调用在本客户端是 `bad argument #1 to '?' (Usage: local texture = self:Get...)`，而且不是所有方法都这么响 —— 另一些只**静默返回 nil**，`SwapArt(nil)` 直接 no-op。
--- 统一走这个漏斗：拿不到就返回 nil（调用点本来就安全）。
function Skin:TexOf(obj, getter)
    if not obj or type(getter) ~= "string" then return nil end
    local fn = obj[getter]
    if type(fn) ~= "function" then return nil end
    local ok, tex = pcall(fn, obj)
    return ok and tex or nil
end

--- Swap a texture's art for one of ours and remember the original (atlas / path, texcoords, alpha) for Rollback;
--- the texture carries mark "art" so Fade leaves it alone, and re-swapping is a no-op.  @return the texture, or
--- nil
--- `opts.keepAlpha = true` —— **不动这张贴图当前的 alpha**。默认换完把 alpha 复位到 1，但有些图集是"暴雪用 alpha 当开关"的（选中行才 α1、其余 α0），复位会把每一行都点亮（专业窗配方行 13 行全填满一片糊）。
--- 零材质字形映射：这些原来走 BLP 的箭头 / 勾选 / 单选箭头，现在一律用 SetColorTexture + SetVertexOffset
--- 画顶点形状（见 Widget:Shape）。check/radio 仍借用 CheckButton 引擎管理的 CheckedTexture 显隐（选中态由暴雪切），
--- 所以形状跟着那块贴图走、不用额外轮询同步；arrow 的方向由 Widget:Arrow 改形状而不是旋转贴图。
local SHAPE_ART = {
    monet_chevron_up      = { kind = "up",      span = 0.55 },
    monet_check           = { kind = "diamond", span = 0.42 },
    monet_radio           = { kind = "diamond", span = 0.30 },
}

function Skin:SwapArt(tex, key, opts)
    if not tex or type(tex.SetTexture) ~= "function" then return nil end
    if Marked(tex, "art") then return tex end

    local atlas = tex.GetAtlas and tex:GetAtlas() or nil
    local path  = tex.GetTexture and tex:GetTexture() or nil
    local u1, v1, u2, v2 = 0, 0, 1, 1
    if tex.GetTexCoord then u1, v1, u2, v2 = tex:GetTexCoord() end
    local alpha = tex.GetAlpha and tex:GetAlpha() or 1

    self:Record(function()
        if tex.SetVertexOffset then
            for i = 1, 4 do pcall(tex.SetVertexOffset, tex, i, 0, 0) end
        end
        if atlas and tex.SetAtlas then pcall(tex.SetAtlas, tex, atlas)
        elseif tex.SetTexture then pcall(tex.SetTexture, tex, path or 0) end
        if tex.SetTexCoord then pcall(tex.SetTexCoord, tex, u1, v1, u2, v2) end
        if tex.SetAlpha then pcall(tex.SetAlpha, tex, alpha) end
        Mark(tex, "art", nil)
        Mark(tex, "shapeKind", nil)
        Mark(tex, "shapeSpan", nil)
    end)

    Mark(tex, "art", true)
    local shape = SHAPE_ART[key]
    if shape then
        local span = (opts and opts.span) or shape.span
        local r, g, b = Color:GetBorder()
        if tex.SetTexCoord then pcall(tex.SetTexCoord, tex, 0, 1, 0, 1) end
        Widget:Shape(tex, shape.kind, { span = span, color = { r, g, b, 1 } })
        if not (opts and opts.keepAlpha) then
            if tex.SetAlpha then pcall(tex.SetAlpha, tex, 1) end
        end
        return tex
    end
    pcall(tex.SetTexture, tex, Media:Texture(key))
    if tex.SetTexCoord then pcall(tex.SetTexCoord, tex, 0, 1, 0, 1) end
    if not (opts and opts.keepAlpha) then
        if tex.SetAlpha then pcall(tex.SetAlpha, tex, 1) end
    end
    return tex
end

--- Find an *anonymous* close button: 一批窗口（LootFrame …）的关闭钮是匿名 Button 子件，三种按名字的查找全落空，但整族都带同一张 `RedButton-Exit` 美术签名（大小写不一致，故一律小写比较）。认签名、不猜名字；有名字的留给名字那条路。
function Skin:FindAnonClose(frame)
    if not frame or type(frame.GetChildren) ~= "function" then return nil end
    local roots = { frame }
    -- TitleContainer / BorderFrame are two common host layers; absent layers are skipped.
    if type(frame.TitleContainer) == "table" then roots[#roots + 1] = frame.TitleContainer end
    if type(frame.BorderFrame) == "table" then roots[#roots + 1] = frame.BorderFrame end
    for _, root in ipairs(roots) do
        for _, kid in ipairs({ root:GetChildren() }) do
            -- `IsObjectType("Button")` 而不是精确比较：匿名关闭钮可能是 EventButton（11-05 判例）
            if kid.IsObjectType and kid:IsObjectType("Button")
                and kid.GetName and not kid:GetName() then
                for _, region in ipairs({ kid:GetRegions() }) do
                    local atlas = region.GetAtlas and region:GetAtlas()
                    if type(atlas) == "string" and atlas:lower():find("redbutton%-exit") then
                        return kid
                    end
                end
            end
        end
    end
    return nil
end

--- Restyle a standard close button into the theme, with our own art under it: normal = monet_close_normal, pushed
--- = monet_close_push, highlight = monet_close_hover over the top (its blend mode is untouched, so hover only brightens
--- the art), disabled = monet_close_push left untinted.
-- The highlight is left white -- an additive tint would go invisible on the darker border colours.
function Skin:CloseButton(button)
    if not button then return button end

    -- 先压掉钮外面那层 1px 装饰方框（8 条 `UI-Frame-Inner*`，α0.80）。**放在最前面**：
    -- 这步与"这张图是不是暴雪的 ✕"无关，重入时 atlas 早已被换掉、上面的签名判据必然落空，排在判据后面就永远压不掉（11-13 作者实测："close 的框也还在"）。
    self:FadeChildBoxArt(button)

    -- 零材质路径：原生四态贴图（normal/pushed/highlight/disabled）全部压 α0，不改图集也不引新 BLP；
    -- ✕ 用主题像素字体的字形表达（Widget:Font 自动跟着主题染 border 色，悬停轮询抬 highlight 色）。
    self:Fade(self:TexOf(button, "GetNormalTexture"))
    self:Fade(self:TexOf(button, "GetPushedTexture"))
    self:Fade(self:TexOf(button, "GetHighlightTexture"))
    self:Fade(self:TexOf(button, "GetDisabledTexture"))

    WindowButtonGlyph(self, button, "close", "closeGlyph")
    -- 补扫认钮只靠这个标记：原生图集压 α 后仍被 FadeChildBoxArt / 签名扫描当自己，见 CloseButtonByArt。
    Mark(button, "closeArt", true)
    return button
end

--- 给图标写裁剪（去掉暴雪图标自带那圈边框），参数 (x0, x1, y0, y1) 按 SetTexCoord(left, right, bottom, top) 落。
--- 纹素坐标是"秘密值"：必须**紧跟 SetTexture 之后**写，顺序反了客户端会把图标拉成一条竖缝（12.1.5 实测）。
--- **不 hooksecurefunc(icon, "SetTexture")**：那会让暴雪每次换贴图都跑我们的代码、把链标脏（后果是 `Tainted value written to global ON_BAR_HIGHLIGHT_MARKS` ← `SpellBookItem.lua:521 OnIconEnter`，之后所有
--- 动作按钮的施法高亮更新都被拒）。
---
--- 裁切后的保活分两条路（2026-12-04 对齐 EllesmereUI BlizzardSkin 的 `ItemCrop`）：
---   ① **物品按钮**（背包 / 商人 / 拾取 / 角色面板那一族）：`Skin:KeepIconCrop` 给那颗按钮挂
---      `hooksecurefunc(btn, "SetItemButtonTexture")`，暴雪换图标那一拍就地补裁，不进下面的账本。
---      与 EUI 唯一不同：只挂我们自己扫到过的按钮（不挂全局 `SetItemButtonTexture`），影响面是已知的。
---      回调体只对一颗登记过的贴图读一次 `GetTexCoord`、必要时重写 —— 不读暴雪状态、不写任何全局表。
---   ② **其余图标**（动作条 / 光环 / 姓名板 / 模板件）：进 `cropped` 账本，1 秒一趟兜底复查。
local cropped = setmetatable({}, { __mode = "k" })
-- 退避计数放旁表：绝不往暴雪贴图写字段。
local cropIdle = setmetatable({}, { __mode = "k" })
local cropTick = 0
local CROP_STABLE_TICKS = 2   -- 连续 2 拍（2s）无漂移才退避
local CROP_IDLE_TICKS = 4     -- 退避后每 4 拍（4s）复查
local CROP_HIDDEN_TICKS = 2   -- 隐藏的图标每 2 拍（2s）复检可见性
local cropId

-- 物品按钮的"换图标即补裁"（EUI `ItemCrop` 同机制）：三张旁表按框弱键。
-- 回调体 `ReapplyCrop` 定义在 `CropMasksOff` 之后（它要用那个 local，写在前面就是全局 nil）。
local cropOwner  = setmetatable({}, { __mode = "k" })   -- btn  -> icon
local cropCoords = setmetatable({}, { __mode = "k" })   -- icon -> { x0, x1, y0, y1 }
local cropHooked = setmetatable({}, { __mode = "k" })   -- btn  -> true

--- 摘掉一张贴图上的**全部**遮罩，返回被摘掉的清单（供回滚重新挂回）。
-- 客户端**拒绝给带遮罩的贴图 SetTexCoord**（"Cannot set tex coords when texture has mask"）⇒ 不摘遮罩裁剪永远静默失败。**倒序**是必须的：摘掉一个会让后面的索引整体前移。读写全 pcall（forbidden 上会抛）。
-- @return table 被摘下的遮罩数组（可能为空）
function Skin:StripMasks(tex)
    local removed = {}
    if not tex
        or type(tex.GetNumMaskTextures) ~= "function"
        or type(tex.RemoveMaskTexture) ~= "function" then
        return removed
    end
    local ok, n = pcall(tex.GetNumMaskTextures, tex)
    if not ok or type(n) ~= "number" then return removed end
    for i = n, 1, -1 do
        local okM, mask = pcall(tex.GetMaskTexture, tex, i)
        if okM and mask then
            local okR = pcall(tex.RemoveMaskTexture, tex, mask)
            if okR then removed[#removed + 1] = mask end
        end
    end
    return removed
end

--- 摘遮罩 + 记账：**CropIcon 与裁切驱动共用这一个入口**。
--- 摘下的遮罩累积进同一个旁表清单（`cropMasks`），关掉美化时倒序挂回去；undo 只登记一次。
--- 为什么要共用：驱动每拍补摘时如果另起一份清单，回滚就只还第一次摘的那批，后来被模板挂回、又被我们摘掉的遮罩永久丢失。
local function CropMasksOff(icon)
    local removed = Skin:StripMasks(icon)
    if #removed == 0 then return end
    local list = Marked(icon, "cropMasks")
    if type(list) == "table" then
        -- list 与 undo 闭包捕获的是同一张表，追加即进回滚清单。
        for i = 1, #removed do list[#list + 1] = removed[i] end
        return
    end
    Mark(icon, "cropMasks", removed)
    Skin:Record(function()
        if type(icon.AddMaskTexture) == "function" then
            for i = #removed, 1, -1 do pcall(icon.AddMaskTexture, icon, removed[i]) end
        end
        Mark(icon, "cropMasks", nil)
    end)
end

--- 暴雪重设贴图之后：坐标被冲回 (0,1) 才补一次，否则什么都不做（EUI `ItemCrop.OnTexture` 同判据）。
local function ReapplyCrop(btn)
    local icon = cropOwner[btn]
    if not icon then return end
    local c = cropCoords[icon]
    if not c then return end
    local ok, l, _, _, _, r = pcall(icon.GetTexCoord, icon)
    -- 读不出来按"需要补"处理（与 CropDrifted 同口径）；已经是我们的裁切就放手。
    if ok and not (l == 0 and r == 1) then return end
    CropMasksOff(icon)
    pcall(icon.SetTexCoord, icon, c[1], c[2], c[3], c[4])
end

--- 裁切按需写：先读回 GetTexCoord（8 个角点）与目标比较（容差 1e-4），只有漂移才返回 true；读不出 / 机密 / 比较抛错一律按"漂移"处理（等价于无条件写）。纵向允许两种上下口径（`SetTexCoord` 按 left,right,bottom,top 落、角点序按 UL/LL/UR/LR 读），不赌客户端的 y 方向。
-- 比较函数提到外面：驱动每拍对每个裁切图标判一次，旧写法每次现造两个闭包（实机 375 次累计 0.86s）。
local function CoordNear(a, b) return math.abs(a - b) <= 1e-4 end
local function CropCoordSame(ulx, uly, llx, lly, urx, ury, lrx, lry, c)
    if not (CoordNear(ulx, llx) and CoordNear(urx, lrx)
        and CoordNear(uly, ury) and CoordNear(lly, lry)) then return false end
    if not (CoordNear(ulx, c[1]) and CoordNear(urx, c[2])) then return false end
    return (CoordNear(uly, c[3]) and CoordNear(lly, c[4]))
        or (CoordNear(uly, c[4]) and CoordNear(lly, c[3]))
end

local function CropDrifted(icon, c)
    if type(icon.GetTexCoord) ~= "function" then return true end
    local okT, ulx, uly, llx, lly, urx, ury, lrx, lry = pcall(icon.GetTexCoord, icon)
    if not okT or type(ulx) ~= "number" then return true end
    local okC, same = pcall(CropCoordSame, ulx, uly, llx, lly, urx, ury, lrx, lry, c)
    if not okC then return true end
    return not same
end

local function EnsureCropDriver()
    if cropId then return end
    -- 1 秒一趟（原 0.5s）：账本里只剩"没有换图标钩子可用"的那批（动作条 / 光环 / 姓名板 / 模板件）——
    -- 物品按钮走 `KeepIconCrop` 的钩子，换图当拍就补，不进这里。
    cropId = Scheduler:Every(1000, function()
        cropTick = cropTick + 1
        for icon, c in pairs(cropped) do
            -- `cropped` 只收过 `SetTexCoord` 存在的图标（CropIcon 门口就挡了），这里不再逐拍 type 检查。
            local st = cropIdle[icon]
            -- 退避期不等 = 这一拍一个调用都不发。原先"每拍每图标问一次 IsShown"是这条驱动最贵的一项
            -- （一次 pcall 约 20–30µs × 账上几十个图标 × 2Hz），而它换来的信息只在"到期该不该写"那一刻有用。
            if not st or cropTick >= st.next then
                if not st then st = { stable = 0, next = 0 }; cropIdle[icon] = st end
                -- 可见性：读不出来（forbidden）按"可见"处理，不能因为一次读失败就永久停摆。
                local shown = true
                if type(icon.IsShown) == "function" then
                    local okS, raw = pcall(icon.IsShown, icon)
                    -- 受限时 IsShown 会返回机密布尔：直接 `shown == false` 就是一次被拦的比较
                    -- （实机 12-04「Scheduler 订阅 #10」）。交给 Secrets.Bool，机密按可见处理。
                    if okS and type(raw) == "boolean" then shown = Secrets.Bool(raw, true) end
                end
                if not shown then
                    -- 隐藏：这一拍不碰，1 秒后再问。LoD 窗口没开时账上几十个图标全在空转，
                    -- 而"隐藏→可见"的切换在 1 秒内没人看得见（开窗那一刻 ShowWatch 会把那一档重扫一遍）。
                    st.stable, st.next = 0, cropTick + CROP_HIDDEN_TICKS
                else
                    -- **每拍都要看遮罩有没有被挂回来**：有些模板在贴图更新时重新 AddMaskTexture，而带遮罩的贴图 SetTexCoord 会被客户端直接拒（"Cannot set tex coords
                    -- when texture has mask"）。以前这里用 `stripped[icon]` 只摘第一次，之后遮罩一回来裁剪就永久失效 —— 这正是"LoD 图标裁切失效"的第二条根因。
                    local masked = false
                    if type(icon.GetNumMaskTextures) == "function" then
                        local okN, rawN = pcall(icon.GetNumMaskTextures, icon)
                        local n = Secrets.Number(rawN)   -- 数量也可能是机密数，先过值级门
                        if n and n > 0 then
                            CropMasksOff(icon)
                            masked = true
                        end
                    end
                    -- 清单#6：坐标没漂移就不重压 —— 省掉常态下每 0.5s 对全部裁切图标的上百次无条件 SetTexCoord（行为等价：漂移时照旧写）。
                    local drifted = CropDrifted(icon, c)
                    if drifted then
                        pcall(icon.SetTexCoord, icon, c[1], c[2], c[3], c[4])
                    end
                    -- 连续 N 拍无漂移 / 无遮罩回流才退避；任一信号出现就回 0.5s 复查，最多晚一拍。
                    if masked or drifted then
                        st.stable, st.next = 0, cropTick + 1
                    else
                        st.stable = st.stable + 1
                        st.next = cropTick + (st.stable >= CROP_STABLE_TICKS and CROP_IDLE_TICKS or 1)
                    end
                end
            end
        end
    end, "皮肤:裁切")
end

function Skin:CropIcon(icon, x0, x1, y0, y1)
    if not icon or type(icon.SetTexCoord) ~= "function" then return icon end
    x0, x1 = x0 or 0, x1 or 1
    y0, y1 = y0 or 0, y1 or 1

    -- **先摘遮罩再裁剪**（顺序反了 SetTexCoord 会被拒）。摘下的留着，关掉美化时挂回去。
    CropMasksOff(icon)

    cropped[icon] = { x0, x1, y0, y1 }
    EnsureCropDriver()

    -- 先把贴图重写一遍，裁剪必须跟在它后面
    if type(icon.SetTexture) == "function" and type(icon.GetTexture) == "function" then
        local tex = icon:GetTexture()
        if tex then pcall(icon.SetTexture, icon, tex) end
    end
    pcall(icon.SetTexCoord, icon, x0, x1, y0, y1)
    return icon
end

--- 方形裁剪的**圆形**版：清掉贴图自身的 mask、藏掉框上的 `CircleMask`，再走方形裁剪。
-- 与 Aurora `Base.CropCircularIcon` 同语义；本客户端没有 `SetMask("")` 时靠 StripMasks 兜底。
function Skin:CropCircularIcon(icon, parent)
    if not icon then return icon end
    if type(icon.SetMask) == "function" then pcall(icon.SetMask, icon, "") end
    local frame = parent or (type(icon.GetParent) == "function" and icon:GetParent())
    if frame and frame.CircleMask and type(frame.CircleMask.Hide) == "function" then
        pcall(frame.CircleMask.Hide, frame.CircleMask)
    end
    return self:CropIcon(icon)
end

--- 物品按钮专用入口：裁一次 + 给这颗按钮挂"换图标即补"的钩子，并把它从 1 秒兜底账本里摘出去。
--- 与 EUI `WSkin.KeepIconCrop` 同一套机制，差别只有一处：钩子只挂在我们**已经扫到并处理过**的按钮上
--- （不挂全局 `SetItemButtonTexture`），影响面是已知的那批物品格。
--- 挂在方法槽（`SetItemButtonTexture`），回调体只对一颗登记过的贴图读一次 `GetTexCoord`、必要时重写 ——
--- 不读暴雪状态、不写任何全局表，与 `OnIconEnter → ClearOnBarHighlightMarks` 那条判例不是一类。
--- @return Texture|nil 真正裁到的贴图（atlas / 不可裁时返回 nil，调用方不必另行判断）
function Skin:KeepIconCrop(btn, icon)
    if not (btn and icon) then return nil end
    self:Icon(icon)                       -- 走统一入口：atlas 门 + 幂等标记
    if not Marked(icon, "icon") then return nil end   -- atlas / 这张不裁
    local c = cropped[icon]
    if not c then return nil end                    -- 已被前一趟 KeepIconCrop 摘出账本
    cropOwner[btn]  = icon
    cropCoords[icon] = c
    cropped[icon]   = nil                           -- 有钩子盯着，不再进 1 秒兜底
    cropIdle[icon]  = nil
    if not cropHooked[btn] and type(btn.SetItemButtonTexture) == "function" then
        cropHooked[btn] = true
        pcall(hooksecurefunc, btn, "SetItemButtonTexture", ReapplyCrop)
    end
    return icon
end

-- ---------------------------------------------------------------------------  品质色边（Bags 案共享版）：FlattenSlotArt 压掉了原生 IconBorder，品质色由我们自绘。
--  真值来源是 `C_Item.GetItemQualityColor`（提示里的品质文字色也出自它），六个手调值只是"接近"；问不到才落回手调表。
--  灰 / 白（0 / 1）不上色保持素边。唯一出口是 `Skin:QualityColor(q)`；品质会变 ⇒ 走 CropIcon 同款 0.5s 驱动帧。
-- ---------------------------------------------------------------------------

local Secrets = ns.Secrets   -- Utils/Secrets.lua 在本文件之前加载（Utils.xml）

-- 客户端问不到色时的兜底：就是改动前那张表，六个数值一个都没动（只是形状从位置表 `{ r, g, b }` 改成命名字段 —— 全仓品质色从此只有一种形状）。
local QUALITY_FALLBACK = {
    [2] = { r = 0.20, g = 0.80, b = 0.20 },   -- Uncommon 绿
    [3] = { r = 0.20, g = 0.55, b = 1.00 },   -- Rare    蓝
    [4] = { r = 0.65, g = 0.30, b = 0.95 },   -- Epic    紫
    [5] = { r = 1.00, g = 0.55, b = 0.00 },   -- Legendary 橙
    [6] = { r = 0.90, g = 0.80, b = 0.40 },   -- Artifact
    [7] = { r = 0.90, g = 0.80, b = 0.40 },   -- Heirloom
}

-- 只给这六档上色（0 灰 / 1 白 与 8 以上都不画边，保持素边）。
local QUALITY_PAINTED = { [2] = true, [3] = true, [4] = true, [5] = true, [6] = true, [7] = true }

--- 单个品质的色块：问一次、算一次。
--- **必须返回同一个表引用**：驱动帧拿 `color ~= entry.last` 判"品质变了没有"，每次现造一张新表会让它每 0.5 秒重涂一遍所有边框。
--- @return { r = number, g = number, b = number } | nil
local function QualityRGB(r, g, b)
    local cr, cg, cb
    if Secrets and Secrets.Number then
        cr, cg, cb = Secrets.Number(r), Secrets.Number(g), Secrets.Number(b)
    else
        cr, cg, cb = r, g, b   -- 离线 tooling（没有 Secrets 层）：值本身已是普通数字
    end
    if type(cr) == "number" and type(cg) == "number" and type(cb) == "number"
        and cr >= 0 and cr <= 1 and cg >= 0 and cg <= 1 and cb >= 0 and cb <= 1 then
        return { r = cr, g = cg, b = cb }
    end
end

local function QualitySwatch(q)
    if not QUALITY_PAINTED[q] then return nil end

    -- 1.60 官方颜色覆盖层优先：尊重玩家 / 无障碍设置里的品质色覆盖。
    local overrides = _G.C_ColorOverrides
    if overrides and type(overrides.GetColorForQuality) == "function" then
        local ok, color = pcall(overrides.GetColorForQuality, q)
        if ok and type(color) == "table" then
            local r, g, b = color.r, color.g, color.b
            if (r == nil or g == nil or b == nil) and type(color.GetRGB) == "function" then
                local okR, gr, gg, gb = pcall(color.GetRGB, color)
                if okR then r, g, b = gr, gg, gb end
            end
            local swatch = QualityRGB(r, g, b)
            if swatch then return swatch end
        end
    end

    -- 兜底：`C_Item.GetItemQualityColor(quality)` -> colorRGBR/G/B, qualityString。
    if C_Item and type(C_Item.GetItemQualityColor) == "function" then
        local ok, r, g, b = pcall(C_Item.GetItemQualityColor, q)
        if ok then
            local swatch = QualityRGB(r, g, b)
            if swatch then return swatch end
        end
    end

    local fb = QUALITY_FALLBACK[q]
    return fb   -- 表引用稳定，和旧行为一致
end

-- 惰性色表：第一次查某个品质才问客户端，问过就 rawset 存下来 —— **同一个品质永远拿到同一张表**，这正是调用方按引用判"品质变没变"的前提（下面的驱动帧、Bags 的 hover 闭包都靠它）。
-- 上界 = 六个品质 × 至多一次 API 调用，一帧之内也不会重复问。
local QUALITY_COLOR = setmetatable({}, {
    __index = function(t, q)
        local c = QualitySwatch(q)
        if c then rawset(t, q, c) end
        return c
    end,
})

--- 品质色在本仓的**唯一出口**：格子品质边与 Modules/Bags 的 ring 都走这里，别处不要再自己算。
--- 返回值是 memo 里那张表（引用稳定），调用方可以 `c ~= 上次那张` 判变化 —— 每次现造新表等于每 0.5s 重涂全部边框。
--- @param q number|nil 品质（0 灰 / 1 白 / 8 以上一律 nil = 素边）  @return { r, g, b } | nil
function Skin:QualityColor(q)
    -- 品质值来自暴雪（容器 / 事件载荷），可能是机密值：机密既不能当表键也不能比较，读不出就按"没有色"处理（= 素边），绝不抛。
    local n
    if Secrets and Secrets.Number then
        n = Secrets.Number(q)
    else
        n = tonumber(q)   -- 离线 tooling（没有 Secrets 层）：拿到的本来就是普通数字
    end
    if type(n) ~= "number" then return nil end
    return QUALITY_COLOR[n]
end

local qualityBorders = setmetatable({}, { __mode = "k" })   -- btn -> { frame, last }
local qualityId

--- 品质查询：本客户端（WOWFOREVER 12.1.5）把全局 `GetItemInfo` / `GetItemInfoInstant` / `GetItemQualityColor` 整族**砍了**（实机探针全
--- nil），但 `C_Item.*` 在—— `C_Item.GetItemQualityByID` 直吃 link / itemID，实机验证 q=2 直接解出。
--- 标准客户端走 GetItemInfo 兜底。
local function QualityOf(idOrLink)
    if C_Item and C_Item.GetItemQualityByID then
        local ok, q = pcall(C_Item.GetItemQualityByID, idOrLink)
        if ok and type(q) == "number" then return q end
    end
    if GetItemInfo then
        local ok, _, _, q = pcall(GetItemInfo, idOrLink)
        if ok and type(q) == "number" then return q end
    end
    return nil
end

--- 品质多路解析（模板不齐，按特征不按名字）：`btn.link` 字段 → `btn.itemID` 字段 → ItemButtonMixin 的 `GetItemID()` / `GetItem()`。全程 pcall，读不出就 nil（素边），绝不抛。取值函数提出去复用：品质驱动
--- 每 0.5 秒扫一遍所有格子，`pcall(function() return btn.link end)` 每次都新建闭包，一秒几百次分配。
local function ReadLink(btn) return btn.link end
local function ReadItemID(btn) return btn.itemID end
local function LocIsValid(loc) return loc:IsValidItem() end

--- 角色 / 观察的装备槽模板不写 .link / .itemID，也没有 GetItemID()，真正的装备槽号在 `btn:GetID()`（1..19）。只有 slotInfo.inventory 点名的档才走这条路 —— 背包 / 交易的 GetID 是别的语义，误当装备槽会读到完全无关的物品品质。
--- 链接可能带机密标记：先 CanRead 再交给 C_Item，别让 string.match 抛 invalid value。
local function InventorySlotOf(btn, enabled)
    if not enabled or type(btn.GetID) ~= "function" then return nil end
    local ok, slot = pcall(btn.GetID, btn)
    if not ok then return nil end
    slot = (Secrets and Secrets.Number and Secrets.Number(slot)) or tonumber(slot)
    if type(slot) == "number" and slot >= 1 and slot <= 19 then return slot end
    return nil
end

local function InventoryKeyOf(slot)
    if type(_G.GetInventoryItemLink) == "function" then
        local ok, link = pcall(_G.GetInventoryItemLink, "player", slot)
        if ok and type(link) == "string" and link ~= ""
            and (not Secrets or not Secrets.CanRead or Secrets.CanRead(link)) then
            return link
        end
    end
    if type(_G.GetInventoryItemID) == "function" then
        local ok, id = pcall(_G.GetInventoryItemID, "player", slot)
        local n = ok and ((Secrets and Secrets.Number and Secrets.Number(id)) or tonumber(id)) or nil
        if type(n) == "number" and n > 0 then return n end
    end
    return nil
end

local function ResolveQuality(btn, inventory)
    local okLink, link = pcall(ReadLink, btn)
    if okLink and type(link) == "string" and Secrets and Secrets.CanRead
        and Secrets.CanRead(link) and link ~= "" then
        local q = QualityOf(link)
        if q then return q end
    end
    local okID, itemID = pcall(ReadItemID, btn)
    if okID and type(itemID) == "number" and itemID > 0 then
        local q = QualityOf(itemID)
        if q then return q end
    end
    if type(btn.GetItemID) == "function" then
        local ok, v = pcall(btn.GetItemID, btn)
        if ok and type(v) == "number" and v > 0 then
            local q = QualityOf(v)
            if q then return q end
        end
    end
    if type(btn.GetItem) == "function" and C_Item and C_Item.GetItemQuality then
        local ok, loc = pcall(btn.GetItem, btn)
        if ok and type(loc) == "table" then
            local okV, valid = pcall(LocIsValid, loc)
            if okV and valid then
                local okQ, q = pcall(C_Item.GetItemQuality, loc)
                if okQ and type(q) == "number" then return q end
            end
        end
    end
    local slot = InventorySlotOf(btn, inventory)
    if slot then
        local key = InventoryKeyOf(slot)
        if key then
            local q = QualityOf(key)
            if q then return q end
        end
    end
    return nil
end

--- 物品键多路解析（与 ResolveQuality 同一套顺序，但返回**键本身**而不是品质）：
--- 等级数字与冷却都要吃它。返回 link 字符串或 itemID 数字，读不出 = nil。
--- 只读字段 / pcall 方法，绝不往暴雪按钮写任何东西。
local function ResolveItemKey(btn, inventory)
    -- 清单#7：品质驱动每拍都要取一次键做缓存比较，改走上面已提好的 ReadLink/ReadItemID，不再每次调用现造闭包（与 ResolveQuality 头注是同一条口径）。
    local okLink, link = pcall(ReadLink, btn)
    if okLink and type(link) == "string" and Secrets and Secrets.CanRead
        and Secrets.CanRead(link) and link ~= "" then return link end
    local okID, itemID = pcall(ReadItemID, btn)
    if okID and type(itemID) == "number" and itemID > 0 then return itemID end
    if type(btn.GetItemID) == "function" then
        local ok, v = pcall(btn.GetItemID, btn)
        if ok and type(v) == "number" and v > 0 then return v end
    end
    local slot = InventorySlotOf(btn, inventory)
    if slot then
        local key = InventoryKeyOf(slot)
        if key then return key end
    end
    return nil
end

--- link → itemID（`C_Item.GetItemID` 只吃 ItemLocation，link 只能自己抠）。
--- **先过 Secrets.CanRead 再做字符串匹配**：受限环境里 link 本身可能被标机密，未守卫的 `string.match` 会直接抛 invalid value（AGENTS 11-02 判例）。
local function ItemIDOf(key)
    if type(key) == "number" then return key end
    if type(key) ~= "string" then return nil end
    if Secrets and Secrets.CanRead and not Secrets.CanRead(key) then return nil end
    return tonumber(key:match("item(%d+)"))
end

--- 物品格三件套里"等级数字"字体的统一创建：10px 点阵 + 描边、主题亮色（不是品质色 ——紫装上的紫字读不出来，边框已经替品质说过一次话），压在 OVERLAY 9 层（图标被抬到 OVERLAY 7，数字要盖过它）。共享原语（CharacterFrame / 交易）与背包 / 银行格（Modules/Bags）
--- 都走这一档，字体口径不再各写各的。
function Skin:SlotInfoFont(btn)
    local fs = Widget:Font(btn, 10, "pixel", "bright", "LEFT", "OVERLAY", Media.emphasisFlags)
    fs:SetPoint("TOPLEFT", btn, "TOPLEFT", 2, -2)
    fs:SetDrawLayer("OVERLAY", 9)
    return fs
end

--- 耐久百分比：和等级数字同一档字体，但落在左下角（右下角是模板的叠堆数量），不挡图标（OVERLAY 7）也不挡品质边（1px 外缘）。
function Skin:SlotDurabilityFont(btn)
    local fs = Widget:Font(btn, 10, "pixel", "bright", "LEFT", "OVERLAY", Media.emphasisFlags)
    fs:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 2, 2)
    fs:SetDrawLayer("OVERLAY", 9)
    return fs
end

--- 附魔角标（批次 A2，参考 Naowh 1.9 槽位标记的机制）：右上角一枚 10px 点阵字符 ——
--- 已附魔 "+"（功能绿）/ 可附魔槽缺附魔 "!"（危险红）。完整附魔名鼠标提示里本来就有，
--- 格子只有 ~37px，放不下 "+4 Stats" 这类短语，角标是清爽档的取舍（作者「清爽干净」口径）。
function Skin:SlotEnchantFont(btn)
    local fs = Widget:Font(btn, 10, "pixel", "bright", "RIGHT", "OVERLAY", Media.emphasisFlags)
    fs:SetPoint("TOPRIGHT", btn, "TOPRIGHT", -2, -2)
    fs:SetDrawLayer("OVERLAY", 9)
    return fs
end

--- 等级数字的统一取词口径：过 `Secrets.Number`（受限环境 `C_Item.GetItemInfo` 第 4 返回可能是机密值），>0 才写（材料 / 布料的 ilvl 是 0 或 nil ⇒ 一个字都不写，不画"0"）， floor 成整数。吃"已经拿到的原始值"，不管它是 rec.ilvl 还是 GetItemInfo 返回值。
function Skin:SlotInfoText(raw)
    local n = Secrets.Number(raw)
    if n and n > 0 then return tostring(math.floor(n)) end -- TAINT-OK: Secrets.Number 守卫
    return ""
end

--- 物品冷却遮罩的统一绘制：三个返回值全过 `Secrets.Number`，拿不到明文就不画；
--- `duration > 0` 且 `enable ~= 0` 才 Show + SetCooldown，否则 Hide。itemID / getter 缺失同样 Hide（背包格子是**复用池**，上一件留下的遮罩不显式收就会画在空位上）。
--- 两边都只吃 `C_Container.GetItemCooldown`，所以 getter 固定，不再参数化。
function Skin:ApplySlotCooldown(cd, itemID)
    if not cd then return end
    local getter = C_Container and C_Container.GetItemCooldown
    local start, duration, enable
    if itemID and getter then
        local ok, s, d, e = pcall(getter, itemID)
        start, duration, enable = ok and Secrets.Number(s) or nil, Secrets.Number(d), Secrets.Number(e)
    end
    if start and duration and duration > 0 and enable ~= 0 then -- TAINT-OK: 三个数全过 Secrets.Number
        cd:Show()
        if not pcall(cd.SetCooldown, cd, start, duration) then cd:Hide() end -- TAINT-OK: Secrets.Number + pcall 兜底；物品冷却没有 duration-object API（那条只服务 GetActionCooldownDuration 的动作槽）
    else
        cd:Hide()
    end
end

--- 耐久分级色：与信息栏耐久格同一档（<30 危险红 / <60 主题主色 / 其余白），走 ns.Color 的同一组功能色，不在皮肤层另配色值。
local function DurabilityColor(pct)
    local color = ns.Color
    if pct and pct < 30 and color and type(color.GetDanger) == "function" then
        return color:GetDanger()
    end
    if pct and pct < 60 and color and type(color.GetPrimary) == "function" then
        return color:GetPrimary()
    end
    return 1, 1, 1
end

--- 可附魔槽（经典口径）：头（秘药）/ 肩 / 胸 / 腿 / 脚 / 腕 / 手 / 背 / 主手 / 副手 / 远程。
--- 颈 / 指 / 饰 / 腰 / 衬衫 / 战袍不可附魔，不画缺附魔红标。
local ENCHANTABLE_SLOT = {
    [1] = true, [3] = true, [5] = true, [7] = true, [8] = true, [9] = true,
    [10] = true, [15] = true, [16] = true, [17] = true, [18] = true,
}

--- 物品键 → 附魔状态："+" 已附魔 / "!" 可附魔槽缺附魔 / "" 其余（空槽、不可附魔、读不出）。
--- 附魔 ID 在链接第二字段（item:<id>:<enchant>:…）；**先过 CanRead 再 match**（同 ItemIDOf 口径）。
--- 键是 itemID 数字（链接读不出的兜底）时拿不到附魔字段 ⇒ ""，不误报缺附魔。
local function EnchantMark(key, slot)
    if type(key) ~= "string" then return "" end
    if Secrets and Secrets.CanRead and not Secrets.CanRead(key) then return "" end
    local enchant = tonumber(key:match("item:%d+:(%d+)"))
    if not enchant then return "" end
    if enchant > 0 then return "+" end
    if slot and ENCHANTABLE_SLOT[slot] then return "!" end
    return ""
end

--- 等级 + 冷却 + 耐久（人物面板装备格用；背包 / 银行格共用 `Skin:Slot*` 原语，差别只在身份来源）。
--- 等级只在 itemKey 变化时取一次（`C_Item.GetItemInfo` 第 4 返回），冷却与耐久每拍重算 —— 时长在走；
--- 两者只在拿得到明文数字时才画。key 由驱动那一拍已解析好传进来，这里不再重算 ResolveItemKey。
local function UpdateSlotInfo(btn, entry, key)
    if key ~= entry.itemKey then
        entry.itemKey = key
        local fs = entry.ilvl
        if fs then
            local text = ""
            if key then
                local info = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
                if info then
                    -- GetItemInfo 返回序：name, link, quality, itemLevel —— 第 4 个才是等级。
                    -- 以前少跳一个，把品质 1/3/4 当等级画在图标左上角（作者 11-27 报的"1 3 4"）。
                    local ok, _, _, _, lv = pcall(info, key)
                    text = Skin:SlotInfoText(ok and lv or nil)
                end
            end
            if text ~= entry.ilvlText then
                entry.ilvlText = text
                fs:SetText(text)
            end
        end
        -- 附魔角标随物品键变化（换装 / 附魔都会改链接）；槽号取按钮 GetID（装备槽语义，仅 inventory 档）。
        local fsE = entry.enchant
        if fsE then
            local okSlot, slot = pcall(btn.GetID, btn)
            slot = okSlot and Secrets.Number(slot) or nil
            local mark = EnchantMark(key, slot)
            if mark ~= entry.enchantText then
                entry.enchantText = mark
                fsE:SetText(mark)
                local color = ns.Color
                if mark == "+" and color then
                    fsE:SetTextColor(color:GetHealth())
                elseif mark == "!" and color then
                    fsE:SetTextColor(color:GetDanger())
                end
            end
        end
    end
    local cd = entry.cd
    if cd then
        Skin:ApplySlotCooldown(cd, ItemIDOf(entry.itemKey))
    end
    local fsD = entry.dura
    if fsD then
        -- 装备槽按钮的 GetID 就是背包槽位号；拿不到 / 读不出（空槽、机密期）就留白，不画 0% —— 和信息栏"名册未载入不显示假数"同一口径。
        local okSlot, slot = pcall(btn.GetID, btn)
        local current, maximum
        if okSlot and type(slot) == "number" and slot > 0 and ns.Durability then
            current, maximum = ns.Durability:ReadSlot(slot)
        end
        local text, band = "", nil
        if current and maximum and maximum > 0 then
            local pct = current / maximum * 100
            text = string.format("%.0f%%", pct)
            band = pct < 30 and "danger" or (pct < 60 and "warn" or "ok")
        end
        if text ~= entry.duraText then
            entry.duraText = text
            fsD:SetText(text)
        end
        if band ~= entry.duraBand then
            entry.duraBand = band
            fsD:SetTextColor(DurabilityColor(band == "danger" and 20 or (band == "warn" and 45 or 100)))
        end
    end
end

--- 把品质边框矩形吸附到物理像素栅格：外扩 1 **物理**像素（有效缩放 0.6 时 1 UI 单位只有 0.6px）、四缘各自取整。实机判例：商人窗按钮物理坐标是小数（16.2 / 111.0 / 133.2 / 38.4），硬外扩 1 单位会让顶边被拆成两行各 55% 强度、底边满强度一行，视觉上"底边比三边厚"。
local function AbsRectUnits(fr)
    -- 绝对单位坐标（父链同尺度累计；读不动就放弃，调用方保持现状）
    local absL, absB = 0, 0
    while fr do
        local okL, l = pcall(fr.GetLeft, fr)
        local okB, b = pcall(fr.GetBottom, fr)
        if not okL or not okB then return nil end
        l, b = Secrets.Number(l), Secrets.Number(b)
        if l == nil or b == nil then return nil end
        absL, absB = absL + l, absB + b
        if fr == UIParent then return absL, absB end
        local okP, parent = pcall(fr.GetParent, fr)
        if not okP then return nil end
        fr = parent
    end
    return nil
end

local function SnapQualityBorder(btn, border, entry)
    local okS, s = pcall(btn.GetEffectiveScale, btn)
    if not okS then return end
    s = Secrets.Number(s)
    if s == nil or s <= 0 then return end
    local absL, absB = AbsRectUnits(btn)
    if not absL then return end
    local okW, W = pcall(btn.GetWidth, btn)
    local okH, H = pcall(btn.GetHeight, btn)
    if not okW or not okH then return end
    W, H = Secrets.Number(W), Secrets.Number(H)
    if W == nil or H == nil then return end
    local pxL, pxB = absL * s, absB * s
    local pxR, pxT = pxL + W * s, pxB + H * s
    -- 边框矩形 = 按钮矩形外扩 1 物理像素，四缘全部落在整数像素上（局部坐标以按钮左下角为原点、y 向上；backdrop 的 edge 画在矩形内侧 = 按钮外那一整行像素）。
    local xl = (math.floor(pxL + 0.5) - 1 - pxL) / s
    local xr = W + (math.floor(pxR + 0.5) + 1 - pxR) / s
    local yb = (math.floor(pxB + 0.5) - 1 - pxB) / s
    local yt = H + (math.floor(pxT + 0.5) + 1 - pxT) / s
    -- 算出来的四个偏移没变就别重设锚点（ClearAllPoints + 2×SetPoint = 3 次 pcall，而格子不动的时候这个结果是不变的 —— 见 EnsureQualityDriver 的注释）。
    if entry then
        if entry.xl == xl and entry.xr == xr and entry.yb == yb and entry.yt == yt then return end
        entry.xl, entry.xr, entry.yb, entry.yt = xl, xr, yb, yt
    end
    pcall(border.ClearAllPoints, border)
    pcall(border.SetPoint, border, "BOTTOMLEFT", btn, "BOTTOMLEFT", xl, yb)
    pcall(border.SetPoint, border, "TOPRIGHT", btn, "BOTTOMLEFT", xr, yt)
end

--- 边框在不在屏幕上（品质驱动用来跳过藏着的格子）。读不出来 / 机密值一律按"显示着" 处理 —— 保守方向：宁可多算一次，也不要因为读不到就漏掉一个真在屏幕上的格子。
local function BorderShown(border)
    local ok, vis = pcall(border.IsVisible, border)
    if not ok or not Secrets.CanRead(vis) then return true end
    return Secrets.Bool(vis, false)
end

--- 格子的"几何指纹" = 绝对左/下 + 宽/高 + 有效缩放。父链原点按父框在**同一拍内** memo（origins）：
--- 同窗上百格共享一条父链，只走一次 AbsRectUnits；拖动 / UI 缩放改变坐标 ⇒ 指纹变 ⇒ 照旧重算。
--- 任一项读不出 / 机密 ⇒ nil，调用方退回原路径。
local function GeoReadable(v)
    if type(v) ~= "number" then return false end
    if Secrets and Secrets.CanRead and not Secrets.CanRead(v) then return false end
    return true
end

local function QualityGeo(btn, origins)
    local okS, s = pcall(btn.GetEffectiveScale, btn)
    if not okS or not GeoReadable(s) or s <= 0 then return nil end
    local okL, l = pcall(btn.GetLeft, btn)
    local okB, b = pcall(btn.GetBottom, btn)
    if not okL or not okB or not GeoReadable(l) or not GeoReadable(b) then return nil end
    local okW, w = pcall(btn.GetWidth, btn)
    local okH, h = pcall(btn.GetHeight, btn)
    if not okW or not okH or not GeoReadable(w) or not GeoReadable(h) then return nil end
    local okP, parent = pcall(btn.GetParent, btn)
    if not okP or not parent then return nil end
    local o = origins[parent]
    if not o then
        local ol, ob = AbsRectUnits(parent)
        if not ol then return nil end
        o = { ol, ob }
        origins[parent] = o
    end
    -- 与 AbsRectUnits(btn) 逐位等价：它的第一圈就是 btn 自己的 GetLeft/GetBottom，其余各圈正是 AbsRectUnits(parent)。
    return l + o[1], b + o[2], w, h, s
end

--- 复用父链原点表：500ms 每拍造一张新表是纯分配，提到模块级复用，每拍开头 wipe 即可。
local qualityOrigins = {}
local function EnsureQualityDriver()
    if qualityId then return end
    qualityId = Scheduler:Every(500, function()
        -- 清单#7：父链原点同一拍只算一次（见 QualityGeo）。
        local origins = qualityOrigins
        wipe(origins)
        for btn, entry in pairs(qualityBorders) do
            local border = entry.frame
            if border and border.GetAlpha then
                -- 藏着的格子整条跳过：`/mui perf` 实测这一路每次 2.57ms（每 0.5 秒一记尖峰、占 16% 帧预算），而当时背包关着 —— 100 多个看不见的格子在白算像素对齐与品质解析。边框藏着自己会跟着藏，重新显示后下一拍（≤0.5 秒）补算一次。
                local shown = BorderShown(border)
                if shown then
                    -- 清单#7：矩形与物品标识都没变 ⇒ 跳过 SnapQualityBorder 与品质解析。
                    -- 品质只在"上次真解析出来了"（qResolved）时才许跳过：未缓存的物品键不变但品质会从 nil 变有值（GetItemInfo 缓存落地），不能冻成素边。
                    -- 缓存键用 qKey，不占 UpdateSlotInfo 的 itemKey（那本账归等级数字）。
                    local gl, gb, gw, gh, gs = QualityGeo(btn, origins)
                    local key = ResolveItemKey(btn, entry.inventory)
                    -- 机密键不做 == 比较（AGENTS：机密值比较会抛）：读不出按 nil 记，受限期保留上次状态，解除后键变可读 ⇒ 指纹不等 ⇒ 照旧重算。
                    if Secrets and Secrets.CanRead and not Secrets.CanRead(key) then
                        key = nil
                    end
                    local unchanged = gl and entry.gl == gl and entry.gb == gb
                        and entry.gw == gw and entry.gh == gh and entry.gs == gs
                        and key == entry.qKey and entry.qResolved
                    if not unchanged then
                        entry.gl, entry.gb, entry.gw, entry.gh, entry.gs = gl, gb, gw, gh, gs
                        entry.qKey = key
                        SnapQualityBorder(btn, border, entry)
                        local q = ResolveQuality(btn, entry.inventory)
                        -- 机密品质不算"解析成功"：否则受限那拍会把素边冻进缓存。
                        entry.qResolved = type(q) == "number"
                            and (not (Secrets and Secrets.CanRead) or Secrets.CanRead(q))
                        local color = Skin:QualityColor(q)
                        if color ~= entry.last then
                            entry.last = color
                            if color then
                                Widget:SetBorderState(border, color.r, color.g, color.b, 1)
                            else
                                Widget:SetBorderState(border, nil)
                            end
                        end
                    end
                    -- 等级 + 冷却只在显式开过格（CharacterFrame 的装备格）上跑：
                    -- 商人 / 邮件那些同走这条扫描的窗口一个字节都不多写。
                    -- 冷却每拍都要重算（时长在走），不受上面的缓存短路影响。
                    if entry.ilvl or entry.cd or entry.dura or entry.enchant then
                        UpdateSlotInfo(btn, entry, key)
                    end
                end
            end
        end
    end, "皮肤:品质染色")
end

--- Draw a quality-coloured 1px border around a flattened item button.  The border starts as the plain neutral edge
--- and recolours itself (poll driver) once the quality is resolvable.
--- @param withInfo true = 等级数字 + 冷却遮罩；表 `{ ilvl, cd, dura }` 可逐项开。两个新对象不入 Track 名单。
-- 性能：每个格子要造一个 BackdropFrame + 四条边（实机 413 个格），是本客户端最贵的一档 —— 只给 QUALITY_SCOPE。
local QUALITY_SCOPE = { character = true, inspect = true, bank = true }

function Skin:ItemQualityBorder(btn, withInfo)
    if not btn then return btn end
    if not QUALITY_SCOPE[self.scope] then return btn end
    local entry = qualityBorders[btn]
    -- 只认"真的造出了背板"的条目：以前 `NewBackdropFrame` 返回 nil 时照样往下走， `Widget:Theme(nil, …)` 抛错被上层 `M:Controls` 的 pcall 吞掉 ⇒ 11-05 商人格"品质边框一个都没加上"在日志里完全看不见（第三次栽在"静默失败"上）。
    if entry and not entry.frame then entry = nil end
    if not entry then
        local border = NewBackdropFrame(btn, 1)
        if not border then
            local who = tostring((type(btn.GetName) == "function" and btn:GetName()) or "匿名格")
            Skin:WarnOnce("qualityBorder:" .. who,
                ("造不出品质边框的背板框：%s（IsScriptObject=%s）")
                    :format(who, tostring(self:IsScriptObject(btn))))
            return btn
        end
        Widget:Theme(border, { thickness = 1, bgAlpha = 0 })
        -- 留一个可认脸的标记：以前这颗边框只有 `qualityBorders` 私有表知道，于是 `probeState` 与现场排查都把它读成"不是我们的"（11-05 商人窗误判就是这么来的）。
        Mark(border, "qualityBorder", true)
        self:Track(border)
        entry = { frame = border }
        qualityBorders[btn] = entry
        -- 先落条目与稳定驱动，再试首次排版；机密几何让首拍 return 也不会永久漏掉后续重排。
        EnsureQualityDriver()
        SnapQualityBorder(btn, border, entry)
    end
    local opts = type(withInfo) == "table" and withInfo or nil
    if opts and opts.inventory and not entry.inventory then entry.inventory = true end
    if (withInfo == true or opts) and not entry.ilvl then
        entry.ilvl = Skin:SlotInfoFont(btn)
        local cd = Widget:Cooldown(btn)
        cd:SetHideCountdownNumbers(true)   -- 装备格不到 40px：遮罩够了，倒计时数字会挤
        cd:Hide()
        entry.cd = cd
    end
    if opts and opts.dura and not entry.dura then
        entry.dura = Skin:SlotDurabilityFont(btn)
        self:Track(entry.dura)
    end
    if opts and opts.enchant and not entry.enchant then
        entry.enchant = Skin:SlotEnchantFont(btn)
        self:Track(entry.enchant)
    end
    return btn
end

--- Flatten an item-slot button's native art (Bags 案的共享版，原实现在 Modules/Bags/Bags.lua).
-- 本客户端的物品格按钮有**圆角 IconMask**（遮罩把图标四角裁圆）+ **圆角 NormalTexture** （quickslot 槽框）——两样都和方形凹槽语言冲突。压掉遮罩与槽框、图标抬到 OVERLAY 7 铺满按钮，质量描边 (IconBorder) 一并压掉（品质色由 Skin:ItemQualityBorder 自绘补回）。
-- 全程 pcall：不同模板的字段不齐（没有的就跳过）。
function Skin:FlattenSlotArt(btn)
    if not btn then return btn end
    if btn.icon then
        pcall(btn.icon.RemoveMaskTexture, btn.icon, btn.IconMask)
        pcall(btn.icon.SetVertexColor, btn.icon, 1, 1, 1, 1)
        pcall(btn.icon.SetTexCoord, btn.icon, 0, 1, 0, 1)
        pcall(btn.icon.SetDrawLayer, btn.icon, "OVERLAY", 7)
        pcall(btn.icon.ClearAllPoints, btn.icon)
        pcall(btn.icon.SetAllPoints, btn.icon, btn)
        pcall(btn.icon.Show, btn.icon)
    end
    if btn.IconMask then
        pcall(btn.IconMask.SetTexture, btn.IconMask, nil)
        pcall(btn.IconMask.SetSize, btn.IconMask, 0.001, 0.001)
        pcall(btn.IconMask.Hide, btn.IconMask)
    end
    if btn.NewItemTexture then
        pcall(btn.NewItemTexture.SetAlpha, btn.NewItemTexture, 0)
        pcall(btn.NewItemTexture.Hide, btn.NewItemTexture)
    end
    if btn.BattlepayItemTexture then
        pcall(btn.BattlepayItemTexture.SetAlpha, btn.BattlepayItemTexture, 0)
        pcall(btn.BattlepayItemTexture.Hide, btn.BattlepayItemTexture)
    end
    if btn.flash then
        pcall(btn.flash.SetAlpha, btn.flash, 0)
        pcall(btn.flash.Hide, btn.flash)
    end
    -- NormalTexture 一般是圆角 quickslot 槽框，压掉它、靠自绘方槽补回；**但它也可能是这颗按钮的内容本身**：
    -- 外观页部位导航钮没有 `.icon`，图标就挂在 NormalTexture 上（引擎设 `transmog-nav-slot-<部位>`）——一律压掉会让整排图标消失、只剩空格子（2026-11-16 玩家判例：铺平档走不到剥图档那层豁免）。
    if btn.NormalTexture and not IsContentIcon(btn.NormalTexture) then
        pcall(btn.NormalTexture.SetAlpha, btn.NormalTexture, 0)
    end
    if btn.IconBorder then
        pcall(btn.IconBorder.SetAlpha, btn.IconBorder, 0)
    end
    local ht = btn.GetHighlightTexture and btn:GetHighlightTexture()
    if ht then
        pcall(ht.ClearAllPoints, ht)
        pcall(ht.SetAllPoints, ht, btn)
    end
    return btn
end

--- Crop an icon to a square and give it a Monet border. **Atlas 门**：UI 图形图标（锤子 / 钱袋 / 箭头）是 atlas 贴图，内容只占图集页的一小块
---  —— 对它们做 0.08 裁切 = 把整页图集拉到按钮上、比例必崩（商人修理 / 出售 / 回购三钮判例）。物品图标是文件贴图（整幅 0..1），
--- 裁切才有意义；atlas 图标原样保留。
function Skin:Icon(icon, border)
    if not icon or Marked(icon, "icon") then return icon end

    local okAtlas, atlas = pcall(icon.GetAtlas, icon)
    if okAtlas and type(atlas) == "string" then return icon end
    -- **标记落在 atlas 门之后**：LoD 包的图标在登录那拍可能还挂着占位 atlas（或根本还没贴图），先落标记就等于把它永久排除 —— 之后补扫进来只读到 icon=Y，裁切再也不会做。
    -- 门没过就不标记，下一趟贴图落地了再来（与 IconWidgetsIn 的 iconFlat 同一条口径）。
    Mark(icon, "icon", true)
    self:CropIcon(icon, 0.08, 0.92, 0.08, 0.92)
    if border and icon.GetObjectType and icon:GetObjectType() == "Texture" then
        local bg = NewBackdropFrame(icon:GetParent(), 1)
        bg:SetPoint("TOPLEFT", icon, "TOPLEFT", -1, 1)
        bg:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", 1, -1)
        Widget:Theme(bg, { thickness = 1, bgAlpha = 0 })
        self:Track(bg)
    end
    return icon
end

--- Style a panel title bar: hide Blizzard's art and recolour the title text.
function Skin:TitleBar(frame, text, size)
    if not frame then return end
    local title = text or frame.TitleContainer and frame.TitleContainer.TitleText or frame.TitleText or frame.Title
    if title then
        -- 清单#2：默认改走 TextTier("title")（15px + edge），与 Dress 主路径一致；
        -- 调用点显式传的 size（窄窗塞回小字号）继续生效。
        self:TextTier(title, "title", size)
    end
end

--- A themed divider the caller anchors itself.  Uses monet_hairline (256×1 single opaque row); height = whatever the caller gives via SetHeight, or 1 default.
function Skin:Divider(parent)
    local line = parent:CreateTexture(nil, "ARTWORK")
    line:SetColorTexture(1, 1, 1, 1)
    local r, g, b = Color:GetNeutral()
    line:SetVertexColor(r, g, b, 0.3)
    self:Track(line)
    self:Record(function() self:ClearTintersFor(line) end)
    self:OnTheme(function()
        local nr, ng, nb = Color:GetNeutral()
        line:SetVertexColor(nr, ng, nb, 0.3)
    end, line)
    return line
end

-- ==================== 诊断：一个窗口的"底"有几层（`/mui skins layers <窗口名>`） ==================== 背景件有三种身份：region（父框自己的贴图，剥
-- 得到）/ 字段（子框名 = 父名 + 名单词，剥得到）/ 要点名（既不是 region 也不在字段名单，Strip 碰不到）。分不清就"剥了一层还剩一层纸"。
-- 上限 1500：600 件就截断的话"看得见 184"其实是个下限数，报告里用"到上限截断"标出来。
local MAX_PROBE_NODES, MAX_PROBE_DEPTH, MAX_PROBE_PRINT, MAX_PROBE_REGIONS = 1500, 6, 20, 24

local BACKDROP_SET = {}
for i = 1, #BACKDROP_PIECES do BACKDROP_SET[BACKDROP_PIECES[i]] = true end

local function probeLabel(obj)
    local ok, name = pcall(obj.GetName, obj)
    -- 游戏返回值 → CanRead 前置：GetName 在受限环境可能给机密串；先看可读再 `~= ""`。
    local secrets = ns.Secrets
    if ok and type(name) == "string" and secrets and secrets.CanRead
        and secrets.CanRead(name) and name ~= "" then return name end
    return "无名"
end

local function probeSize(obj)
    local okW, w = pcall(obj.GetWidth, obj)
    local okH, h = pcall(obj.GetHeight, obj)
    if okW and okH and w and h then
        return ("%dx%d"):format(math.round(w), math.round(h))
    end
    return "?"
end

-- 斜纹/织纹那层的 alpha 就是从这儿读的（AGENTS：GetAlpha 和顶点色 alpha 同一个存储）。
local function probeAlpha(obj)
    local ok, a = pcall(obj.GetAlpha, obj)
    if ok and type(a) == "number" then return ("α%.2f"):format(a), a end
    return "α?", nil
end

-- "这是谁画的"：这版客户端的窗口美术基本走 atlas（SetAtlas），GetTexture 只在少数几件上给得出路径、其余返回文件 id 或 nil —— 三样都印出来，否则一屏全是"无名"，等于没探。
local function probeArt(obj)
    local okA, atlas = pcall(obj.GetAtlas, obj)
    -- 游戏返回值 → CanRead 前置：GetAtlas 在受限环境可能给机密串；先看可读再 `~= ""`。
    local secrets = ns.Secrets
    if okA and type(atlas) == "string" and secrets and secrets.CanRead
        and secrets.CanRead(atlas) and atlas ~= "" then return atlas end
    local okT, tex = pcall(obj.GetTexture, obj)
    if okT then
        -- 游戏返回值 → CanRead 前置：GetTexture 在受限环境可能给机密串；gsub 之前先看可读。
        local secretsT = ns.Secrets
        if type(tex) == "string" and secretsT and secretsT.CanRead
            and secretsT.CanRead(tex) and tex ~= "" then return (tex:gsub("[^\\/]*[\\/]", "")) end
        if type(tex) == "number" then return "id:" .. tex end
    end
    return "-"
end

-- 状态分三档，第二档必须**随父继承**：一个 α0 的父框，底下二十件 α1.00 的贴图是看不见的，按件数算"暴雪原样"会得出 147 件这种没有意义的数（实机第一版就是这样报的）。
-- 我们自己的件（背板 / 织纹）都是匿名 CreateFrame，只能靠"挂在父框上的旁表指向谁"认出来。
local function probeState(obj, owner, fadedParent)
    if Marked(obj, "skinPlate") then return "我们的背板", false end
    if owner then
        if Marked(owner, "skinBg") == obj then return "我们的背板", false end
        if Marked(owner, "questWeave") == obj then return "我们的织纹", false end
        if Marked(owner, "controlBg") == obj then return "我们的控件底", false end
    end
    if Marked(obj, "skinBg") then
        -- 背板挂在谁身上，谁的 alpha 决定它显不显形（2026-11-02 MerchantFrame 判例：
        -- 容器被 Strip 整框 Fade 成 α0，「已挂我们的背板」的绿标签会把这件事遮住）。
        local _, hostA = probeAlpha(obj)
        if hostA and hostA <= 0.001 then return "已挂背板但容器α0", true end
        return "已挂我们的背板", false
    end
    if Marked(obj, "questWeave") then return "已挂我们的织纹", false end
    if Marked(obj, "art") then return "我们的美术件", false end
    -- 裁成方形的肖像：图集**仍然是那张肖像图**（我们只改 texcoord 与位置），所以不能落到下面"暴雪原样"那一档 —— 11-05 就因为这条口径，`layers` 把已经裁好、已在框内的 `SocialUIFramePortrait` 报成"暴雪原样"，差点又被当成没做。
    if Marked(obj, "portraitSquared") then return "我们的肖像(已裁方)", false end
    -- 格子品质边框：也是"我们的东西"，以前探针认不出（11-05 商人窗误判的源头）
    if Marked(obj, "qualityBorder") then return "我们的格子边框", false end
    if Marked(obj, "hidden") then return "已剥掉", true end
    local _, alpha = probeAlpha(obj)
    if alpha and alpha <= 0.001 then return fadedParent and "随父已剥" or "α0", true end
    if fadedParent then return "随父已剥", true end
    return "暴雪原样", false
end

-- 子框能不能被 Strip 顺着字段名剥到：把父名前缀去掉，剩下的正好在名单里才算。
local function probeTag(name, parentName)
    if type(name) == "string" and type(parentName) == "string"
        and #name > #parentName and name:sub(1, #parentName) == parentName then
        if BACKDROP_SET[name:sub(#parentName + 1)] then return "字段可剥" end
    end
    return "要点名"
end

--- 一个窗口的"底"有几层、每层谁能碰。`filter` 只影响打印，不影响账本。
--- 图集/贴图名归成"家族"：`UI-Frame-Metal-EdgeTop` → `ui-frame-metal`，路径取末段去扩展名，纯文件 ID 的图标单成一类。600 件的窗子逐行读不完，只能按家族数出"剩下的是哪一坨美术"。
local function artFamily(art)
    if type(art) ~= "string" or art == "" or art == "-" then return "无美术" end
    local s = string.lower(art)
    if s:find("^id:") or s:find("^atlas:%s*id:") then return "文件ID 图标" end
    s = s:match("([%w_%-%.:%,]+)$") or s
    s = s:match("([^/\\]+)$") or s
    s = s:gsub("%.%w+$", "")
    s = s:gsub("^[!_]+", "")
    local parts = {}
    for seg in s:gmatch("[^%-]+") do parts[#parts + 1] = seg end
    local fam = table.concat(parts, "-", 1, math.min(3, #parts))
    if fam == "" then return "无美术" end
    if #fam > 28 then fam = fam:sub(1, 28) end
    return fam
end

function Skin:ProbeLayers(path, filter)
    local root = self:Need(path)
    if not root then
        ns:Print(("「%s」不在美化对象账本里，或这版客户端没有它 —— /mui skins diagnose 读那本账。"):format(tostring(path)))
        return 0
    end

    local rows, nodes = {}, 0
    local counts = { plain = 0, faded = 0, ours = 0, hidden = 0 }

    -- "看得见"的口径：只看 alpha 和我们的标记会把宿主框根本没显示的件（如手柄专用的 `gamepad-uiframemetal-largeportrait-focus`）也算进"还看得见的暴雪美术"，QuestFrame 因此报出 300 件虚高数。
    -- ⇒ 同时要求宿主框 `IsVisible()`（含父链）为真 **且** 贴图自己 `IsShown()` 为真；读不出来一律算"看得见"。
    local function visOf(obj, method)
        if type(obj[method]) ~= "function" then return true end
        local ok, v = pcall(obj[method], obj)
        if not ok then return true end
        return v and true or false
    end

    -- 整扇窗关着时探结构还有意义，但"看得见"这一列全空是废话 ⇒ 单独提醒，不让它冒充观感结论。
    local rootVisible = visOf(root, "IsVisible")

    local function placeOfFrame(obj)
        local okS, strata = pcall(obj.GetFrameStrata, obj)
        local okL, level = pcall(obj.GetFrameLevel, obj)
        return ("%s/lv%s"):format(okS and tostring(strata) or "?", okL and tostring(level) or "?")
    end

    -- 贴图没有 frame level，只有 layer/sublayer；`GetDrawInfo` 在这版客户端不存在（快照里查不到），用它会整列打成 "?"。
    local function placeOfTex(obj)
        local ok, layer, sub = pcall(obj.GetDrawLayer, obj)
        if ok and layer then return ("%s/%s"):format(tostring(layer), tostring(sub or 0)) end
        return "?"
    end

    local function push(indent, tag, obj, place, owner, fadedParent, hostHidden, regionSelf)
        local label = probeLabel(obj)
        local art = probeArt(obj)
        local alphaText = probeAlpha(obj)
        local state, invisible = probeState(obj, owner, fadedParent)
        if state == "暴雪原样" and (hostHidden or regionSelf == false) then
            state = hostHidden and "看不见（宿主未显示）" or "看不见（自己隐藏）"
        end
        if state == "暴雪原样" then counts.plain = counts.plain + 1
        elseif state == "看不见（宿主未显示）" or state == "看不见（自己隐藏）" then counts.hidden = counts.hidden + 1
        elseif state == "已剥掉" or state == "随父已剥" or state == "α0" then counts.faded = counts.faded + 1
        else counts.ours = counts.ours + 1 end
        rows[#rows + 1] = {
            text = ("%s%s %s %s %s %s %s %s"):format(
                string.rep("  ", indent), tag, label, place, art,
                probeSize(obj), alphaText, state),
            key = string.lower(label .. " " .. art .. " " .. state),
            -- 两张汇总表用的字段（600 件的窗子逐行读不完，只能按家族/按宿主数）：
            state = state,
            family = artFamily(art),
            host = (owner and probeLabel(owner)) or label,
        }
        return invisible
    end

    local function walkRegions(frame, depth, fadedParent, hostHidden)
        if type(frame.GetRegions) ~= "function" then return end
        local ok, regions = pcall(function() return { frame:GetRegions() } end)
        if not ok or type(regions) ~= "table" then return end
        local shown = 0
        for i = 1, #regions do
            local region = regions[i]
            if IsTexture(region) then
                if nodes >= MAX_PROBE_NODES then return end
                if shown < MAX_PROBE_REGIONS then
                    nodes = nodes + 1
                    shown = shown + 1
                    -- region 是父框本人的贴图，Strip 的 regions 这一层直接够得到
                    push(depth + 1, "region", region, placeOfTex(region), frame, fadedParent,
                        hostHidden, visOf(region, "IsShown"))
                end
            end
        end
        if #regions > MAX_PROBE_REGIONS then
            rows[#rows + 1] = {
                text = ("%s（region 还有 %d 个没列）"):format(string.rep("  ", depth + 2), #regions - MAX_PROBE_REGIONS),
                key = "",
            }
        end
    end

    local function walk(frame, parentName, depth, fadedParent, hostHidden)
        if nodes >= MAX_PROBE_NODES or depth > MAX_PROBE_DEPTH then return end
        nodes = nodes + 1
        if not Widget:Readable(frame) then
            rows[#rows + 1] = {
                text = ("%s读不出（forbidden） %s"):format(string.rep("  ", depth), probeLabel(frame)),
                key = "forbidden",
            }
            return
        end
        -- 只按"自己"判，父链交给 IsVisible（它本身就含父链），避免两层口径互相抵消
        local hiddenHere = hostHidden or (rootVisible and not visOf(frame, "IsShown"))
        local invisible = push(depth, depth == 0 and "根框" or probeTag(probeLabel(frame), parentName),
            frame, placeOfFrame(frame), nil, fadedParent, hiddenHere, nil)
        walkRegions(frame, depth, invisible or fadedParent, hiddenHere)
        local ok, kids = ns.Widget:ChildrenOf(frame)
        if ok and type(kids) == "table" then
            local myName = probeLabel(frame)
            for i = 1, #kids do
                if nodes >= MAX_PROBE_NODES then return end
                walk(kids[i], myName, depth + 1, invisible or fadedParent, hiddenHere)
            end
        end
    end

    walk(root, nil, 0, false, not rootVisible)

    -- 全量进 SavedVariables：聊天框只留最后十几行，几十行一定被顶掉（读法同 compatReport，落盘比 /reload 晚 1–2 分钟）。
    local needle = (type(filter) == "string" and filter ~= "") and string.lower(filter) or nil
    local texts = {}
    for i = 1, #rows do texts[i] = rows[i].text end
    local okDb, db = pcall(function() return ns.DB and ns:DB() end)
    if okDb and type(db) == "table" then
        db.layerReport = {
            when = (_G.date and _G.date("%Y-%m-%d %H:%M:%S")) or nil,
            root = tostring(path), filter = needle, total = #rows,
            rootVisible = rootVisible,
            plain = counts.plain, faded = counts.faded, hidden = counts.hidden, ours = counts.ours,
            rows = texts,
        }
    end

    local printed, matched = 0, 0
    for i = 1, #rows do
        if not needle or string.contains(rows[i].key, needle) then
            matched = matched + 1
            if printed < MAX_PROBE_PRINT then
                printed = printed + 1
                ns:Print(rows[i].text)
            end
        end
    end
    if matched > printed then
        ns:Print(("  （还有 %d 行没打，全量在 MonetUIDB.layerReport）"):format(matched - printed))
    end

    -- 两张汇总表：只数**还看得见的暴雪美术**，回答"下一步该剥哪一坨 / 该给哪个容器补美化"。
    -- 没这两张表时，587 件的窗子只能看到前 20 行，等于没有结论（11-05 实测 SocialUIFrame 就是这样）。
    local fams, hosts = {}, {}
    for i = 1, #rows do
        local r = rows[i]
        if r.state == "暴雪原样" and (not needle or string.contains(r.key, needle)) then
            fams[r.family] = (fams[r.family] or 0) + 1
            hosts[r.host] = (hosts[r.host] or 0) + 1
        end
    end
    local function topOf(t, n)
        local list = {}
        for k, v in pairs(t) do list[#list + 1] = { k, v } end
        table.sort(list, function(a, b)
            if a[2] ~= b[2] then return a[2] > b[2] end
            return a[1] < b[1]
        end)
        local out = {}
        for i = 1, math.min(n, #list) do out[i] = ("%s ×%d"):format(list[i][1], list[i][2]) end
        return out, #list
    end
    local famTop, famN = topOf(fams, 8)
    local hostTop, hostN = topOf(hosts, 6)
    if counts.plain > 0 then
        ns:Print(("  还看得见的美术家族（%d 类，前 8）：%s"):format(famN, table.concat(famTop, "、")))
        ns:Print(("  这些美术挂在谁身上（%d 个宿主，前 6）：%s"):format(hostN, table.concat(hostTop, "、")))
        ns:Print("  读法：家族 = 该补哪一类剥离；宿主 = 该给哪个容器开深扫。"
            .. "宿主名后带 ×N 越大越优先，×1 的零头不用管。")
    end

    if okDb and type(db) == "table" then
        db.layerReport.families, db.layerReport.hosts = famTop, hostTop
    end
    ns:Print(("|cffffd100%s 的底层|r：%d 件 —— 还看得见的暴雪美术 %d / 已剥或看不见 %d / 没显示 %d / 我们自己的 %d%s%s"):format(
        tostring(path), #rows, counts.plain, counts.faded, counts.hidden, counts.ours,
        needle and ("；其中含 %q 的 %d 件"):format(needle, matched) or "",
        nodes >= MAX_PROBE_NODES and "，到上限截断" or ""))
    if not rootVisible then
        ns:Print("|cffff6b6b这扇窗此刻没显示|r ⇒ 结构能读，但\"看得见的美术\"那一列全是 0 —— "
            .. "**先打开这扇窗再跑一次**，否则数出来的是结构，不是玩家看到的画面。")
    end
    return #rows
end

-- ------------------------------------------------------------------ 动态字符徽章 LFG 的"大眼睛"用字符动态变化代替（不引参考件贴图，零新增材质）。两处（复古组队窗肖像位 / 小地图右下角排队状态）共用同一块 1px 方板、同一档案与**同一个驱动** ⇒ 任意时刻两帧一致；
-- 改花样只动 GLYPH_FRAMES 这一张表。
local GLYPH_FRAMES   = { ".", "..", "..." }
local GLYPH_INTERVAL = 0.45
local glyphBadges    = setmetatable({}, { __mode = "k" })  -- 弱键：宿主回收后自动摘掉
local glyphIndex     = 1
local glyphDriver    = false

-- PollWatch 的回调只投一个参数（Scheduler 契约，见 tools/scheduler-callback-probe.js），这里不用它，函数体保持无参。驱动挂在 UIParent 上：徽章自己会长期隐藏（没排队时），挂在它们身上动画就停了。
local function GlyphTick()
    glyphIndex = glyphIndex % #GLYPH_FRAMES + 1
    local text = GLYPH_FRAMES[glyphIndex]
    for host, badge in pairs(glyphBadges) do
        if badge and badge.fs then
            -- 宿主隐藏时多写一次 SetText 也无害（每 0.45 秒、至多两处）。
            local ok = pcall(badge.fs.SetText, badge.fs, text)
            if not ok then glyphBadges[host] = nil end
        end
    end
end

local function EnsureGlyphDriver()
    if glyphDriver then return end
    glyphDriver = true
    Widget:PollWatch(UIParent, GlyphTick, GLYPH_INTERVAL)
end

--- 在 parent 上挂一块「动态字符徽章」。
--- opts = { w, h, size, colorKey, name, bgAlpha, borderAlpha, thickness }
--- @return frame（自建 BackdropTemplate 框；标 art / ownPlate，公共美术遍历整棵跳过）
function Skin:GlyphBadge(parent, opts)
    if not parent or type(parent.CreateTexture) ~= "function" then return nil end
    opts = opts or {}
    local ok, frame = pcall(CreateFrame, "Frame", opts.name or nil, parent, "BackdropTemplate")
    if not ok or not frame then return nil end
    pcall(frame.SetSize, frame, opts.w or 20, opts.h or 15)
    -- 关鼠标：绝不吃掉底下暴雪按钮的点击。
    pcall(frame.EnableMouse, frame, false)
    Widget:Theme(frame, {
        thickness   = opts.thickness or 1,
        bgAlpha     = opts.bgAlpha or 0.35,
        borderAlpha = opts.borderAlpha or 0.75,
    })
    local fs = Widget:Font(frame, opts.size or 12, "pixel", opts.colorKey or "bright", "CENTER")
    if fs then
        pcall(fs.SetPoint, fs, "CENTER", frame, "CENTER", 0, 0)
        pcall(fs.SetText, fs, GLYPH_FRAMES[glyphIndex])
        Mark(fs, "art", true)
    end
    Mark(frame, "art", true)
    Mark(frame, "ownPlate", true)
    Mark(frame, "glyph", fs)
    glyphBadges[frame] = { fs = fs }
    -- 皮肤层 Apply 开着 recording：面板关掉（Skin:Rollback）时也要把自建板藏起来，否则暴雪肖像恢复了、字符板还盖在上面 —— 违反「关掉完整还原」。
    self:Record(function()
        glyphBadges[frame] = nil
        pcall(frame.Hide, frame)
    end)
    EnsureGlyphDriver()
    return frame
end

--- 还原路径：只藏并从驱动里摘掉，不销毁（下次 Apply 直接复用同一块板）。
function Skin:GlyphBadgeOff(frame)
    if not frame then return end
    glyphBadges[frame] = nil
    pcall(frame.Hide, frame)
end

function Skin:GlyphBadgeOn(frame)
    if not frame then return end
    glyphBadges[frame] = { fs = Marked(frame, "glyph") }
    pcall(frame.Show, frame)
end

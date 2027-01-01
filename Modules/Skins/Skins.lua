-- Modules/Skins/Skins.lua
-- Blizzard panel beautification (界面美化) engine: panel files (Modules/Skins/*.lua) register windows through Skins:Panel(key, { apply = fn, ... }); the engine applies them at login / ADDON_LOADED / loading screen, records every mutation for rollback, and exposes the list to the config panel.
-- Skins only fade Blizzard art and add our own child frames: no SetScript / SetParent / SetShown / Hide on a Blizzard frame; hover feedback is polled (Widget:HoverWatch) -- never HookScript.

local ADDON_NAME, ns = ...

local Skin     = ns.Skin
local Media    = ns.Media
local EventBus = ns.EventBus
local Widget   = ns.Widget
local Secrets  = ns.Secrets


-- 旁表标记：**绝不往暴雪的框体 / 贴图 / 字体串上写字段**。
-- 本客户端把“插件写过字段的对象”判成脏的（实机：issecurevariable 在 NamePlate1UnitFrame 上唯一为 false 的键就是我们的
-- 标记，随后暴雪自己的 OnUpdate 就报 secret value / anchor family），所以标记一律走
-- Core.lua 的 ns:Mark / ns:Marked（以对象为弱键的旁表）。
local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end
-- 模块私有的幂等守卫键走 per-module 弱旁表（ns:NewFrameData，Ellesmere 同款）：
-- `deepSweep`/`extrasSweep`/`showHook` 只在本文件读写，迁到这里就不再占全局键名空间。
-- 跨文件共享的键（art/hidden/skinBg…）仍走上面的 Mark/Marked。
local FFD, GetFFD = ns:NewFrameData()

local M = { name = "Skins" }

-- 补扫热路径（每秒一趟、每趟过几十上百个格子）里 pcall 不带内联闭包：
-- `pcall(function() return o[k] end)` 每个键现造一张闭包，一秒就是几百张垃圾。
-- 提成稳定函数后 `pcall(FieldOf, o, k)` 语义完全不变（保护 + 同样的返回值）。
local function FieldOf(o, k) return o[k] end

--- 子件类型只问一次就缓存：`GetObjectType` 与 `IsObjectType` 都是**不可变**属性
--- （池化复用换的是内容，不是控件类型），而补扫每秒要对同一批子件各问两遍。
--- 读不出来（forbidden）不落缓存 —— 下次再试，别把"暂时读不到"记成永久的 nil。
local function SubKind(child)
    local fd = GetFFD(child)
    local kind = fd.subKind
    if kind == nil then
        local ok, got = pcall(child.GetObjectType, child)
        if not ok then return nil, nil, false end
        kind = got
        fd.subKind = kind
        local isBtn = false
        if type(child.IsObjectType) == "function" then
            local okB, v = pcall(child.IsObjectType, child, "Button")
            isBtn = (okB and v) or false
        else
            isBtn = (kind == "Button")
        end
        fd.subIsButton = isBtn
        return kind, isBtn, true
    end
    return kind, fd.subIsButton or false, true
end
ns.Skins = M

M.registry = {}   -- ordered list of panel entries
M.byKey    = {}   -- key -> entry
M.active   = false

--- 展平 `frames` 名单：字符串照收，表递归展开。
--- 名单允许直接引用皮肤文件里那份**代码在用的**常量表，不再手抄第二遍 —— 抄的那份会漂
--- （本轮就抓到 EditModeManager / EditModeManagerFrameAcceptChanges / MacroEditBox 三处
--- 名单与代码不一致）。Lua 5.1 的 `unpack` 只有摆在表构造器**最末位**才展开全部返回值，
--- 中间位置会被截成一个，所以这里不用 unpack，用嵌套表。
local function FlattenFrames(spec, out)
    out = out or {}
    if type(spec) ~= "table" then return out end
    for i = 1, #spec do
        local item = spec[i]
        if type(item) == "string" then
            out[#out + 1] = item
        else
            FlattenFrames(item, out)
        end
    end
    return out
end

--- Register one window / group of windows for beautification.
-- @param opts { label, group, apply = function(entry) (idempotent), default = false to ship off, addons = { ... }, frames = { ... 字符串或常量表 } }
function M:Panel(key, opts)
    assert(type(key) == "string", "Skins:Panel needs a string key")
    opts = opts or {}

    local entry = {
        key     = key,
        label   = opts.label or key,
        group   = opts.group or "其它",
        apply   = opts.apply,
        default = opts.default ~= false,
        -- Blizzard load-on-demand addons this pack waits for, e.g. { Blizzard_Collections = true }; the pack is applied once one is loaded, and re-applied the moment one arrives.
        addons  = opts.addons,
        -- 这个皮肤包**打算**碰的暴雪对象（点路径）。诊断优先读实际查找的账本，这一份只在
        -- 面板从没跑过时兜底核对；同时它是离线闸门 tools/check-frame-list.js 的输入。
        frames  = FlattenFrames(opts.frames),
    }

    if not self.byKey[key] then
        self.registry[#self.registry + 1] = entry
    else
        -- replace the placeholder in place
        for i = 1, #self.registry do
            if self.registry[i].key == key then
                self.registry[i] = entry
                break
            end
        end
    end

    self.byKey[key] = entry
    return entry
end

function M:Settings()
    local db = ns:DB()
    if type(db.skins) ~= "table" then db.skins = {} end
    return db.skins
end

function M:IsEnabled(key)
    local entry = self.byKey[key]
    local panels = self:Settings().panels
    local value = panels and panels[key]
    if value == nil then
        value = entry and entry.default
    end
    return value ~= false
end

--- Has a pack's load-on-demand addon (if declared) actually loaded?  A missing addon keeps the pack idle; the lookup is pcall'd, so it can never raise.
local function AddonLoaded(name)
    local api = _G.C_AddOns
    if not (api and api.IsAddOnLoaded) then return false end
    local ok, loaded = pcall(api.IsAddOnLoaded, name)
    return ok and loaded and true or false
end

--- Can this pack be applied right now?  Packs that declared `addons` wait for one of them; everything else is always applicable.
function M:IsApplicable(entry)
    local addons = entry and entry.addons
    if not addons then return true end
    for name in pairs(addons) do
        if AddonLoaded(name) then return true end
    end
    return false
end

--- Toggle a single panel.  Enabling applies live; disabling needs a /reload to put Blizzard's art fully back, which the message says.
function M:SetPanelEnabled(key, value)
    local skins = self:Settings()
    skins.panels = skins.panels or {}
    skins.panels[key] = value and true or false

    if value then
        if self.active then
            self:Apply(self.byKey[key])
        end
    else
        ns:Print("界面美化「" .. tostring(key) .. "」已关闭，执行 /reload 后恢复原生外观。")
    end
end

function M:IsActive()
    return self.active and true or false
end

function M:Apply(entry, fromShow)
    if not entry or type(entry.apply) ~= "function" then return end
    if not self:IsApplicable(entry) then return end
    if not self:IsEnabled(entry.key) then return end

    -- 按需建档：声明了 frames 的档在一个都不存在时先不跑；ADDON_LOADED 与 ShowWatch 会在它
    -- 真正出现时再跑。
    if type(entry.frames) == "table" and #entry.frames > 0 then
        local objects = {}
        pcall(Skin.With, entry.key, function()
            for i = 1, #entry.frames do
                local obj = Skin:Need(entry.frames[i])
                if obj then objects[#objects + 1] = obj end
            end
        end)
        if #objects == 0 then return end
        -- `fromShow` = 这趟是被 HookShow 叫来的，我们**就是**因为"它显示了"才跑到这里的，
        -- 不该再拿轮询式的 IsShown 复核一遍：那一读可能比暴雪的 Show 晚一拍（框又关了），
        -- 也可能读的是整档里另一扇还藏着的窗 —— 用它当门会让这一档永久裸。
        -- 2026-12-04 实机判例：拾取窗登录时藏着 ⇒ 挂 ShowWatch；第一次开窗触发的那趟
        -- 又被 IsShown 挡回去，`__appliedOnce` 已经置位，之后手动 Dress 立刻正常但自动路径再也不来。
        if not fromShow then
            -- 框在、但整档都还藏着：挂一次稳定回调，等它第一次显示再跑，别在登录期白扫。
            local anyVisible = false
            for i = 1, #objects do
                local ok, shown = pcall(objects[i].IsShown, objects[i])
                if ok and ns.Secrets and ns.Secrets.Bool(shown, false) then anyVisible = true break end
            end
            if not anyVisible then
                if not entry.__showApply then
                    entry.__showApply = function() -- TAINT-OK: entry 是 M:Panel 自建注册表记录（纯 Lua table，非暴雪对象），裸字段写无按键污染；与 :219 __appliedOnce 同款口径
                        if entry.__appliedOnce then return end
                        -- 不在这里置位：`__appliedOnce` 的含义是"这档真的美化过了"，由下面
                        -- apply 跑成功之后写。以前先置位再 Apply，中途任何一次提前返回都会让
                        -- 这档永久裸，而且再没有任何重试入口。
                        M:Apply(entry, true)
                    end
                end
                for i = 1, #objects do
                    -- forbidden 对象（被接管的受保护框）读 IsVisible 会抛，挂进 ShowWatch 等于永久空转。
                    if type(ns.Widget.Readable) ~= "function" or ns.Widget:Readable(objects[i]) then
                        M:HookShow(objects[i], entry.__showApply)
                    end
                end
                return
            end
        end
    end

    local ok, err = pcall(Skin.With, entry.key, entry.apply, entry)
    if ok then
        entry.__appliedOnce = true -- TAINT-OK: entry 是自建注册表记录（纯 Lua table），非暴雪对象
    else
        -- 每档只报一次：坏档会被每次 ApplyAll / ADDON_LOADED / 世界事件反复重跑，
        -- 不设守卫会把一个坏名字刷成几十行。
        if not entry.__applyFailed then
            entry.__applyFailed = true -- TAINT-OK: entry 是自建注册表记录（纯 Lua table），非暴雪对象
            ns:Print("界面美化「" .. tostring(entry.key) .. "」应用失败: " .. tostring(err))
        end
    end
end

--- 全量换肤一次性跑完 47 档要 350–500ms，且多数 LoD 窗还没出生。有 Async 时按帧预算切片
--- （每帧最多 12ms，空闲摘驱动）；没有任务器退回同步循环。防重入：重复触发先 Cancel 再起新片。
local applyAllJob

function M:ApplyAll()
    local Async = ns.Async
    local function runOne(entry)
        M:Apply(entry)
    end
    if not (Async and type(Async.Each) == "function") then
        for i = 1, #self.registry do
            runOne(self.registry[i])
        end
        return
    end
    if applyAllJob then
        pcall(applyAllJob.Cancel)
        applyAllJob = nil
    end
    local job
    job = Async:Each(self.registry, function(entry)
        runOne(entry)
    end, function()
        if applyAllJob == job then applyAllJob = nil end
    end, "Skins:ApplyAll")
    applyAllJob = job
end

--- Collapse a burst of calls into a single pass on the next frame (C_Timer.After(0)); wrap repaint hooks in this so a burst costs one repaint, not dozens.
function M:Debounce(fn)
    local pending = false
    return function()
        if pending then return end
        pending = true
        C_Timer.After(0, function()
            pending = false
            if M.active then pcall(fn) end
        end)
    end
end

--- 物品图标的"显示期补扫"（稳定引用，ShowWatch 与 PollWatch 共用同一个函数）。
--- **LoD 图标裁切失效的主因就是缺这一条**：`M:Dress` 的 Apply 只在登录那拍扫一次图标，
--- 而 LoD 包的格子那时还没出生 / 还没排版；只有 `deep + lazy` 的窗口有 `SweepDeep` 轮询兜着，
--- 其余窗口此后再没人进来看一眼。这里按"可见期每 3 秒一趟"补，窗口藏着时驱动自己停。
--- 行**内容**换了不再靠它（`M:HookRowButton` 当场补），它只管"新格子穿上皮肤"。
local function IconPass(frame)
    if not M.active or not frame then return end
    local fd = GetFFD(frame)
    if not fd.iconPass then return end
    pcall(M.IconWidgetsIn, M, frame, nil, fd.iconInfo)
end

--- 窗口**每次显示**补的一趟（LoD 包的救场，稳定引用：`Widget:ShowWatch` 按函数身份去重）。
--- 补四样"显示时才出生 / 会被暴雪重设"的东西：
---   ① 滚动条（`SkinScrollsIn`：ScrollFrame / ScrollBox 细把手 / 上下箭头）；
---   ② 肖像（`Skin:HidePortraits`：三种放法一并压掉）；
---   ③ 方向钮（`Skin:WatchMaximizeMinimize`：sweep 一遍 + 自己登记 ShowWatch）；
---   ④ 物品图标（`IconPass`，与 Dress 登记的可见期轮询同一个函数）。
--- 关闭按钮不在这里：它自己的 `FadeChildBoxArt` 已经按显示时机补过。
local function WindowShowPass(frame)
    if not M.active or not frame then return end
    pcall(M.SkinScrollsIn, M, frame)
    pcall(Skin.HidePortraits, Skin, frame)
    pcall(Skin.WatchMaximizeMinimize, Skin, frame)
    -- 画面类子树（模型 / 场景）在 LoD 窗口里是"第一次显示才出生"的：这里再认一次，
    -- 认到就把整棵摘掉（类型判定有缓存，重复进来只是一次查表）。
    pcall(M.ExemptContent, M, frame)
    IconPass(frame)
end

--- chrome 褪色：每棵窗子树里那套通用的金属框 / 内框 / 分隔线（共享名单见 `Skin.CHROME_ATLAS`）。
--- 稳定引用（PollWatch 按函数身份去重，闭包每次新建 = 每一拍都多挂一条轮询）。
local function ChromePass(frame)
    if not M.active then return end
    pcall(Skin.FadeChrome, Skin, frame)
end

--- 给一扇窗登记 chrome 褪色（2 秒一趟，只在窗口可见时跑）。
function M:SweepChrome(frame)
    if not frame then return end
    local fd = GetFFD(frame)
    if fd.chromeSweep then return end
    fd.chromeSweep = true
    ChromePass(frame)
    if Widget and Widget.PollWatch and Widget:Readable(frame) then
        Widget:PollWatch(frame, ChromePass, 2)
    end
end

--- 窗口大板织纹默认档：2027-01-01 简洁化精修（参考 Aurora 的安静平面 + Andromeda 的克制质感）——
--- 织纹从「能读出的布面」退成「若有若无的微纹理」：0.05（原 0.12，实测斜纹压在有色彩底上显脏）。
--- 复用 monet_stripe_weave + Skin:Panel 自己的背板，主题切换随 themed 表重涂；`panel = { weave = false }` 关闭。
local WINDOW_WEAVE_ALPHA = 0.05

--- The common window treatment: fade the frame's *own* chrome (not its children, so icons stay intact), hang a Monet backplate under it, restyle title and close button.
-- @param opts { layer, inset, panel = Widget:Theme opts, titleSize, noTitle = true, noClose = true, inset = true|{opts} }
function M:SkinWindow(frame, opts)
    if not frame then return nil end
    opts = opts or {}

    Skin:Strip(frame, opts.strip)
    -- 织纹默认档只注入**窗口大板**这一入口，小控件 / 按钮底绝不受影响。
    -- 浅拷贝：多扇窗共用同一张 panel 参数表时，不能把 weave 写回那张共享表。
    local panelOpts = opts.panel
    if panelOpts ~= false then
        if panelOpts == nil then
            panelOpts = { weave = WINDOW_WEAVE_ALPHA }
        elseif panelOpts.weave == nil then
            local copy = {}
            for k, v in pairs(panelOpts) do copy[k] = v end
            copy.weave = WINDOW_WEAVE_ALPHA
            panelOpts = copy
        end
    end
    Skin:Panel(frame, panelOpts)

    -- 正文凹槽那一档（insetFrame.bg）：窗口有 `.Inset` 就补 lost 底 + 我们的凹槽边框，没有就什么都不做
    -- （Skin:InsetWell 自带这层判断）。`inset = true` 用默认档；要调底色/边框传 `inset = { bgSurface=..., ... }`。
    if opts.inset then
        Skin:InsetWell(frame, type(opts.inset) == "table" and opts.inset or nil)
    end

    -- 多内容窗口的次级内容区（列表 / 详情 / 侧栏 / 底栏）：同一套凹槽语言
    -- （Skin:Well）。键是**名字后缀**：`wells = { MountDisplay = true, MoneyBg = { borderAlpha = 0 } }`
    -- 解析 frame[suffix] 或同名全局 <窗口名>..suffix；懒建区（第一次显示才生成）由 Well 内部的
    -- ShowWatch 延迟补。区不存在整体 no-op，任何窗口都能安全地写。
    if opts.wells then
        for suffix, wopts in pairs(opts.wells) do
            Skin:Well(frame, suffix, type(wopts) == "table" and wopts or nil)
        end
    end

    -- 肖像一律剥掉（三种取法见 Skin:HidePortraits）；`portrait = false` 可单独豁免。
    if opts.portrait ~= false then Skin:HidePortraits(frame) end

    -- 标题字串和关闭按钮的位置各家不同：新框架挂在 TitleContainer 里，老框架直接挂在框上，
    -- 还有一批（WorldMapFrame 这类）两者都在 BorderFrame 那一层。
    local border = frame.BorderFrame

    if not opts.noTitle then
        local title = (frame.TitleContainer and frame.TitleContainer.TitleText)
            or frame.TitleText or frame.Title
            or (border and (border.TitleText or border.Title))
        if title then
            -- 标题走层级入口（15px + edge）：12px 和正文同档时窗口没有视觉落点；窄窗用 titleSize 塞回 12。
            Skin:TextTier(title, "title", opts.titleSize)
            -- 标题下发丝线默认关、逐窗口 opt-in（rule = true）：线位要等窗口第一次显示才算得出，
            -- 没实机确认过的窗口先别开（见 docs/DESIGN-LANGUAGE.md §5.2）。
            if opts.rule then
                ns.Widget:HeaderRule(frame, title, {
                    pad = opts.rulePad or 8,
                    gap = opts.ruleGap or 3,
                    -- ruleTop 必须往下传：它是"标题矩形比字形小"那类窗口的唯一正确锚法（漏了线会穿字）。
                    ruleTop = opts.ruleTop,
                    rulePad = opts.rulePad,
                })
            end
        end
    end

    if not opts.noClose then
        local close = frame.CloseButton or (border and border.CloseButton)
        if not close and type(frame.GetName) == "function" then
            local name = frame:GetName()
            if name then close = _G[name .. "CloseButton"] end
        end
        -- 名字三路全空时按 RedButton-Exit atlas 签名认一次（12.x 一批窗口的关闭按钮是匿名
        -- Button，LootFrame 实测如此；见 Skin:FindAnonClose）。
        if not close then close = Skin:FindAnonClose(frame) end
        if close then Skin:CloseButton(close) end
    end

    -- 右上角的"最大化 / 最小化"斜箭头。宿主位置不统一：`CommunitiesFrame` 挂在窗口本身，
    -- `WorldMapFrame` 挂在 BorderFrame 上，法术书两颗直接挂窗口下、没有容器字段 ⇒ 容器字段走一遍后
    -- 再浅扫一次（认 atlas 签名），并登记"每次显示再扫"。
    local maxFrame = frame.MaximizeMinimizeFrame or (border and border.MaximizeMinimizeFrame)
    if maxFrame then Skin:MaximizeMinimizeFrame(maxFrame) end
    Skin:WatchMaximizeMinimize(frame)

    -- LoD 包的 close / maxmin / scroll / 肖像往往是窗口第一次显示时才建出来的；登录时 Dress
    -- 跑到的是空壳。close 由 Skin:CloseButton 的 ShowWatch 自补，这里补另外三样。
    if not Marked(frame, "winShowPass") then
        Mark(frame, "winShowPass", true)
        if Widget and Widget.ShowWatch then Widget:ShowWatch(frame, WindowShowPass) end
    end

    -- 通用 chrome（金属框 / 内框 / 分隔线 …）：**每个窗的子帧上都带同一整套**，
    -- 逐窗写的名单只覆盖了一部分 ⇒ 每个窗都留着一圈暴雪金框（11-14 全量普查的结论）。
    -- 共享名单在 `Skin.CHROME_ATLAS`；2 秒一趟、只在窗口可见时跑。
    M:SweepChrome(frame)

    return frame
end

--- 点名控件的换肤器（`Dress(spec, { as = "tab" })` 用它分派）。
--- 点名控件的换肤器（`M:Dress(spec, { as = "tab" })` 用它分派）。
--- 只有 editbox / slider 需要认类型：名单里的名字在本客户端可能是别的控件
--- （拍卖行的 BrowseMinLevel 就既见过 EditBox 也见过 Slider），认错就跳过，不硬套。
local function IsAnyType(obj, ...)
    if type(obj.GetObjectType) ~= "function" then return false end
    local ok, got = pcall(obj.GetObjectType, obj)
    if not ok then return false end
    for i = 1, select("#", ...) do
        if got == select(i, ...) then return true end
    end
    return false
end

--- 对象叫什么（诊断用）：命名框给 GetName，匿名件给类型。绝不抛 —— 它就在报错路径上。
local function ObjectName(obj)
    if obj == nil then return "?" end
    if type(obj.GetName) == "function" then
        local ok, name = pcall(obj.GetName, obj)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    if type(obj.GetObjectType) == "function" then
        local ok, kind = pcall(obj.GetObjectType, obj)
        if ok and kind then return "<" .. tostring(kind) .. ">" end
    end
    return tostring(obj)
end

local DRESSERS = {
    tab      = function(obj, opts) Skin:Tab(obj, opts and opts.control) end,
    button   = function(obj, opts) M:Buttons({ obj }, opts and opts.control) end,
    scroll   = function(obj) Skin:ScrollFrame(obj) end,
    slider   = function(obj) if IsAnyType(obj, "Slider") then Skin:Slider(obj) end end,
    dropdown = function(obj, opts) Skin:Dropdown(obj, opts and opts.control) end,
    editbox  = function(obj, opts) if IsAnyType(obj, "EditBox", "SearchBox") then Skin:EditBox(obj, opts and opts.control) end end,
    fade     = function(obj) Skin:Fade(obj) end,
}

--- 深扫一个框的直接子控件，并在它**可见期间**继续补扫。
--- 为什么不是"显示时补扫一次"：标签页 / 列表的行是在帧**已经显示着**的时候懒建出来的
--- （切标签、翻页、滚进视野），OnShow 那一刻它们还不存在。轮询按可见性计时，隐藏的框不跑。
--- 登记以帧去重：`M:Apply` 会被 QUEST_LOG_UPDATE / ADDON_LOADED / PLAYER_ENTERING_WORLD 反复触发，
--- 不去重就是每触发一次多塞一条轮询回调。
--- forbidden 对象的身份描述：类型 + 父链两级，**全部 pcall**（对这种对象连 `GetName`
--- 都可能抛）。要区分"被引擎接管的安全框"（`Widget:Readable` 把没有 IsVisible 也算进去）
--- 与"递进来的是非框体对象" —— 两者处置不同，只印"无名框"分不出来。
local function UnreadableDesc(frame)
    local kind = select(2, pcall(function() return frame:GetObjectType() end)) or "?"
    if type(frame.IsVisible) ~= "function" then kind = kind .. "(无 IsVisible 方法)" end
    local parents = {}
    local node = frame
    for _ = 1, 2 do
        local ok, parent = pcall(function() return node:GetParent() end)
        if not ok or not parent then break end
        local okName, name = pcall(function() return parent:GetName() end)
        parents[#parents + 1] = (okName and type(name) == "string" and name ~= "") and name or "?"
        node = parent
    end
    return ("%s · 父链 %s"):format(kind, #parents > 0 and table.concat(parents, " ← ") or "读不出")
end

--- 单个物品格按钮的铺平 / 裁切 / 品质边。图标扫与大扫（`SweepNode`）共用的**唯一**实现：
--- 以前这段内联在 `IconWidgetsIn` 的循环里，合并遍历要么复制一份（两份会漂），要么就只能继续分开走两遍。
local SkinIconButton

--- ---------------------------------------------------------------------------
--- 单趟合并深扫（算法层）
--- 旧版一条 deep pass = 四棵独立递归：按钮（`SkinButtonsIn`，1 层 / 可到 deepRows）、滚动条
--- （`SkinScrollsIn`，3 层）、滑块（`SkinSlidersIn`，1 层）、图标（`IconWidgetsIn`，4 层）。
--- 同一棵子树被走四遍，每个节点各取一次 `GetChildren` —— 每次都是一次 pcall + 一张新表
--- （对象多的窗口一秒几百张）。合并成一趟 DFS 之后：
---   * 节点访问量 ≈ 四者取最大值（原来是相加），临时表分配约降到 1/4；
---   * 节点类型只问一次（`SubKind` 已做一次性缓存）；
---   * 豁免 / 别家插件子树只在**进入前**判一次，原来要在四条递归里各判一次。
--- 每个节点做的事与原版逐条对齐（含 `SkinScrollsIn` 只认精确 "Button"、图标扫只沿 Frame 下潜）。
--- 深度档按"离 root 几层"计：按钮默认 1 层、滚动条 3 层、图标 5 层 —— 旧 `IconWidgetsIn` 的
--- 入口判据是 `depth > 4`，而它从 0 起算、进来先处理一层再递归，实际扫到的正是第 5 层。
local ICON_MAX_DEPTH   = 5
local SCROLL_MAX_DEPTH = 3

local function SweepNode(child, kind, isButton, depth, controlOpts, withInfo, btnDepth)
    -- ① 按钮扫（`M:SkinButtonsIn` 同序同判；物品格跳过）
    if depth <= btnDepth then
        if kind == "RadioButton" then
            pcall(Skin.RadioButton, Skin, child, controlOpts)
        elseif kind == "CheckButton" then
            pcall(Skin.CheckButton, Skin, child, controlOpts)
        elseif isButton then
            local okItem, isItem = pcall(LooksLikeItemButton, child)
            if not okItem or not isItem then pcall(Skin.Button, Skin, child, controlOpts) end
            -- 行按钮：挂"内容变了就当场补皮"的钩子，之后复用（滚动 / 翻页 / 换页）不必等下一拍轮询。
            M:HookRowButton(child)
        end
    end

    -- ② 滚动条扫（`M:SkinScrollsIn` 同判：ScrollFrame / atlas 箭头 / ScrollBox 的 `.Thumb`）
    if depth <= SCROLL_MAX_DEPTH then
        if kind == "ScrollFrame" then
            pcall(Skin.ScrollFrame, Skin, child)
        elseif kind == "Button" then
            pcall(Skin.ScrollArrowButton, Skin, child)
        elseif child.Thumb then
            pcall(Skin.ScrollThumb, Skin, child.Thumb)
        end
    end

    -- ③ 滑块：原版只看直接子层，这里保持一致（滑块都挂在容器第一层）
    if depth == 1 and kind == "Slider" then
        pcall(Skin.Slider, Skin, child)
    end

    -- ④ 图标铺平：原版只认精确 "Button"（EventButton 之类不进），只沿 Frame 下潜
    if depth <= ICON_MAX_DEPTH and kind == "Button" then
        pcall(SkinIconButton, child, withInfo)
        M:HookRowButton(child)
    end
end

--- 一趟走完四类补扫。返回访问过的节点数（对账用：改前四棵加起来 vs 现在这一趟）。
local function SweepTree(root, controlOpts, withInfo, btnDepth)
    if not root or type(root.GetChildren) ~= "function" then return 0 end
    btnDepth = tonumber(btnDepth) or 1
    local visited = 0
    local walk
    walk = function(node, depth)
        local ok, kids = ns.Widget:ChildrenOf(node)
        if not ok or type(kids) ~= "table" then return end
        for i = 1, #kids do
            local child = kids[i]
            -- 豁免 / 别家插件子树：整棵不进（合并之后这是**唯一**一次判定机会）
            if not ns.Widget:IsWalkExempt(child) and not ns.Widget:IsForeignFrame(child) then
                local kind, isButton = SubKind(child)
                if kind ~= nil then
                    visited = visited + 1
                    SweepNode(child, kind, isButton, depth, controlOpts, withInfo, btnDepth)
                    local descend = depth < btnDepth or depth < SCROLL_MAX_DEPTH
                    if not descend and depth < ICON_MAX_DEPTH and kind == "Frame" then descend = true end
                    if descend then walk(child, depth + 1) end
                end
            end
        end
    end
    walk(root, 1)
    return visited
end
ns.SweepTree = SweepTree      -- 诊断 / 离线对账入口

function M:SweepDeep(frame, controlOpts, withInfo, rowDepth)
    if not frame or type(frame.GetChildren) ~= "function" then return end
    -- 读不出可见性 = forbidden 对象（被引擎接管的安全框）：挂常驻轮询只会永远检不回来。
    -- 直接放手：这个框保持暴雪原样，等下一次 Apply 它若能读了再补。
    if not Widget:Readable(frame) then
        local who = ("%s｜%s"):format(Widget:FrameLabel(frame), UnreadableDesc(frame))
        -- 带上"是哪个面板把它交进来的"（`Skin.scope` 在 M:Panel 的 Apply 期间就是那档的名字，
        -- 和 Skin:Need 账本同一个来源）：只有对象身份的话，知道"有个 forbidden 框"也无处下手。
        who = who .. ("｜来源档 %s"):format(tostring(Skin.scope or "-"))
        Skin:WarnOnce("sweepSkip:" .. who,
            ("%s 读不出来（forbidden 对象），跳过子控件补扫，不挂轮询。"):format(who))
        return
    end
    -- 轮询里的抛错不在任何 Apply 的 pcall 保护下，而且每秒一次 —— 自己吞，并借
    -- Skin:WarnOnce 报名字（受限框读 GetChildren 就会被拒）。
    local sweep = function()
        if not M.active then return end
        local ok, err = pcall(SweepTree, frame, controlOpts, withInfo, rowDepth)
        if not ok then
            -- 名字走 Widget 那本账：这个框变 forbidden 之后 GetName 自己也会抛。
            local label = Widget:FrameLabel(frame)
            Skin:WarnOnce("sweep:" .. label,
                ("补扫 %s 的子控件失败: %s"):format(label, tostring(err)))
        end
    end
    sweep()
    local fd = GetFFD(frame)
    if fd.deepSweep then return end
    fd.deepSweep = true
    -- 1 秒一趟，不是 PollWatch 的 0.2 默认：深扫要递归子树 + 每格两次 pcall，
    -- 是美化侧最贵的一条（旧账本「控件:自定轮询 14.21s」的大头）。2026-12-04 起这趟是**单趟合并遍历**
    -- （`SweepTree`：按钮 / 滚动条 / 滑块 / 图标一趟走完，节点访问量从四份相加降到取最大），
    -- 再加上豁免 / 归属摘子树 —— 同样的一趟，做的事比改前少一个量级。
    -- 2026-12-08：行内容变化改由 `M:HookRowButton` 的 `Set*` post-hook 当场补
    -- （商人 / 邮箱 / 拍卖 / roll 这些**复用行**不再等这一拍），所以这趟轮询只剩一个职责：
    -- "新出生、还没见过的格子"。节拍因此从 1 秒放宽到 3 秒 —— 新格子晚 3 秒穿上皮肤肉眼看不出来
    -- （窗口第一次显示还有 `WindowShowPass` 立即补一趟）。
    Widget:PollWatch(frame, sweep, 3)

    -- 清单#4：深扫补上下拉 chevron 与输入框（以前只有三处窗口显式补扫，其余一直是暴雪原样箭头）。
    --   * 下拉走 `Skin:DropdownsIn`（atlas 认脸，自带幂等 + Readable 守卫），只扫直接子层；
    --   * 输入框走 as="editbox" 的同一个 dresser（IsAnyType 认 EditBox/SearchBox），旁表去重；
    --     Skin:EditBox 内部 Fade/Strip/ControlBg 自带幂等守卫，重叠只是一次查表。
    -- 1 秒一趟：这两类懒建但不常变；模板层 ExtrasIn 仍照旧兜更深层。
    if not fd.deepControls then
        fd.deepControls = true
        local controls = function()
            if not M.active then return end
            local ok, err = pcall(function()
                Skin:DropdownsIn(frame, { depth = 1 })
                local okKids, kids = ns.Widget:ChildrenOf(frame)
                if okKids and type(kids) == "table" then
                    for i = 1, #kids do
                        local child = kids[i]
                        -- 豁免 / 别家插件子树整棵不进（与深扫同一套判据）
                        if not ns.Widget:IsWalkExempt(child) and not ns.Widget:IsForeignFrame(child) then
                            -- forbidden 子件上连 GetObjectType 都会抛（SkinButtonsIn 同款），pcall。
                            local okKind, kind = pcall(child.GetObjectType, child)
                            if okKind and (kind == "EditBox" or kind == "SearchBox") then
                                local cfd = GetFFD(child)
                                if not cfd.deepEditBox then
                                    cfd.deepEditBox = true
                                    DRESSERS.editbox(child, { control = controlOpts })
                                end
                            end
                        end
                    end
                end
            end)
            if not ok then
                Skin:WarnOnce("deepControls:" .. Widget:FrameLabel(frame),
                    ("下拉/输入框补扫 %s 失败: %s"):format(Widget:FrameLabel(frame), tostring(err)))
            end
        end
        controls()
        Widget:PollWatch(frame, controls, 1)
    end

    M:SweepTemplates(frame, controlOpts)
end

--- 直接子件里有没有"我们这层要换肤的东西"（三切按钮 / 复选 / 单选 / 滚动条 / 滑块 / 输入框）。
--- 有就不豁免 —— 宁可多扫，不能把真控件漏掉（Ellesmere 那条红线的判据）。
function M:HasSkinnableControl(frame)
    local ok, kids = ns.Widget:ChildrenOf(frame)
    if not ok or type(kids) ~= "table" then return false end
    for i = 1, #kids do
        local kind = SubKind(kids[i])
        if kind == "Button" or kind == "CheckButton" or kind == "RadioButton"
            or kind == "ScrollFrame" or kind == "Slider" or kind == "EditBox" then
            return true
        end
    end
    return false
end

--- "画面类"子树整棵豁免（模型 / 场景）：子件全是引擎画的，没有三切按钮 / 滚动条 / 输入框，
--- 深度遍历只会一路 pcall 到底 —— 正是 Ellesmere `ExemptWalk` 要摘掉的那类节点。
--- 判据走**类型**（`GetObjectType`，暴雪 API）而不是名字：窗口名各客户端不一样，类型是稳定信号。
--- 扫到 2 层：模型一般挂在容器下一两层（人物面板 `.Model` / 收藏窗的 `DressUpModel`）。
function M:ExemptContent(root, depth)
    depth = depth or 0
    if not root or depth > 2 then return 0 end
    if ns.Widget:IsWalkExempt(root) then return 0 end
    local ok, kids = ns.Widget:ChildrenOf(root)
    if not ok or type(kids) ~= "table" then return 0 end
    local n = 0
    for i = 1, #kids do
        local child = kids[i]
        local kind = SubKind(child)
        if kind ~= nil then
            if ns.Widget:IsContentFrame(child, kind) then
                if not M:HasSkinnableControl(child) then
                    ns.Widget:ExemptWalk(child)
                    n = n + 1
                end
            elseif kind == "Frame" then
                n = n + M:ExemptContent(child, depth + 1)
            end
        end
    end
    return n
end

--- 模板层补扫：只处理**静态**控件（金币 / 输入框 / 1.60 的 ColoredProgressBar），
--- 不碰按钮 —— 所以可以安全地加到每一个面板上，而不用把 `deep`（会重铺每个按钮）也打开。
---
--- 2 秒一次而不是 0.2 秒：这几类控件不会每帧变，没必要占热路径。
--- 回调必须是稳定引用（AGENTS：在 Apply 里现造闭包会每触发一次多挂一条轮询）。
function M:SweepTemplates(frame, controlOpts)
    if not frame or type(frame.GetChildren) ~= "function" then return end
    if ns.Widget:IsWalkExempt(frame) then return end
    local fd = GetFFD(frame)
    if fd.extrasSweep then return end
    if not Widget:Readable(frame) then return end
    fd.extrasSweep = true

    local extras = function()
        if not M.active then return end
        local ok, err = pcall(Skin.ExtrasIn, Skin, frame, controlOpts)
        if not ok then
            Skin:WarnOnce("extras:" .. Widget:FrameLabel(frame),
                ("模板补扫 %s 失败: %s"):format(Widget:FrameLabel(frame), tostring(err)))
        end
    end
    extras()
    Widget:PollWatch(frame, extras, 2)
end

--- 本仓唯一的"美化一个对象"入口：确认对象 → 剥暴雪原美术 → 挂我们的底衬 →
--- 窗口件（标题 / 关闭）→ 子控件深扫 → 懒建内容在显示时补扫。
--- 顺序固定；新皮肤一律走这里，别再复制那五行（手抄版会先挂底衬再 Strip，把自己的底衬剥掉）。
-- @param spec  对象、对象名（可点路径，每个都过 `Skin:Need` 记账）、或它们的列表
-- @param opts  { window=true 走窗口装饰, panel={底衬参数}, strip={剥的参数}, noStrip,
--               deep=true 扫直接子控件并在可见期间补扫, lazy=false 关掉补扫,
--               templates=false 关掉模板层补扫（金币/输入框/ColoredProgressBar，默认开）,
--               control={传给单个控件的参数}, as="tab|button|scroll|slider|dropdown|editbox|fade",
--               tabs / buttons / scrolls = { 点名的控件 } }
--               （window 档还吃 titleSize / noTitle / noClose / inset=true|{opts} 补正文凹槽那一档底色；
--               wells={ 后缀=true|{opts} } 给次级内容区吃同一套凹槽语言（多内容窗口）；
--               icons=false 关掉图标铺平裁切（**默认开**：.icon 指纹按钮压圆角遮罩 / 原生
--               槽框 + 8% 裁切 + 1px 方边，与背包 / 动作条同语言；deep 轮询里追新格子）；
--               noPanel 只剥原美术、不挂底衬）
function M:Dress(spec, opts)
    opts = opts or {}
    local list = Skin:AsList(spec)

    -- **非框体条目在门口就挡掉**：名单里会有"命中但不是框体"的东西（Mixin 表 / 函数，如
    -- `TradePlayerInputMoneyFrame`），它们共享方法名、能过掉 `type(x.GetChildren)=="function"`，
    -- 然后在每个真正的方法调用上抛 forbidden object。`Skin:IsScriptObject` 是唯一靠得住的前置。
    -- 身份留在 Need 台账（`/mui skins diagnose bad` 能看到 `notObject:mixin 表`），这里只汇总一行。
    -- AsList 会丢原始名，所以这里自己解一遍，把 (原始名 → 解析结果) 成对拿着。
    local raw = {}
    if type(spec) == "string" then
        raw[1] = spec
    elseif type(spec) == "table" and spec[1] ~= nil then
        for i = 1, #spec do raw[i] = spec[i] end
    else
        raw[1] = spec
    end

    local real = {}
    for i = 1, #raw do
        local item = raw[i]
        local obj = (type(item) == "string") and Skin:Need(item) or item
        if obj ~= nil and Skin:IsScriptObject(obj) then
            real[#real + 1] = obj
        end
        -- 非框体条目（Mixin 表 / 函数）就地跳过：字符串条目的身份已由 `Skin:Need` 记进台账
        -- （`shape = "notObject:<类型>"`），**登录时不打印**（2026-12-05 作者拍板降级 ——
        -- InspectFrame / CollectionsJournal / AchievementFrame 等多半只是 LoD 窗还没造出来，
        -- 每个面板两条、一次登录十几行）。`/mui skins diagnose` 按面板列「命中但不是框体」，
        -- `/mui compat find <片段>` 扫真名。直接传进来的非框体表（不走 Need）本就极少，静默跳过。
    end
    list = real

    -- **一个控件炸了不能带走整面板**：名单里某个老窗口名变成表时，被当 parent 交给 CreateFrame
    -- 会抛，整窗口一点没美化。逐对象 pcall + 一次性报名字，剩下的照常涂。
    local function dressOne(frame, what, fn)
        local ok, err = pcall(fn)
        if not ok then
            local name = ObjectName(frame)
            Skin:WarnOnce("dress:" .. what .. ":" .. name,
                ("美化 %s 的「%s」这步失败: %s"):format(name, what, tostring(err)))
        end
    end

    if opts.as then
        local dress = DRESSERS[string.lower(opts.as)]
        if not dress then return end
        for i = 1, #list do
            if list[i] then
                local obj = list[i]
                dressOne(obj, "as=" .. tostring(opts.as), function() dress(obj, opts) end)
            end
        end
        return
    end

    for i = 1, #list do
        local frame = list[i]
        if frame then
            dressOne(frame, "body", function()
                if opts.window then
                    M:SkinWindow(frame, opts)
                else
                    if not opts.noStrip then Skin:Strip(frame, opts.strip) end
                    if not opts.noPanel then Skin:Panel(frame, opts.panel) end
                end

                if opts.deep then
                    if opts.lazy ~= false then
                        M:SweepDeep(frame, opts.control, opts.slotInfo, opts.deepRows)
                    else
                        M:SkinButtonsIn(frame, opts.control)
                        M:SkinScrollsIn(frame)
                        M:SkinSlidersIn(frame)
                        M:IconWidgetsIn(frame, nil, opts.slotInfo)
                    end
                elseif opts.templates ~= false then
                    -- 模板层默认开（`templates = false` 可关）：只铺金币 / 输入框 /
                    -- ColoredProgressBar 这几类静态控件，**不碰按钮** —— 所以对每个面板
                    -- 都安全，不必像 `deep` 那样逐个确认。deep 里已经包含它，别重复登记。
                    M:SweepTemplates(frame, opts.control)
                end

                -- 非窗口档（子面板 / 内容区）也吃同一套 chrome 褪色：
                -- 这些区里的金属框同样是暴雪那套族，逐窗名单覆盖不全（见 Skin.CHROME_ATLAS）。
                M:SweepChrome(frame)

                -- 画面类子树（模型 / 场景）整棵豁免：一次判定，之后所有递归都不进。
                M:ExemptContent(frame)

                -- 物品图标铺平 + 裁切（**默认开**，`icons = false` 才关）：子树里带 .icon 指纹的
                -- 按钮压掉圆角遮罩 / 原生槽框，图标 8% 裁切 + 品质色方边（素底兜底）——
                -- 与背包 / 动作条同一语言。与 deep 互补——deep 的按钮扫**跳过**物品按钮，
                -- 这条只管它们；deep+lazy 的窗口由 SweepDeep 的轮询补扫追新格子，
                -- 非 lazy 的窗口建格时机覆盖不了的（如运行期才建的列表）单独点名 `icons = true` 再补一遍。
                if opts.icons ~= false then
                    -- 登记"可见期补扫"：LoD 包的格子是开窗之后才建出来 / 才排版的，
                    -- 登录这一趟扫到的是空壳。fd 记下本档的 slotInfo，补扫时原样透传。
                    local fd = GetFFD(frame)
                    fd.iconPass = true
                    fd.iconInfo = opts.slotInfo
                    M:IconWidgetsIn(frame, nil, opts.slotInfo)
                    if Widget and Widget.PollWatch and Widget:Readable(frame) then
                        -- 3 秒（原 1 秒）：行**内容**重设已由 `M:HookRowButton` 的 `Set*` 钩子当场补，
                        -- 这一趟只剩"新出生的格子第一次穿皮肤"，晚两秒看不出来。
                        Widget:PollWatch(frame, IconPass, 3)
                    end
                end
            end)
        end
    end

    -- 深扫够不到的（不在直接子层）再点名补一遍。
    if opts.tabs then M:Tabs(opts.tabs, opts.control) end
    if opts.buttons then M:Buttons(opts.buttons, opts.control) end
    if opts.scrolls then M:Scrolls(opts.scrolls) end
end

--- Run `fn` over a list of named controls; each may be a string (resolved and counted by
--- `Skin:Need`) or an object, and missing ones are skipped.
function M:Controls(list, fn)
    if not list then return end
    for i = 1, #list do
        local item = list[i]
        local object = type(item) == "string" and Skin:Need(item) or item
        if object then pcall(fn, object) end
    end
end

--- Restyle a list of buttons (check boxes get the check-button skin, with our own checkmark art, instead of the text-button plate).
function M:Buttons(list, opts)
    self:Controls(list, function(button)
        local kind = type(button.GetObjectType) == "function" and button:GetObjectType()
        -- RadioButton is a CheckButton subclass, so without this branch every radio button in the
        -- skinned windows falls into Skin:CheckButton and gets a CHECK glyph.  monet_radio is drawn
        -- and registered for exactly this and had no call site until now.
        if kind == "RadioButton" then
            Skin:RadioButton(button, opts)
        elseif kind == "CheckButton" then
            Skin:CheckButton(button, opts)
        elseif not kind or kind == "Button" then
            Skin:Button(button, opts)
        end
    end)
end

--- Restyle a list of tabs.
function M:Tabs(list, opts)
    self:Controls(list, function(tab)
        Skin:Tab(tab, opts)
    end)
end

--- Restyle a list of scroll frames (and their scroll bars).
function M:Scrolls(list)
    self:Controls(list, function(scroll)
        Skin:ScrollFrame(scroll)
    end)
end

--- Item buttons (the ones carrying an icon -- reward / slot icons we must not fade) are skipped.
--- 实现已下沉到 `Utils/SkinTemplates.lua`（模板层也要用同一份判断）；这里保留同名局部，
--- 调用点一个字都不用改。
local LooksLikeItemButton = function(button) return Skin:LooksLikeItemButton(button) end

--- Restyle every direct child Button of a frame, skipping item buttons.
function M:SkinButtonsIn(frame, opts, depth)
    if not frame or type(frame.GetChildren) ~= "function" then return end
    if ns.Widget:IsWalkExempt(frame) then return end
    -- `depth` 只给"列表行藏在 ScrollBox 好几层下面"的窗口用（社交窗的行是四深，直接子件档永远扫不到）。
    -- 默认仍然 1 层：递归深度是轮询成本的主要来源，不给所有窗口默认打开。
    local maxDepth = tonumber(depth) or 1
    ns.Widget:WalkChildren(frame, maxDepth, function(child)
        -- 受保护窗口的子控件在零售服上是 forbidden object：连 GetObjectType 都可能抛，整段走 pcall。
        -- 类型与 `IsObjectType("Button")` 走 SubKind 的**一次性缓存**（每拍对同一批子件重问两遍是纯浪费）。
        -- 类型判断仍走 IsObjectType：`EventButton` 的 GetObjectType 回的是最派生名，精确比较会整批漏掉。
        local kind, isButton = SubKind(child)
        if kind == nil then return end
        if kind == "RadioButton" then
            pcall(Skin.RadioButton, Skin, child, opts)
        elseif kind == "CheckButton" then
            pcall(Skin.CheckButton, Skin, child, opts)
        elseif isButton then
            local okItem, isItem = pcall(LooksLikeItemButton, child)
            if not okItem or not isItem then
                pcall(Skin.Button, Skin, child, opts)
            end
        end
    end)
end

--- Flatten + square-crop every item-icon button in a frame's subtree.  This is Dress's
--- **default pass**（`icons = false` 才关）：物品按钮是按钮扫**故意跳过**的那批
--- （`Skin:LooksLikeItemButton` 指纹，`.icon` / `.Icon` / ... 字段），这条是它们的补集——
--- 压掉圆角 IconMask 与原生 NormalTexture 槽框、图标 8% 裁切 + 品质色 1px 方边
--- （灰/白品质与解析不出品质的按钮保持素边），与背包 / 动作条完全同一套语言。
--- **认字段不认名字**：12.x 的物品格大量匿名（商人物品格 / 交易双方物品格 / 附魔格都是
--- 「容器 frame > ItemButton」的形状），按名字的名单永远追不上，按指纹一遍全收。
--- 裁剪参数进 `Skin:CropIcon` 的轮询账本：商人翻页 / 交易换物品重设贴图后，每 0.5s
--- 重压一遍 texcoord，不会退回竖缝（12.x 秘密纹素那条判例）。
--- 已处理的按钮走旁表标记（iconFlat）跳过：deep 轮询补扫反复进来时不再做功，
--- 也不会跟账本抢 texcoord（FlattenSlotArt 会把 texcoord 重置回 0..1，重复调用就是拉锯）。
--- 模板计数（SetItemButtonCount 写的 .count）抬到 OVERLAY 8——图标在 OVERLAY 7，
--- 不抬会被整个盖住（Bags 案判例；Bags 自绘白字在 9，不受影响）。
--- @param withInfo 透传给 Skin:ItemQualityBorder：这些格子额外挂"等级数字 + 冷却遮罩"
---   （只有人物面板那类点名 `slotInfo = true` 的面板会开）。
--- `.itemButton / .ItemButton` 拆包：真正的格子按钮挂在容器框的字段上（「容器 frame > ItemButton > 一格」）。
--- **判据不能写成 `pcall(f) == "Button"`**：函数调用的多返回值在比较式里被截成第一个（恒 true）——
--- 本仓原来那两处就是这么写的，等于死判据，带容器的那批格子一直没被认出来过。这里接住第二个返回值。
local ITEM_BUTTON_KEYS = { "itemButton", "ItemButton" }
local function ItemButtonOf(frame)
    if type(frame) ~= "table" then return nil end
    for i = 1, #ITEM_BUTTON_KEYS do
        local okInner, inner = pcall(FieldOf, frame, ITEM_BUTTON_KEYS[i])
        if okInner and type(inner) == "table" and type(inner.GetObjectType) == "function" then
            local okKind, kind = pcall(inner.GetObjectType, inner)
            if okKind and kind == "Button" then return inner end
        end
    end
    return nil
end

--- 单个物品格按钮的铺平 / 裁切 / 品质边。图标扫与合并深扫共用的**唯一**实现：
--- 以前这段内联在 `IconWidgetsIn` 的循环里；合并遍历要么复制一份（两份早晚会漂），要么就得多走一遍。
--- 参数就是"格子按钮本身"（`.itemButton / .ItemButton` 的拆包在函数里做）。
--- @param withInfo 透传给 `Skin:ItemQualityBorder`（等级数字 + 冷却遮罩，只有点名 slotInfo 的档会开）
SkinIconButton = function(child, withInfo)
                if not Marked(child, "iconFlat") then
                    -- `.itemButton / .ItemButton` 指纹：真正的格子按钮挂在字段上（容器框包一格）。
                    local target = ItemButtonOf(child) or child
                    -- **方形门**：铺平档只认近似方形（宽高比 ≤ 1.5）的按钮 —— `.icon` 不是物品格专属，
                    -- 训练师列表行（316x40 / 301x47）也有，误铺平会把图标拉满整行。
                    -- `sized` 与 `isSlot` 分开：尺寸还没落地（LoD 拍 w/h=0 或机密）不是"按设计跳过"，
                    -- 不能落标记，否则永久排除该格。
                    local okW, w = pcall(target.GetWidth, target)
                    local okH, h = pcall(target.GetHeight, target)
                    local sized = okW and okH and type(w) == "number" and type(h) == "number"
                        and Secrets.CanRead(w) and Secrets.CanRead(h) and w > 0 and h > 0
                    local isSlot = false
                    if sized then
                        local ratio = w / h
                        if ratio < 1 then ratio = 1 / ratio end
                        isSlot = ratio <= 1.5
                    end
                    -- **Atlas 门**：图标是 atlas（锤子 / 钱袋等 UI 图形）就整钮跳过 —— SetTexCoord 0..1
                    -- 与 Icon 的 0.08 裁切都按"整幅文件贴图"假设，对 atlas 是整页拉伸（商人三钮比例崩）。
                    -- 物品格图标是文件贴图（SetTexture fileID，GetAtlas 为 nil），不受影响。
                    local hasAtlas = false
                    for _, key in ipairs({ "icon", "Icon", "iconTexture", "IconTexture" }) do
                        local okIcon, tex = pcall(FieldOf, target, key)
                        if okIcon and type(tex) == "table" and type(tex.GetAtlas) == "function" then
                            local okA, atlas = pcall(tex.GetAtlas, tex)
                            if okA and type(atlas) == "string" then
                                hasAtlas = true
                                break
                            end
                        end
                    end
                    -- **标记落在门之后**：只有"真做了事"或"按设计确定跳过"才落 iconFlat。
                    -- **内容在 NormalTexture 上的按钮也跳过**：外观页部位导航钮（31x31、无 `.icon`）
                    -- 图标就是 NormalTexture，压 α0 会整排消失。判据走内容分类器，不是"有没有 atlas"。
                    local contentInNormal = false
                    if not hasAtlas and type(Skin.IsContentIcon) == "function"
                        and type(target.GetNormalTexture) == "function" then
                        local okNT, nt = pcall(target.GetNormalTexture, target)
                        if okNT and nt then contentInNormal = Skin.IsContentIcon(nt) end
                    end
                    if sized and isSlot and not hasAtlas and not contentInNormal then
                    Mark(child, "iconFlat", true)
                    pcall(Skin.FlattenSlotArt, Skin, target)
                    for _, key in ipairs({ "icon", "Icon", "iconTexture", "IconTexture" }) do
                        local okIcon, tex = pcall(FieldOf, target, key)
                        local okTex, texKind
                        if okIcon and type(tex) == "table" then
                            okTex, texKind = pcall(tex.GetObjectType, tex)
                        end
                        if okTex and texKind == "Texture" then
                            -- 物品格：一次性裁切 + 给这颗按钮挂"换图标即补"的钩子（`SetItemButtonTexture`），
                            -- 之后不再进 1 秒兜底账本。EUI `ItemButton` / `ItemCrop` 同一套机制。
                            pcall(Skin.KeepIconCrop, Skin, target, tex)
                        end
                    end
                    pcall(Skin.ItemQualityBorder, Skin, target, withInfo)
                    -- 模板计数抬层（图标 OVERLAY 7 会盖住模板 count）。`.count` 不一定是字体串
                    -- （商人窗实测是数字），先验 type(table) 再索引。
                    local okCount, count = pcall(FieldOf, target, "count")
                    if okCount and type(count) == "table" and type(count.SetDrawLayer) == "function" then
                        pcall(count.SetDrawLayer, count, "OVERLAY", 8)
                        pcall(count.ClearAllPoints, count)
                        pcall(count.SetPoint, count, "BOTTOMRIGHT", target, "BOTTOMRIGHT", -2, 2)
                    end
                    elseif sized then
                        -- 尺寸可读但不是物品格（非方形 / atlas）：按设计跳过，落标记免得每趟重读。
                        Mark(child, "iconFlat", true)
                    end -- sized and isSlot and not hasAtlas
                else
                    -- 格子可能已被别的 deep 扫描先标了 iconFlat（那趟没带 slotInfo），
                    -- 角色面板这种点名 slotInfo 的档会被挡在外面 —— 等级数字和耐久从来没加上过。
                    -- ItemQualityBorder 幂等：已标过的格子只补信息件，不重铺美术 / 不抢 texcoord。
                    if withInfo then
                        local target = ItemButtonOf(child) or child
                        pcall(Skin.ItemQualityBorder, Skin, target, withInfo)
                    end
                end
end

--- Flatten + square-crop every item-icon Button in a frame's subtree（保留的"点名补扫"入口）。
--- 轮询用的深扫已经走 `SweepTree` 一趟，别在这里再递归一遍。
function M:IconWidgetsIn(frame, depth, withInfo)
    if not frame or type(frame.GetChildren) ~= "function" then return end
    depth = depth or 0
    if depth > ICON_MAX_DEPTH then return end
    if ns.Widget:IsWalkExempt(frame) then return end
    -- GetChildren 也会撞 forbidden object（bad argument #1 ... self:GetChildren()）——
    -- 不裹起来整棵子树连同 body 一起炸。
    local okKids, children = ns.Widget:ChildrenOf(frame)
    if not okKids or type(children) ~= "table" then return end
    for i = 1, #children do
        local child = children[i]
        -- 豁免 / 别家插件子树整棵不进（与合并深扫同一套判据）
        if not ns.Widget:IsWalkExempt(child) and not ns.Widget:IsForeignFrame(child) then
            -- forbidden 对象上连 GetObjectType 都会抛（见 SkinButtonsIn 同款注释）：SubKind 内部挡住并缓存成功结果。
            local kind = SubKind(child)
            if kind == "Button" then
                pcall(SkinIconButton, child, withInfo)
                M:HookRowButton(child)
            elseif kind == "Frame" then
                M:IconWidgetsIn(child, depth + 1, withInfo)
            end
        end
    end
end

--- Restyle every child ScrollFrame / ScrollBox scrollbar of a frame (recurses a little,
--- because ScrollBox scrollbars are anonymous Frames nested inside the list).
function M:SkinScrollsIn(frame, depth)
    if not frame or type(frame.GetChildren) ~= "function" then return end
    if ns.Widget:IsWalkExempt(frame) then return end
    depth = depth or 0
    -- GetChildren 本身也可能撞 forbidden object（本函数带递归，IconWidgetsIn 同款判例），裹住。
    local okKids, children = ns.Widget:ChildrenOf(frame)
    if not okKids or type(children) ~= "table" then return end
    for i = 1, #children do
        local child = children[i]
        -- forbidden object 上连 GetObjectType 都会抛（见 SkinButtonsIn 的注释）：走缓存版本的守门。
        local kind = SubKind(child)
        if kind ~= nil then
            if kind == "ScrollFrame" then
                pcall(Skin.ScrollFrame, Skin, child)
            elseif kind == "Button" then
                -- ScrollBox 的上下箭头（atlas minimal-scrollbar-arrow-*）。
                pcall(Skin.ScrollArrowButton, Skin, child)
            elseif child.Thumb then
                -- ScrollBox 的滚动条：无名 Frame + .Thumb Button（没有具名的 ScrollUpButton）。
                pcall(Skin.ScrollThumb, Skin, child.Thumb)
            end
        end
        if depth < 3 then
            pcall(M.SkinScrollsIn, M, child, depth + 1)
        end
    end
end

--- Restyle every direct child Slider of a frame.
function M:SkinSlidersIn(frame)
    if not frame or type(frame.GetChildren) ~= "function" then return end
    if ns.Widget:IsWalkExempt(frame) then return end
    local okKids, children = ns.Widget:ChildrenOf(frame)
    if not okKids or type(children) ~= "table" then return end
    for i = 1, #children do
        local child = children[i]
        local kind = SubKind(child)
        if kind == "Slider" then
            pcall(Skin.Slider, Skin, child)
        end
    end
end

--- 列表行"内容一变就当场补皮"（受控 post-hook，六个条件逐条对齐 AGENTS「污染模型」那一节）：
---   ① 只钩 `Set*`（换图标 / 品质 / 数量 / 库存 / 普通贴图），**不钩** `Update*` / `Setup*` / 驱动 / 池；
---   ② 钩子不可摘 ⇒ 回调首行守 `M.active`（模块关掉就纯 no-op）；
---   ③ 自己的写入立 `rowBusy` 标志防递归；
---   ④ 只写外观，受限期（`ns:IsRestricted()`）直接跳过，钩子里不比任何数值；
---   ⑤ 弱键表按按钮去重，同一颗只挂一次；
---   ⑥ 不裸调暴雪方法，回调体整段 pcall（失败只记一行账）。
---
--- 挂在这里（`SkinIconButton` 与 `LooksLikeItemButton` 都声明之后）是有意的：Lua 5.1 不提升 local，
--- 写在它们前面就变成"全局 nil"，只在真正触发那一刻才炸（AGENTS 有这条判例）。
---
--- 为什么值得挂：列表行是**复用**的（滚动 / 翻页 / 拍卖换页 / roll 滚动），暴雪在复用那一刻重设内容，
--- 以前要等下一拍 `SweepDeep` 轮询才补，肉眼就是"行闪一下旧的"。挂上之后当场补，轮询只管
--- "新出生、还没见过的格子"，节拍因此可以放宽（见 `SweepDeep` / `IconPass`）。
local rowHooked  = setmetatable({}, { __mode = "k" })
local rowBusy    = setmetatable({}, { __mode = "k" })
local rowPending = setmetatable({}, { __mode = "k" })

local ROW_SET_METHODS = {
    "SetItemButtonTexture", "SetItemButtonQuality", "SetItemButtonCount",
    "SetItemButtonStock", "SetItemButtonDesaturated", "SetButtonTexture",
}

--- 真正的重涂体（在**我们自己的**执行环境里跑，见 RepaintSoon）。
local function RowRepaintNow(btn)
    if not M.active or not btn or rowBusy[btn] then return end
    if ns:IsRestricted() then return end
    rowBusy[btn] = true
    local ok, err = pcall(function()
        if LooksLikeItemButton(btn) then
            pcall(SkinIconButton, btn)
        else
            pcall(Skin.Button, Skin, btn)
            pcall(SkinIconButton, btn)
        end
    end)
    rowBusy[btn] = nil
    if not ok then
        Skin:WarnOnce("rowRepaint:" .. Widget:FrameLabel(btn),
            ("行重涂 %s 失败: %s"):format(Widget:FrameLabel(btn), tostring(err)))
    end
end

--- 钩子回调：稳定引用（hooksecurefunc 把原调用的实参原样透传，第一个就是按钮本身）。
---
--- **必须挪出这个栈再干活**（2026-12-08 实机判例）：钩子体跑在暴雪自己那次 `Set*` 的调用栈里，
--- 那一刻执行环境可能已被标成"机密来源"（行内容本身就是机密值）。此时去读尺寸 / 建背板，
--- Backdrop 的 `SetupTextureCoordinates` 会在 `width / edgeSize` 上抛
--- `attempt to perform arithmetic on local 'width' (a secret number value, while execution tainted by 'MonetUI')`
--- —— 也就是我们**没碰**机密值，却因为站在机密栈里做了尺寸算术而被拦。
--- 做法：钩子里只排一个 `C_Timer.After(0, …)`，重涂在下一拍、以我们自己的环境跑；顺带把
--- 「一次更新连发好几个 Set*」合并成一次（`rowPending` 去重）。
local function RowRepaint(btn)
    if not M.active or not btn or rowPending[btn] or rowBusy[btn] then return end
    if ns:IsRestricted() then return end
    if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
        rowPending[btn] = true
        C_Timer.After(0, function()
            rowPending[btn] = nil
            RowRepaintNow(btn)
        end)
    else
        RowRepaintNow(btn)
    end
end

--- 给一颗行按钮挂钩子。返回 true = 这颗已带钩子（含本次刚挂上的）；没有内容 `Set*` 方法的装饰按钮返回 false。
function M:HookRowButton(btn)
    if type(btn) ~= "table" then return false end
    if rowHooked[btn] then return true end
    local any = false
    for i = 1, #ROW_SET_METHODS do
        local name = ROW_SET_METHODS[i]
        if type(btn[name]) == "function" then
            hooksecurefunc(btn, name, RowRepaint) -- TAINT-OK: 受控 post-hook（AGENTS 六条）——只钩 Set* 内容方法、不钩 Update*/Setup*/驱动/池；回调首行守 M.active、受限期早退、rowBusy 防递归、只写外观、弱键幂等、整段 pcall
            any = true
        end
    end
    if not any then return false end
    rowHooked[btn] = true
    return true
end

--- 让 `fn` 在某个暴雪框从隐藏变显示的那一刻跑一次（懒建内容的皮肤靠这个补）。
--- **不再 HookScript("OnShow")**：那是往暴雪框体的脚本槽里写我们的函数（污染源）。
--- 改用 Widget:ShowWatch 轮询"从隐藏变显示"这一个瞬间。
--- 同一帧可以挂多个**不同**的回调（用标记位判重会把第二个调用点静默丢掉，实机表现是
--- "皮肤时有时无"，取决于哪个 Apply 先跑）。因此**回调必须是稳定引用**：模块级函数，
--- 或 `SweepDeep` 那样自己带去重的一次性登记。在 Apply 里现造的闭包每次都是新函数，
--- 每触发一次 Apply 就多挂一条 —— 需要补扫子控件时用 M:SweepDeep，别在这里造闭包。
function M:HookShow(frame, fn)
    if not frame or type(fn) ~= "function" then return end
    local fd = GetFFD(frame)
    local list = fd.showHook
    if not list then
        list = {}
        fd.showHook = list
        ns.Widget:ShowWatch(frame, function()
            if not M.active then return end
            for i = 1, #list do pcall(list[i]) end
        end)
    end
    for i = 1, #list do
        if list[i] == fn then return end
    end
    list[#list + 1] = fn
end

--- Run `fn` on a WoW event, but only while the module is active.
function M:OnEvent(event, fn)
    EventBus:Register(event, function()
        if M.active then pcall(fn) end
    end)
end

-- Restyles Blizzard's shared font objects so static vanilla text matches the MonetUI font track. Off by default: it touches every window at once, so it stays the player's explicit choice.
-- 名单口径（对照 1.60.1 的 Blizzard_Fonts_Shared + Blizzard_ObjectiveTracker 定义逐组核对）：
--   System / Game / Fancy / Number / Quest 各字体族、共享文本族（提示框 / 聊天 / 社交 / 邮件 / 成就 / 价格 / 任务追踪），
--   以及仍被老窗口引用的 GameFont / NumberFont / QuestFont 风格对象 —— 原先只覆盖 27 个，聊天 / 提示框 / 任务追踪 /
--   角色面板的大部分文字都还是暴雪原字体（Andromeda 的 replaceFont 覆盖了同一层级的面）。
local FONT_OBJECTS = {
    -- ── System 族：全局正文 / 姓名板 / 飘字 ────────────────────────────
    "System15Font", "System15Font_Shadow",
    "SystemFont_Tiny", "SystemFont_Tiny2", "SystemFont_InverseShadow_Small",
    "SystemFont_Small", "SystemFont_Small2", "SystemFont_Shadow_Small",
    "SystemFont_Shadow_Small_Outline", "SystemFont_Shadow_Small2", "SystemFont_Shadow_Small2_Outline",
    "SystemFont_Outline_Small", "SystemFont_Shadow_Outline_Small",
    "SystemFont_Outline", "SystemFont_Outline_Med2", "SystemFont_Outline_WTF2",
    "SystemFont_Outline_Slug_Huge2", "SystemFont_Outline_Slug_Large2",
    "SystemFont_Shadow_Outline_Large", "SystemFont_OutlineThick_Huge2", "SystemFont_OutlineThick_Huge4",
    "SystemFont_OutlineThick_WTF", "SystemFont16_Shadow_ThickOutline", "SystemFont18_Shadow_ThickOutline",
    "SystemFont22_Outline", "SystemFont22_Shadow_Outline", "SystemFont22_Shadow_ThickOutline",
    "SystemFont_Med1", "SystemFont_Med2", "SystemFont_Med3",
    "SystemFont_Shadow_Med1", "SystemFont_Shadow_Med1_Outline",
    "SystemFont_Shadow_Med2", "SystemFont_Shadow_Med2_Outline",
    "SystemFont_Shadow_Med3", "SystemFont_Shadow_Med3_Outline",
    "SystemFont_Large", "SystemFont_Large2", "SystemFont_Shadow_Large", "SystemFont_Shadow_Large_Outline",
    "SystemFont_Shadow_Large2", "SystemFont_Shadow_Large2_Outline",
    "SystemFont_Huge1", "SystemFont_Huge1_Outline", "SystemFont_Shadow_Huge1", "SystemFont_Shadow_Huge1_Outline",
    "SystemFont_Huge2", "SystemFont_Shadow_Huge2", "SystemFont_Shadow_Huge2_Outline",
    "SystemFont_Shadow_Huge3", "SystemFont_Shadow_Outline_Huge3", "SystemFont_Huge4",
    "SystemFont_Shadow_Huge4", "SystemFont_Shadow_Huge4_Outline",
    "SystemFont_World", "SystemFont_World_ThickOutline", "SystemFont_WTF2",
    "SystemFont_NamePlate", "SystemFont_NamePlateFixed", "SystemFont_NamePlate_Outlined",
    "SystemFont_NamePlateCastBar", "SystemFont_NamePlateLevel",
    "SystemFont_LargeNamePlate", "SystemFont_LargeNamePlateFixed",
    -- ── Game 字号族 / Fancy：大标题 / 伤害数字 / 过场字 ──────────────
    "Game10Font_o1", "Game11Font", "Game11Font_o1", "Game11Font_Shadow",
    "Game12Font", "Game12Font_o1", "Game13Font", "Game13Font_o1", "Game13FontShadow",
    "Game15Font", "Game15Font_o1", "Game15Font_Shadow",
    "Game16Font", "Game17Font_Shadow", "Game18Font", "Game19Font", "Game20Font", "Game21Font", "Game22Font",
    "Game24Font", "Game27Font", "Game30Font", "Game32Font", "Game32Font_Shadow2",
    "Game36Font", "Game40Font", "Game42Font", "Game46Font", "Game48Font", "Game48FontShadow",
    "Game52Font_Shadow2", "Game58Font_Shadow2", "Game60Font", "Game69Font_Shadow2",
    "Game72Font", "Game72Font_Shadow", "Game120Font", "GameFont_Gigantic",
    "Fancy12Font", "Fancy14Font", "Fancy16Font", "Fancy18Font", "Fancy20Font", "Fancy22Font", "Fancy24Font",
    "Fancy27Font", "Fancy30Font", "Fancy32Font", "Fancy36Font", "Fancy40Font", "Fancy48Font",
    -- ── Number / Quest 族 ──────────────────────────────────────────
    "Number11Font", "Number12Font", "Number12Font_o1", "Number12FontOutline",
    "Number13Font", "Number15Font", "Number16Font", "Number18Font",
    "NumberFont_GameNormal", "NumberFont_GameLarge", "NumberFont_Normal_Med",
    "NumberFont_Outline_Med", "NumberFont_Outline_Large", "NumberFont_Outline_Large2", "NumberFont_Outline_Huge",
    "NumberFont_OutlineThick_Mono_Small",
    "NumberFont_Shadow_Tiny", "NumberFont_Shadow_Small", "NumberFont_Shadow_Med", "NumberFont_Shadow_Large",
    "NumberFont_Small",
    "QuestFont_30", "QuestFont_39", "QuestFont_Enormous", "QuestFont_Huge", "QuestFont_Large",
    "QuestFont_Outline_Huge", "QuestFont_Shadow_Small", "QuestFont_Super_Huge", "QuestFont_Super_Huge_Outline",
    -- ── 共享文本族：提示框 / 聊天 / 社交 / 邮件 / 成就 / 价格 ──────────
    "GameTooltipHeader", "Tooltip_Med", "Tooltip_Small",
    "GameTooltipText", "GameTooltipTextSmall", "GameTooltipHeaderText",
    "ChatFontNormal", "ChatFontSmall", "ChatBubbleFont",
    "CombatLogFont", "CombatTextFont", "CombatTextFontOutline", "ErrorFont",
    "FriendsFont_11", "FriendsFont_Small", "FriendsFont_Normal", "FriendsFont_Large", "FriendsFont_UserText",
    "MailFont_Large", "MailTextFontNormal",
    "InvoiceFont_Med", "InvoiceFont_Small", "InvoiceTextFontNormal", "InvoiceTextFontSmall",
    "AchievementFont_Small", "AchievementCriteriaFont", "AchievementDateFont",
    "AchievementDescriptionFont", "AchievementPointsFont", "AchievementPointsFontSmall",
    "PriceFont", "PriceFontWhite", "PriceFontGray", "PriceFontGreen", "PriceFontRed", "PriceFontYellow",
    "ReputationDetailFont", "SpellFont_Small", "ObjectiveFont", "BossEmoteNormalHuge", "FocusFontSmall",
    -- ── GameFont 风格（旧版共享窗口仍引用） ──────────────────────────
    "GameFontNormal", "GameFontNormalSmall", "GameFontNormalSmall2",
    "GameFontNormalLarge", "GameFontNormalLarge2",
    "GameFontNormalHuge", "GameFontNormalHuge2", "GameFontNormalHuge3", "GameFontNormalHuge4",
    "GameFontNormalTiny", "GameFontNormalTiny2",
    "GameFontNormalMed1", "GameFontNormalMed2", "GameFontNormalMed3",
    "GameFontNormalOutline", "GameFontNormalSmallOutline", "GameFontNormalLargeOutline",
    "GameFontNormalHugeOutline", "GameFontNormalHuge2Outline", "GameFontNormalHuge3Outline",
    "GameFontNormalHuge4Outline", "GameFontNormalMed2Outline", "GameFontNormalMed3Outline",
    "GameFontNormalOutline22", "GameFontNormalShadowOutline22",
    "GameFontHighlight", "GameFontHighlightSmall", "GameFontHighlightSmall2",
    "GameFontHighlightLarge", "GameFontHighlightLarge2", "GameFontHighlightHuge", "GameFontHighlightHuge2",
    "GameFontHighlightMed2", "GameFontHighlightMedium", "GameFontHighlightExtraSmall",
    "GameFontHighlightOutline", "GameFontHighlightSmallOutline", "GameFontHighlightHugeOutline",
    "GameFontHighlightMed2Outline", "GameFontHighlightOutline22", "GameFontHighlightShadowHuge2",
    "GameFontHighlightShadowOutline22",
    "GameFontDisable", "GameFontDisableSmall", "GameFontDisableSmall2", "GameFontDisableLarge",
    "GameFontDisableHuge", "GameFontDisableTiny", "GameFontDisableTiny2",
    "GameFontDisableMed2", "GameFontDisableMed3", "GameFontDisableOutline22",
    "GameFontGreen", "GameFontGreenSmall", "GameFontGreenLarge",
    "GameFontRed", "GameFontRedSmall", "GameFontRedLarge",
    "GameFontWhite", "GameFontWhiteSmall", "GameFontWhiteLarge", "GameFontWhiteTiny", "GameFontWhiteTiny2",
    "GameFontDarkGraySmall", "GameFontBlack", "GameFontBlackMedium", "GameFontBlackSmall",
    "GameFontBlackSmall2", "GameFontBlackTiny", "GameFontBlackTiny2",
    "GameFont72Normal", "GameFont72NormalShadow", "GameFont72Highlight", "GameFont72HighlightShadow",
    -- ── Number 风格 ────────────────────────────────────────────────
    "NumberFontNormal", "NumberFontNormalSmall", "NumberFontNormalLarge", "NumberFontNormalHuge",
    "NumberFontNormalRight", "NumberFontNormalYellow", "NumberFontNormalGray",
    "NumberFontNormalSmallGray", "NumberFontNormalLargeYellow", "NumberFontNormalLargeRight",
    "NumberFontNormalLargeRightGray", "NumberFontNormalLargeRightGreen", "NumberFontNormalLargeRightRed",
    "NumberFontNormalLargeRightYellow", "NumberFontNormalRightGray", "NumberFontNormalRightGreen",
    "NumberFontNormalRightRed", "NumberFontNormalRightYellow",
    "Number11FontWhite", "Number13FontGray", "Number13FontRed", "Number13FontWhite", "Number13FontYellow",
    "Number14FontGray", "Number14FontGreen", "Number14FontRed", "Number14FontWhite",
    "Number15FontWhite", "Number18FontWhite",
    -- ── Quest 风格 ─────────────────────────────────────────────────
    "QuestFont", "QuestFontLeft", "QuestFontNormalSmall", "QuestFontNormalLarge", "QuestFontNormalHuge",
    "QuestFontHighlightHuge", "QuestFont_Shadow_Enormous", "QuestFont_Shadow_Huge",
    "QuestFont_Shadow_Super_Huge", "QuestTitleFont", "QuestTitleFontBlackShadow",
    "QuestDifficulty_Standard", "QuestDifficulty_Trivial", "QuestDifficulty_Difficult",
    "QuestDifficulty_VeryDifficult", "QuestDifficulty_Impossible", "QuestDifficulty_Header",
    -- ── 任务追踪（Blizzard_ObjectiveTracker 的 12..22 档） ────────────
    "ObjectiveTrackerFont12", "ObjectiveTrackerFont13", "ObjectiveTrackerFont14", "ObjectiveTrackerFont15",
    "ObjectiveTrackerFont16", "ObjectiveTrackerFont17", "ObjectiveTrackerFont18", "ObjectiveTrackerFont19",
    "ObjectiveTrackerFont20", "ObjectiveTrackerFont21", "ObjectiveTrackerFont22",
    "ObjectiveTrackerLineFont", "ObjectiveTrackerHeaderFont",
    -- ── 2027-01-01 覆盖补齐：Blizzard_Fonts_Shared 真加载共享字体的其余成员 ──────────────
    -- 口径：TOC 实际加载的 Shared/Mainline Fonts · FontStyles · GameFonts · GameFontStyles 的
    -- 全部非 Glue 全局字体对象；Glue 专用（GlueFont* / UserScaledFontGlue* / CharacterCreateTooltipFont）
    -- 在 tools/skin-coverage-ledger.js 的 FONT_EXEMPT 登记，游戏内不渲染。
    -- ── GameFont 左对齐 / 变体族（角色 / 选项 / 世界地图等左对齐标签走这些）──────
    "GameFontNormalLeft", "GameFontNormalSmallLeft", "GameFontNormalLargeLeft", "GameFontNormalLargeLeftTop",
    "GameFontNormalLeftBottom", "GameFontNormalLeftGreen", "GameFontNormalLeftGrey",
    "GameFontNormalLeftLightBlue", "GameFontNormalLeftLightGreen", "GameFontNormalLeftLightGrey",
    "GameFontNormalLeftOrange", "GameFontNormalLeftRed", "GameFontNormalLeftYellow",
    "GameFontNormalSmallBattleNetBlueLeft", "GameFontNormal_NoShadow", "GameFontNormalHugeBlack",
    "GameFontNormalShadowHuge2", "GameFontNormalWTF2", "GameFontNormalWTF2Outline",
    "GameFontHighlightLeft", "GameFontHighlightSmallLeft", "GameFontHighlightSmallLeftTop",
    "GameFontHighlightSmallRight", "GameFontHighlightRight", "GameFontHighlightExtraSmallLeft",
    "GameFontHighlightExtraSmallLeftTop", "GameFontHighlightCenter", "GameFontHighlight_NoShadow",
    "GameFontDisableLeft", "GameFontDisableSmallLeft",
    -- ── 选项 / 对话框 / 角色 / 界面文本族 ──────────────────────────────
    "OptionsFontSmall", "OptionsFontLarge", "OptionsFontLeft", "OptionsFontHighlight", "OptionsFontHighlightSmall",
    "DialogButtonNormalText", "DialogButtonHighlightText",
    "ArtifactAppearanceSetNormalFont", "ArtifactAppearanceSetHighlightFont",
    "OrderHallTalentRowFont", "LFGActivityEntry", "LFGActivityEntryDifficult", "LFGActivityEntryTrivial",
    "LFGActivityHeader", "ItemTextFontNormal", "PVPInfoTextFont", "WorldMapTextFont", "ZoneTextFont",
    "SubZoneTextFont", "MovieSubtitleFont",
    -- ── 字幕 / 战斗文字 / 特殊玩法 UI 族 ───────────────────────────────
    "CommentatorCCFont", "CommentatorDampeningFont", "CommentatorFontMedium", "CommentatorFontSmall",
    "CommentatorTeamNameFont", "CommentatorTeamScoreFont", "CommentatorVictoryFanfare",
    "CommentatorVictoryFanfareTeam", "ConsoleFontNormal", "ConsoleFontSmall",
    "CoreAbilityFont", "DestinyFontMed", "DestinyFontLarge", "DestinyFontHuge", "SplashHeaderFont",
    "SubSpellFont", "NewSubSpellFont", "MissionCombatTextFontOutline",
    -- ── 数值 / 状态条 / 输入法族 ───────────────────────────────────────
    "Game36Font_Shadow2", "Game40Font_Shadow2", "Game46Font_Shadow2", "GameNormalNumberFont",
    "NumberFontSmallBattleNetBlueLeft", "NumberFontSmallWhiteLeft", "NumberFontSmallYellowLeft",
    "WhiteLargeNumberFont", "WhiteNormalNumberFont", "TextStatusBarText", "TextStatusBarTextLarge",
    "VehicleMenuBarStatusBarText", "SystemFont_Huge1_Outline_Slug",
    "IMEHighlight", "IMENormal", "System_IME",
    -- ── UserScaled 族（客户端"用户缩放字体"开关启用时的同源副本）─────────
    "UserScaledChatFontNormal", "UserScaledFontBody", "UserScaledFontHeader",
    "UserScaledFontSystem_Body", "UserScaledFontSystem_Header", "UserScaledFontSystem15Shadow",
    "UserScaledFontGame15Shadow", "UserScaledFontGameDisable", "UserScaledFontGameDisableSmall",
    "UserScaledFontGameHighlight", "UserScaledFontGameHighlightLarge", "UserScaledFontGameHighlightRight",
    "UserScaledFontGameHighlightSmall", "UserScaledFontGameNormal", "UserScaledFontGameNormalLarge",
    "UserScaledFontGameNormalMed2", "UserScaledFontGameNormalSmall",
    "UserScaledFontNumberNormalRight", "UserScaledFontNumberNormalRightGray",
    "UserScaledFontNumberNormalRightGreen", "UserScaledFontNumberNormalRightRed",
    "UserScaledFontNumberNormalRightYellow",
}

-- 深墨字体：暴雪写在浅色羊皮纸上的黑 / 深棕字（Blizzard_Fonts_Shared/FontStyles + GameFontStyles）：
--   QuestTitleFont / QuestFont / QuestFontNormalSmall（纯黑 / 深棕任务字）
--   GameFontBlackMedium（黑体标签）/ MailTextFontNormal / InvoiceTextFontNormal / InvoiceTextFontSmall（深棕 0.18,0.12,0.06）
-- 皮肤把底板换成深色后这些字直接看不见。参考 Aurora 的 Blizzard_Fonts_Shared（SharedFontStyles/FontStyles）：
-- 随统一字体一并改写成主题文字色，旧色记入回滚（关闭 Skins 后还原）。
local DARK_INK_FONTS = {
    { "QuestTitleFont", "edge" },
    { "GameFontBlackMedium", "neutral" },
    { "QuestFont", "neutral" },
    { "QuestFontNormalSmall", "neutral" },
    { "MailTextFontNormal", "neutral" },
    { "InvoiceTextFontNormal", "neutral" },
    { "InvoiceTextFontSmall", "neutral" },
}

--- 改一个深墨 Font 对象的文字色；只在第一次见到时记旧色（Mark("darkInk") 幂等）。
local function RecolorInkFont(fs, colorKey)
    if not fs or type(fs.SetTextColor) ~= "function" or Marked(fs, "darkInk") then return end
    local nr, ng, nb, na = Widget:PaletteColor(colorKey or "neutral")
    if not nr then nr, ng, nb, na = 0.88, 0.86, 0.82, 1 end
    local ok, r, g, b, a = false, nil, nil, nil, nil
    if type(fs.GetTextColor) == "function" then ok, r, g, b, a = pcall(fs.GetTextColor, fs) end
    if ok and type(r) == "number" then
        Mark(fs, "darkInk", true)
        Skin:Record(function()
            if fs.SetTextColor then pcall(fs.SetTextColor, fs, r, g, b, a) end
            Mark(fs, "darkInk", nil)
        end)
    end
    pcall(fs.SetTextColor, fs, nr, ng, nb, na or 1)
end

function M:GetFontKey()
    local key = self:Settings().font
    if key == "off" or key == nil then return nil end
    return key
end

function M:ApplyFont()
    local key = self:GetFontKey()
    if not key then return end

    -- 记账在"统一字体"这个作用域下：哪个字体对象在本客户端不存在，`/mui skins diagnose` 直接读账本。
    Skin.With("统一字体", function()
        for i = 1, #FONT_OBJECTS do
            local fontName = FONT_OBJECTS[i]
            local fs = Skin:Need(fontName)
            if fs and type(fs.SetFont) == "function" then
                if not Marked(fs, "globalFont") then
                    Mark(fs, "globalFont", true)
                    local oldPath, oldSize, oldFlags = fs:GetFont()
                    local okSC, oldSR, oldSG, oldSB, oldSA = false
                    local okSO, oldSX, oldSY = false
                    if fs.GetShadowColor then okSC, oldSR, oldSG, oldSB, oldSA = pcall(fs.GetShadowColor, fs) end
                    if fs.GetShadowOffset then okSO, oldSX, oldSY = pcall(fs.GetShadowOffset, fs) end
                    if oldPath then
                        Skin:Record(function()
                            if fs.SetFont then pcall(fs.SetFont, fs, oldPath, oldSize, oldFlags) end
                            if okSC and fs.SetShadowColor then pcall(fs.SetShadowColor, fs, oldSR, oldSG, oldSB, oldSA) end
                            if okSO and fs.SetShadowOffset then pcall(fs.SetShadowOffset, fs, oldSX, oldSY) end
                            Mark(fs, "autoShadow", nil)
                            Mark(fs, "globalFont", nil)
                        end)
                    end
                end
                local _, size = fs:GetFont()
                -- Keep Blizzard's own size (their layouts are built around it); 字体 / 标志 / 阴影全部走
                -- Media 双轨漏斗（≤13px 点阵硬边；>13px 大字轨无描边 + 2,-2 阴影）。
                -- 提示框是唯一例外：标题 / 正文 / 小字统一 12px 点阵字 + 硬描边（像素字落非 12 格会发虚）；
                -- 仍走 ApplyFontShadow，带 OUTLINE 会自动清掉 2,-2 阴影。
                size = size or 12
                local isTooltipFont = string.startswith(fontName, "GameTooltip")
                    or fontName == "Tooltip_Med" or fontName == "Tooltip_Small"
                local flags
                if isTooltipFont then
                    size = Media.tooltipSize
                    flags = Media.smallFlags
                else
                    flags = Media:EffectiveFlags(Media.fontFlags, size)
                end
                local ok = pcall(fs.SetFont, fs, Media:FontFor(key, size), size, flags)
                if ok then Widget:ApplyFontShadow(fs, flags) end
            end
        end

        -- 第二趟：深墨字改写为主题文字色（与第一趟同作用域，诊断账本一并记在「统一字体」）。
        for i = 1, #DARK_INK_FONTS do
            local item = DARK_INK_FONTS[i]
            local fs = Skin:Need(item[1])
            if fs then RecolorInkFont(fs, item[2]) end
        end
    end)
end

local hooksInstalled = false

-- 清单#5：两趟全局滚动扫描之间的最小间隔（秒）。登录四趟（+1/+3/+6/+10）保留不动、
-- 只记时间戳；包加载补扫（ArtRescan）落在间隔内就跳过 —— LoD 突发不再把
-- EnumerateFrames 全量扫描一遍又一遍地触发。Async 切片与 cancel 守卫在 Skin 侧，不动。
local lastArtScan = 0

local function InstallHooks()
    if hooksInstalled then return end
    hooksInstalled = true

    -- Blizzard windows are load-on-demand: a pack that declared its addon is re-applied the moment that exact addon arrives; packs that declared nothing get ONE debounced pass per burst, so the login ADDON_LOADED burst collapses into a single re-skin.
    local loosePass = M:Debounce(function()
        for i = 1, #M.registry do
            local entry = M.registry[i]
            if not entry.addons then M:Apply(entry) end
        end
    end)

    -- LoD 包里的**匿名美术**（✕ / ↗↙ / 滚动条细把手）只有等这个包加载之后才存在于世界里：
    -- 登录那几趟全局扫描（+1/+3/+6/+10 秒）全都扫不到它们，于是一批 LoD 窗口的按钮一直是原样。
    -- ⇒ 每有 Blizzard UI 包加载就推迟 1 秒补扫一趟。`Async` 切片 + 重触发先取消，连扫几趟不会叠着跑；
    -- 1 秒的窗口把"同一个包拆成好几次 ADDON_LOADED"的突发合并成一趟（`C_Timer.After` 只排一条）。
    local rescanPending = false
    local function ArtRescan()
        if rescanPending then return end
        rescanPending = true
        C_Timer.After(1, function()
            rescanPending = false
            if not M.active then return end
            -- 清单#5：距上一趟（含登录四趟）不足 5 秒 ⇒ 跳过本趟包加载补扫。
            local now = GetTime() or 0
            if now - lastArtScan < 5 then return end
            lastArtScan = now
            if Skin.ScanScrollArrows then Skin:ScanScrollArrows() end
        end)
    end

    EventBus:Register("ADDON_LOADED", function(_, addonName)
        if not M.active then return end
        if type(addonName) == "string" then
            for i = 1, #M.registry do
                local entry = M.registry[i]
                if entry.addons and entry.addons[addonName] then
                    M:Apply(entry)
                end
            end
            -- Blizzard UI 包（`Blizzard_*`）：新窗口里的匿名按钮 / 滚动条要重扫才会被认出来。
            if addonName:sub(1, 9) == "Blizzard_" then ArtRescan() end
        end
        loosePass()
    end)

    -- Edit Mode / loading screens can rebuild chrome, so re-apply.
    -- Debounced for the same reason as the ADDON_LOADED burst above: PLAYER_ENTERING_WORLD fires on
    -- every loading screen and relog, and a full ApplyAll walks every panel's Strip.
    EventBus:Register("PLAYER_ENTERING_WORLD", M:Debounce(function()
        if not M.active then return end
        M:ApplyAll()
    end))

    -- The UI scale slider is the one input that invalidates the pixel model itself.  Media:Mult() reads
    -- the uiScale CVar, and every border edgeSize / inset and every SnapUnit length is derived from it,
    -- so without this the borders keep their old physical width while new widgets get the new one --
    -- two different border widths on screen at once.  This is the only place that reacts to it.
    -- Login catch-up.  The client frequently applies the UI scale AFTER the first frames are built,
    -- and our UI_SCALE_CHANGED listener may not be installed yet when that happens -- so the event
    -- never reaches us and the borders keep a grid computed from a stale CVar.  AishCore's PixelSnap
    -- documents the same race and re-snaps at 1s and 4s; these two passes close that window.
    -- Guarded to run once per session, not once per zone.
    local loginRescaled = false
    EventBus:Register("PLAYER_ENTERING_WORLD", function()
        if loginRescaled then return end
        loginRescaled = true
        if type(C_Timer) ~= "table" or type(C_Timer.After) ~= "function" then return end
        local function pass()
            if M.active then Widget:RefreshThemes(true) end
        end
        C_Timer.After(1, pass)
        C_Timer.After(4, pass)
        -- 滚动条细把手 / 上下箭头：ScrollBox 懒创建，多扫几遍兜底（只扫存在的帧）。
        local function scanScrolls()
            if M.active and Skin.ScanScrollArrows then
                lastArtScan = GetTime() or 0   -- 清单#5：登录四趟不受节流，只记时间戳
                Skin:ScanScrollArrows()
            end
        end
        C_Timer.After(1, scanScrolls)
        C_Timer.After(3, scanScrolls)
        C_Timer.After(6, scanScrolls)
        C_Timer.After(10, scanScrolls)
    end)

    EventBus:Register("UI_SCALE_CHANGED", M:Debounce(function()
        if not M.active then return end
        Widget:RefreshThemes(true)   -- re-derive edgeSize / insets, then re-tint
        M:ApplyAll()                  -- skin-layer plates are Widget:Theme'd, so this picks them up too
    end))
end

function M:Initialize()
    self.active = true
    InstallHooks()

    Skin:BeginRecord()
    self:ApplyFont()
    self:ApplyAll()
end

function M:SetEnabled(enabled)
    enabled = enabled and true or false

    if enabled then
        if self.active then return end
        self.active = true
        Skin:BeginRecord()
        self:ApplyFont()
        Skin:ShowAdded()
        self:ApplyAll()
    else
        self.active = false
        -- 关掉时若还有切片没跑完，先 Cancel：否则后半段会在 Rollback 之后把美术又涂回来。
        if applyAllJob then
            pcall(applyAllJob.Cancel)
            applyAllJob = nil
        end
        Skin:Rollback()
        Skin:HideAdded()
    end
end

-- Frame names are our own recall of the retail UI (never lifted from a reference addon, which may target another build); a guarded lookup fails silently, so `/mui skins diagnose` turns that silence into an exact list.
-- 优先读 `Skin:Need` 的账本 —— 那是**这个客户端上真实发生过的查找**。只有从没跑过的面板
-- （关着 / LoD 未到 / 选项没打开）才退回声明名单核一遍，两种情况分开报，别混成一个数。
-- 退回核对也走 `Skin:Need`：全仓只有这一个"确认对象存在"的入口，核过的名字同样进账。

--- 当场核对一份声明名单，返回（存在数, 缺失名列表）。
local function VerifyList(scope, names)
    local missing, found = {}, 0
    Skin.With(scope, function()
        for i = 1, #names do
            if Skin:Need(names[i]) then
                found = found + 1
            else
                missing[#missing + 1] = names[i]
            end
        end
    end)
    return found, missing
end

local function PrintVerified(key, names, applied)
    local found, missing = VerifyList(key, names)
    if #missing == 0 then
        local tone = applied and "88ff88" or "808080"
        ns:Print(("|c%s%s|r [%s] %d/%d 对象存在"):format(tone, applied and "✓" or "○", key, found, #names))
    else
        ns:Print(("|cffff6b6b✗|r [%s] %d/%d 存在，缺少: %s"):format(
            key, found, #names, table.concat(missing, ", ")))
    end
    return found, #missing
end

function M:Diagnose(onlyBad)
    if onlyBad then
        ns:Print("命中但不是框体的对象（会让 CreateFrame / GetRegions 抛的那一类）：")
        return Skin:ReportBad()
    end
    ns:Print("界面美化对象自检（按实际发生的查找）：")

    local totalFound, totalMissing = Skin:Report()

    for _, entry in ipairs(self.registry) do
        local names = entry.frames
        if names and #names > 0 and not Skin:HasScope(entry.key) then
            local found, missing = PrintVerified(entry.key, names, false)
            totalFound = totalFound + found
            totalMissing = totalMissing + missing
        end
    end

    -- 共享字体对象不属于任何窗口；全局字体开关没打开时也没有查找发生过，这里补核一遍。
    if not Skin:HasScope("统一字体") then
        local found, missing = PrintVerified("统一字体", FONT_OBJECTS, false)
        totalFound = totalFound + found
        totalMissing = totalMissing + missing
    end

    ns:Print(("合计 %d 存在 / %d 缺失。"):format(totalFound, totalMissing))
    if totalMissing > 0 then
        -- 缺失 ≠ 名字写错：登录当拍很大一块是 LoD 包还没加载 / 窗还没造出来，
        -- 名字本身没问题（实机"225 存在 / 227 缺失"，离线对撞后过半有名字可对上）。
        -- 所以先分清两种原因，再决定改不改名。
        ns:Print("缺失 ≠ 缺陷：分两种 —— ① 这客户端没这名字（要改名/摘掉）② 属 LoD 包或窗还没出生（开了那个窗再跑一次就会变成存在）。")
        ns:Print("要改名的那批，用「/mui compat find <片段>」在真客户端里扫真名，别照参考插件或记忆写。")
    end
end

--- `/mui skins templates [片段]`：模板库账本。
--- 不带参数：模板总数 / 有 skinAs 的条数 / Camelot 覆盖数 / 类型与 skinAs 分布；
--- 带片段：按模板名或 skinAs 子串匹配，回答"这个控件会被认成什么"。
--- 只读 `ns.TemplateDB`，不碰任何框，也不改识别结果。
function M:PrintTemplates(raw)
    local db = ns.TemplateDB
    if type(db) ~= "table" then
        ns:Print("模板数据库未加载：Templates.xml 必须排在 Skins.xml 之前（见 MonetUI.toc）。")
        return
    end

    local filter = string.match(raw or "", "^%s*templates?%s+(%S+)%s*$")
    if filter then
        filter = string.lower(filter)
        local names = {}
        for name, entry in pairs(db) do
            local skinAs = type(entry.skinAs) == "string" and entry.skinAs or ""
            if string.contains(string.lower(name), filter)
                or string.contains(string.lower(skinAs), filter) then
                names[#names + 1] = name
            end
        end
        table.sort(names)
        ns:Print(("模板库里匹配 \"%s\" 的：|cffffd100%d|r 条"):format(filter, #names))
        for i = 1, math.min(#names, 15) do
            local entry = db[names[i]]
            ns:Print(("  %s  →  %s%s"):format(
                names[i],
                tostring(entry.skinAs or "-"),
                entry.camelotOnly and "  (Camelot 覆盖)" or ""))
        end
        if #names > 15 then
            ns:Print(("  …另有 %d 条（用更长的片段缩小范围）"):format(#names - 15))
        end
        return
    end

    local total, mapped, camelot, matchable = 0, 0, 0, 0
    local byType, bySkinAs = {}, {}
    for _, entry in pairs(db) do
        total = total + 1
        local t = entry.type or "?"
        byType[t] = (byType[t] or 0) + 1
        if entry.skinAs then
            mapped = mapped + 1
            bySkinAs[entry.skinAs] = (bySkinAs[entry.skinAs] or 0) + 1
        end
        if entry.camelotOnly then camelot = camelot + 1 end
        -- 只有带指纹的条目会被 LookupTemplate 真正匹配（MatchFingerprints 对无指纹的条目直接返回 false）。
        if entry.fingerprints then matchable = matchable + 1 end
    end

    --- 按数量降序、同数量按名字升序（结果稳定，不会每次刷新顺序不同）。
    local function ranked(map)
        local list = {}
        for k, n in pairs(map) do list[#list + 1] = { k = k, n = n } end
        table.sort(list, function(a, b)
            if a.n ~= b.n then return a.n > b.n end
            return a.k < b.k
        end)
        return list
    end

    ns:Print(("模板库（运行时）：|cffffd100%d|r 条，|cffffd100%d|r 条带指纹（能被 LookupTemplate 匹配），|cffffd100%d|r 条映射到 skinAs，Camelot 覆盖 |cffffd100%d|r 条")
        :format(total, matchable, mapped, camelot))
    if matchable < total then
        ns:Print(("  注：%d 条没有指纹 —— 只登记了 type/skinAs，识别时不会被命中（生成文件里无指纹的模板多以注释保留）。")
            :format(total - matchable))
    end

    local types = ranked(byType)
    ns:Print("类型分布：")
    for i = 1, math.min(#types, 8) do
        ns:Print(("  %-12s %d"):format(types[i].k, types[i].n))
    end

    local mappedList = ranked(bySkinAs)
    if #mappedList > 0 then
        ns:Print("skinAs 分布：")
        for i = 1, math.min(#mappedList, 8) do
            ns:Print(("  %-14s %d"):format(mappedList[i].k, mappedList[i].n))
        end
        if #mappedList > 8 then
            ns:Print(("  …另有 %d 种"):format(#mappedList - 8))
        end
    end

    ns:Print("用法：/mui skins templates <片段> 按模板名 / skinAs 查映射。")
end

--- `/mui Skins <sub>`.  Returns false when the sub-command is unknown, so the slash handler can fall back to printing the usage line.
function M:HandleCommand(rest)
    local raw = rest or ""
    local sub = string.lower(raw)
    if sub == "diagnose bad" or sub == "diag bad" or sub == "probe bad" then
        self:Diagnose(true)
        return true
    end
    if sub == "diagnose" or sub == "diag" or sub == "probe" then
        self:Diagnose()
        return true
    end
    -- 模板库账本：不带参数看统计，带片段按名字 / skinAs 查映射。
    if string.find(sub, "^templates?") then
        self:PrintTemplates(raw)
        return true
    end
    -- 窗口"底"有几层：参数是窗口名（可再跟一个名字片段做过滤），**帧名大小写敏感**，
    -- 所以从原始参数里取、不能过 string.lower
    if string.find(sub, "^layers") then
        local name, filter = string.match(raw, "^%s*layers%s+(%S+)%s*(%S*)%s*$")
        if not name then
            ns:Print("用法：/mui skins layers <窗口名> [名字片段]，例如 /mui skins layers QuestFrame Bg")
        else
            Skin:ProbeLayers(name, filter)
        end
        return true
    end
    -- 只读探针：换皮覆盖面三档清点，实现在 DevTools；这里只开入口，皮肤层一个字节都不写。
    if sub == "closes" or sub == "inset" or sub == "arrows" then
        local DevTools = ns.GetModule and ns:GetModule("DevTools")
        if DevTools and type(DevTools.SkinsProbe) == "function" then
            DevTools:SkinsProbe(sub)
            return true
        end
        ns:DevPrint("DevTools 探针模块没加载（检查 Modules/Tools/Tools.xml）。")
        return true
    end
    -- 行钩子账本：挂了几颗、都是谁（弱键表，格子被宿主销毁就自己消失）。
    if sub == "rows" then
        local n, names = 0, {}
        for btn in pairs(rowHooked) do
            n = n + 1
            if #names < 12 then names[#names + 1] = Widget:FrameLabel(btn) end
        end
        ns:Print(("行钩子：%d 颗（`Set*` 内容变更即当场重涂）"):format(n))
        if n > 0 then ns:Print("  " .. table.concat(names, " · ") .. (n > 12 and " …" or "")) end
        return true
    end
    -- 机密尺寸自查：Backdrop 的尺寸算术只会在"宽/高读不出普通数字"的框上抛，这里点名。
    if sub == "secret" or sub == "secrets" then
        local bad, total = Widget:AuditSecretSizes()
        ns:Print(("机密尺寸自查：%d / %d 个主题框当前读不出尺寸"):format(#bad, total))
        for i = 1, math.min(#bad, 20) do ns:Print("  ! " .. bad[i]) end
        if #bad > 20 then ns:Print("  … 其余 " .. (#bad - 20) .. " 个未列出") end
        return true
    end
    return false
end

ns:Register("Skins", M)

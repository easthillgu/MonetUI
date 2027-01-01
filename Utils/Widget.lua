-- Utils/Widget.lua — widget factory: shared UI construction (the addon's private API).
-- Everything created here can be themed: Widget:Theme() registers the widget in a weak table, and every
-- registered widget is re-tinted when Core fires "MONETUI_THEME_CHANGED" -- the loose coupling modules rely on.

local ADDON_NAME, ns = ...


-- 旁表标记（见 Core.lua 的 ns:Mark）：Widget 也会套到**暴雪的**按钮上，写字段会把它们标脏，之后暴雪自己的安全调用就被拒。
local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end
local Color = ns.Color
local Media = ns.Media
local Math = ns.Math           -- Math.lua 在本文件之前加载（见 Utils.xml）
local EventBus = ns.EventBus
local Secrets = ns.Secrets      -- Secrets.lua 在本文件之前加载（见 Utils.xml）
local Scheduler = ns.Scheduler  -- Scheduler.lua 在本文件之前加载（见 Utils.xml）
local Fx = ns.Fx              -- Fx.lua 在 Scheduler 之后、本文件之前加载（见 Utils.xml）

-- ---------------------------------------------------------------------------
-- 轮询式 hover / 显隐观察（见 AGENTS.md「界面美化原则」）
-- **绝不在暴雪的框体上 HookScript**：写脚本槽等于给框体打上"被插件写过"的标记，它自己的脚本（如法术书
-- OnIconEnter → ClearOnBarHighlightMarks）之后就跑在污染环境里，把 ON_BAR_HIGHLIGHT_MARKS 写脏，动作按钮
-- 的高亮 / 显隐更新随之被拒。改成轮询：悬停问 frame:IsMouseOver()，按键状态也靠轮询 —— 不写字段、不铺遮挡层。

local Widget = {}

-- Skin:Rollback 的登记入口（Utils 在 Skin 之前加载，运行期取，不在加载期抓局部）。
local function SkinRecord(fn)
    if ns.Skin and type(ns.Skin.Record) == "function" then ns.Skin:Record(fn) end
end

--- 状态钩覆盖（EUI `ThumbWatcher` 同款：Enable / Disable / SetEnabled 三个入口都钩）。
--- 只给**我们自建**的控件用：暴雪对象钩方法槽 = 写字段 = 污染调用链（AGENTS 明禁）。
--- 回调必须只读状态 + 重涂我们自己的背板；钩本身是 post-call，卸载不了，所以回滚只关旗标。
--- 返回是否装成；任一入口失败都按失败处理，让调用方保留轮询兜底。
function Widget:StateHooks(frame, fn)
    if not frame or type(fn) ~= "function" or type(hooksecurefunc) ~= "function" then return false end
    local installed = Marked(frame, "stateHooks")
    if installed == fn then return true end
    if installed and installed ~= fn then return false end

    local active = true
    local function onState() if active then fn() end end
    local okAll = true
    for _, name in ipairs({ "Enable", "Disable", "SetEnabled" }) do
        if type(frame[name]) == "function" then
            local ok = pcall(hooksecurefunc, frame, name, onState)
            if not ok then okAll = false end
        end
    end
    if not okAll then
        -- 已挂上的那几个入口卸不掉：先停旗，避免"钩成功一半 + 轮询兜底"双份重涂。
        active = false
        return false
    end

    Mark(frame, "stateHooks", fn)
    SkinRecord(function() active = false; Mark(frame, "stateHooks", nil) end)
    return true
end

-- 主题参数常量：单点定义。bgAlpha **不**收进来：0.9/0.92/0.85/0.55/0.6/0.25 各按表面语义挑（面板 / 施法条 / 条底 / 按钮底）。
Widget.BORDER   = 1   -- 1px Monet 发丝边（框 / 条 / 牌 / 按钮的内嵌边）
-- 文字行与条顶边之间的空隙。单一来源（Nameplates / UnitFrames 都读它），别在调用点再写裸 3。
Widget.TEXT_GAP = 3

-- 弱键：自建框体被丢弃后条目跟着回收（以前是强引用，永不释放）。
local hoverWatch = setmetatable({}, { __mode = "k" })
--- showWatch 的定义在下面（ShowWatch 一节）；显隐事件通道要先引用它 ⇒ 前置声明。
--- （引用未声明的 local 会静默变全局 nil —— 本仓踩过这条，见 AGENTS「静态闸门抓不到」。）
local showWatch
--- 静止光标剪枝的"脏"旗（见 HoverPrune）。提前声明：限制换边处理器在它下面。
local hoverDirty = true
--- 悬停轮询里"这个框现在显示着吗"的缓存寿命（秒）。见 HoverPass。
--- **两路分开**（2026-12-04 拆段实测）：一次可见性读 = `CanBeAccessedInContext` + `IsVisible` 两个 pcall，
--- 而这段 pcall 占了 poll 段的大头（9.81s 里回调本体只有 1.7s）。
--- 2026-12-04 之后再加一档：登记时给**自建**框挂 `OnShow`/`OnHide`（只把缓存置过期，纯 Lua 赋值），
--- 常态读次数由 TTL 决定，事件只负责"该变的那一刻立刻变"。hover 的缓存只影响"框隐藏/出现"的识别
--- （变色回调每拍照跑，不受它影响），但悬停要跟手 ⇒ 只温和放大到 0.5；poll 是补染，放到 2 秒。
local HOVER_VIS_TTL = 0.5
local POLL_VIS_TTL = 2.0
--- 读出来是"藏着"的框，下一次复核间隔放大到 8 秒（2026-12-04 实机账本归因）：
--- poll 段每拍 0.87ms 仍是"每拍约 10 个框真读"的必然结果（2 秒 TTL × 5 拍/秒 = 10 拍轮完 100 框）。
--- 而登记进 poll 的框里**大多数长期是藏着的**（背包关着、各窗口没开），藏着的框不会自己变显示
--- （要变显示一定有 Show，能收到 OnShow 的自建框已被置过期；暴雪框由模块自己的 ShowWatch/补扫管）。
--- 所以"藏着"这一档可以懒：8 秒查一次，预期把每拍真读数压到 3 个以内。
local POLL_VIS_TTL_HIDDEN = 8.0
--- 挂上显隐事件的框（见 InstallVisHook）：变化会立刻把缓存置过期，所以常态复核可以放得很松。
--- 15 秒 / 30 秒意味着 poll 段每拍基本不用真读（100 个框 ÷ 30 拍 = 每拍 0.3 个）。
local POLL_VIS_TTL_HOOKED = 15.0
local POLL_VIS_TTL_HIDDEN_HOOKED = 30.0

--- 驱动循环遇到暂停中的框时用它替下监听表：状态照常推进，但一个回调都不跑。
local idleList = {}

--- 底衬"通透度"与边框收细系数：**真相在 Color.lua**（对比判定也读它们）。panel 0.60 / lost 0.42 / hover 0.55，
--- 大面积面不再接近全不透明；hover 的 alpha 差**不能**抹平：暗环境里它透出更亮的世界色、反而帮悬停拉开。
local SURFACE_FILL = Color.SURFACE_FILL
local SURFACE_BORDER = Color.SURFACE_BORDER

--- 订阅表的**快照**：回调里可能自己 `Widget:Unwatch`，`table.remove` 掉**正在遍历**的表 ⇒ 后面 `list[i]` 是 nil（11-14 实机）。
local function Snapshot(list)
    local out = {}
    for i = 1, #list do out[i] = list[i] end
    return out
end
-- 监听列表在登记/注销时才变化。缓存副本避免 hover 的 10Hz 热路径和同一
-- 框体的按键路径重复分配临时表；回调仍可安全地注销自己，dispatch 继续
-- 遍历旧快照，语义与 Snapshot 完全一致。
local function SnapshotState(st)
    local version = st.listVersion or 0
    if st.snapshotVersion ~= version then
        st.snapshot = Snapshot(st.list)
        st.snapshotVersion = version
    end
    return st.snapshot
end
local function Live(e)
    if e == nil then return false end
    if type(e) ~= "table" then return true end   -- ShowWatch 的列表存的是**函数**，没有 dead 标记
    return not e.dead
end

--- 驱动循环用的键快照：回调里 `Widget:Unwatch` 可能把**当前这个键**删掉，而 `pairs` 在删除后继续 `next()` 会抛
--- "invalid key to 'next'"（Lua 5.1）。按"订阅表版本号"缓存，只有登记 / 注销时才重建（11-27 实机：每拍重建累计 2.57s）。
local keyCache = setmetatable({}, { __mode = "k" })
local keyVersion = 0
local function BumpKeys() keyVersion = keyVersion + 1 end
local function Keys(map)
    local c = keyCache[map]
    if c and c.version == keyVersion then return c.list end
    -- 弱值：订阅表本身已经是弱键，键快照不能反过来强引用同一个框。
    local out = setmetatable({}, { __mode = "v" })
    for k in pairs(map) do out[#out + 1] = k end
    if not c then
        c = {}
        keyCache[map] = c
    end
    c.version, c.list = keyVersion, out
    return out
end

--- 读一个框的可见性。本客户端有**forbidden 对象**（被接管的安全框、战斗里的受保护框）：对它们调 `IsVisible` 会抛
--- "Attempt to access forbidden object from code tainted by an AddOn"，而三个轮询每拍都要读一次（实机一个框刷了 2087 条）。
--- 第二个返回值 `readable` 为 false 时调用方这一拍**什么都不要做**（回调全是对这个框的写入，跑一次只是多一条拦截）。
local forbidWarned
local PAUSE_RETRY = 5
local function FrameLabel(frame)
    local name
    local Secrets = ns.Secrets
    local okName, n = pcall(function() return frame.GetName and frame:GetName() end)
    if okName and type(n) == "string" and not (Secrets and Secrets.IsSecret(n)) then name = n end
    if not name then
        local okP, parent = pcall(function() return frame.GetParent and frame:GetParent() end)
        if okP and parent and parent ~= frame then
            local okN, pn = pcall(function() return parent.GetName and parent:GetName() end)
            if okN and type(pn) == "string" and not (Secrets and Secrets.IsSecret(pn)) then
                name = pn .. " 的子框"
            end
        end
    end
    -- 连父框也没名字（暴雪大量控件是匿名 CreateFrame）时至少报对象类型："ScrollFrame（无名）"一眼就知道是谁家的。
    if not name then
        local okT, kind = pcall(function() return frame.GetObjectType and frame:GetObjectType() end)
        if okT and type(kind) == "string" and not (Secrets and Secrets.IsSecret(kind)) then
            name = kind .. "（无名）"
        end
    end
    return name
end

--- 框的名字要**趁还能读的时候**记下来：变 forbidden 之后连 `GetName` 都会抛，那时告警只能报"无名框"；三个轮询登记时各问一次。
local frameLabels = setmetatable({}, { __mode = "k" })
local function labelOf(frame)
    local known = frameLabels[frame]
    if known then return known end
    local label = FrameLabel(frame)
    if label then frameLabels[frame] = label end
    return label
end

--- 客户端给的**正规前置问法**：我这个上下文能不能访问这个对象（`CanBeAccessedInContext()`，无参、返回 bool，答案本身可以是机密值）。
--- 比"调一次 `IsVisible` 看抛不抛"高一级：临时的光环限制**不置 ordinary forbidden 旗**，只在这里答 false —— 那种框走老判据会一直"可读"。
--- @return boolean|nil true=可访问 · false=不可访问 · nil=问不出来（没有此方法 / 答案机密）
local function ContextAccess(frame)
    if type(frame) ~= "table" then return nil end
    if type(frame.CanBeAccessedInContext) == "function" then
        local ok, allowed = pcall(frame.CanBeAccessedInContext, frame)
        if ok and type(allowed) == "boolean" and not Secrets.IsSecret(allowed) then
            return allowed
        end
        return nil        -- 问不出来（含答案是机密）：不许把"读不懂"当成"不能访问"
    end
    if type(frame.IsForbidden) == "function" then
        local ok, denied = pcall(frame.IsForbidden, frame)
        if ok and denied == true then return false end
    end
    return nil
end

--- 这个框是不是**根本读不了**（forbidden）：先问客户端（`ContextAccess`），问不出来才退回老判据 —— 调 `IsVisible` 抛不抛。
--- 注意"读不到名字"不能当判据：暴雪大量控件本来匿名，算成 forbidden 会让告警永远指错对象。
local function Forbidden(frame)
    if type(frame) ~= "table" or type(frame.IsVisible) ~= "function" then return true end
    local access = ContextAccess(frame)
    if access ~= nil then return not access end
    return not pcall(frame.IsVisible, frame)
end

--- 报名字（无名时返回"无名框"）。皮肤模块的告警也走这里，别再各自 `frame:GetName()`。
function Widget:FrameLabel(frame)
    return labelOf(frame) or "无名框"
end

--- 交给我们轮询 / 换肤之前先问一句：这个框读得出来吗？`EnumerateFrames` 会把这个客户端里**所有**帧都给我们，包括 forbidden 对象。
function Widget:Readable(frame)
    return not Forbidden(frame)
end

--- `GetChildren` / `GetRegions` 返回的是**多返回值**：`pcall(frame.GetChildren, frame)` 只能接到第一个子框，随后 `#userdata` 会抛。
local function captureChildren(frame)
    return { frame:GetChildren() }
end
local function captureRegions(frame)
    return { frame:GetRegions() }
end

function Widget:ChildrenOf(frame)
    if not frame or type(frame.GetChildren) ~= "function" then return false, nil end
    local ok, kids = pcall(captureChildren, frame)
    if not ok then return false, nil end
    return true, kids
end

--- 同 ChildrenOf：返回 `ok, regions`。forbidden 对象 / 方法缺失时给 `false, nil`，调用方自己决定兜底。
function Widget:RegionsOf(frame)
    if not frame or type(frame.GetRegions) ~= "function" then return false, nil end
    local ok, regions = pcall(captureRegions, frame)
    if not ok then return false, nil end
    return true, regions
end

-- 2027-01-01 性能对齐（复用缓冲版）：`{ frame:GetRegions() }` / `ChildrenOf` 每调一次就是一张新表
-- （外加捕获用的闭包）。FadeChrome / WalkFrames 这类"每 2 秒扫整棵窗子树"的路径上，单窗就是几百次
-- 分配 —— 全部落进 GC 账。这里把结果写进调用方给的 `out`（按深度复用的 scratch），返回有效条数。
-- 约定：`out.n` 记有效长度，**超出的旧槽位在这里清掉**，别让 scratch 表替我们常驻框体引用。
-- 语义与 RegionsOf/ChildrenOf 一致：方法缺失 / pcall 抛 ⇒ 返回 0（调用方不需要 ok 分支）。
local grabTarget, grabCount
local function StashResults(...)
    local out = grabTarget
    local n = select("#", ...)
    for i = 1, n do out[i] = select(i, ...) end
    grabCount = n
end
local function GrabRegions(frame)
    StashResults(frame:GetRegions())
end
local function GrabChildren(frame)
    StashResults(frame:GetChildren())
end
local function CollectInto(frame, out, grabber)
    if type(out) ~= "table" then return 0 end
    local oldN = out.n or 0
    local prevTarget, prevCount = grabTarget, grabCount
    grabTarget, grabCount = out, 0
    local ok = pcall(grabber, frame)
    local n = ok and grabCount or 0
    grabTarget, grabCount = prevTarget, prevCount
    for i = n + 1, oldN do out[i] = nil end
    out.n = n
    return n
end

--- 把 `frame:GetChildren()` 写进 `out[1..n]`，返回 n（0 = 读不出 / 方法缺失）。不新分配表。
function Widget:ChildrenInto(frame, out)
    if not frame or type(frame.GetChildren) ~= "function" then return 0 end
    return CollectInto(frame, out, GrabChildren)
end

--- 把 `frame:GetRegions()` 写进 `out[1..n]`，返回 n（0 = 读不出 / 方法缺失）。不新分配表。
function Widget:RegionsInto(frame, out)
    if not frame or type(frame.GetRegions) ~= "function" then return 0 end
    return CollectInto(frame, out, GrabRegions)
end

-- ---------------------------------------------------------------------------
-- 子树豁免 + 帧归属（EllesmereUI BlizzardSkin 的 `ExemptWalk` / `IsForeignFrame` 同款机制）
--
-- 我们的美化是**轮询式**的：不停暴雪的框（AGENTS 禁令），靠每 0.5 秒对整棵窗子树递归补扫。
-- 于是有两类节点是纯亏的：
--   ① 内容是"画面"的子树（模型预览 / 场景）：几百个池化帧里一个可换肤控件都没有；
--   ② 别家插件挂进暴雪窗口的子树：扫到了也只会把别人的观感改坏。
-- Ellesmere 用两个机制把这两类整棵摘掉，我们照机制、不照代码：判据全走暴雪 API ——
-- `GetObjectType`（类型）、`issecurevariable`（**读污染但不扩散**）、`IsForbidden`（读不读得出来）。
-- 结论一律进弱旁表（弱键），绝不往暴雪对象写字段（那是本仓四个污染判例的起点）。

--- 画面类框：子件（贴图 / 模型 / 场景光）全是引擎画的，永远不会长出三切按钮 / 滚动条 /
--- 输入框 / 下拉 / 翻页钮。**按类型认，不按名字**：窗口名各客户端（含时光服）不一样，类型是稳定信号。
local CONTENT_TYPES = {
    PlayerModel = true,
    DressUpModel = true,
    ModelScene = true,
    Model = true,
}

--- 豁免树：按框弱键。命中即整棵跳过 —— 不进、不回调、不递归。
local walkExempt = setmetatable({}, { __mode = "k" })

--- 把一个子树标成"纯内容，别再扫"。调用方负责确认它里面没有可换肤控件（Ellesmere 的红线同款）。
function Widget:ExemptWalk(frame)
    if type(frame) == "table" then walkExempt[frame] = true end
end

function Widget:IsWalkExempt(frame)
    return walkExempt[frame] == true
end

--- 这个对象是不是画面类（模型 / 场景）。`kind` 可传已读到的 `GetObjectType` 结果，省一次调用。
function Widget:IsContentFrame(frame, kind)
    if kind == nil then
        if type(frame) ~= "table" or type(frame.GetObjectType) ~= "function" then return false end
        local ok, got = pcall(frame.GetObjectType, frame)
        if not ok then return false end
        kind = got
    end
    return type(kind) == "string" and CONTENT_TYPES[kind] == true
end

--- 归属判定结果缓存：`"ours" | "blizzard" | "addon" | "unknown"`。无名的池化行一律 `"unknown"`
--- （它们本来就是暴雪的，缓存下来就不再逐拍重问名字）。
local frameOwner = setmetatable({}, { __mode = "k" })
--- 我们自己造的框（`CreateFrame` 出来的）。**白名单的意义**：我们造的框引用天然是脏的，
--- 按归属判定会被当成别家插件 —— 建框那一刻登记进来，才不会把自己刚挂的底衬摘出扫描范围。
local ownFrames = setmetatable({}, { __mode = "k" })

function Widget:Own(frame)
    if type(frame) ~= "table" then return frame end
    ownFrames[frame] = true
    frameOwner[frame] = "ours"
    return frame
end

--- 这个框是不是我们自己建的（显隐事件通道只给自建框挂脚本槽；暴雪框挂 = 污染，见 AGENTS）。
function Widget:IsOwnFrame(frame)
    return type(frame) == "table" and ownFrames[frame] == true
end
local function SecureVar(...)
    if type(_G.issecurevariable) ~= "function" then return nil end
    local ok, secure = pcall(_G.issecurevariable, ...)
    if not ok or type(secure) ~= "boolean" then return nil end
    return secure
end

--- 这个框是谁的（Ellesmere `IsForeignFrame` 同款判据，只读不写）：
--- 暴雪的安全代码给自己的框留下的是**安全引用**（具名框的全局槽 / 父框上指向它的键位），
--- 任何插件造的框留下的一定是**脏引用**。`issecurevariable` 读这个污染而**不扩散**，判定无副作用。
--- @param deep boolean 无名框要不要再翻一遍父框键位（一次扫描，结论缓存；只给扫描根用）
--- @return "ours"|"blizzard"|"addon"|"unknown"
function Widget:FrameOwner(frame, deep)
    local known = frameOwner[frame]
    if known then return known end
    if ownFrames[frame] then frameOwner[frame] = "ours" return "ours" end
    if type(frame) ~= "table" then return "unknown" end

    -- ① 具名框：全局槽指回自己 ⇒ 谁登记了这个名字，就是谁造的。
    local okName, name = pcall(frame.GetName, frame)
    if okName and type(name) == "string" and name ~= "" and not Secrets.IsSecret(name) then
        -- **先按名字认自己的脸**（我们的框统一叫 MonetUI*）：再去读 `issecurevariable` 就会读到
        -- 我们自己写脏的全局槽，客户端会往 taint.log 记一条（2026-12-04 实测 `MonetUILfgGlyph`，
        -- 1210 字节，来源正是下面那次 SecureVar）。这不是本轮 HookScript 引起的，但既然看见了就顺手清掉。
        if name:sub(1, 7) == "MonetUI" then
            frameOwner[frame] = "ours"
            return "ours"
        end
        if rawget(_G, name) == frame then
            local secure = SecureVar(name)
            if secure ~= nil then
                local owner = secure and "blizzard" or "addon"
                frameOwner[frame] = owner
                return owner
            end
        end
    end

    -- ② 无名框（列表池的行）：默认按暴雪家处理 —— 别家插件挂进窗口的框绝大多数是具名的，
    -- 深扫没必要为这条边界付"逐拍翻父表"的钱。`deep` 只给扫描根用一次。
    if deep then
        local okP, parent = pcall(frame.GetParent, frame)
        if okP and type(parent) == "table" then
            local secureRef, insecureRef = false, false
            pcall(function()
                for k, v in pairs(parent) do
                    if type(k) == "string" and v == frame and not Secrets.IsSecret(v) then
                        local secure = SecureVar(parent, k)
                        if secure == true then secureRef = true break end
                        if secure == false then insecureRef = true end
                    end
                end
            end)
            if insecureRef then frameOwner[frame] = "addon" return "addon" end
            if secureRef then frameOwner[frame] = "blizzard" return "blizzard" end
        end
    end

    frameOwner[frame] = "unknown"
    return "unknown"
end

--- 扫描时要不要跳过这个子树：**别家插件的框**。
--- 开关留着（`Widget.skipForeign = false` 可整体关掉），排查观感问题时不改代码就能回退。
Widget.skipForeign = true

function Widget:IsForeignFrame(frame)
    if not self.skipForeign then return false end
    if ownFrames[frame] then return false end
    return self:FrameOwner(frame) == "addon"
end

--- 深度受限地遍历子框：对每个子框调用 `fn(child, depth)`，返回访问过的帧数（root 本身不算）。
--- 某个分支取不到子件（forbidden / 没有 GetChildren）就停在那条分支，不抛。
--- 豁免子树与别家插件的子树**整棵不进**（不回调用方、不递归）：省掉的是"几百个节点逐个问类型
--- + 每个节点一次 GetChildren"。这两个判定都是 O(1) 表查（结论一次成形、弱键缓存）。
--- 需要同时看 region / 可见性 / carry 的遍历（Skin:WalkFrames、Forever）各有语义，别硬套这一层。
function Widget:WalkChildren(root, maxDepth, fn)
    if not root or type(maxDepth) ~= "number" or type(fn) ~= "function" then return 0, 0 end
    local visited, skipped = 0, 0
    local walk
    walk = function(node, depth)
        if depth > maxDepth then return end
        local ok, kids = self:ChildrenOf(node)
        if not ok or type(kids) ~= "table" then return end
        for i = 1, #kids do
            local child = kids[i]
            if walkExempt[child] or self:IsForeignFrame(child) then
                skipped = skipped + 1
            else
                visited = visited + 1
                fn(child, depth)
                walk(child, depth + 1)
            end
        end
    end
    walk(root, 1)
    return visited, skipped
end

--- "谁把这个框交给了我们轮询"：只能在**登记那一刻**记下来（驱动每拍都是同一个 OnUpdate，栈里没线索；框一旦 forbidden
--- 连名字都读不出）。登记时取**调用点那一行**（多行栈会被加载输出顶出聊天框），真出事时跟告警一起报。
local frameOrigins = setmetatable({}, { __mode = "k" })
local function Origin(src, frame)
    if frameOrigins[frame] then return end
    local at = "?"
    if type(_G.debugstack) == "function" then
        local trace = (_G.debugstack(3, 1, 1) or "?"):gsub("Interface[/\\]AddOns[/\\]MonetUI[/\\]", "")
        at = string.ltrim(trace, " \t\r\n\v\f")
    end
    frameOrigins[frame] = ("%s · %s"):format(src, at)
end

local function OriginOf(frame)
    return frameOrigins[frame] or "登记点未知"
end

--- "读不出来"这一支的告警（每框一次）：归因两种 —— 客户端答"当前上下文不能访问"（临时光环 / 受限窗口，脱战自好）vs 调 `IsVisible` 直接抛（真 forbidden）。
local function Unreadable(frame, src, byClient)
    forbidWarned = forbidWarned or setmetatable({}, { __mode = "k" })
    if not forbidWarned[frame] then
        forbidWarned[frame] = true
        ns:Print(("|cffffa940轮询读不到可见性|r：%s（%s · 驱动 %s），暂停它的轮询，%d 秒复检一次。登记点：%s")
            :format(labelOf(frame) or "无名框",
                    byClient and "客户端答不可访问" or "forbidden 对象",
                    src or "?", PAUSE_RETRY, OriginOf(frame)))
    end
    return false, false
end

local function Visible(frame, src)
    -- 客户端答"这个上下文访问不了"就到此为止：再调 `IsVisible` 只会拿到机密布尔、被下面当成"显示着"放回去。
    if ContextAccess(frame) == false then return Unreadable(frame, src, true) end

    local ok, value = pcall(frame.IsVisible, frame)
    if ok then
        -- 受限环境里 `IsVisible` 返回**机密布尔**，真值测试直接抛（11-01 实机：光环按钮进 PollWatch 后一次刷 225 条）。
        -- 这里按"**显示着**"处理而非"读不出来"：pcall 失败那条才是真读不到；按藏了处理会让 PollWatch 永远跳过它（而那正是战斗中）。
        if Secrets.IsSecret(value) then return true, true end
        return value and true or false, true
    end

    return Unreadable(frame, src, false)
end

--- 带暂停的可见性读（三个驱动都走这里）：读不出来就挂起 PAUSE_RETRY 秒，期间一次都不碰，期满再真读一次。
--- 为什么不直接摘掉：模块用旁表标记去重，条目没了标记还在，这个框就永远没人管；"读不到"多半是战斗中临时受限，脱战自好。
local pausedUntil = setmetatable({}, { __mode = "k" })
local function VisibilityOf(frame, src)
    local untilTime = pausedUntil[frame]
    if untilTime then
        if GetTime() < untilTime then return false, false end
        pausedUntil[frame] = nil          -- 到复检点：这一拍真读一次
    end
    local shown, readable = Visible(frame, src)
    if readable then return shown, true end
    pausedUntil[frame] = GetTime() + PAUSE_RETRY
    return false, false
end

--- poll 的可见性缓存：与 hover / show 同口径 0.3s。12-04 归因证实框架每拍开销的大头是
--- VisibilityOf 的两次 pcall；poll 默认 0.2s 一拍 ⇒ 缓存后读次数减半以上。
local pollVis = setmetatable({}, { __mode = "k" })

--- 受限窗口换边（进战斗 / 脱战 / 地图 / 聊天锁定…）时把暂停中的框全部放行，下一拍按各自 TTL 自然复核。
--- **不清 pollVis**（2026-12-04 实机账本）：以前这里把整本可见性缓存清掉，于是换边后第一拍要把所有登记框
--- 各真读一次（两次 pcall/框）—— 副本里一分钟好几次换边，`控件:poll段` 的单拍峰值就是 38.8ms 这个东西，
--- 平均每拍也被它抬到 0.99ms（TTL 2.0 等于没设）。代价：换边后可见性判断最多旧 2 秒，可接受。
ns.EventBus:Register("MONETUI_RESTRICTION_CHANGED", function()
    for frame in pairs(pausedUntil) do pausedUntil[frame] = nil end
    hoverDirty = true     -- 受限前后悬停状态会翻转：下一拍全量复核（hover 那条只看光标，成本极低）
end)

--- 现在哪些框被暂停了 + 各自是谁登记的（`/mui restrict` 用）：告警每框只印一条、很快被聊天顶掉，这本账一直在。
function Widget:PrintStalled()
    local n = 0
    for frame, untilTime in pairs(pausedUntil) do
        n = n + 1
        ns:Print(("  %d. %s · 登记点 %s · %0.1f 秒后复检"):format(
            n, labelOf(frame) or "无名框", OriginOf(frame),
            math.max(0, (untilTime or 0) - (GetTime() or 0))))
    end
    if n == 0 then ns:Print("  （没有）") end
    return n
end

local function MouseOver(frame)
    -- 本客户端没有 MouseIsOver / GetMouseFocus（实测都是 nil），但有 frame:IsMouseOver()（先 frame 方法，再全局函数）。
    -- **`IsMouseOver` 受限时返回机密布尔**（11-06 实机：`over and true` 抛 ×14）：先 `IsSecret`，机密就当作"这一拍读不出来"往下退。
    local okFrame, over = pcall(frame.IsMouseOver, frame)
    if okFrame and not Secrets.IsSecret(over) then return over and true or false end
    if _G.MouseIsOver then
        local ok, value = pcall(_G.MouseIsOver, frame)
        if not ok or Secrets.IsSecret(value) then return false end
        return value and true or false
    end
    local focus = _G.GetMouseFocus and _G.GetMouseFocus()
    local guard = 0
    while focus and guard < 32 do
        if focus == frame then return true end
        focus = focus.GetParent and focus:GetParent()
        guard = guard + 1
    end
    return false
end

--- 批处理命中：每拍取一次 GetMouseFoci()（返回普通 region 表、不是机密；run 探针实测），
--- 用暴雪自己的 DoesAncestryIncludeAny 判"框在焦点父链上"，替代逐框 IsMouseOver pcall。
--- 焦点里有 forbidden region 时 GetParent 可能抛 ⇒ 整个判定 pcall 包住，失败退回逐框 MouseOver。
--- 机密布尔绝不能做 `inside and ...` 真值判断（直接抛错中断整趟 HoverPass ⇒ 后面框的 leave 全丢），
--- 先过 IsSecret，机密就退回带保护的 MouseOver 逐框判。
local function FociMouseOver(foci, frame)
    if type(foci) ~= "table" or #foci == 0 then return MouseOver(frame) end
    if type(_G.DoesAncestryIncludeAny) == "function" then
        local ok, inside = pcall(_G.DoesAncestryIncludeAny, frame, foci)
        if ok and not Secrets.IsSecret(inside) then return inside and true or false end
    end
    return MouseOver(frame)
end

--- 三路 watch 的**单一驱动**（2026-12-04 合并）：hover(100ms) / show(200ms) / poll(100ms) 原来是三个独立订阅，
--- 每拍各自 `GetTime()`、各走一次 `Keys`、各付一次 Scheduler 的 acc 记账与 pcall。现在只有一路 100ms 订阅，
--- 一次 `GetTime()` 给三段共用，show 用绝对到期时间（`showDue`）隔拍跑。
--- 语义保持：暂停旗（VisibilityOf）、键快照（Keys）、回调快照（Snapshot / pollSnap）、登记点账全不动。
local WATCH_TICK_MS = 100
local SHOW_PERIOD = 0.2
--- poll 段的节拍。全仓所有 `PollWatch` 的间隔最小就是 0.2 秒（0.2 / 0.25 / 0.5 / 1 / 2，
--- 没有比 0.2 更小的登记），而驱动是 100ms ⇒ 原来有一半的拍子必然"没有任何回调到期"，
--- 却照样把 pollWatch 整个遍历一遍（2026-12-04 拆段实测：9.81s / 14570 次，占轮询 56%）。
--- 改成隔拍跑：精度不变（最小间隔 0.2），遍历次数直接减半。
local POLL_PERIOD = 0.2
local watchId = nil
local showDue = 0
local pollDue = 0
local EnsureWatchDriver   -- 前置声明：三路登记函数都在它前面定义（引用未声明的 local 会静默变全局 nil）
local StopWatchDriver

--- 显隐事件通道（2026-12-04）：登记时给框挂 `OnShow` / `OnHide`，回调只把该框的可见性缓存**置过期**
--- （三张表的赋值，纯 Lua；不读暴雪状态、不写任何全局表）。
--- 参考 EllesmereUIBlizzardSkin 的 `frame:HookScript("OnShow", Recheck)`（EUI 27 个 lua 里 301 处 HookScript），
--- 这里按**形状**放行，只挂装饰框：
---   ✗ `IsProtected()` 的框（动作条按钮 / 单位框体 / 战斗中受限框）
---   ✗ 引擎生产件（动作条 / 姓名板 / 光环 / 团队框：它们的产物会带着我们的执行环境跑）
---   ✗ forbidden / 读不出的框
--- 其余（页签、下拉、物品格、滚动条外壳、窗口本体）一律挂。
--- 仍保留 TTL 兜底：`IsVisible` 含父链，父框隐藏时子框**收不到** OnHide ⇒ 事件只能当加速器。
local visHooked = setmetatable({}, { __mode = "k" })

--- **不要在这里"置过期"**（2026-12-04 第二轮实机判例）：打开地图 / 背包那一下，暴雪会给几百个
--- 子框批量 Show，每个都发 OnShow ⇒ 每个都把缓存置过期 ⇒ 下一拍集中真读，`poll段` 单拍 30ms。
--- 事件自己就带着答案：OnShow ⇒ 这个框的自身标志已经是 true；OnHide ⇒ 一定是 false。
--- 所以直接**写值**，一个框一次表写，O(1)，风暴消失。父链隐藏的例外交给 TTL（15/30 秒）兜底纠正。
local function PollMarkShown(frame, shown)
    local now = GetTime() or 0
    local ttl = shown and POLL_VIS_TTL_HOOKED or POLL_VIS_TTL_HIDDEN_HOOKED
    local v = pollVis[frame]
    if v then
        v.shown, v.readable, v.untilTime = shown, true, now + ttl
    else
        pollVis[frame] = { shown = shown, readable = true, untilTime = now + ttl }
    end
end

--- show / hover 两路仍置过期：show 要判"从隐藏变显示"的上升沿、hover 要判光标，两者都不能拿事件当答案。
local function VisOnShow(frame)
    PollMarkShown(frame, true)
    local sw = showWatch and showWatch[frame]
    if sw then sw.visUntil = 0 end
    local st = hoverWatch[frame]
    if st then st.visUntil = 0 end
    hoverDirty = true
end

local function VisOnHide(frame)
    PollMarkShown(frame, false)
    local sw = showWatch and showWatch[frame]
    if sw then sw.visUntil = 0 end
    local st = hoverWatch[frame]
    if st then
        st.visUntil = 0
        -- 事件化 hover 的框（HoverPass 的 hooked 分支）不读可见性：框 Hide 而不发 OnLeave 时
        -- inside 会冻在 true。记一个可疑离开，下一拍 MouseOver 复核落定（隐藏框必 false），
        -- 顺带停掉 DrivePress（只在 inside 的框上跑）。注意这只覆盖「框自身被 Hide」：
        -- 父窗口关掉时子框收不到 OnHide（:522 判例），那一路靠 HoverPass 的 inside 快复核
        -- （HOVER_INSIDE_RECHECK）兜底。未挂 hover 钩子的框不理这个字段，行为不变。
        st.leaveAt = GetTime() or 0
    end
    hoverDirty = true
end

--- 引擎生产件 / 受保护件：脚本槽绝不碰（AGENTS 污染模型的三条实机判例都栽在这类框上）。
local HOOK_DENY = {
    "^ActionButton", "^MultiBar", "^MainActionBar", "^MainMenuBar", "^PetActionButton",
    "^NamePlate", "^CompactUnitFrame", "^TargetFrame", "^FocusFrame",
    "^PartyMemberFrame", "^Raid", "^BuffButton", "^DebuffButton", "^AuraButton",
    -- 暴雪的冷却管理器（Essential / Utility / BuffIcon / BuffBar CooldownViewer 及它们的
    -- CooldownViewerItemFrame 池）。2026-12-06 实机判例：给这四块挂 OnShow/OnHide 之后，
    -- 它们自己的 UNIT_AURA 回调全部以 MonetUI 的名义执行（红色原文：
    -- `attempted to index a table that cannot be accessed while tainted (execution tainted by
    -- 'MonetUI')` / `GetUnitAuras(): Auras cannot be accessed when secret`），3 分钟 10 条。
    -- 它和姓名板驱动框是同一类：**自己 pool 出 itemFrame** 的引擎生产件，碰一次整族都脏。
    "^%a*CooldownViewer",
}

--- 这个框的脚本槽能不能写我们的函数。整个判断包在 pcall 里：`GetName` 可能返回机密串，
--- 拿它做 `string.find` 属于"运算"，受限期会抛（AGENTS：机密串类型检查判不出来）。
local function HookAllowed(frame)
    if Widget:IsOwnFrame(frame) then return true end
    if not Widget:Readable(frame) then return false end
    local okAll, allowed = pcall(function()
        local okP, prot = pcall(frame.IsProtected, frame)
        if okP and prot then return false end
        local okN, nm = pcall(frame.GetName, frame)
        if okN and type(nm) == "string" then
            for i = 1, #HOOK_DENY do
                if nm:find(HOOK_DENY[i]) then return false end
            end
        end
        return true
    end)
    return okAll and allowed or false
end

-- ---------------------------------------------------------------------------
-- 统一受控 post-hook（2026-12-08 作者放开非保护暴雪框后的唯一入口）
-- 只钩 `Set*` 外观方法，不钩 Update*/Setup*/驱动/池/管理器；准入走 HookAllowed。
-- 钩子里**什么都不做**，只排 C_Timer.After(0)：12-08 RowRepaint 实机判例中，钩子体
-- 站在暴雪那次 Set* 的机密栈里做尺寸算术会抛 secret 比较。重涂在下一拍以自己的环境跑。
local hookEntries  = setmetatable({}, { __mode = "k" })  -- obj -> { entry, ... }
local hookMethods  = setmetatable({}, { __mode = "k" })  -- obj -> method -> { entry, ... }
local hookApplying = setmetatable({}, { __mode = "k" })  -- obj -> 重涂中计数（防自触发递归）
local hookPending  = setmetatable({}, { __mode = "k" })  -- entry -> true（同一次更新连发合并）

--- 给 obj 的若干 `Set*` 方法挂外观 post-hook。返回是否装成（失败时调用方保留轮询兜底）。
--- fn 在下一拍以 obj 为唯一实参调用；fn 内只写外观、不比机密值，模块开关自己守。
function Widget:HookAppearance(obj, methods, fn)
    if not obj or type(obj) ~= "table" or type(fn) ~= "function" then return false end
    if type(hooksecurefunc) ~= "function" or not HookAllowed(obj) then return false end

    local list = type(methods) == "table" and methods or { methods }
    local entries = hookEntries[obj]
    if not entries then entries = {}; hookEntries[obj] = entries end
    local entry
    for i = 1, #entries do
        if entries[i].fn == fn then entry = entries[i] break end
    end
    if not entry then
        entry = { fn = fn, active = true }
        entries[#entries + 1] = entry
        -- 钩子不可摘：回滚只关旗，轮询与旁表仍在，重开窗口再登记时复用同一条。
        SkinRecord(function() entry.active = false end)
    elseif not entry.active then
        entry.active = true   -- 回滚后再次 Apply 要复用同一条钩，不能 permanently 停掉
    end

    local byMethod = hookMethods[obj]
    if not byMethod then byMethod = {}; hookMethods[obj] = byMethod end
    local any = false
    for i = 1, #list do
        local name = list[i]
        if type(name) == "string" and type(obj[name]) == "function" then
            local cbs = byMethod[name]
            if not cbs then
                cbs = {}
                byMethod[name] = cbs
                local function dispatch()
                    if hookApplying[obj] then return end
                    if ns.Skins and ns.Skins.active == false then return end
                    if type(ns.IsRestricted) == "function" and ns:IsRestricted() then return end
                    local after = _G.C_Timer and _G.C_Timer.After
                    if type(after) ~= "function" then return end
                    for j = 1, #cbs do
                        local e = cbs[j]
                        if e.active and not hookPending[e] then
                            hookPending[e] = true
                            local okSchedule = pcall(after, 0, function()
                                hookPending[e] = nil
                                if not e.active then return end
                                hookApplying[obj] = (hookApplying[obj] or 0) + 1
                                pcall(e.fn, obj)
                                hookApplying[obj] = hookApplying[obj] - 1
                                if hookApplying[obj] <= 0 then hookApplying[obj] = nil end
                            end)
                            if not okSchedule then hookPending[e] = nil end
                        end
                    end
                end
                if not pcall(hooksecurefunc, obj, name, dispatch) then
                    byMethod[name] = nil
                else
                    any = true
                end
            end
            if byMethod[name] then
                local found = false
                for j = 1, #cbs do
                    if cbs[j] == entry then found = true break end
                end
                if not found then cbs[#cbs + 1] = entry end
            end
        end
    end
    return any
end

--- 挂一次（每框）。不满足 HookAllowed / 没有 HookScript 就静默退回纯 TTL —— 行为不变。
local function InstallVisHook(frame)
    if visHooked[frame] then return true end
    if type(frame) ~= "table" or type(frame.HookScript) ~= "function" then return false end
    if not HookAllowed(frame) then return false end
    local ok1 = pcall(frame.HookScript, frame, "OnShow", VisOnShow)
    local ok2 = pcall(frame.HookScript, frame, "OnHide", VisOnHide)
    if ok1 and ok2 then
        visHooked[frame] = true
        return true
    end
    return false
end

--- 静止光标剪枝：光标没动、左键状态没变、也没有新登记时，悬停状态不可能变（悬停只看这两件事），
--- 整段跳过不扫框。每 HOVER_RECHECK 秒仍全量复核一次，覆盖"框在静止光标下出现 / 被换掉"这类事件
--- （实机里这类切换都有 ShowWatch 或模块自身的补扫，最坏晚 0.4 秒）。
local HOVER_RECHECK = 0.4
local hoverRecheck = 0
local lastCursorX, lastCursorY, lastDown
local cursorProbe = type(_G.GetCursorPosition) == "function"

--- 返回 true = 这一拍不用扫。先问光标位置：读不出来就**永久**退回全量（老行为），别每拍都 pcall 一次问。
local function HoverPrune(now, down)
    if not cursorProbe then return false end
    local ok, cx, cy = pcall(_G.GetCursorPosition)
    if not (ok and type(cx) == "number" and type(cy) == "number") then
        cursorProbe = false
        return false
    end
    if not hoverDirty and down == lastDown and now < hoverRecheck
        and cx == lastCursorX and cy == lastCursorY then
        return true
    end
    lastCursorX, lastCursorY, lastDown = cx, cy, down
    hoverDirty, hoverRecheck = false, now + HOVER_RECHECK
    return false
end

--- hover / show 两路的可见性读（2026-12-04 第三轮）：挂了事件通道的框**直接吃 `pollVis`** ——
--- 那是 OnShow/OnHide 精确写的长 TTL（15/30 秒），比这里自己缓 0.3 秒精确得多，还省掉每次两次 pcall
--- （77 个登记点 × 10Hz，账本实测 hover 段的 0.28ms/拍几乎全是 VisibilityOf）。
--- 父链隐藏的子框收不到 OnHide ⇒ `shown` 可能偏旧一档，但两条路的判据都在后面自己纠：
--- hover 还要 `and MouseOver(frame)`（不可见框必 false），show 只认上升沿。
--- 未挂事件 / 刚登记还没有 pollVis 条目的框走原逻辑（0.3 秒缓存）。
local function WatchVisibility(st, frame, now)
    local v = visHooked[frame] and pollVis[frame]
    if v then return v.shown, v.readable end
    if st.visUntil and now < st.visUntil then
        return st.visShown, st.visReadable
    end
    local shown, readable = VisibilityOf(frame, "hover")
    st.visShown, st.visReadable, st.visUntil = shown, readable, now + HOVER_VIS_TTL
    return shown, readable
end

--- 状态落定 + 派发（HoverPass 与 OnEnter/OnLeave 事件共用）：`inside` 变了才跑 enter/leave。
--- **绝不能用 readable 砍掉本次迁移的回调**：以前 `readable == false`（战斗受限可见性读不出、暂停窗口
--- 都回 false,false）时改用空的 idleList 派发，却仍把 `st.inside` 翻成 false —— leave 被吞且状态已消费，
--- 之后 `inside == st.inside` 永远不再补发，单位/队伍/动作条提示框没人收，只能靠"换个目标再移开"解决
--- （2026-12-31 战斗鼠标提示粘滞判例）。回调本就逐个 pcall，enter/leave 内部也有可读性守卫，照常派发。
local function SettleInside(st, frame, inside)
    local list = SnapshotState(st)
    if inside == st.inside then return list end
    st.inside = inside
    if inside then
        for i = 1, #list do
            local e = list[i]
            if Live(e) and e.enter then pcall(e.enter, frame) end
        end
    else
        if st.pressed then
            st.pressed = false
            for i = 1, #list do
                local e = list[i]
                if Live(e) and e.up then pcall(e.up, frame) end
            end
        end
        for i = 1, #list do
            local e = list[i]
            if Live(e) and e.leave then pcall(e.leave, frame) end
        end
    end
    return list
end

--- 鼠标按下 / 抬起（只是"在框上"这个状态下的附属监听，只有 inside 的框才跑）。
local function DrivePress(st, frame, down, readable)
    local list = readable and SnapshotState(st) or idleList
    local wantsDown = false
    for i = 1, #list do
        local e = list[i]
        if Live(e) and e.down then wantsDown = true break end
    end
    if not wantsDown then return end
    if down and not st.pressed then
        st.pressed = true
        for i = 1, #list do
            local e = list[i]
            if Live(e) and e.down then pcall(e.down, frame) end
        end
    elseif not down and st.pressed then
        st.pressed = false
        for i = 1, #list do
            local e = list[i]
            if Live(e) and e.up then pcall(e.up, frame) end
        end
    end
end

--- 悬停事件化（2026-12-04 第四轮，这一段的成本已经从 VisibilityOf 变成逐框 IsMouseOver：41136 次 × 0.365ms）：
--- 给 hoverWatch 的框挂 `OnEnter` / `OnLeave`，进框立刻落定，**离框不立刻落定** ——
--- 子控件 EnableMouse 时父框也会收到 OnLeave，立刻落定会让 hover 高亮在子控件上闪断。
--- 所以 OnLeave 只记一个"可疑离开"（`leaveAt`），由 HoverPass 下一拍（≤100ms）用 IsMouseOver 复核：
--- 真离开才派发 leave，还在子控件上就清掉标记、保持 inside。
--- 另加 `HOVER_HOOK_RECHECK` 秒一次全量真读兜底：暴雪之后 `SetScript("OnEnter")` 会顶掉我们的钩子（静默失效），
--- 以及"框在静止光标底下凭空出现"这类事件不触发的情况。
local hoverHooked = setmetatable({}, { __mode = "k" })
--- 兜底复核的周期。**第一版写了 2.0，实机立刻打脸**（2026-12-04 账本）：499 个框 / 2 秒 ≈ 250 次
--- `IsMouseOver`/s，把事件化省下的钱又全花回去了（hover 段 3.77 → 2.78ms/s，只降 26%）。
--- 30 秒 ≈ 16 次/s，事件路径仍是主判据；钩子被暴雪顶掉时最坏 30 秒才恢复高亮，可接受。
local HOVER_HOOK_RECHECK = 30.0
--- inside（正被悬停）的框复核周期。父窗口关掉时子框收不到 OnHide（:522 判例）⇒ 事件化路径对
--- 「窗口关了、光标还停在原按钮位置」这一形态只能靠复核兜底；冻 30 秒的代价是 hover 染色残留、
--- DrivePress 每 100ms 空跑。inside 的框通常只有 1~3 个，2 秒一次 MouseOver（pcall 守卫过）
--- 约 0.5~1.5 次/s，成本可忽略 ⇒ 这一形态的收敛从 30 秒压到 2 秒。未 inside 的框仍走 30 秒。
local HOVER_INSIDE_RECHECK = 2.0

local function HoverEntered(frame)
    local st = hoverWatch[frame]
    if not st then return end
    st.leaveAt = nil
    SettleInside(st, frame, true, true)
end

local function HoverExited(frame)
    local st = hoverWatch[frame]
    if not st then return end
    st.leaveAt = GetTime() or 0
end

--- 挂一次（每框）。判据与显隐通道同一份（HookAllowed），不满足就静默退回逐框轮询 —— 行为不变，只是没变快。
local function InstallHoverHook(frame)
    if hoverHooked[frame] then return true end
    if type(frame) ~= "table" or type(frame.HookScript) ~= "function" then return false end
    if not HookAllowed(frame) then return false end
    local ok1 = pcall(frame.HookScript, frame, "OnEnter", HoverEntered)
    local ok2 = pcall(frame.HookScript, frame, "OnLeave", HoverExited)
    if ok1 and ok2 then
        hoverHooked[frame] = true
        return true
    end
    return false
end

--- hover 段（每 100ms）。**注意**：进入这里时 `now` 已经由驱动取过，本段不再调 GetTime。
local function HoverPass(now, down)
    if HoverPrune(now, down) then return end
    -- 每拍只取一次鼠标焦点表（GetMouseFoci 实测返回普通 table、非机密），逐框用父链判定
    -- 替代 IsMouseOver pcall；拿不到就传 nil，FociMouseOver 会退回逐框 MouseOver。
    local foci = nil
    if type(_G.GetMouseFoci) == "function" then
        local ok, list = pcall(_G.GetMouseFoci)
        if ok and type(list) == "table" then foci = list end
    end
    for _, frame in pairs(Keys(hoverWatch)) do
            local st = hoverWatch[frame]
            if st then
            if hoverHooked[frame] then
                -- 事件驱动：inside 由 OnEnter/OnLeave 维护，这里只做三件事
                -- ① 可疑离开复核 ② 兜底复核（inside 2s / 其余 30s）③ 按下状态（只有 inside 的框才跑，通常 1~3 个）。
                local probe = false
                if st.leaveAt then
                    st.leaveAt = nil
                    probe = true
                elseif now >= (st.checkAt or 0) then
                    st.checkAt = now + (st.inside and HOVER_INSIDE_RECHECK or HOVER_HOOK_RECHECK)
                    probe = true
                end
                if probe then
                    local real = FociMouseOver(foci, frame)
                    if real ~= st.inside then SettleInside(st, frame, real, true) end
                end
                if st.inside then DrivePress(st, frame, down, true) end
            else
            -- 可见性：挂了事件通道的框吃 pollVis（见 WatchVisibility）。
            local shown, readable = WatchVisibility(st, frame, now)
            -- 暂停中的框：shown=false → inside=false，状态照常推进但 list 为空，一个回调都不跑（回调全是往这个框写）。
            -- **快照**只在**真要跑回调**时才拷，代价是"每拍 × 每个在册框一张表"（10Hz，全仓 77 处登记点）。
            local inside = shown and FociMouseOver(foci, frame)
            local list = SettleInside(st, frame, inside, readable)
            if inside then
                DrivePress(st, frame, down, readable)
            end
            end -- if hooked
            end -- if st
    end
end

--- 轮询式 hover（onEnter/onLeave/onDown/onUp 都只收到 frame）。**一个框可以挂多个监听**：早先是后者覆盖前者，Skin:Button 先挂的 HoverHighlight 被静默顶掉。
function Widget:HoverWatch(frame, onEnter, onLeave, onDown, onUp)
    if not frame then return end
    local st = hoverWatch[frame]
    if not st then
        st = { list = {}, inside = false, pressed = false, listVersion = 0 }
        hoverWatch[frame] = st
        InstallVisHook(frame)
        InstallHoverHook(frame)
        BumpKeys()
        labelOf(frame)                -- 名字趁还能读记下来
        Origin("hover", frame)
        hoverDirty = true             -- 新登记的框可能正压在静止的光标下面
        EnsureWatchDriver()
    end
    for i = 1, #st.list do
        local e = st.list[i]
        if e.enter == onEnter and e.leave == onLeave and e.down == onDown and e.up == onUp then
            return e
        end
    end
    local entry = { enter = onEnter, leave = onLeave, down = onDown, up = onUp }
    st.list[#st.list + 1] = entry
    st.listVersion = st.listVersion + 1
    return entry
end

--- 同样的轮询思路，观察"从隐藏变成显示"这一个瞬间（替掉 HookScript("OnShow")）；同样支持一个框多个监听。
showWatch = setmetatable({}, { __mode = "k" })

--- show 段（每 200ms，由驱动按 showDue 隔拍调用）。
local function ShowPass(now)
    for _, frame in pairs(Keys(showWatch)) do
        local st = showWatch[frame]
        if st then
            -- 与 HoverPass 同一口径：挂了事件通道的框吃 pollVis，其余走 0.3 秒缓存（见 WatchVisibility）。
            local shown, readable = WatchVisibility(st, frame, now)
            if readable then
                if shown and not st.shown then
                    -- 快照：回调里可能自己 Unwatch（见 `Snapshot`）
                    local snap = SnapshotState(st)
                    for i = 1, #snap do
                        if Live(snap[i]) then pcall(snap[i], frame) end
                    end
                end
                st.shown = shown
            end
        end
    end
end

function Widget:ShowWatch(frame, fn)
    if not frame or type(fn) ~= "function" then return end
    local st = showWatch[frame]
    if not st then
        labelOf(frame)              -- 名字趁现在还能读记下来
        Origin("show", frame)       -- 登记点也要趁还能拿到栈时记下（Visible 的告警会用到）
        st = { list = {}, shown = VisibilityOf(frame, "show"), listVersion = 0 }
        showWatch[frame] = st
        InstallVisHook(frame)
        EnsureWatchDriver()
    end
    for i = 1, #st.list do
        if st.list[i] == fn then return fn end
    end
    st.list[#st.list + 1] = fn
    st.listVersion = st.listVersion + 1
    return fn
end

--- dev 归因：登记点取一行 debugstack（发布版不进这段，连 debugstack 都不问）。
--- 按"文件:行"聚合：同一处给多个框挂回调也算同一路，正好回答"哪一类订阅最贵"。
local function CallbackSite()
    if not ns.dev or type(_G.debugstack) ~= "function" then return nil end
    -- pcall 不算栈层：1=debugstack, 2=CallbackSite, 3=PollWatch, 4=真正的登记处。
    local ok, at = pcall(_G.debugstack, 4, 1, 1)
    if not ok or type(at) ~= "string" then return nil end
    -- debugstack 末尾带 `...下一层` 和尾换行：只取首行，才是这一个登记点。
    at = at:gsub("[\r\n].*$", "")
    at = string.ltrim((at:gsub("Interface[/\\]AddOns[/\\]MonetUI[/\\]", "")), " \t\r\n\v\f")
    return at ~= "" and at or nil
end

--- 通用轮询：默认每 0.2 秒对登记的框调一次 fn，第三个参数给每个回调**自己的间隔**（秒）。2026-12-03：与 hoverWatch / showWatch 对齐成弱键。
local pollWatch = setmetatable({}, { __mode = "k" })
-- 每拍每个到期的框都 Snapshot 一张表 ⇒ 纯分配开销。驱动是单线程且不重入：一块复用表即可。
local pollSnap = {}
local POLL_INTERVAL = 0.2
--- 驱动门：早先它**每帧**走一遍 pollWatch（每拍每框两次 pcall），几十次/帧换来的回调最快也只 0.2 秒一次。
--- 2026-11-07 起改用**绝对到期时间**（`cb.due`）：不在期的框连可见性都不读；驱动节拍由共用的
--- `WATCH_TICK_MS`（100ms）决定，不再单独定常量。
--- 到期却发现框是藏着的：隔这么久再看一次（早先是顺着 0.1 秒的拍子每拍都读一次可见性，框藏着的时段全白付）。
local POLL_HIDDEN_RETRY = 0.3

--- 一个框可以挂**多个**回调：早先是 `pollWatch[frame] = fn`，而四个模块都拿 UIParent 当锚点，后注册的会把先注册的**静默顶掉**。返回句柄交给 Widget:Unwatch。
function Widget:PollWatch(frame, fn, interval)
    if not frame or type(fn) ~= "function" then return end
    local list = pollWatch[frame]
    if not list then
        list = {}
        pollWatch[frame] = list
        InstallVisHook(frame)
        BumpKeys()
        labelOf(frame)                -- 名字趁还能读记下来
        Origin("poll", frame)
    end
    for i = 1, #list do
        if list[i].fn == fn then
            -- 同一回调重复登记只更新间隔（登记处从 2 秒改 0.2 秒时不用等满旧周期）。
            local iv = tonumber(interval) or POLL_INTERVAL
            list[i].interval = iv
            local now = GetTime() or 0
            if not list[i].due or list[i].due > now + iv then list[i].due = now + iv end
            return list[i]
        end
    end
    local entry = { fn = fn, interval = tonumber(interval) or POLL_INTERVAL,
                    due = (GetTime() or 0) + (tonumber(interval) or POLL_INTERVAL) }
    -- dev 计时壳：只包执行，不动 entry.fn 的身份（Unwatch 按原 fn 匹配）；发布版 ns.dev=false，
    -- Profile 壳根本不生成，热路径零开销。key 带登记点，/mui perf 直接看是哪一路最贵。
    if ns.dev and type(Scheduler.Profile) == "function" then
        local site = CallbackSite()
        if site then
            entry.profiled = Scheduler:Profile("widget:poll:" .. site, "轮询:" .. site, fn)
        end
    end
    list[#list + 1] = entry
    EnsureWatchDriver()
    return entry
end

--- poll 段（每 100ms）：只对"有到期回调"的框读可见性，再按各自 `due` 跑。
--- dev 版带慢拍探针（2026-12-04 账本：`控件:poll段` 峰值 49.8ms / 471 框，平均只 1.16ms/拍）：
--- 单拍超过 8ms 就打一行"遍历 N · 真读 M"，定位是"框太多"还是"真读太贵"。
local POLL_SLOW_SEC = 0.008
local pollSlowReportAt = 0
--- 单拍预算（2026-12-13 · 1.60.1 · 71346 主城实测）：6778 拍累计 10.64s、峰值 49.3ms，平均 1.6ms/拍
--- ⇒ 常规拍一趟走完 765 个框只需 1.6ms，问题只在"偶尔一拍 49ms 掉整帧"。所以按预算切片而不是
--- 固定分批：常规拍照旧一次走完（延迟一毫秒都不变），只有重拍才**带游标**摊到后面几拍接着走；
--- 游标不清零，摊开期间每个框都轮得到（否则每次都从第一个框开始、末尾永远饿着）。
local POLL_BUDGET = 0.004
local POLL_BUDGET_STEP = 16
local pollCursor = 1
local function PollPass(now)
    local keys = Keys(pollWatch)
    local total = #keys
    if total == 0 then pollCursor = 1 return end
    local probeT0 = ns.dev and GetTime() or nil
    local t0 = probeT0 or GetTime()
    local probedReads = 0
    local probedTotal = 0
    local visited = 0
    local idx = pollCursor
    if idx < 1 or idx > total then idx = 1 end
    while visited < total do
        local f = keys[idx]
        probedTotal = probedTotal + 1
        -- 键快照这一拍可能正好被重建（BumpKeys）⇒ 取不到就空转一步，游标照样前进。
        local cbs = f and pollWatch[f]
        -- 回调里可能把这一整个框的订阅都摘掉（`Unwatch(f)` 不带 fn）⇒ 下一拍再说。
        if cbs then
            -- 先问"这一拍有没有到期的回调"：没到期就连可见性都不读。
            local due = false
            for i = 1, #cbs do
                if now >= cbs[i].due then due = true break end
            end
            if due then
                local shown, readable
                local vis = pollVis[f]
                if vis and now < vis.untilTime then
                    shown, readable = vis.shown, vis.readable
                else
                    probedReads = probedReads + 1
                    if type(f) == "table" and f.IsVisible then shown, readable = VisibilityOf(f, "poll") end
                    if not vis then vis = {}; pollVis[f] = vis end
                    -- 挂上显隐事件的框走长 TTL（变化会由 OnShow/OnHide 置过期）；其余维持 2 秒 / 8 秒的懒查。
                    local hooked = visHooked[f]
                    local ttl
                    if shown then
                        ttl = hooked and POLL_VIS_TTL_HOOKED or POLL_VIS_TTL
                    else
                        ttl = hooked and POLL_VIS_TTL_HIDDEN_HOOKED or POLL_VIS_TTL_HIDDEN
                    end
                    vis.shown, vis.readable, vis.untilTime = shown, readable, now + ttl
                end
                -- **快照**：回调里可能自己 `Widget:Unwatch`，`table.remove` 掉正在遍历的 `cbs` ⇒ `cbs[i]` 直接是 nil。
                -- 复用同一张表（驱动单线程不重入），先清旧尾再拷当前批，避免每拍分配。
                for i = #pollSnap, 1, -1 do pollSnap[i] = nil end
                for i = 1, #cbs do pollSnap[i] = cbs[i] end
                local snap = pollSnap
                for i = 1, #snap do
                    local cb = snap[i]
                    if Live(cb) and now >= cb.due then
                        if shown and readable then
                            cb.due = now + cb.interval
                            pcall(cb.profiled or cb.fn, f)
                        else
                            -- 隐藏 / 读不出来：**不累加间隔**，0.3 秒后再看一次（既不补执行一堆，也不拖满一个周期）。
                            cb.due = now + POLL_HIDDEN_RETRY
                        end
                    end
                end
            end
        end
        visited = visited + 1
        idx = (idx % total) + 1
        pollCursor = idx
        -- 预算判定与探针无关：分片看的是"这一拍已经花了多少"，发布版（ns.dev 为假）同样生效。
        if visited % POLL_BUDGET_STEP == 0 and visited < total and (GetTime() - t0) >= POLL_BUDGET then
            break
        end
    end
    if probeT0 then
        local dur = (GetTime() or 0) - probeT0
        if dur >= POLL_SLOW_SEC and now >= pollSlowReportAt then
            pollSlowReportAt = now + 10
            ns:Print(("  [poll 慢拍] %.0fms · 遍历 %d/%d 框 · 真读 %d 框%s"):format(
                dur * 1000, visited, total, probedReads, visited < total and " · 已分片" or ""))
        end
    end
end

--- 三路共用的唯一驱动帧订阅（100ms）。hover 每拍、show 按 showDue 每 0.2s、poll 每拍。
--- 2026-12-04 补观测：合并后 `/mui perf` 只有「控件:轮询」一行（12.5 分钟 11.8s / 7531 次），
--- 三段谁是主因**看不出来**。dev 版给三段各包一层 Profile（进外部驱动账，发布版零开销、不生成壳）。
function EnsureWatchDriver()
    if watchId then return end
    local hoverStep, showStep, pollStep = HoverPass, ShowPass, PollPass
    if ns.dev and type(Scheduler.Profile) == "function" then
        hoverStep = Scheduler:Profile("widget:hover", "控件:hover段", HoverPass)
        showStep  = Scheduler:Profile("widget:show",  "控件:show段",  ShowPass)
        pollStep  = Scheduler:Profile("widget:poll",  "控件:poll段",  PollPass)
    end
    watchId = Scheduler:Every(WATCH_TICK_MS, function()
        local now = GetTime()
        local down = _G.IsMouseButtonDown and _G.IsMouseButtonDown("LeftButton")
        hoverStep(now, down)
        if now >= showDue then
            showDue = now + SHOW_PERIOD
            showStep(now)
        end
        if now >= pollDue then
            pollDue = now + POLL_PERIOD
            pollStep(now)
        end
    end, "控件:轮询")
end

-- 最后一个 watch 摘掉后停止共享驱动；重新登记时由 EnsureWatchDriver 懒启动。
StopWatchDriver = function()
    if next(pollWatch) ~= nil or next(showWatch) ~= nil or next(hoverWatch) ~= nil then return end
    if watchId and Scheduler and type(Scheduler.Unregister) == "function" then
        Scheduler:Unregister(watchId)
    end
    watchId = nil
end

--- 注销回调（PollWatch / ShowWatch / HoverWatch 都走这里）：省略 fn 时注销该框的全部回调；给了 fn 时
--- HoverWatch 按"任一回调等于 fn"摘整条，ShowWatch / PollWatch 按值匹配。框体没有回调了就整条移除
--- （驱动帧自己留着，开销只是一次空循环）。遍历安全见 `Snapshot` / `Live`。
function Widget:Unwatch(frame, fn)
    if not frame then return end
    BumpKeys()   -- 可能删掉某个键；键快照下一拍重建（这一拍照旧走手里的快照）

    local list = pollWatch[frame]
    if list then
        if not fn then
            for i = 1, #list do list[i].dead = true end
            pollWatch[frame] = nil
        else
            for i = #list, 1, -1 do
                if list[i].fn == fn then
                    list[i].dead = true
                    table.remove(list, i)
                end
            end
            if #list == 0 then pollWatch[frame] = nil end
        end
    end

    local show = showWatch[frame]
    if show then
        if not fn then
            showWatch[frame] = nil
        else
            for i = #show.list, 1, -1 do
                -- 这一条存的是**函数**：摘掉即可；驱动那边的快照可能还会跑一次，那些回调都是幂等的重涂。
                if show.list[i] == fn then table.remove(show.list, i); show.listVersion = (show.listVersion or 0) + 1 end
            end
            if #show.list == 0 then showWatch[frame] = nil end
        end
    end

    local hover = hoverWatch[frame]
    if hover then
        if not fn then
            for i = 1, #hover.list do hover.list[i].dead = true end
            hoverWatch[frame] = nil
        else
            for i = #hover.list, 1, -1 do
                local e = hover.list[i]
                if e.enter == fn or e.leave == fn or e.down == fn or e.up == fn then
                    e.dead = true
                    table.remove(hover.list, i)
                    hover.listVersion = (hover.listVersion or 0) + 1
                end
            end
            if #hover.list == 0 then hoverWatch[frame] = nil end
        end
    end
    StopWatchDriver()
end

--- 子树级鼠标静音：本客户端的 HUD 框（追踪框的任务块按钮池尤甚）点击件埋在深层，只关根框照样能点。
--- 两个旁表键**不能合成一个**：只存一个键时"本来就没开鼠标"的 false 会被 `== nil` 判成"已处理"，池化复用后再没人关鼠标。
local function MuteMouseTree(node, depth, on)
    if not node then return true end
    if node.EnableMouse then
        if on then
            if not Marked(node, "muiMouseHeld") then
                local canReadMouse = type(node.IsMouseEnabled) == "function"
                local was
                if canReadMouse then
                    local ok, value = pcall(node.IsMouseEnabled, node)
                    -- 受限窗口可能让这个普通状态变成“不可读”，但不代表
                    -- EnableMouse 的写入失败。写入成功时继续记账；只有能安全
                    -- 读到的值才用于还原，避免把一次成功的静音误报成失败。
                    if ok and Secrets.CanRead(value) then was = value end
                end
                if not pcall(node.EnableMouse, node, false) then return false end
                if node.EnableMouseClicks and not pcall(node.EnableMouseClicks, node, false) then return false end
                if node.EnableMouseMotion and not pcall(node.EnableMouseMotion, node, false) then return false end
                if canReadMouse then
                    local okNow, now = pcall(node.IsMouseEnabled, node)
                    if okNow and Secrets.CanRead(now) and now ~= false then return false end
                end
                Mark(node, "muiMouseHeld", true)
                if was == true then Mark(node, "muiMousePrior", true) end
            end
        elseif Marked(node, "muiMouseHeld") then
            local prior = Marked(node, "muiMousePrior")
            if prior then
                if not pcall(node.EnableMouse, node, true) then return false end
                if node.EnableMouseClicks and not pcall(node.EnableMouseClicks, node, true) then return false end
                if node.EnableMouseMotion and not pcall(node.EnableMouseMotion, node, true) then return false end
                if type(node.IsMouseEnabled) == "function" then
                    local ok, now = pcall(node.IsMouseEnabled, node)
                    if ok and Secrets.CanRead(now) and now ~= true then return false end
                end
            end
            Mark(node, "muiMouseHeld", nil)
            Mark(node, "muiMousePrior", nil)
        end
    end
    if depth <= 0 then return true end
    -- `GetChildren` 返回的是**多返回值**不是表：直接 pcall 只拿到第一个子框 → 递归空转，整棵子树一个都关不掉（必须包成表）。
    local ok, kids = ns.Widget:ChildrenOf(node)
    if not ok or not kids then return false end
    for i = 1, #kids do
        if not MuteMouseTree(kids[i], depth - 1, on) then return false end
    end
    return true
end

--- 墓碑父帧（`detach` 档用）：懒建、常隐、1×1。挂在它下面的框就算暴雪再 `Show()` 也弹不出来
--- （Show 只改自己的 shown 位，祖先隐藏 ⇒ 整条链仍不可见），比 alpha 0 少一轮轮询补压。
local hiddenSink
local function HiddenSink()
    if hiddenSink then return hiddenSink end
    if type(CreateFrame) ~= "function" then return nil end
    local ok, frame = pcall(CreateFrame, "Frame", "MonetUIHiddenSink", UIParent)
    if not ok or not frame then return nil end
    pcall(frame.SetSize, frame, 1, 1)
    pcall(frame.EnableMouse, frame, false)
    pcall(frame.Hide, frame)
    hiddenSink = frame
    return hiddenSink
end

--- `detach` 档的实质动作：`SetParent(隐藏父帧)` + `UnregisterAllEvents()`。
--- **不可逆**：暴雪框的事件表没有读取/枚举 API，卸掉之后 Unmute 也装不回来（只还会父帧/alpha/鼠标）。
--- 因此只对"**一次性墓碑**"的框开：非受保护、不回原生、Blizzard 不再重建业务逻辑；
--- 动作条 / 单位框 / 宠物条壳 / 光环框 / 面板开关（这些要可逆或必须继续收事件）一律不许开。
--- 安全框（`IsProtected()=true`）直接拒绝 → 退回软压制，调用方不会因此被锁。
--- 重复调用会补校父帧：暴雪把框 `SetParent` 回去时再压回来（这就是"被重新拉起"的兜底）。
--- @return boolean 是否已处于 detach 状态
local function DetachFrame(frame)
    if type(frame.IsProtected) == "function" then
        local okP, protected = pcall(frame.IsProtected, frame)
        if not okP or protected == true then return false end
    end
    if type(frame.SetParent) ~= "function" then return false end
    local sink = HiddenSink()
    if not sink then return false end
    if not Marked(frame, "muiDetachSaved") then
        local prior = false
        if type(frame.GetParent) == "function" then
            local okG, parent = pcall(frame.GetParent, frame)
            if not okG then return false end
            prior = parent or false
        end
        Mark(frame, "muiMuteParent", prior)
        Mark(frame, "muiDetachSaved", true)
    end
    local already = Marked(frame, "muiDetached") == true
    if already and type(frame.GetParent) == "function" then
        local okNow, parentNow = pcall(frame.GetParent, frame)
        if okNow and parentNow == sink then return true end
    end
    if not pcall(frame.SetParent, frame, sink) then return false end
    if type(frame.GetParent) == "function" then
        local okNow, parentNow = pcall(frame.GetParent, frame)
        if not okNow or parentNow ~= sink then return false end
    end
    -- 换父被拒时还没动事件（上面的 verify 会先返回）—— 事件一旦卸掉就装不回来，放在最后一步。
    if type(frame.UnregisterAllEvents) == "function" then
        pcall(frame.UnregisterAllEvents, frame)
    end
    Mark(frame, "muiDetached", true)
    return true
end

--- 把暴雪的 HUD 框收起来：alpha 0 + 关鼠标（BuffFrame / QuestTracker / Tooltip / 宠物条壳 / 姿态条壳 一个入口）。
--- **不 Hide()**：暴雪"一有更新就 Show 一次"，补一刀它顶一刀就是闪烁；alpha 0 的框一直算显示着，不触发 Show。
--- **默认不写字段 / 不卸事件 / 不换父**：那会把这个框标成"被 MonetUI 写过"，之后它自己跑的暴雪代码全记在我们名下。
--- 只有显式 `opts.detach = true` 才追加 `SetParent(隐藏父帧)` + `UnregisterAllEvents()`（见 DetachFrame；
--- 事件不可恢复，用于永久墓碑件）；受保护框会被自动降级回软压制。
--- 原状态存进 ns:Mark 的旁表（弱键），重复调用只是一次表查询；暴雪新建的池化子按钮由下次调用补关。
--- @param opts { depth = 子树关鼠标层数（0 = 只根框，默认 2；math.huge = 整棵树）, alpha = 默认 0, combat = "write" 时战斗里也写, detach = true 追加事件摘除 + 挂隐藏父帧 }
--- @return 是否真的动了手（战斗里跳过返回 false）
function Widget:Mute(frame, opts)
    if not frame then return false end
    opts = opts or {}
    if opts.combat ~= "write" and ns:InCombat() then return false end
    if not Marked(frame, "muiMuted") then
        local ok, alpha = pcall(frame.GetAlpha, frame)
        if not ok then return false end
        Mark(frame, "muiMuteAlpha", alpha)
        Mark(frame, "muiMuted", true)
    end
    if not pcall(frame.SetAlpha, frame, opts.alpha or 0) then return false end
    local okAlpha, alpha = pcall(frame.GetAlpha, frame)
    -- SetAlpha 是写入判据。受限窗口下 GetAlpha 可能不可读，不能因此把已
    -- 成功的隐藏判成失败；能读到时仍严格确认，防止真正被拒绝的写入漏过。
    if okAlpha and Secrets.CanRead(alpha) and alpha ~= (opts.alpha or 0) then return false end
    if not MuteMouseTree(frame, opts.depth or 2, true) then return false end
    if opts.detach then
        -- detach 失败（受保护 / 受限 / 不支持）不算整体失败：alpha + 鼠标已经压好了，
        -- 下一次补压（ticker / 脱战后重试）会再试；调用方仍以"静音已生效"看待。
        DetachFrame(frame)
    end
    return true
end

--- 放开：alpha 与鼠标状态都还原成 Mute 之前记下的那一份（只还我们改过的节点）。
--- `detach` 档还会把父帧还回原处；**被卸掉的事件不会回来**（无枚举 API），
--- 所以 detach 框的 Unmute 只给"开关要恢复显示"用，恢复后它不再收事件，需要完整原生行为应重载。
function Widget:Unmute(frame, opts)
    if not frame or not Marked(frame, "muiMuted") then return false end
    opts = opts or {}
    if opts.combat ~= "write" and ns:InCombat() then return false end
    local prior = Marked(frame, "muiMuteAlpha")
    if not pcall(frame.SetAlpha, frame, prior or 1) then return false end
    local okAlpha, alpha = pcall(frame.GetAlpha, frame)
    if okAlpha and Secrets.CanRead(alpha) and alpha ~= (prior or 1) then return false end
    if not MuteMouseTree(frame, opts.depth or 2, false) then return false end
    if Marked(frame, "muiDetached") then
        local target = Marked(frame, "muiMuteParent")
        if type(frame.SetParent) == "function" then
            local ok = pcall(frame.SetParent, frame, target or nil)
            if not ok then return false end
            if type(frame.GetParent) == "function" then
                local okG, parentNow = pcall(frame.GetParent, frame)
                if okG and (parentNow or false) ~= (target or false) then return false end
            end
        end
        Mark(frame, "muiDetached", nil)
        Mark(frame, "muiMuteParent", nil)
        Mark(frame, "muiDetachSaved", nil)
    end
    Mark(frame, "muiMuted", nil)
    Mark(frame, "muiMuteAlpha", nil)
    return true
end

--- 这块框现在是不是被我们压着（战斗里被跳过、等脱战补一刀的调用方用它判断还有没有活干）。
function Widget:IsMuted(frame)
    return frame ~= nil and Marked(frame, "muiMuted") == true
end

--- 这块框是否已进 `detach` 墓碑（事件已摘、挂在隐藏父帧下）。
function Widget:IsDetached(frame)
    return frame ~= nil and Marked(frame, "muiDetached") == true
end

--- 对"暴雪会重新拉起 / 换新对象"的框做针对性再压制：模块的补压循环每拍调它即可。
--- 已 detach 的框：父帧被改回去就重新 SetParent（Mute 内部幂等补校）；换了新对象（LoD 重建）
--- 则由调用方对新对象再调一次。战斗里仍按 Mute 的规矩跳过（受保护框另走脱战队列）。
function Widget:ReassertMute(frame, opts)
    if not frame then return false end
    local merged = opts
    if opts and not opts.detach and Marked(frame, "muiDetached") then
        merged = {}
        for k, v in pairs(opts) do merged[k] = v end
        merged.detach = true
    end
    return self:Mute(frame, merged)
end

-- ---------------------------------------------------------------------------
-- 精确断流与无损恢复（源头切事件 / EventRegistry 回调，适用非保护、纯事件驱动的杂件按钮）
-- 与 detach 墓碑档的区别：不动父帧、不 UnregisterAllEvents（事件枚举本客户端也没有），只退 spec 点名的
-- 几项，且完整可逆（关开关 / 关模块立即恢复原生订阅，无需 /reload）。
-- 铁律：只调官方 C 事件接口与 EventRegistry 注销/登记；不写框体字段、不覆写方法槽（覆盖 `btn.X = fn`
-- 注销不掉 EventRegistry 在注册时已捕获的旧引用，反而留下污染键）、不 SetScript / HookScript。
-- spec = {
--   events   = { "EVENT_A", ... },                                -- 可选：普通或单位事件名
--   unit     = "auto" | "player" | <unit 字符串>,                  -- 可选：恢复用 RegisterUnitEvent(ev, unit)；
--                                                                 --   "auto" 在断流当下取 frame.unit 快照；不设则恢复用 RegisterEvent(ev)
--   registry = { { name = "Event.Name", method = "MethodName" }, ... }, -- 可选：EventRegistry 回调，owner = frame
-- }
-- 不适用：secure / 单位驱动 / 光环 / 驱动池框（它们靠事件维护内部差分状态，断事件会卡死状态机）。

--- 断流指定事件与回调。成功（或已处于断流态）返回 true；受保护框战斗中 / 无可退项 / 接口缺失返回 false。
--- 记录存 Core `ns:Mark` 弱表旁账本，静态 spec 直接存引用，不在 frame 表写字段、不做每帧闭包分配。
function Widget:CutFrameEvents(frame, spec)
    if not frame or type(spec) ~= "table" then return false end
    if Marked(frame, "muiCutEvents") then return true end
    if type(frame.UnregisterEvent) ~= "function" then return false end
    local okP, prot = pcall(frame.IsProtected, frame)
    if okP and prot and ns.InCombat and ns:InCombat() then return false end

    local events = spec.events
    local nEvents = type(events) == "table" and #events or 0
    local regItems = spec.registry
    local nReg = type(regItems) == "table" and #regItems or 0
    if nEvents == 0 and nReg == 0 then return false end

    for i = 1, nEvents do
        local ev = events[i]
        -- 与暴雪 SetUnit(nil) 同款 `UnregisterEvent(ev)`：无论原先是 RegisterEvent 还是 RegisterUnitEvent 订阅都退得掉
        if type(ev) == "string" then pcall(frame.UnregisterEvent, frame, ev) end
    end

    local ER = _G.EventRegistry
    if nReg > 0 and type(ER) == "table" and type(ER.UnregisterCallback) == "function" then
        for i = 1, nReg do
            local item = regItems[i]
            if type(item) == "table" and type(item.name) == "string" then
                pcall(ER.UnregisterCallback, ER, item.name, frame) -- 两参按 owner 注销，原生 OnHide 同款写法
            end
        end
    end

    if spec.unit == "auto" then
        local okU, unit = pcall(function() return frame.unit end)
        if not (okU and type(unit) == "string" and not (Secrets and Secrets.IsSecret(unit))) then unit = nil end
        Mark(frame, "muiCutEvents", { events = events, registry = regItems, unit = unit })
    else
        Mark(frame, "muiCutEvents", spec)
    end
    return true
end

--- 恢复 CutFrameEvents 断掉的订阅（幂等；从未断流返回 false）。只恢复订阅，不主动调 Show / OnEvent：
--- 让暴雪下一拍原生事件在它自己的环境执行 OnShow / 状态更新，避免在我方栈跑 ManagedFrameMixin 或机密算术。
function Widget:RestoreFrameEvents(frame)
    local rec = frame and Marked(frame, "muiCutEvents")
    if not rec then return false end
    Mark(frame, "muiCutEvents", nil)

    local events = rec.events
    if type(events) == "table" and type(frame.RegisterEvent) == "function" then
        local unit = rec.unit
        local canUnit = type(unit) == "string" and type(frame.RegisterUnitEvent) == "function"
        for i = 1, #events do
            local ev = events[i]
            if type(ev) == "string" then
                if canUnit then
                    pcall(frame.RegisterUnitEvent, frame, ev, unit)
                else
                    pcall(frame.RegisterEvent, frame, ev)
                end
            end
        end
    end

    local ER = _G.EventRegistry
    local regItems = rec.registry
    if type(regItems) == "table" and type(ER) == "table"
        and type(ER.RegisterCallback) == "function" and type(ER.UnregisterCallback) == "function" then
        for i = 1, #regItems do
            local item = regItems[i]
            local fn
            if type(item) == "table" and type(item.name) == "string" and type(item.method) == "string" then
                local okF, f = pcall(function() return frame[item.method] end)
                if okF and type(f) == "function" then fn = f end
            end
            if fn then
                pcall(ER.UnregisterCallback, ER, item.name, frame) -- 先按 owner 清一次防重复登记
                pcall(ER.RegisterCallback, ER, item.name, fn, frame)
            end
        end
    end
    return true
end

--- 这块框当前是否处于 CutFrameEvents 断流态（调用方据此决定是否还要挂 ShowWatch 兜底）。
function Widget:IsFrameCut(frame)
    return frame ~= nil and Marked(frame, "muiCutEvents") ~= nil
end

ns.Widget = Widget

-- weak keys so hidden / discarded widgets do not leak
local themed = setmetatable({}, { __mode = "k" })
-- 槽位织纹的画笔单独存：ButtonMaterial 的框多半也在 themed 里（边框 / 底色重涂），两者必须互不覆盖。
local slotPaints = setmetatable({}, { __mode = "k" })

-- Shading is geometry, not art: a StatusBar's texture is a flat tintable base colour and the volume comes
-- from a runtime gradient along the bar's own axis.  Baking the ramp into the texture ties the shading to one
-- bar height.  SetGradient copies the values at call time, so the two pairs are shared with no per-widget state.
-- 客户端没有 CreateColor 时保持平涂，不在每根条上抛错。
local gradTail, gradHead   -- StatusBar fill: trailing end -> leading edge
local surfLit, surfSunk    -- flat surface: lit on top -> sunk below
local function EnsureGradients()
    if gradTail then return true end
    if type(CreateColor) ~= "function" then return false end
    gradTail = CreateColor(0.60, 0.60, 0.64, 1)
    gradHead = CreateColor(1, 1, 1, 1)
    surfLit  = CreateColor(1, 1, 1, 1)
    surfSunk = CreateColor(0.28, 0.28, 0.30, 1)
    return true
end

--- Re-derive a StatusBar's fill gradient from the bar's own orientation.
-- 只在**显式要求**老视觉时用：Widget:Bar 的两条默认路径（剖面已烤进贴图）都不叠它。
-- MUST be called again after SetStatusBarTexture: that call builds a brand new texture object, and the old one carried the gradient.
function Widget:BarGradient(bar)
    if not bar then return end
    local tex = bar.GetStatusBarTexture and bar:GetStatusBarTexture()
    if not tex or not EnsureGradients() then return end
    local vertical = false
    if bar.GetOrientation then
        local ok, o = pcall(bar.GetOrientation, bar)
        vertical = ok and o == "VERTICAL"
    end
    tex:SetGradient(vertical and "VERTICAL" or "HORIZONTAL", gradTail, gradHead)
end

--- Cross-sectional shading for a flat surface (button sheen, scroll thumb): lit from the top, sinking toward the bottom; always vertical (surface thickness, not fill direction).
function Widget:TopLight(tex)
    if not tex or not EnsureGradients() then return end
    tex:SetGradient("VERTICAL", surfLit, surfSunk)
end

-- ---------------------------------------------------------------------------
-- 顶点偏移画形状（不需要材质文件）：一块纯白方图 + SetVertexOffset 就能画三角 / 菱形。
-- **不新开区域、不改尺寸、不改锚点**（新增区域会挤动布局，这对按文字高度排版的框是硬要求）。
-- 顶点序固定：1 左上、2 左下、3 右上、4 右下；偏移是 UI 单位。贴图先涂纯白再上顶点色：白乘任何主题色都不偏色。
local SHAPES = {
    -- 每个函数返回按顶点序 1..4 的 { dx, dy }。s = 字形占整块贴图的比例。
    up = function(w, h, s)
        local dx, dy = w * (1 - s) / 2, h * (1 - s) / 2
        return { w / 2, -dy }, { dx, 0 }, { -w / 2, -dy }, { -dx, 0 }
    end,
    down = function(w, h, s)
        local dx, dy = w * (1 - s) / 2, h * (1 - s) / 2
        return { dx, 0 }, { w / 2, dy }, { -dx, 0 }, { -w / 2, dy }
    end,
    left = function(w, h, s)
        -- 与 up/down 同一口径旋转：三角形沿箭头方向收成 (1+s)/2，横向宽度 s；
        -- 之前漏了 dx，左右箭头始终占满整宽 32px，方形按钮上（商人翻页 32×32）
        -- 就会显得扁宽变形。
        local dx, dy = w * (1 - s) / 2, h * (1 - s) / 2
        return { dx, -h / 2 }, { dx, h / 2 }, { 0, -dy }, { 0, dy }
    end,
    right = function(w, h, s)
        local dx, dy = w * (1 - s) / 2, h * (1 - s) / 2
        return { 0, -dy }, { 0, dy }, { -dx, -h / 2 }, { -dx, h / 2 }
    end,
    -- 菱形沿用 Aurora 那组偏移（引擎按 1-2-4 / 1-4-3 三角化，实测成立）；同样受 s（字形占比）约束。
    diamond = function(w, h, s)
        local dx, dy = w * s / 2, h * s / 2
        return { 0, -dy }, { dx, 0 }, { -dx, 0 }, { 0, dy }
    end,
}

--- 颜色参数：Color 键（"edge" / "highlight" …）或 { r, g, b[, a] } / { r = , g = , b = }。
local function ResolveColor(c, alpha)
    if type(c) == "string" then
        local r, g, b, a = Color:Get(c)
        return r, g, b, alpha or a or 1
    end
    if type(c) == "table" then
        local r, g, b = c.r or c[1], c.g or c[2], c.b or c[3]
        if type(r) == "number" and type(g) == "number" and type(b) == "number" then
            return r, g, b, alpha or c.a or c[4] or 1
        end
    end
    local r, g, b, a = Color:Get("edge")
    return r, g, b, alpha or a or 1
end

--- 把一块**已有**的贴图画成形状（会覆盖它当前的材质）。
--- @param kind "up" | "down" | "left" | "right" | "diamond"
--- @param opts { color = Color 键 | { r, g, b, a }, span = 0..1 字形占比, alpha = number }
--- @return true 已画好；false 这块贴图现在还没有尺寸（父框隐藏 / 还没布局），已排队等它出现再画
function Widget:Shape(tex, kind, opts)
    if not tex or type(tex.SetVertexOffset) ~= "function" then return false end
    if not SHAPES[kind or "diamond"] then return false end
    opts = opts or {}

    -- 立刻记身份（不等 Paint）：SwapArt 后面紧跟的 Widget:Arrow 在框隐藏/还没尺寸时也要能认出来改方向；
    -- 延迟的 Paint 读的是**当下**的 shapeKind/shapeSpan，不是调用那一刻的旧值。
    Mark(tex, "shapeKind", kind or "diamond")
    Mark(tex, "shapeSpan", opts.span or 1)

    local done = false
    local function Paint()
        if done then return end
        -- 尺寸可能是机密值（"锚到机密框"时 GetWidth/GetHeight 会返回机密）：读不出来就等下一拍。
        local okW, w = pcall(tex.GetWidth, tex)
        local okH, h = pcall(tex.GetHeight, tex)
        if not (okW and okH) or type(w) ~= "number" or type(h) ~= "number"
            or not Secrets.CanRead(w) or not Secrets.CanRead(h) or w <= 0 or h <= 0 then
            -- 没尺寸：挂轮询等它可见（隐藏的框轮询会自己跳过，不空转）。
            Widget:PollWatch(tex, Paint, 0.2)
            return
        end

        local liveKind = Marked(tex, "shapeKind") or kind or "diamond"
        local draw = SHAPES[liveKind] or SHAPES.diamond
        local span = Marked(tex, "shapeSpan") or opts.span or 1
        if type(span) ~= "number" or span <= 0 or span > 1 then span = opts.span or 1 end
        if type(span) ~= "number" or span <= 0 or span > 1 then span = 1 end
        local quad = { draw(w, h, span) }
        tex:SetColorTexture(1, 1, 1, 1)
        for i = 1, 4 do
            local point = quad[i]
            tex:SetVertexOffset(i, point[1], point[2])
        end
        local r, g, b, a = ResolveColor(opts.color, opts.alpha)
        tex:SetVertexColor(r, g, b, a)
        Mark(tex, "shapeKind", liveKind)
        Mark(tex, "shapeSpan", span)

        done = true
        -- 画好就摘掉轮询（一次性的补扫必须注销）。放到新执行上下文里摘，免得改驱动正在遍历的表。
        if C_Timer and C_Timer.After then
            C_Timer.After(0, function() Widget:Unwatch(tex, Paint) end)
        end
    end

    Paint()
    return done
end

-- ---------------------------------------------------------------------------
-- 状态栏：接管**暴雪自己建的**条（呼吸/疲劳条、伤害统计行、场景进度条…），换成我们的剖面，并在暴雪换回去之后的下一个
-- 轮询拍重新接管。单位框 / 姓名板 / 动作条里的条一律自绘 Widget:Bar。
-- 为什么要复检：暴雪的条在初始化和每次状态变化都会调 SetStatusBarTexture / SetStatusBarColor，只皮肤一次会被第一次状态更新顶掉。
-- **为什么是轮询而不是双钩**：hooksecurefunc 往暴雪框的方法槽写函数等于"写过这个框"，之后它自己的调用链都算 MonetUI 的执行环境。
-- 三条纪律：只对**非安全框**里的暴雪条用；轮询回调里**不读**条的颜色（生命条颜色可能是机密值）；
-- 颜色优先级 opts.color > opts.assets[原材质] > 暴雪自己的颜色。

--- 这条现在填充的"身份"：atlas 名、贴图路径，或 **fileDataID（数字）**。
--- 12.x 的 `GetTexture()` 对 addon 贴图也常返回数字（实机：`WHITE8X8` → `130871`），两种都得认，
--- 只是数字不能和字符串比。读不出来（机密 / 无 Get）就是 nil。
local function BarAsset(bar)
    local ok, tex = pcall(bar.GetStatusBarTexture, bar)
    if not ok or not tex then return nil end
    local okA, atlas = pcall(tex.GetAtlas, tex)
    if okA and type(atlas) == "string" and not Secrets.IsSecret(atlas) then return atlas end
    local okT, path = pcall(tex.GetTexture, tex)
    if okT and (type(path) == "string" or type(path) == "number") and not Secrets.IsSecret(path) then
        return path
    end
    return nil
end

-- 「设过了，但引擎读不回来」的哨兵：读不回来的框不该变成每拍重建一次贴图对象。
local UNREADABLE = {}

local function ApplyBar(bar, rec)
    if Marked(bar, "sbBusy") then return end
    Mark(bar, "sbBusy", true)

    local key = rec.textureKey
    if not key then
        -- 条高决定用哪张剖面（粗条 / 细条）。高度读不出来就按粗条，别为了选剖面去碰机密值。
        local h = 0
        local okH, vh = pcall(bar.GetHeight, bar)
        if okH and type(vh) == "number" and Secrets.CanRead(vh) then h = vh end
        key = Widget:BarFillTexture(h)
    end
    if rec.fillKey ~= key then
        rec.fillKey = key
        rec.texPath = nil                 -- 换了剖面，重新记一次引擎回报的写法
    end

    -- 比对用**引擎自己回报的写法**：传进去的字符串和 GetTexture 回来的可能不同（斜杠 / 扩展名），拿传进去的比会永远不等 —— 那就是每拍重建一次贴图对象。
    local current = BarAsset(bar)
    local ours = (rec.texPath == UNREADABLE) or (rec.texPath ~= nil and current == rec.texPath)
    if not ours then
        pcall(bar.SetStatusBarTexture, bar, Media:Texture(key))
        rec.texPath = BarAsset(bar) or UNREADABLE
    end

    if rec.color then
        local r, g, b = ResolveColor(rec.color)
        pcall(bar.SetStatusBarColor, bar, r, g, b)
    end

    Mark(bar, "sbBusy", nil)
end

--- 接管一条暴雪状态条（可重复调用：第二次起只更新参数，不会重复登记轮询）。
--- @param opts textureKey = 材质键（省略则按条高自动选 monet_barfill_* 剖面）；color = Color 键 | {r,g,b,a}；
---             assets = { [原 atlas 名或贴图路径] = 颜色 } 语义色表；watch = 复检间隔秒数（默认 0.2，false = 只换一次）
--- @return true 接管成功；false = 它不是 StatusBar（1.60 的 ColoredProgressBarTemplate 就是 Frame）
function Widget:StatusBar(bar, opts)
    if not bar then return false end
    -- 1.60 的 ColoredProgressBarTemplate 是 Frame 不是 StatusBar：对它调 SetStatusBarTexture 会直接抛，把调用方整个皮肤函数带走。
    if type(bar.SetStatusBarTexture) ~= "function" or type(bar.SetStatusBarColor) ~= "function" then
        return false
    end
    if not Widget:Readable(bar) then return false end

    opts = opts or {}
    local rec = Marked(bar, "statusbar")
    if not rec then
        rec = {}
        Mark(bar, "statusbar", rec)
    end
    rec.textureKey = opts.textureKey or rec.textureKey
    rec.color      = opts.color or rec.color

    -- 语义色表在**替换填充之前**查一次：换掉之后原来的 atlas / 路径就认不出来了。
    if not rec.color and opts.assets then
        local asset = BarAsset(bar)
        if asset then rec.color = opts.assets[asset] end
    end

    -- 回调必须是**稳定引用**：PollWatch 按函数身份去重，闭包一次性的话每次 Apply 都叠一条轮询。
    if not rec.watchFn then
        rec.watchFn = function(self) ApplyBar(self, rec) end
    end
    if opts.watch ~= false then
        Widget:PollWatch(bar, rec.watchFn, opts.watch or 0.2)
    end

    ApplyBar(bar, rec)
    return true
end

--- 立刻按登记过的参数重涂一次（给"暴雪刚改了填充、而轮询因框还隐藏没跑"的时机用；呼吸条走这条路径）。
function Widget:ReapplyBar(bar)
    local rec = bar and Marked(bar, "statusbar")
    if not rec then return false end
    ApplyBar(bar, rec)
    return true
end

--- The border colour for a widget: its own override, otherwise the user's global slot (Color:GetBorderKey).  Only
--- the hue comes from the key -- the opacity stays the edge slot's, so the translucent ambient tint can never hide
--- a border.
local function BorderColor(opts)
    local key = (opts and opts.borderKey) or Color:GetBorderKey()
    local r, g, b = Color:Get(key)
    return r, g, b
end

-- Every size the addon hands to the engine goes through one of these three, so the whole UI lands on the grid without
-- any call site remembering: a raw SetSize is a size that missed the grid.
function Widget:Size(frame, width, height)
    if not frame then return frame end
    local w = Media:SnapUnit(width)
    local h = height and Media:SnapUnit(height) or w
    frame:SetSize(w, h)
    -- 条：定了尺寸就按最终高度重选剖面（粗条 / 细条两张贴图）。
    if Widget.SyncBarFill then Widget:SyncBarFill(frame) end
    return frame
end

function Widget:Width(frame, width)   if frame then frame:SetWidth(Media:SnapUnit(width)) end return frame end
function Widget:Height(frame, height)
    if frame then
        frame:SetHeight(Media:SnapUnit(height))
        if Widget.SyncBarFill then Widget:SyncBarFill(frame) end
    end
    return frame
end

--- 建一个框体。template 省略时用 "BackdropTemplate"（要有 SetBackdrop）。
--- 单位框要当"安全单位按钮"用：kind = "CheckButton" + template = "SecureUnitButtonTemplate, BackdropTemplate"
--- —— 两个模板写在同一条串里实测可用（SetBackdrop / SetAttribute / 受保护标记都在）。
function Widget:CreateFrame(name, parent, width, height, template, kind)
    local frame = CreateFrame(kind or "Frame", name, parent, template or "BackdropTemplate")
    if width then Widget:Size(frame, width, height or width) end
    return frame
end

--- 细条阈值：条高 <= 6 改用单向细条剖面（4–6px 上 64 行渐变只剩 4 个台阶，读起来最像"被上方打光"）。
local THIN_BAR_MAX = 6

--- 某条高的条该用哪张剖面填充贴图。
function Widget:BarFillTexture(height)
    if height and height <= THIN_BAR_MAX then return "monet_barfill_thin" end
    return "monet_barfill_gradient"
end

-- 由 Widget:Bar 建出来的条：true = 剖面自动跟着高度走；字符串 = 调用方显式指定的材质。弱键。
local barFill = setmetatable({}, { __mode = "k" })

--- 空槽只占"损失部分"：从填充条右缘到条右端（oUF/Andromeda 的 bg 锚法）。
--- 全宽空槽 + 半透明填充会让当前血量那一段也透出空槽色，整条糊成一片；锚到填充条后
--- 满血时空槽宽 0、掉血时才露出，当前血量下面就是条底。填充贴图被 SyncBarFill 换过要重锚一次。
local function AnchorLostBG(bar, lost)
    local fill = bar and bar.GetStatusBarTexture and bar:GetStatusBarTexture()
    if not fill then return end
    lost:ClearAllPoints()
    lost:SetPoint("TOPLEFT", fill, "TOPRIGHT")
    lost:SetPoint("BOTTOMRIGHT", bar)
end

--- 按条**当前**高度重选剖面；只对 Widget:Bar 建出来、且没显式指定材质的条生效（触发点是 Widget:Size / Height，
--- 条可以是"先建、后定高"的）。只按创建时的高度选，1px 的条会拿到"粗条"那张剖面（只采样到最顶一行）；
--- 用裸 SetHeight 改高的条接不到这一步。能量条显式给了扁平材质，不走这里。
function Widget:SyncBarFill(bar, height)
    if not bar then return end
    if barFill[bar] ~= true then return end
    -- height 可省：调用方是"按锚点定高"（GetHeight 这一帧可能还没结算）时显式给一个。
    local h = height or (bar.GetHeight and bar:GetHeight())
    local key = Widget:BarFillTexture(h)
    if Marked(bar, "fillKey") == key then return end
    Mark(bar, "fillKey", key)
    bar:SetStatusBarTexture(Media:Texture(key))
    -- 换贴图会丢顶点色 / 渐变：作废统一上色的 styleGradient 幂等键，下一次上色才会重新叠。
    Mark(bar, "styleGradient", nil)
    -- 换贴图可能换掉 statusbar texture 对象，空槽锚点要跟着重贴（幂等，只在换档那一趟）。
    local lost = Marked(bar, "lostBG")
    if lost then AnchorLostBG(bar, lost) end
end

--- 建一条状态条。textureKey **不传**时按条高自动选剖面（细条 / 常规，两张都已烤进贴图），
--- 所以都不叠 Widget:BarGradient（运行时渐变会和贴图相乘 = 双倍压暗）。
--- textureKey **传了**就按字面用、不叠任何渐变（能量条走这条路径 —— 纯高亮平涂，只要顶点色）。
function Widget:Bar(parent, width, height, textureKey)
    local key = textureKey or Widget:BarFillTexture(height)
    local bar = CreateFrame("StatusBar", nil, parent)
    bar:SetStatusBarTexture(Media:Texture(key))
    bar:SetMinMaxValues(0, 1)
    bar:SetValue(1)
    -- 登记必须**在** Widget:Size 之前：Size 会调 SyncBarFill 按最终高度复核剖面，此时 barFill[bar] 还是 nil 的话那次复核空转。
    barFill[bar] = textureKey or true
    Mark(bar, "fillKey", key)
    if width then Widget:Size(bar, width, height or 18) end

    bar.bg = bar:CreateTexture(nil, "BACKGROUND")
    bar.bg:SetAllPoints()
    local r, g, b = Color:GetSurface("lost")
    bar.bg:SetColorTexture(r, g, b, 0.25)

    themed[bar] = { kind = "bar", bgAlpha = 0.25, texture = key }
    return bar
end

--- 血条的"损失部分"底（UnitFrames / Groups / Nameplates 三处共用）。底色走 SetVertexColor 而不是 SetColorTexture
--- 烧 texel —— 底面还要被顶点色动态改（血量换色、死亡灰化），烧死 texel 会堵死那条路（黑 texel × 灰顶点色 = 永远黑）。
--- UF / Groups 白底，Nameplates 黑底。subLevel 留默认 0：BarWeave 也是 BACKGROUND/0 且创建在后，天然压在 lost 之上。
--- @return the just-created "lost health" underlay texture
function Widget:LostBarBG(bar, r, g, b, subLevel)
    local lost = bar:CreateTexture(nil, "BACKGROUND", nil, subLevel)
    -- 白纯色 texel 是顶点色的载体：没贴图的 Texture 不绘制，只 SetVertexColor 时改色完全不显示
    -- （12-27 实机判例：反色透明档把职业色写进 healthLost，画面上仍是暗底）。
    -- 用白色而不是把颜色烧进 texel，后续 LostColorFor / 死亡灰化 / 风格覆盖都能继续改顶点色。
    lost:SetColorTexture(1, 1, 1, 1)
    lost:SetVertexColor(r, g, b, 1)
    AnchorLostBG(bar, lost)
    Mark(bar, "lostBG", lost)
    return lost
end

-- B1 血条刻度线（docs/DESIGN-LANGUAGE.md §10.1）：25/50/75 三道 1px hairline，色取 Color:GetEdge()
-- 的低 alpha —— 只给"读数"用的结构线，不抢填充和血量数字（同层打架时数字赢，血量文字层级天然更高）。
-- 门控：**条高 ≥10px** 才画（默认单位框 4px 不画、姓名板不接，小队 18 / 团队 24 / 首领 16 画）。
-- 几何一律取调用点传进来的**配置里的普通数字**，一次都不读帧几何：受保护框的 GetWidth / GetHeight 是
-- 机密数（BarWeave 的判例），而且三个建条点本来就有这些数（BuildUnitBars / StyleHealthBars 的参数）。
-- 幂等 + 零每帧写入：只在建条 / 样式重排 / 配置刷新 / 主题重涂四条路径上跑，从不挂 OnUpdate。
-- opts.width / opts.height 缺省时沿用旁表存的上次几何（"只改开关"的刷新路径不用重算几何）；
-- opts.enabled 缺省时读配置总开关（unitFrames.healthTicks，2027-01-01 按当前存档默认关）。刻度**建好即建**（建条期建，
-- 免得开关后第一次打开要 CreateTexture 撞上受限窗口），开关只管 Show / Hide。
local TICK_POS = { 0.25, 0.5, 0.75 }

function Widget:BarTicks(bar, opts)
    if not bar or type(bar.CreateTexture) ~= "function" then return nil end
    opts = opts or {}

    local st = Marked(bar, "tickState")
    if opts.width or opts.height then
        if not st then
            st = {}
            Mark(bar, "tickState", st)
        end
        if opts.width then st.w = opts.width end
        if opts.height then st.h = opts.height end
    end

    local w, h = st and st.w, st and st.h
    local ticks = Marked(bar, "ticks")
    -- 建：只看几何门（≥10px），不看开关 —— 开关关着也建好藏起来，之后打开才不用现场 CreateTexture。
    if not ticks and type(w) == "number" and type(h) == "number" and h >= 10 and w > 0 then
        ticks = {}
        for i = 1, #TICK_POS do
            -- OVERLAY：压过填充（ARTWORK）；吸收盾 / 治疗预估是条的子框、层级更高，盖过来时半透明不碍读。
            ticks[i] = bar:CreateTexture(nil, "OVERLAY")
        end
        Mark(bar, "ticks", ticks)
    end
    if not ticks then return nil end

    local on = opts.enabled
    if on == nil then
        local db = ns.DB and ns:DB()
        on = true
        if db and db.unitFrames and db.unitFrames.healthTicks ~= nil then
            on = db.unitFrames.healthTicks ~= false
        elseif ns.DEFAULTS and ns.DEFAULTS.unitFrames and ns.DEFAULTS.unitFrames.healthTicks ~= nil then
            on = ns.DEFAULTS.unitFrames.healthTicks ~= false
        end
    end
    if not on then
        for i = 1, #ticks do ticks[i]:Hide() end
        return nil
    end

    -- edge 低 alpha；主题重涂从 Refresh 的 kind=="bar" 分支回来重上色（见下）。
    local r, g, b, a = Color:GetEdge()
    local alpha = math.min(1, (a or 1) * 0.5)
    for i = 1, #TICK_POS do
        local t = ticks[i]
        t:ClearAllPoints()
        t:SetWidth(Media:SnapUnit(1))
        -- 三个锚点：LEFT 定 x（比例 × 宽度），TOP + BOTTOM 让竖线自己吃满条高 —— 条高变了不用重算。
        t:SetPoint("LEFT", bar, "LEFT", w * TICK_POS[i], 0)
        t:SetPoint("TOP", bar, "TOP", 0, 0)
        t:SetPoint("BOTTOM", bar, "BOTTOM", 0, 0)
        t:SetColorTexture(r, g, b, alpha)
        t:Show()
    end
    return ticks
end

-- The bar ground texture: 64x64, one-direction 45° hairlines on an 8px period (2026-10-31: 4 → 8, at 4 it read
-- as fog at 50% duty; the reference bars measure 27%).  The number is the texture's, not a taste call -- the
-- texcoord window below is measured in it.
local WEAVE_SIZE = 64

--- The Monet ground for a bar: a fine 45° hairline cloth (monet_stripe_weave) over the bar's background, so the
--- empty part reads as painted cloth instead of a flat hole.  The fill stays flat on purpose.
--- ORDER MATTERS: call AFTER the bar's other background textures, so the cloth draws over them while the fill still
--- covers it.  TILED, not stretched: one texel per physical pixel on both axes, so the 45° angle holds at any width.
--- 8px 周期的代价：比周期还细的条只能看到一条条纹的一部分（4px 血条读成虚线）—— 觉得碍眼用 Widget:BarWeaveDensity
--- 调淡，别把周期改回 4（雾感就是那么来的）。
---   opts.height 条高（默认取条自己的）;  opts.alpha 布纹不透明度（默认 0.85，要压得住底下黑/红的"掉血"色）
--- @return the weave texture, cached on the bar as __monetWeave
function Widget:BarWeave(bar, opts)
    if not bar then return nil end
    opts = opts or {}

    -- 混合模式：血条沿用默认 BLEND（0.85 的灰布要盖住空槽色），窗口大板 / 内容凹槽走 ADD ——
    -- BLEND 在亮底上几近消失（塔纳利斯 0.18 只剩 Δ5），ADD 的增益与底色无关（0.14 ≈ Δ14）。
    -- 写进 mark：主题重涂 / SyncBarFill 再调本函数时即使没带 blend，也不会被悄悄切回 BLEND。
    local blend = opts.blend or Marked(bar, "weaveBlend") or "BLEND"

    local weave = Marked(bar, "weave")
    if not weave then
        -- Same layer as the bar's other background textures, created after them, so it draws over them; the fill sits higher and still covers the cloth.
        weave = bar:CreateTexture(nil, "BACKGROUND")
        -- REPEAT on both axes: the texcoord below asks for more than one tile of the 64px stripe, so CLAMP would smear the last column.
        weave:SetTexture(Media.texture["monet_stripe_weave"], "REPEAT", "REPEAT")
        weave:SetAllPoints(bar)
        Mark(bar, "weave", weave)
    end

    -- One texel per physical pixel on both axes（tile = 64 * Mult() UI 单位）；竖向窗口**连续**（height / Mult 不取整），只把 x 取整会让 45° 斜纹被拉歪。
    -- 尺寸机密时**不写 texcoord**（12-01 实机判例）：保护框的 GetWidth / GetHeight 是机密数，做除法再传 SetTexCoord
    -- 会污染执行环境，随后暴雪自己的 Backdrop 回调抛 `Backdrop.lua:226 … tainted by 'MonetUI'`（宿主帧 MenuPlate）。
    -- 走 Secrets.Number，读不出就不写 texcoord（保留默认 0..1 铺满），等尺寸可读那趟刷新再补上平铺坐标。
    local rawW = opts.width or (bar.GetWidth and bar:GetWidth())
    local rawH = opts.height or (bar.GetHeight and bar:GetHeight())
    local width  = Secrets and Secrets.Number and Secrets.Number(rawW) or nil
    local height = Secrets and Secrets.Number and Secrets.Number(rawH) or nil
    if width and height then
        local mult = Media:Mult()
        local cols = math.max(0, width / (mult * WEAVE_SIZE))
        local v0 = 1 / WEAVE_SIZE
        local v1 = v0 + height / (mult * WEAVE_SIZE)
        weave:SetTexCoord(0, cols, v0, v1)
    end

    local r, g, b = Color:GetSurface("weave")
    -- 浓度可以被调用方钉住（Widget:BarWeaveDensity）：留 mark 而不是每次传参，免得主题刷新 / SyncBarFill 互相覆盖回默认值。
    local alpha = Marked(bar, "weaveDensity") or opts.alpha or 0.85
    weave:SetVertexColor(r, g, b, alpha)
    -- 只写我们自己的 texture；幂等，theme 重涂带不带 blend 都保持同一模式。
    weave:SetBlendMode(blend)
    Mark(bar, "weaveBlend", blend)

    -- The ground follows the theme like the flat background does.
    local entry = themed[bar]
    if entry then
        entry.weave = weave
        entry.weaveAlpha = alpha
    end
    return weave
end

--- 标题下面的一条 1px 细线（monet_hairline）。「平板 + 一条细线」是"清爽简洁"最省的一条杠杆：不加材质、不动暴雪美术。
--- @param parent 承载细线的框（通常是窗口本身）
--- @param title 以它的底边为基准（FontString 或区域）
--- @param opts { pad = 8, gap = 4, alpha = 0.45, key = 去重键 }
function Widget:HeaderRule(parent, title, opts)
    if not parent or not title then return nil end
    opts = opts or {}
    local key = "headerRule:" .. tostring(opts.key or title)
    local existing = Marked(parent, key)
    if existing then return existing end

    local tex = parent:CreateTexture(nil, "ARTWORK")
    tex:SetColorTexture(1, 1, 1, 1)
    tex:SetHeight(Media:SnapUnit(1))
    if tex.SetSnapToPixelGrid then pcall(tex.SetSnapToPixelGrid, tex, true) end
    if tex.SetTexelSnappingBias then pcall(tex.SetTexelSnappingBias, tex, 0) end
    -- **必须标成"我们的美术"**：window + deep 的面板之后还会跑 M:SweepDeep，它把认不出来的 region 当暴雪美术
    -- SetAlpha(0)。实机症状：线宽位置都对（204x1），但顶点 alpha 读出来是 0 —— 本客户端 SetAlpha 和顶点 alpha
    -- 是同一个存储；Skin:Fade 看到 "art" 标记就跳过，所以这一行是线能不能看见的关键。
    Mark(tex, "art", true)
    local r, g, b = Color:GetEdge()
    tex:SetVertexColor(r, g, b, opts.alpha or 0.45)
    Mark(parent, key, tex)

    local pad = (opts.pad or 0) * Media:Mult()
    local gap = (opts.gap or 2) * Media:Mult()

    -- 两种锚法，**默认按标题底边**（坐标无关，但对"矩形比字形小"的标题会落在字中间，如时钟窗口）；`opts.ruleTop = 26` 是固定距窗口顶边的偏移、逐窗口调。
    tex:ClearAllPoints()
    if opts.ruleTop then
        tex:SetPoint("TOPLEFT", parent, "TOPLEFT", (opts.rulePad or 8) * Media:Mult(), -opts.ruleTop * Media:Mult())
        tex:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -(opts.rulePad or 8) * Media:Mult(), -opts.ruleTop * Media:Mult())
    else
        tex:SetPoint("TOPLEFT", title, "BOTTOMLEFT", -pad, -gap)
        tex:SetPoint("TOPRIGHT", title, "BOTTOMRIGHT", pad, -gap)
    end
    return tex
end

--- 钉住一条条的织纹浓度（默认 0.85）。**本客户端 GetAlpha 和顶点色的 alpha 是同一个存储**（SetAlpha(0.25) → GetVertexColor
--- 的 a 也是 0.25），所以调淡不能用 SetAlpha：下次 BarWeave 会用 SetVertexColor 把 alpha 顶回去 —— 浓度只能走这个旋钮。
--- 用途：血条"损失部分"选实色（高亮红 / 浅灰 / 黑）时，那层布纹会把红压成灰褐 → 玩家以为设置没生效。
function Widget:BarWeaveDensity(bar, alpha)
    if not bar then return end
    Mark(bar, "weaveDensity", alpha)
    local weave = Marked(bar, "weave")
    if weave then
        local r, g, b = Color:GetSurface("weave")
        pcall(weave.SetVertexColor, weave, r, g, b, alpha)
    end
end

function Widget:Icon(parent, size, layer, sublevel)
    local icon = parent:CreateTexture(nil, layer or "ARTWORK", nil, sublevel)
    if size then Widget:Size(icon, size, size) end
    return icon
end

--- 小图标字形的唯一入口（关闭 / 最大最小化 / 方向 / 三角 / 加减 / 勾选 / 单选 / 面板展开）。
--- 用 Assets/Fonts/MonetIcons.ttf 的轮廓直接画，不需要贴图 region 或文件索引；颜色跟随主题，
--- 不加 OUTLINE，避免 1px 描边把细笔画糊粗。size 按真实像素传入（不吸附像素格），以图标光学尺寸为准。
--- @param name Media.iconGlyph 里的名字（也接受语义别名 collapse / expand / up / down / left / right）
function Widget:IconGlyph(parent, name, size, colorKey, layer)
    local text = Media:GlyphText(name)
    if not text or not parent then return nil end
    local fs = parent:CreateFontString(nil, layer or "OVERLAY")
    local px = tonumber(size) or 12
    pcall(fs.SetFont, fs, Media:Font("icon"), px, "")
    if fs.SetShadowOffset then fs:SetShadowOffset(0, 0) end
    fs:SetJustifyH("CENTER")
    fs:SetJustifyV("MIDDLE")
    fs:SetText(text)
    Widget:ColorText(fs, colorKey or "border")
    themed[fs] = { kind = "text", colorKey = colorKey or "border" }
    return fs
end

--- 修改已有图标字形的字号（exact，不吸附 12px 网格）。
function Widget:SetIconGlyphSize(fs, size)
    if not fs or not fs.SetFont then return end
    local px = tonumber(size) or 12
    pcall(fs.SetFont, fs, Media:Font("icon"), px, "")
end

--- 文本阴影政策（Andromeda 口径）：硬描边文字（flags 带 OUTLINE）不加阴影；大字轨改用 2,-2 纯黑阴影。
--- 记在旁表上而不是对象字段：`customShadow` = 调用方显式指定的阴影（如 HUD 名字压条的 1,-1），
--- `autoShadow` = 我们按字体政策设的阴影。两者分开，SetFont / FitText 重设字体时才不会把调用方的选择洗掉。
local function ShadowRaw(fs, r, g, b, a, x, y)
    if fs.SetShadowColor then pcall(fs.SetShadowColor, fs, r, g, b, a) end
    if fs.SetShadowOffset then pcall(fs.SetShadowOffset, fs, x, y) end
end

--- 按解析后的 flags 上阴影（FontString / EditBox / 全局 Font 对象都吃同一套）。导出给 Skin 与全局字体覆盖用。
function Widget:ApplyFontShadow(fs, flags)
    if not fs then return fs end
    local custom = Marked(fs, "customShadow")
    if custom then
        ShadowRaw(fs, 0, 0, 0, 1, custom.x, custom.y)
        return fs
    end
    local sh = Media:ShadowFor(flags)
    if sh then
        ShadowRaw(fs, sh.r, sh.g, sh.b, sh.a, sh.x, sh.y)
        Mark(fs, "autoShadow", true)
    else
        -- 无自定义阴影的硬边文字：清掉旧阴影（暴雪字体对象自带 1,-1 阴影，像素字上再叠一层会发糊）。
        ShadowRaw(fs, 0, 0, 0, 0, 0, 0)
        Mark(fs, "autoShadow", nil)
    end
    return fs
end

--- 调用方显式指定文字阴影（HUD 名字 / 血量数字压条的 1,-1）。幂等，之后 SetFont / FitText 仍会保留。
function Widget:TextShadow(fs, x, y)
    if not fs then return fs end
    x = tonumber(x) or 1
    y = tonumber(y) or -1
    Mark(fs, "customShadow", { x = x, y = y })
    ShadowRaw(fs, 0, 0, 0, 1, x, y)
    return fs
end

--- A FontString using the addon fonts.
-- @param key font key in Media.font ("pixel" / "large" / "cooldown"); @param colorKey "edge" | "neutral" | "highlight" | "border" | "health" | "danger" | {r,g,b}
-- @param flags 传 Media.fontFlags / outlineFlags（"默认口径"）或不传时按字号换挡；自定义 flags 尊重调用方。
function Widget:Font(parent, size, key, colorKey, justify, layer, flags)
    local fs = parent:CreateFontString(nil, layer or "OVERLAY")
    local finalSize = Media:SnapSize(size)
    local resolved = Media:EffectiveFlags(flags, finalSize)
    fs:SetFont(Media:FontFor(key, finalSize), finalSize, resolved)
    Widget:ApplyFontShadow(fs, resolved)
    fs:SetJustifyH(justify or "LEFT")
    Widget:ColorText(fs, colorKey)

    themed[fs] = { kind = "text", colorKey = colorKey }
    return fs
end

--- Re-apply an existing FontString's font (used when a widget already exists).
--- exact = true 时**不**吸附像素格（SnapSize 把 ≤10 的都夹到 10）：只有"按图标尺寸等比缩放"用得上
--- （光环图标只有 14 单位高，按比例算出来是 8 就得让它真的是 8）。
function Widget:SetFont(fs, size, key, flags, exact)
    if not fs or not fs.SetFont then return fs end
    local finalSize = exact and (tonumber(size) or 12) or Media:SnapSize(size)
    local resolved = Media:EffectiveFlags(flags, finalSize)
    local ok = pcall(fs.SetFont, fs, Media:FontFor(key, finalSize), finalSize, resolved)
    if ok then Widget:ApplyFontShadow(fs, resolved) end
    return fs
end

--- FitText 的换档动作，**提到函数外面**：以前是每次调用现造的局部闭包，而名字 / 血量在战斗里刷新很频繁。
local function ApplyFontSize(fs, size, flags)
    if fs.SetFont then
        local resolved = Media:EffectiveFlags(flags, size)
        local ok = pcall(fs.SetFont, fs, Media:FontFor("pixel", size), size, resolved)
        if ok then Widget:ApplyFontShadow(fs, resolved) end
    end
end

--- 官方名字缩写：`Ambiguate(text, "short")` 去掉 `-服务器` 后缀；机密串 / 失败原样返回。
function Widget:ShortName(text)
    if type(text) ~= "string" then return text end
    local Secrets = ns.Secrets
    if Secrets and Secrets.IsSecret(text) then return text end
    if type(_G.Ambiguate) ~= "function" then return text end
    local ok, short = pcall(_G.Ambiguate, text, "short")
    if ok and type(short) == "string" and not (Secrets and Secrets.IsSecret(short)) then
        return short
    end
    return text
end

--- 把文本塞进 `maxWidth`：默认超宽就**逐档缩小字号**（1px 步进），绝不裁字。名字最多占姓名条 70%（玩家 10-27 定），姓名板 / 单位框 /
-- 小队框全走这一个入口。`preferAbbrev=true`（单位框架名字）先走官方缩写：`Ambiguate(..., "short")` 去服务器后缀，
-- 再用 `FontString:SetTextToFit` 按宽度缩写（带省略号、允许机密串）；缩写后仍超宽才回退逐档缩字号。
-- 机密文本或宽度读回来是机密 → 不测不缩，交给 SetTextToFit / 原样按 baseSize 显示。字体按**当档字号**换挡（跨 12 要切轨）。
-- @param fs FontString；text 要显示的文本；maxWidth 允许的最大宽度（UI 单位）；preferAbbrev 名字优先官方缩写
-- @return 最终字号（未吸附网格 —— 缩字需要连续档）
function Widget:FitText(fs, text, maxWidth, baseSize, flags, minSize, boxWidth, preferAbbrev)
    if not (fs and fs.SetText) then return baseSize end
    baseSize = tonumber(baseSize) or 12
    minSize  = tonumber(minSize) or 6
    local Secrets = ns.Secrets
    local raw = text or ""
    local secretText = Secrets and Secrets.IsSecret(raw) or false

    ApplyFontSize(fs, baseSize, flags)

    if not (maxWidth and maxWidth > 0) then
        fs:SetText(raw)
        return baseSize
    end

    -- 名字框固定 SetSize 的调用方（Groups）显式传 boxWidth：盒子比限额窄就以盒子为准。
    -- **不要用 fs:GetWidth() 去猜**：自动宽度的 FontString（只锚一个点）等于把限额压成"文本自身宽度"，
    -- 同源浮点比大小，毛刺一翻就白缩一档（2026-10-28 实机：玩家名 10 号被压成 9）。
    local box = tonumber(boxWidth)
    if box and box > 0 and box < maxWidth then
        maxWidth = box
    end

    -- 官方缩写优先：SetTextToFit 要 FontString 有界宽才生效（UnitFrames 的 name 原本自动宽度）。
    local canAbbrev = preferAbbrev and type(raw) == "string" and type(fs.SetTextToFit) == "function"
    if canAbbrev then
        if type(fs.SetWidth) == "function" then pcall(fs.SetWidth, fs, maxWidth) end
        if type(fs.SetWordWrap) == "function" then pcall(fs.SetWordWrap, fs, false) end
        if secretText then
            -- 官方 API 标注允许污染代码传机密串，由 C 侧缩写/显示；不读宽度、不比较。
            pcall(fs.SetTextToFit, fs, raw)
            return baseSize
        end
        raw = Widget:ShortName(raw)
        local ok = pcall(fs.SetTextToFit, fs, raw)
        if ok then
            local truncated = false
            if type(fs.IsTruncated) == "function" then
                local okT, value = pcall(fs.IsTruncated, fs)
                if okT then
                    if Secrets then
                        truncated = Secrets.Bool(value, false)
                    else
                        truncated = value == true
                    end
                end
            end
            if truncated then return baseSize end
            local width = fs.GetStringWidth and fs:GetStringWidth() or 0
            if type(width) == "number" and not (Secrets and Secrets.IsSecret(width)) then
                if width <= maxWidth then return baseSize end
            else
                return baseSize
            end
        end
    end

    fs:SetText(raw)
    if secretText then return baseSize end

    local width = fs.GetStringWidth and fs:GetStringWidth() or 0
    if type(width) ~= "number" or (Secrets and Secrets.IsSecret(width)) then return baseSize end

    local size = baseSize
    while width > maxWidth and size > minSize do
        size = size - 1
        ApplyFontSize(fs, size, flags)
        width = fs:GetStringWidth()
        if type(width) ~= "number" or (Secrets and Secrets.IsSecret(width)) then return size end
    end
    return size
end

--- 把一个颜色键解析成 r, g, b, a；返回 nil = 不认识的键（调用方决定回退）。**这是唯一的键表**：`Widget:ColorText` 和
--- `Skin:ColorText` 都走它（以前两处各写一份，`Skin` 那份走 `Color:Get(key)`，新键在皮肤层会**静默落成 edge**）。
--- 认的键：table{r,g,b,a} / "edge" / "ambient" / "highlight" / "border" / "health" / "resource" / "danger" /
--- "neutral" / "bright" / "white"
function Widget:PaletteColor(colorKey)
    if type(colorKey) == "table" then
        return colorKey.r, colorKey.g, colorKey.b, colorKey.a or 1
    end
    if colorKey == "edge" then return Color:GetEdge() end
    if colorKey == "ambient" then return Color:GetAmbient() end
    if colorKey == "highlight" then return Color:GetHighlight() end
    if colorKey == "border" then
        -- 跟随用户的边框槽（edge / ambient / highlight / neutral）：文字和描边用同一套主题色。
        local r, g, b = Color:GetBorder()
        return r, g, b, 1
    end
    if colorKey == "health" then return Color:GetHealth() end
    if colorKey == "danger" then return Color:GetDanger() end
    if colorKey == "resource" then return Color:GetResource() end
    if colorKey == "neutral" then return Color:GetNeutral() end
    if colorKey == "bright" then
        -- 大字 / 大按钮用的高对比文字色：从 neutral 往白推、**不带彩相**（neutral 在 200×36 深色大按钮上读成"禁用"，highlight 是职业色不许进通用文字）。
        local nr, ng, nb = Color:GetNeutral()
        local k = 0.62
        return nr + (1 - nr) * k, ng + (1 - ng) * k, nb + (1 - nb) * k, 1
    end
    if colorKey == "white" then
        -- 清单#1：HUD 数字 / 计时等必须纯白、不随主题变的文字（bright 是 neutral 推白 62%，不是纯白）。
        return 1, 1, 1, 1
    end
    return nil
end

function Widget:ColorText(fs, colorKey)
    if not fs or not fs.SetTextColor then return fs end

    local r, g, b, a = Widget:PaletteColor(colorKey)
    if not r then
        r, g, b, a = Color:GetNeutral()
    end

    fs:SetTextColor(r, g, b, a or 1)
    return fs
end

function Widget:Cooldown(parent, size)
    local cd = CreateFrame("Cooldown", nil, parent, "CooldownFrameTemplate")
    cd:SetAllPoints()
    if size then Widget:Size(cd, size) end
    cd:SetDrawEdge(false)
    cd:SetDrawBling(false)
    cd:SetDrawSwipe(true)
    cd:SetHideCountdownNumbers(false)
    Widget:StyleCooldownText(cd)
    return cd
end

--- Style the built-in countdown numbers of a Cooldown widget.
function Widget:StyleCooldownText(cd, size, key, color, flags, exact)
    if not cd then return end
    for _, region in ipairs({ cd:GetRegions() }) do
        if region and region.GetObjectType and region:GetObjectType() == "FontString" then
            local px = exact and (tonumber(size) or 12) or Media:SnapSize(size)
            local resolved = Media:EffectiveFlags(flags, px)
            local ok = pcall(region.SetFont, region, Media:FontFor(key or "cooldown", px), px, resolved)
            if ok then Widget:ApplyFontShadow(region, resolved) end
            local r, g, b = 1, 1, 1
            if type(color) == "table" then r, g, b = color.r, color.g, color.b end
            pcall(region.SetTextColor, region, r, g, b, 1)
        end
    end
end

-- ---------------------------------------------------------------------------
-- 箭头：**只 ship 一张朝上的图**，其余方向全部靠这里转（四张图 = 四处生成、四处改比例、四处漂移）：
--   * up ↔ down 是 180°，用 4 参 `SetTexCoord` 双轴镜像 —— 逐像素精确、**不重采样**；
--   * left / right 是 90°，4 参 texcoord 做不了（本客户端没有 8 参形式），走 `Texture:SetRotation`。
-- **旋转口径**：`SetRotation(θ)` 把贴图**逆时针**转 θ 弧度；基图朝上时 θ=+π/2 → 朝左、-π/2 → 朝右。
-- 12.1.5 踩过一次（照抄 Ellesmere 那组 —— 它是**基图朝左** —— 左右正好反了）：**换基图方向就要重新推**。
local ARROW_ROT = { left = math.pi / 2, right = -math.pi / 2 }
local ARROW_UV = {
    up    = { 0, 1, 0, 1 },
    down  = { 1, 0, 1, 0 },   -- 双轴镜像 = 精确的 180°，任何图形都成立
    left  = { 0, 1, 0, 1 },
    right = { 0, 1, 0, 1 },
}

--- 把一张**朝上的**箭头贴图转到 dir（"up"/"down"/"left"/"right"）；幂等。配合 `Skin:SwapArt` 用：先换成本仓的图（它会把 texcoord 归 0..1），再转方向。
function Widget:Arrow(tex, dir)
    if not tex then return tex end
    -- 顶点形状（零材质字形）：改画成对应方向的三角，保留当前染色；SetTexCoord/SetRotation 会把形状裁歪。
    if Marked(tex, "shapeKind") then
        local span = Marked(tex, "shapeSpan") or 0.9
        local color
        if type(tex.GetVertexColor) == "function" then
            local okC, r, g, b, a = pcall(tex.GetVertexColor, tex)
            if okC and type(r) == "number" and Secrets.CanRead(r) then
                color = { r = r, g = g, b = b, a = a }
            end
        end
        if not SHAPES[dir] then dir = "up" end
        Widget:Shape(tex, dir, { span = span, color = color })
        return tex
    end
    if type(tex.SetTexCoord) ~= "function" then return tex end
    local uv = ARROW_UV[dir]
    if not uv then dir, uv = "up", ARROW_UV.up end
    pcall(tex.SetTexCoord, tex, uv[1], uv[2], uv[3], uv[4])
    if type(tex.SetRotation) == "function" then
        pcall(tex.SetRotation, tex, ARROW_ROT[dir] or 0)
    end
    return tex
end

--- Our close button: UIPanelCloseButton 的尺寸与行为 + **统一的 ✕ 材质**。
-- 皮肤这一步刻意放在工厂里、不留给调用点（2026-11-03：InfoBar 属性面板漏了这一句，就是暴雪的红色圆钮）。
-- `Skin:CloseButton` 幂等，所以 SimpleConfig / Bags 那两处显式调用重复跑也无害，不必删。
function Widget:CloseButton(parent, size)
    local btn = CreateFrame("Button", nil, parent, "UIPanelCloseButton")
    Widget:Size(btn, size or 24)
    -- Skin.lua 在 Utils.xml 里排在本文件**之后**，加载期拿不到；调用发生在运行期，届时它已就位。
    local Skin = ns.Skin
    if Skin and type(Skin.CloseButton) == "function" then
        Skin:CloseButton(btn)
    end
    return btn
end

--- 我们自己的轻量底衬：替掉 Blizzard 九宫格的 9 个 region。
--- 为什么动它（2026-12-13 实测）：`SetBackdrop` 一次铺 Center + 八条边，本客户端 `Backdrop.lua`
--- 的 `textureUVs` 是写死的 9 项、`NineSliceUtil.ApplyLayout` 全建 —— 而我们只用 1px 直角细线。
--- 实机 591 个底衬 = 5,319 张贴图；关掉美化后占用从 26.1 MB 掉到 8.6 MB，这 17.5 MB 的大头就是它们。
--- **第一版做错过一次**（14:23 实机「背景变得很扎眼」）：把描边色铺成整框一张、填充半透明压在上面，
--- 描边色从填充底下透出来，整块背景被抬亮。所以描边必须是**真的环**：
---   底部 1 张填充（BACKGROUND 层，内缩 edge 像素）+ 4 条 1px 边条（BORDER 层，与旧九宫格的边同层）。
--- 两张表都**按需创建**：`borderAlpha = 0` 的框只留填充 1 张；`bgAlpha = 0` 的只留边条。
--- 典型成本：有框的 5 张 / 无框的 1 张（旧口径一律 9 张）。
--- 几何全靠 SetPoint 偏移交给引擎，Lua 侧不做 `width - edgeSize` 算术，机密尺寸的框也不再走
--- SetupTextureCoordinates 那条抛错路径。
local surfaces = setmetatable({}, { __mode = "k" })

local function TrackAdded(tex)
    local Sk = ns.Skin
    if Sk and type(Sk.Track) == "function" then Sk:Track(tex) end
end

--- 填充（底）：第一次真的要用（alpha > 0）时才建。
local function EnsureFill(frame, s)
    if s.fill then return s.fill end
    local edge = s.edgeSize or 1
    local t = frame:CreateTexture(nil, "BACKGROUND")
    t:SetPoint("TOPLEFT", frame, "TOPLEFT", edge, -edge)
    t:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -edge, edge)
    s.fill = t
    TrackAdded(t)
    return t
end

--- 四条边条（上 / 下 / 左 / 右），同样按需建；四角各画一遍也无所谓（都是实色）。
local function EnsureEdges(frame, s)
    if s.edges then return s.edges end
    local edge = s.edgeSize or 1
    local top = frame:CreateTexture(nil, "BORDER")
    top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    top:SetHeight(edge)
    local bottom = frame:CreateTexture(nil, "BORDER")
    bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
    bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    bottom:SetHeight(edge)
    local left = frame:CreateTexture(nil, "BORDER")
    left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -edge)
    left:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, edge)
    left:SetWidth(edge)
    local right = frame:CreateTexture(nil, "BORDER")
    right:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, -edge)
    right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, edge)
    right:SetWidth(edge)
    s.edges = { top, bottom, left, right }
    for i = 1, 4 do TrackAdded(s.edges[i]) end
    return s.edges
end

--- 重排几何（UI 缩放变了要重跑：edgeSize 是物理像素）。
local function LayoutSurface(frame, s)
    local edge = s.edgeSize or 1
    if s.fill then
        s.fill:ClearAllPoints()
        s.fill:SetPoint("TOPLEFT", frame, "TOPLEFT", edge, -edge)
        s.fill:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -edge, edge)
    end
    if s.edges then
        local top, bottom, left, right = s.edges[1], s.edges[2], s.edges[3], s.edges[4]
        top:ClearAllPoints();   top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0);   top:SetHeight(edge)
        bottom:ClearAllPoints(); bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0); bottom:SetHeight(edge)
        left:ClearAllPoints();  left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -edge)
        left:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, edge);  left:SetWidth(edge)
        right:ClearAllPoints(); right:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, -edge)
        right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, edge); right:SetWidth(edge)
    end
end

--- (Re)build the surface geometry.  Split out of Theme so it can re-run on its own: every value here is
--- derived from Media:Mult(), so a UI scale change invalidates all of them.
function Widget:ApplyBackdrop(frame, opts)
    -- 覆盖面与以前逐帧一致：只给**本来就会挂背板**的框（BackdropTemplate）做底衬。
    -- 没模板的框以前就没有底、现在也不新加 —— 否则等于顺手给它们补了一块深色板，外观会变。
    if not frame or type(frame.CreateTexture) ~= "function" or not frame.SetBackdrop then return end
    local edge = (opts and opts.thickness or 1) * Media:Mult()
    local s = surfaces[frame]
    local relayout = false
    if not s then
        s = { edgeSize = edge }
        surfaces[frame] = s
        relayout = true
    elseif s.edgeSize ~= edge then
        s.edgeSize = edge
        relayout = true
    end
    -- 同参数重入不再重刷 5 个 region 的锚点/尺寸（Theme、RefreshThemes(否) 都会到这里）。
    if relayout and (s.fill or s.edges) then LayoutSurface(frame, s) end
    -- 普查仍按这个键数：语义 = "这个框挂的是我们自己的底衬"（不再是 SetBackdrop）。
    Mark(frame, "backdrop", s)
    Mark(frame, "backdropPending", nil)
end

--- 底衬底色的唯一写入点。接过轻量底衬的框写我们那张填充贴图；其余（暴雪自己带背板的框、
--- 提示框 / 菜单）仍走它自己的 `SetBackdropColor` —— 未接管的框行为一个字节都不变。
--- alpha = 0 时不建贴图（无底的框不该为"透明"付一张 region）。
function Widget:BackdropColor(frame, r, g, b, a)
    local s = frame and surfaces[frame]
    if s then
        local alpha = a or 1
        if alpha <= 0 and not s.fill then return true end
        local t = EnsureFill(frame, s)
        if s.fillShown and s.fillR == r and s.fillG == g and s.fillB == b and s.fillA == alpha then
            return true
        end
        if not s.fillShown then
            t:Show()
            s.fillShown = true
        end
        t:SetColorTexture(r, g, b, alpha)
        s.fillR, s.fillG, s.fillB, s.fillA = r, g, b, alpha
        return true
    end
    if frame and type(frame.SetBackdropColor) == "function" then
        return (pcall(frame.SetBackdropColor, frame, r, g, b, a))
    end
    return false
end

--- 描边色（边框）的唯一写入点，口径同上：alpha = 0 就不建那 4 条边条。
function Widget:BorderColor(frame, r, g, b, a)
    local s = frame and surfaces[frame]
    if s then
        local alpha = a or 1
        if alpha <= 0 then
            if s.edges and not s.edgesHidden then
                for i = 1, #s.edges do s.edges[i]:Hide() end
                s.edgesHidden = true
            end
            return true
        end
        local edges = EnsureEdges(frame, s)
        if not s.edgesHidden
            and s.borderR == r and s.borderG == g and s.borderB == b and s.borderA == alpha then
            return true
        end
        for i = 1, #edges do
            if s.edgesHidden then edges[i]:Show() end
            edges[i]:SetColorTexture(r, g, b, alpha)
        end
        s.edgesHidden = false
        s.borderR, s.borderG, s.borderB, s.borderA = r, g, b, alpha
        return true
    end
    if frame and type(frame.SetBackdropBorderColor) == "function" then
        return (pcall(frame.SetBackdropBorderColor, frame, r, g, b, a))
    end
    return false
end

--- 账本自查：主题过的框里，谁的宽 / 高**此刻**读不出普通数字。
--- 这些框正是 Backdrop `SetupTextureCoordinates` 会抛
--- "... arithmetic on local 'width' (a secret number value, while execution tainted by 'MonetUI')" 的候选
--- —— `pcall` 包不住（那是客户端 C 侧回调），只能从源头不去给它们建九宫格 / 等脱战再建。
--- 返回 (名单, 总数)。
function Widget:AuditSecretSizes()
    local bad, total = {}, 0
    for frame in pairs(themed) do
        total = total + 1
        local okW, w = pcall(frame.GetWidth, frame)
        local okH, h = pcall(frame.GetHeight, frame)
        local badNow = not okW or not okH
        if not badNow and Secrets then
            badNow = Secrets.Number(w) == nil or Secrets.Number(h) == nil
        end
        if badNow then
            bad[#bad + 1] = self:FrameLabel(frame)
                .. (Marked(frame, "backdropPending") and "（pending）" or "（已建背板！）")
        end
    end
    return bad, total
end

--- Register a frame for themed background + border. @param opts table { thickness=, bgAlpha=, borderAlpha=, bgTexture=, borderKey= }
function Widget:Theme(frame, opts)
    if not frame then return frame end
    opts = opts or {}
    opts.thickness = opts.thickness or 1
    opts.bgAlpha = opts.bgAlpha or 0.85
    opts.kind = "frame"

    themed[frame] = opts

    Widget:ApplyBackdrop(frame, opts)
    Widget:Refresh(frame, opts)
    return frame
end

function Widget:Refresh(frame, opts)
    opts = opts or themed[frame] or {}

    -- 上一次因为尺寸机密跳过了建背板（见 ApplyBackdrop）：这里补一枪，尺寸可读了就补上。
    if frame.SetBackdrop and Marked(frame, "backdropPending") then
        Widget:ApplyBackdrop(frame, opts)
    end

    if opts.kind == "pixelglow" then
        -- 像素环：颜色跟主题走，刷新只重新上色，不动几何。
        Widget:RefreshPixelGlow(frame)
    elseif opts.kind == "bar" then
        if frame.bg then
            local r, g, b = Color:GetSurface("lost")
            frame.bg:SetColorTexture(r, g, b, opts.bgAlpha or 0.25)
        end
        -- The woven ground follows the theme like the flat background does, and its texcoord window follows the UI scale.
        if opts.weave then
            Widget:BarWeave(frame, { alpha = opts.weaveAlpha })
        end
        -- B1 刻度线跟主题重涂（edge 色变了）：只刷**已建过**的（Marked 为 nil 的一根都不跑，
        -- 主题事件因此永远不会在受限窗口里现场 CreateTexture）。
        if Marked(frame, "ticks") then
            Widget:BarTicks(frame)
        end
    elseif opts.kind == "text" then
        Widget:ColorText(frame, opts.colorKey)
    elseif surfaces[frame] or frame.SetBackdropColor then
        -- 底色的阶梯档：默认 panel（常规窗底），正文凹槽这类要"比窗口亮一档"的传 bgSurface = "lost"。
        -- 悬停档（hover）也走**命名档**，不在这里现算乘数：实测 D +3 时有效底 L* 12.6 → 15.0、正文对比度
        -- 5.72 → 5.38，仍在线内（天花板是 +10）；`hover` 是在 panel 之上定义的一档，所以只对常态底生效。
        local base = opts.bgSurface or "panel"
        local hovered = opts.hovered and true or false
        local pr, pg, pb
        -- 悬停短过渡：登记了 hoverFade 的框按 hoverMix (0..1) 在 panel↔hover 间插值；未登记走原来的瞬时切档。
        local mix = opts.hoverMix
        if mix and mix > 0 and mix < 1 and base == "panel" then
            local ar, ag, ab = Color:GetSurface("panel")
            local br, bg2, bb = Color:GetSurface("hover")
            pr, pg, pb = Math:Lerp(ar, br, mix), Math:Lerp(ag, bg2, mix), Math:Lerp(ab, bb, mix)
        else
            pr, pg, pb = Color:GetSurface(hovered and base == "panel" and "hover" or base)
        end
        -- **通透度**（作者 11-14：「很多大块的灰色，不够通透」）：乘在调用点 alpha 上的按档系数。只作用于**底衬**
        -- （SetBackdropColor），不碰条填充 / 织纹 / 文字 / 边框。`bgAlpha = 0.96` 散在 ~40 个调用点上，逐点改既漏
        -- 又难回退；在阶梯这一层收口，全窗口一次到位。panel ≈0.77、lost ≈0.60（大块灰的主源）、hover 不能更实。
        local bgAlpha = opts.bgAlpha or 0.85
        -- 提案 b（批次 1 第 4 项）：HUD 档 0.92 在正文合成 CR < 4.5 的地图允许向上借 0.96 ——
        -- 判定在 Color 的纠偏层（Color:HudBorrowed），这里只执行借档；阶梯表不新增值，借的是相邻既有档。
        if bgAlpha == 0.92 and Color:HudBorrowed() then
            bgAlpha = 0.96
        end
        local fill = bgAlpha * (opts.fillFull and 1 or (SURFACE_FILL[base] or 1))
        -- 12-12：`fillFull = true` 的框跳过 panel 折扣（0.60）。只给单位框这种"小面积、衬托血条"的板用 ——
        -- 大块窗底不走这条，否则 11-14 拍板的通透感会被整面抹平。
        -- 轻量底衬：写我们那两张贴图（未接管的框在这里回落到它自己的 SetBackdropColor，行为不变）。
        Widget:BackdropColor(frame, pr, pg, pb, fill)

        local state = opts.borderState
        if state then
            -- A live state (threat glow ...) outranks the themed colour and lives in this opts table, so a theme-refresh broadcast re-applies *it* instead of stomping it.
            Widget:BorderColor(frame, state.r, state.g, state.b, state.a or 1)
        else
            -- alpha 只从**常态那一份**取（opts.borderAlpha → edge 的 a），highlight 只贡献 RGB：GetHighlight 自带 a=0.5（高亮文字强度），当边框 alpha 会让悬停边框更暗。
            local r, g, b = BorderColor(opts)
            local _, _, _, a = Color:GetEdge()
            if hovered then
                -- §7-a：悬停那一拍边框换成 highlight（只亮不跳），alpha 保持这一块板自己的。
                r, g, b = Color:GetHighlight()
            end
            -- 边框也收细（`SURFACE_BORDER`）：显式 0 仍是 0，其余一律乘系数。
            local ba = opts.borderAlpha or a or 1
            if ba ~= 0 then
                ba = ba * SURFACE_BORDER
                -- 提案 a（批次 1 第 4 项）：L* 纠偏仍够不到边框线的地图，结构线 alpha 抬一步
                -- （0.55→0.75 口径，Color:EdgeAlphaLift；常态地图返回 1 = 一字节不动）。夹在 1
                -- 以下：显式 borderAlpha=1 的窗不因借档越权变全不透明。
                ba = math.min(1, ba * Color:EdgeAlphaLift())
            end
            Widget:BorderColor(frame, r, g, b, ba)
        end

        -- 面板 / 凹槽的装饰织纹也跟着主题走：themed 登的是 kind="frame"，上面的 "bar" 分支够不着（以前换地图后斜纹停在旧色）。不传 blend：BarWeave 从 weaveBlend mark 读回 ADD。
        if opts.weave and opts.weaveAlpha ~= nil then
            Widget:BarWeave(frame, { alpha = opts.weaveAlpha })
        end
    end
end

--- Give a themed frame a live border colour, or take it back with no colour.
-- The override is kept in the widget's theme entry, so a MONETUI_THEME_CHANGED repaint applies the same override
-- rather than resetting to the global slot.  Returns false for a frame that was never themed.
function Widget:SetBorderState(frame, r, g, b, a)
    local opts = frame and themed[frame]
    if not opts then return false end

    if r then
        -- The table is reused: the state layer repaints the border on every pulse frame, a fresh table would be garbage.
        local state = opts.borderState
        if not state then
            state = { r = r, g = g, b = b, a = a }
            opts.borderState = state
        else
            state.r, state.g, state.b, state.a = r, g, b, a
        end
    else
        opts.borderState = nil
    end
    Widget:Refresh(frame, opts)
    return true
end

--- 悬停整块提亮（A5 / D +3）的唯一入口：把悬停态写进 widget 自己的主题条目，再重刷一次。和 `SetBorderState`
-- 同一套理由：状态存在 `themed[frame]` 的 opts 里，所以 MONETUI_THEME_CHANGED 重涂时**重放的是悬停态**；
-- 同一拍里背板（hover）和边框（highlight）一起动。只吃命名档，不现算乘数。
-- @return false 表示这个框没进过工厂（没登记），调用方自己退回原路径
--- 悬停短过渡：统一走 Fx:Tween（共享主循环）；只给 Widget:Theme 过的自建框登记，暴雪框走瞬时切档。
local HOVER_FADE_SEC = Math.FX.hoverFade
--- 给**我们自己**的背板登记「悬停短过渡」：只认 Widget:Theme 登过记的框，暴雪控件拿不到 themed 条目 ⇒ 返回 false。
function Widget:EnableHoverFade(frame)
    local opts = frame and themed[frame]
    if not opts then return false end
    opts.hoverFade = true
    return true
end

function Widget:SetHoverLift(frame, on)
    local opts = frame and themed[frame]
    if not opts then return false end

    local hovered = on and true or false
    if (opts.hovered and true or false) == hovered then return true end
    opts.hovered = hovered or nil
    if opts.hoverFade and frame.CreateTexture and Fx and Fx:FadeOn() then
        local target = hovered and 1 or 0
        local from = opts.hoverMix or 0
        opts.hoverMix = from
        Fx:Tween(frame, from, target, HOVER_FADE_SEC, function(v)
            local live = themed[frame]
            if not live then return end
            live.hoverMix = v
            Widget:Refresh(frame, live)
        end)
    else
        if Fx then Fx:Cancel(frame) end
        opts.hoverMix = nil
        Widget:Refresh(frame, opts)
    end
    return true
end
--- Re-tint every widget created through the factory.  Also re-derives the backdrop geometry, not just the
-- colours: edgeSize / insets come from Media:Mult(), so a UI scale change leaves them stale (`rescale` is set
-- by the UI_SCALE_CHANGED handler; on an ordinary theme change only the colours move).
function Widget:RefreshThemes(rescale)
    for frame, opts in pairs(themed) do
        if frame then
            if rescale and opts.kind == "frame" then
                Widget:ApplyBackdrop(frame, opts)
            end
            Widget:Refresh(frame, opts)
        end
    end
    -- 槽位织纹独立于 themed（按钮常同时登记了边框/底色），这里只重涂织纹顶点色。
    for frame, paint in pairs(slotPaints) do
        if frame and paint then pcall(paint) end
    end
end

--- Border only (no background) using the current border colour.
function Widget:ApplyBorder(frame, thickness, borderKey)
    local r, g, b
    if borderKey then
        r, g, b = Color:Get(borderKey)
    else
        r, g, b = Color:GetBorder()
    end
    local _, _, _, a = Color:GetEdge()
    thickness = thickness or 1
    -- 只画边、不画底：同一套两张贴图，填充涂成全透明即可（旧的 9 片 NineSlice 在这里同样只用 1 张、白烧 8 张）。
    Widget:ApplyBackdrop(frame, { thickness = thickness })
    Widget:BackdropColor(frame, 0, 0, 0, 0)
    Widget:BorderColor(frame, r, g, b, a or 1)
    return frame
end

--- 光环类小按钮的 1px 主题边框重涂(共用点):UnitFrames 的 AuraContainer 与 Nameplates 的 debuff 色带原本各写一套。
--- 带 Backdrop 的框体 → 交给 Widget:ApplyBorder(顺带重建几何),颜色恒走主题边框色;
--- 纯 Texture → 先垫白 texel 再 SetVertexColor(染色走顶点色,_CHANGED 之后可重复重涂,texel 不烧死)。
--- r/g/b 缺省 = 当前主题边框色;pcall 全程兜底(受限环境这些目标可能暂时拿不到)。
--- @return the target (for chaining), ok=nil when the target was unusable
function Widget:TintIconBorder(target, r, g, b, a)
    if not target or type(target) ~= "table" then return target end
    if type(target.SetBackdropBorderColor) == "function" then
        return self:ApplyBorder(target, 1)
    end
    if r == nil then r, g, b = Color:GetBorder() end
    pcall(target.SetColorTexture, target, 1, 1, 1, 1)   -- white stencil, tint by vertex colour
    pcall(target.SetVertexColor, target, r, g, b, a or 1)
    return target
end

--- Subtle hover highlight used by the modules: one shared driver breathes the border alpha every ~1.2 s between
--- 40% and full while hovered -- the Andromeda "button hover animation" idea, run against our border slot so it
--- reads as the Monet edge quietly pulsing.
local pulsing = setmetatable({}, { __mode = "k" })
local PULSE_PERIOD = 1.2
local pulseSubId = nil

--- Put a border back to whatever it should show when not hovered: its live dynamic state (quality, threat) if it has one, otherwise the theme slot.
local function RestoreBorder(frame)
    if not frame or not (surfaces[frame] or frame.SetBackdropBorderColor) then return end
    local opts = themed[frame]
    local st = opts and opts.borderState
    if st then
        Widget:BorderColor(frame, st.r, st.g, st.b, st.a or 1)
    else
        local r, g, b = BorderColor(opts)
        local _, _, _, a = Color:GetEdge()
        Widget:BorderColor(frame, r, g, b, a or 1)
    end
end

--- IsMouseOver that can never raise.  This client declares IsMouseOver's return as SecretWhenAnchoringSecret:
-- it is a SECRET boolean whenever the frame's anchoring is secret (protected frames in combat), pcall does not
-- help -- the call succeeds and hands back a secret -- and `not secret` / `secret and x` raise.  Every hover
-- question goes through this one guarded answer; the secret test must come before ANY comparison.
function Widget:IsMouseOver(frame)
    if not frame or type(frame.IsMouseOver) ~= "function" then return false end
    local ok, value = pcall(frame.IsMouseOver, frame)
    if not ok then return false end
    if type(_G.issecretvalue) == "function" and _G.issecretvalue(value) then return false end
    if value == nil then return false end
    return value and true or false
end

--- 呼吸订阅只在**账上真有为悬停而呼吸的框**时存在（照 Nameplates:SyncGuard 的写法：计数归零就摘订阅）。以前两条
--- 都是错的：`Pulse` 每调一次就新挂一条每帧回调、老 id 被覆盖、永不摘（鼠标扫过一排背包格子 = 永久多挂 N 条）；
--- `UnPulse` 又无条件摘整条订阅，先离开的那个会把还悬停着的动画和收尾一起带走（边框永久停在半透明）。
--- tick 与 SyncPulse 互相引用，所以先前置声明、再各写实现：写反了其中一个是**全局 nil**，第一次悬停才炸。
local PulseTick, SyncPulse

--- Border breath tick, driven by the unified scheduler (batch B).
PulseTick = function(elapsed)
    for frame, st in pairs(pulsing) do
        if not frame:IsShown() or not Widget:IsMouseOver(frame) then
            -- lost the leave event (hidden / teleported) -- close out by hand
            pulsing[frame] = nil
            if frame.icon then frame.icon:SetVertexColor(1, 1, 1) end
            RestoreBorder(frame)
        else
            st.t = st.t + elapsed
            local wave = 0.5 + 0.5 * math.sin(st.t * (2 * math.pi) / PULSE_PERIOD)
            Widget:BorderColor(frame, st.r, st.g, st.b, st.amax * (0.4 + 0.6 * wave))
        end
    end
    -- 账被自己清空了（框藏了 / 传送了，没收到 OnLeave）：这一拍起没有活，把订阅摘掉。
    SyncPulse()
end

SyncPulse = function()
    if next(pulsing) == nil then
        if pulseSubId then
            Scheduler:Unregister(pulseSubId)
            pulseSubId = nil
        end
    elseif not pulseSubId then
        pulseSubId = Scheduler:EveryFrame(PulseTick, "控件:呼吸边框")
    end
end

--- Start the border breath on a frame.  Public so hand-written hover scripts (bag slots also drive a tooltip) breathe exactly like Widget:Highlight -- one driver, one look.
--   r,g,b 色相;  amax 峰值 alpha（默认 1）
function Widget:Pulse(frame, r, g, b, amax)
    if not frame or not (surfaces[frame] or frame.SetBackdropBorderColor) then return end
    pulsing[frame] = { r = r, g = g, b = b, amax = amax or 1, t = 0 }
    Widget:BorderColor(frame, r, g, b, amax or 1)
    SyncPulse()
end

--- Stop the breath and put the border back (dynamic state first); 只摘**这一个框**，别的框还在呼吸时订阅得留着。
function Widget:UnPulse(frame)
    if not frame then return end
    pulsing[frame] = nil
    SyncPulse()
    RestoreBorder(frame)
end

function Widget:Highlight(frame, alpha)
    frame:SetScript("OnEnter", function(self)
        if self.icon then self.icon:SetVertexColor(1.2, 1.2, 1.2) end
        local r, g, b = Color:GetHighlight()
        local st = themed[self] and themed[self].borderState
        if st then r, g, b = st.r, st.g, st.b end   -- pulse the live hue
        Widget:Pulse(self, r, g, b, alpha or 1)
    end)
    frame:SetScript("OnLeave", function(self)
        if self.icon then self.icon:SetVertexColor(1, 1, 1) end
        Widget:UnPulse(self)
    end)
    return frame
end

--- The Monet button/slot "material": a seamless weave tile UNDER the content plus an ADD-blended top-lit sheen OVER it.
-- Both layers are tintable (one theme colour drives the material) and purely additive, so the frame itself is untouched —
-- safe on Blizzard secure buttons.  Weave uses ADD so a low vertex alpha reads as cloth grain, not a grey wash.
--   opts.weaveAlpha / opts.alpha 强度;  2027-01-01 简洁化精修默认档 0.25→0.10：
--   斜纹从「布面主角」退成「微纹理」，控件靠 sheen（顶部柔光，调用点给 0.06）读出 Andromeda 式弱体积感；
--   opts.r,g,b 显式色; opts.weaveLayer,Sublevel / layer,Sublevel 绘制层 (BACKGROUND/2, OVERLAY/1)
-- 织纹颜色取 `Color:GetSurface("weave")`，与窗口大板 / 凹槽同色系；画笔挂独立弱表 slotPaints，RefreshThemes 末尾
-- 只重写顶点色、不碰几何与脚本。主题色每次重涂都重新取、**不缓存进闭包**（缓存会让换地图后按钮停在旧色）。
function Widget:ButtonMaterial(frame, opts)
    if Marked(frame, "material") then return Marked(frame, "material") end
    opts = opts or {}

    local weave = frame:CreateTexture(nil, opts.weaveLayer or "BACKGROUND", nil, opts.weaveSublevel or 2)
    -- Same fine 45° hatch as the bar ground, tiled 1 texel = 1 physical pixel, so neighbouring buttons continue it.
    weave:SetTexture(Media.texture["monet_stripe_weave"], "REPEAT", "REPEAT")
    weave:SetAllPoints(frame)
    -- ADD blend: the hatch brightens the black well instead of painting over it, so a low vertex alpha reads as grain.
    weave:SetBlendMode("ADD")
    -- 尺寸安全门（与 BarWeave 同源）：ButtonMaterial 会套到暴雪的受保护按钮，战斗中 GetWidth / GetHeight 是机密数；走 Secrets.Number，读不出保留默认 0..1。
    local function FitWeave()
        local okW, rawW = pcall(frame.GetWidth, frame)
        local okH, rawH = pcall(frame.GetHeight, frame)
        local fw = okW and Secrets and Secrets.Number and Secrets.Number(rawW) or nil
        local fh = okH and Secrets and Secrets.Number and Secrets.Number(rawH) or nil
        if not fw or not fh then return end
        local mult = Media:Mult()
        weave:SetTexCoord(0, math.max(0, fw / (mult * WEAVE_SIZE)),
            0, math.max(0, fh / (mult * WEAVE_SIZE)))
    end
    FitWeave()
    -- Action buttons are created at Blizzard's template size and resized later; re-fit so the hatch stays 1:1.
    -- **只有我们自己的框才挂 OnSizeChanged**：给暴雪的受保护按钮写脚本槽等于把它们标脏，之后它自己的
    -- SetShown / 冷却刷新都算"以 MonetUI 的名义执行"。暴雪那一侧改用轮询比对尺寸（同样 1:1）。
    local fname = frame.GetName and frame:GetName()
    if type(frame.HookScript) == "function" and fname and fname:find("^MonetUI") then
        frame:HookScript("OnSizeChanged", FitWeave) -- TAINT-OK: 名字门控，只挂我们自己的框
    else
        local lastW, lastH
        Widget:PollWatch(frame, function()
            -- 用闭包里的 frame（不用 self:）：test-skin-lua 会把 self:X 当成 Widget 方法去校验。先过 Secrets.Number。
            local okW, rawW = pcall(frame.GetWidth, frame)
            local okH, rawH = pcall(frame.GetHeight, frame)
            local w = okW and Secrets and Secrets.Number and Secrets.Number(rawW) or nil
            local h = okH and Secrets and Secrets.Number and Secrets.Number(rawH) or nil
            if w and h and (w ~= lastW or h ~= lastH) then
                lastW, lastH = w, h
                FitWeave()
            end
        end, 0.5)
    end
    local weaveAlpha = opts.weaveAlpha or 0.10
    local function PaintWeave()
        -- 主题色**每次重取**，绝不缓存进闭包：MONETUI_THEME_CHANGED 回来重涂时存成 upvalue 就永久停在旧主题。
        local cr, cg, cb
        if opts.r ~= nil then
            cr, cg, cb = opts.r, opts.g, opts.b
        else
            cr, cg, cb = Color:GetSurface("weave")
        end
        weave:SetVertexColor(cr or 1, cg or 1, cb or 1, weaveAlpha)
    end
    PaintWeave()
    -- 主题重涂单独挂弱表（**不写 themed[frame]** —— 这些按钮多半已被 Widget:Theme 登记，覆盖会丢边框/底色条目）。
    slotPaints[frame] = PaintWeave

    local sheen = frame:CreateTexture(nil, opts.layer or "OVERLAY", nil, opts.sublevel or 1)
    sheen:SetTexture(Media.texture["monet_barfill"])
    sheen:SetAllPoints(frame)
    sheen:SetBlendMode("ADD")
    -- The sheen is a flat base colour too; the top-lit look comes from this gradient (under ADD a dark end stops adding).
    Widget:TopLight(sheen)
    sheen:SetVertexColor(opts.r or 1, opts.g or 1, opts.b or 1, opts.alpha or 0)

    Mark(frame, "material", { weave = weave, sheen = sheen })
    return Marked(frame, "material")
end

--- Soft drop shadow around a frame: four gradient strips reaching outward from the frame edge (opaque where they touch
-- the frame, fading to nothing at the far side), tinted from the Monet ambient tone.  Pure SetGradient geometry -- no
-- texture ships, and the fade direction is explicit per side, which one edgeFile texture cannot guarantee.
--   opts.size   reach, in physical pixels (default 6);  opts.alpha  opacity at the frame edge (default 0.55)
function Widget:Shadow(frame, opts)
    if not frame then return nil end
    if Marked(frame, "shadow") then return Marked(frame, "shadow") end
    opts = opts or {}

    -- The shadow sits one level below the frame; a level-0 frame would tie with its own child, so lift the frame first.
    if frame.GetFrameLevel and frame:GetFrameLevel() < 1 then
        frame:SetFrameLevel(1)
    end

    local reach = (opts.size or 6) * Media:Mult()
    local a = opts.alpha or 0.55
    local ar, ag, ab = Color:GetAmbient()
    local r, g, b = ar * 0.3, ag * 0.3, ab * 0.3

    local sh = CreateFrame("Frame", nil, frame)
    sh:SetFrameLevel(frame:GetFrameLevel() - 1)
    sh:SetAllPoints(frame)
    pcall(sh.EnableMouse, sh, false)
    Mark(frame, "shadow", sh)

    local function MakeColor(rr, gg, bb, aa)
        if type(CreateColor) == "function" then return CreateColor(rr, gg, bb, aa) end
        return { GetRGBA = function() return rr, gg, bb, aa end }
    end
    local far  = MakeColor(r, g, b, 0)
    local near = MakeColor(r, g, b, a)

    local okAll = false
    -- Two anchors fix the strip's span, SetHeight/SetWidth fix its reach; every strip is oriented so the opaque end lands against the frame.
    local function Strip(orient, minC, maxC, ...)
        local tex = sh:CreateTexture(nil, "ARTWORK")
        tex:ClearAllPoints()
        tex:SetPoint(...)
        local ok = false
        if type(CreateColor) == "function" then
            ok = pcall(tex.SetGradient, tex, orient, minC, maxC)
        end
        if not ok then
            local r1, g1, b1, a1 = minC:GetRGBA()
            local r2, g2, b2, a2 = maxC:GetRGBA()
            ok = pcall(tex.SetGradient, tex, orient, r1, g1, b1, a1, r2, g2, b2, a2)
        end
        if ok then okAll = true else tex:Hide() end
        return tex
    end

    -- SetGradient: minColor at the BOTTOM for VERTICAL, at the LEFT for HORIZONTAL.  So the order depends on which end
    -- touches the frame, and the strips do NOT pair up the obvious way: top = strip's BOTTOM → near first; bot = TOP →
    -- near last; lef = RIGHT → near last; rig = LEFT → near first.  Swapped, it fades 0 → 0.55 outward: a halo.
    local top = Strip("VERTICAL", near, far,
        "TOPLEFT", sh, "TOPLEFT", 0, reach,
        "TOPRIGHT", sh, "TOPRIGHT", 0, reach)
    top:SetHeight(reach)

    local bot = Strip("VERTICAL", far, near,
        "BOTTOMLEFT", sh, "BOTTOMLEFT", 0, -reach,
        "BOTTOMRIGHT", sh, "BOTTOMRIGHT", 0, -reach)
    bot:SetHeight(reach)

    local lef = Strip("HORIZONTAL", far, near,
        "TOPLEFT", sh, "TOPLEFT", -reach, 0,
        "BOTTOMLEFT", sh, "BOTTOMLEFT", -reach, 0)
    lef:SetWidth(reach)

    local rig = Strip("HORIZONTAL", near, far,
        "TOPRIGHT", sh, "TOPRIGHT", reach, 0,
        "BOTTOMRIGHT", sh, "BOTTOMRIGHT", reach, 0)
    rig:SetWidth(reach)

    if not okAll then
        sh:Hide()
        Mark(frame, "shadow", nil)
        return nil
    end
    return sh
end

-- 像素环：一串小方块沿框体边缘跑（替掉暴雪宠物条那圈旋转的"蚂蚁" AutoCastOverlay.Shine）；纯几何方块，不带贴图。
local pixelGlows = setmetatable({}, { __mode = "k" })

--- 沿正方形边框走一圈：d 是从左上角起、顺时针量出的边长距离，返回相对中心的 x / y。
local function SquarePoint(side, d)
    local half = side / 2
    if d < side then return -half + d, half end
    if d < side * 2 then return half, half - (d - side) end
    if d < side * 3 then return half - (d - side * 2), -half end
    return -half, -half + (d - side * 3)
end

--- 把一串方块摆到环上。动画环：头像素在前、尾巴依次往后；静态环：等距铺满一圈、不动。
local function LayoutPixelGlow(st)
    local side = st.side
    if not side or side <= 0 then return end
    local perimeter = side * 4
    local count = st.count
    for i = 1, count do
        local tex = st.tex[i]
        if tex then
            local d, alpha
            if st.static then
                d = (i - 1) * (st.step or 0)
                alpha = st.ringAlpha
            else
                -- 尾巴在头后面，所以距离是减的；取模把尾巴绕回环的另一头，不然它会跑到框外面去。
                d = (st.phase * perimeter - (i - 1) * st.spacing) % perimeter
                -- 尾巴比头淡：一串方块里最前的那颗最亮。
                local t = count > 1 and (i - 1) / (count - 1) or 0
                alpha = st.headAlpha + (st.alpha - st.headAlpha) * t
            end
            local x, y = SquarePoint(side, d)
            tex:ClearAllPoints()
            tex:SetPoint("CENTER", st.frame, "CENTER", x, y)
            tex:SetVertexColor(st.r, st.g, st.b, alpha)
        end
    end
end

-- 一个驱动跑所有动画环：环自己转，驱动只在有动画环时醒着（走 Scheduler，环清零就注销订阅）。
local animatedGlows = 0
local pixelGlowId = nil
local function PixelGlowTick(elapsed)
    for frame, st in pairs(pixelGlows) do
        if not st.static then
            local okShown, shown = pcall(frame.IsShown, frame)
            if not okShown or not Secrets.CanRead(shown) or shown == nil then
                -- 读不到（含机密）时只跳过本帧，不能把仍可能显示的环误收掉。
            elseif not Secrets.Bool(shown, false) then
                -- 框体藏了（宠物条收起来、条被换页）：收摊，等下次点亮再重新开始
                Widget:StopPixelGlow(frame)
            else
                st.phase = (st.phase + elapsed / st.period) % 1
                LayoutPixelGlow(st)
            end
        end
    end
    if animatedGlows <= 0 then
        animatedGlows = 0
        if pixelGlowId then Scheduler:Unregister(pixelGlowId); pixelGlowId = nil end
    end
end

--- 上色：调用方给了颜色就用给定的，否则取主题的 highlight 槽。
function Widget:RefreshPixelGlow(frame)
    local st = pixelGlows[frame]
    if not st then return end
    local opts = st.opts or {}
    local r, g, b = opts.r, opts.g, opts.b
    if not r then r, g, b = Color:GetHighlight() end
    st.r, st.g, st.b = r, g, b
    LayoutPixelGlow(st)
end

--- 开启（或更新）一个框体的像素环。环画在框体自己的 ARTWORK 层：图标之上，按键提示之下。
--   opts.side 环边长（默认框宽）; opts.scale 父链缩放（物理像素换算用）; opts.static true = 静态环
--   opts.pixel/spacing 方块尺寸/间距（默认 2/3）; opts.count/period 动画环颗数/圈速（默认 7/3.5）
--   opts.pitch/ringAlpha 静态环点距/透明度（默认 4/0.85）; opts.alpha/headAlpha 尾/头透明度（默认 0.2/1）; opts.r,g,b
function Widget:PixelGlow(frame, opts)
    if not frame then return end
    opts = opts or {}

    local st = pixelGlows[frame]
    if not st then
        st = { tex = {}, phase = 0 }
        pixelGlows[frame] = st
        st.frame = frame
    end

    st.opts = opts
    st.period = opts.period or 3.5
    st.alpha = opts.alpha or 0.2
    st.headAlpha = opts.headAlpha or 1

    -- 物理像素 -> 框体单位：被缩放过的条里，框体自己的单位比 UIParent 的单位大 scale 倍。
    local scale = opts.scale or 1
    local mult = Media:Mult()
    local pixel = (opts.pixel or 2) * mult / scale
    st.spacing = (opts.spacing or 3) * mult / scale
    st.side = opts.side or frame:GetWidth() or 0

    -- 静态环 / 动画环切换：驱动只跟动画环，切一次就改一次计数，免得白跑每帧。
    local wasAnimated = st.animated or false
    st.static = opts.static and true or false
    st.animated = not st.static
    if st.animated ~= wasAnimated then
        animatedGlows = animatedGlows + (st.animated and 1 or -1)
    end

    if st.static then
        -- 等距铺满一圈：点距是物理像素，点数按周长推，余数摊平（step 按实际点数重算，首尾不会撞在一起）。
        local pitch = (opts.pitch or 4) * mult / scale
        local perimeter = st.side * 4
        if pitch <= 0 then pitch = 1 end
        st.count = math.max(4, math.floor(perimeter / pitch))
        st.step = perimeter / st.count
        st.ringAlpha = opts.ringAlpha or 0.85
    else
        st.count = opts.count or 7
        st.step = nil
    end

    for i = 1, st.count do
        local tex = st.tex[i]
        if not tex then
            tex = frame:CreateTexture(nil, "ARTWORK")
            tex:SetColorTexture(1, 1, 1, 1)
            tex:SetBlendMode("ADD")
            st.tex[i] = tex
        end
        tex:SetSize(pixel, pixel)
        tex:Show()
    end
    for i = st.count + 1, #st.tex do
        st.tex[i]:Hide()
    end

    -- 主题变了要重新上色：登记进 themed，RefreshThemes 会回来刷。
    local entry = themed[frame]
    if not entry or entry.kind ~= "pixelglow" then
        themed[frame] = { kind = "pixelglow" }
    end

    Widget:RefreshPixelGlow(frame)
    if st.animated and not pixelGlowId then pixelGlowId = Scheduler:EveryFrame(PixelGlowTick, "控件:像素环") end
end

--- 停掉像素环：方块藏起来，登记也撤掉。
function Widget:StopPixelGlow(frame)
    local st = pixelGlows[frame]
    if not st then return end
    pixelGlows[frame] = nil
    local entry = themed[frame]
    if entry and entry.kind == "pixelglow" then themed[frame] = nil end
    for i = 1, #st.tex do
        local tex = st.tex[i]
        if tex then tex:Hide() end
    end
    if st.animated then
        animatedGlows = animatedGlows - 1
        if animatedGlows <= 0 then
            animatedGlows = 0
            if pixelGlowId then Scheduler:Unregister(pixelGlowId); pixelGlowId = nil end
        end
    end
end

--- An oil-painted brush underline (monet_brush_stroke) beneath `anchor` -- our version of Andromeda's gradient hairline.
-- The art carries its own colours (cream core / ochre rim / dry edge, five tones), so it is only faded, never re-tinted.
-- Stretched between the two anchors and squeezed to `height`: no thickness taper (a taper would stretch into a spike)
-- and every lengthwise variation is an integer number of periods, so the stroke stays a stroke at any width.
--   opts.gap 距锚点下方（默认 3 物理px）; opts.height 笔画高（默认 9）; opts.alpha (默认 0.9)
function Widget:Rule(frame, anchor, opts)
    if not frame or not anchor then return nil end
    if Marked(frame, "rule") then return Marked(frame, "rule") end
    opts = opts or {}
    local gap = (opts.gap or 3) * Media:Mult()
    local tex = frame:CreateTexture(nil, "ARTWORK")
    tex:SetTexture(Media.texture["monet_brush_stroke"])
    tex:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -gap)
    tex:SetPoint("TOPRIGHT", anchor, "BOTTOMRIGHT", 0, -gap)
    tex:SetHeight((opts.height or 9) * Media:Mult())
    tex:SetVertexColor(1, 1, 1, opts.alpha or 0.9)
    Mark(frame, "rule", tex)
    return tex
end

--- A plain 1px rule (monet_hairline) stretched between two points -- the quiet sibling of Widget:Rule.  The 256x1 art
-- is one opaque row, so it reads as a hairline only at 1px tall; give it height and it becomes a separator band.
--   opts.alpha (default 0.55);  opts.anchor  anchor point pair, default TOPLEFT/TOPRIGHT
function Widget:Hairline(frame, anchor, opts)
    if not frame or not anchor then return nil end
    if Marked(frame, "hairline") then return Marked(frame, "hairline") end
    opts = opts or {}
    local tex = frame:CreateTexture(nil, "ARTWORK")
    tex:SetColorTexture(1, 1, 1, 1)
    tex:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -(opts.gap or 1))
    tex:SetPoint("TOPRIGHT", anchor, "BOTTOMRIGHT", 0, -(opts.gap or 1))
    tex:SetHeight(Media:SnapUnit(1))
    -- A hairline is where texel snapping is unambiguously right: one opaque row, any sub-texel placement is blur (animated fills want the opposite, hence per texture).
    if tex.SetSnapToPixelGrid then pcall(tex.SetSnapToPixelGrid, tex, true) end
    if tex.SetTexelSnappingBias then pcall(tex.SetTexelSnappingBias, tex, 0) end
    local r, g, b = Color:GetEdge()
    tex:SetVertexColor(r, g, b, opts.alpha or 0.55)
    -- Deliberately NOT Skin:Track()ed: no Blizzard art to roll back, and on Skin's undo list the Skins toggle would hide it.
    Mark(frame, "hairline", tex)
    return tex
end

--- Four brush ornaments on the frame corners (monet_corner), on a child frame raised above the content level so a
-- window's own buttons can never bury them; the asset's painted two-tone is kept (tinted only for opacity).
--   opts.size 边缘长（默认 16 物理px）; opts.alpha (默认 0.9); opts.omit 不画的角，如 { "TOPRIGHT" }（那颗钮占了位置）
function Widget:Corners(frame, opts)
    if not frame then return nil end
    if Marked(frame, "corners") then return Marked(frame, "corners") end
    opts = opts or {}

    local omit = {}
    for _, name in ipairs(opts.omit or {}) do omit[name] = true end

    local orn = CreateFrame("Frame", nil, frame)
    orn:SetFrameLevel(frame:GetFrameLevel() + 10)
    orn:SetAllPoints(frame)
    pcall(orn.EnableMouse, orn, false)
    Mark(frame, "ornament", orn)

    local size = (opts.size or 16) * Media:Mult()
    local r, g, b = Color:GetEdge()
    local a = opts.alpha or 0.9
    local path = Media.texture["monet_corner"]

    -- The asset is the top-left arc; the other three are mirror images.
    local defs = {
        { "TOPLEFT",     nil, nil },
        { "TOPRIGHT",    true, nil },
        { "BOTTOMLEFT",  nil, true },
        { "BOTTOMRIGHT", true, true },
    }
    local list = {}
    for _, d in ipairs(defs) do
        if not omit[d[1]] then
            local tex = orn:CreateTexture(nil, "ARTWORK")
            tex:SetTexture(path)
            tex:SetPoint(d[1], orn, d[1], 0, 0)
            tex:SetSize(Media:SnapUnit(size), Media:SnapUnit(size))
            if d[2] and d[3] then
                tex:SetTexCoord(1, 0, 1, 0)
            elseif d[2] then
                tex:SetTexCoord(1, 0, 0, 1)
            elseif d[3] then
                tex:SetTexCoord(0, 1, 1, 0)
            end
            tex:SetVertexColor(r, g, b, a)
            list[#list + 1] = tex
        end
    end
    Mark(frame, "corners", list)
    return list
end

--- Themed, safe tooltip helper (GameTooltip methods are guarded).
function Widget:UnitTooltip(frame, unit)
    local GameTooltip = _G.GameTooltip
    if not GameTooltip then return frame end

    frame:SetScript("OnEnter", function(self)
        pcall(GameTooltip.SetOwner, GameTooltip, self, "ANCHOR_RIGHT")
        pcall(GameTooltip.SetUnit, GameTooltip, unit)
        pcall(GameTooltip.Show, GameTooltip)
    end)
    frame:SetScript("OnLeave", function()
        pcall(GameTooltip.Hide, GameTooltip)
    end)
    frame:EnableMouse(true)
    return frame
end

-- Re-tint automatically whenever the theme changes.
EventBus:Register("MONETUI_THEME_CHANGED", function()
    Widget:RefreshThemes()
end)

--- 事件通道挂载率（诊断用，`/mui perf` 打一行）：poll 里的框有多少真挂上了 OnShow/OnHide。
--- 挂不上就退回 2 秒 TTL，等于这一刀白做 —— 必须有数字能看。
function Widget:HookStats()
    local total, hooked = 0, 0
    for f in pairs(pollWatch) do
        total = total + 1
        if visHooked[f] then hooked = hooked + 1 end
    end
    return total, hooked
end

--- 各本旁表的条目数（诊断用，`/mui perf` 打一行）：这几本都是弱键表，数字只涨不落就是漏了。
function Widget:TableStats()
    local n = { poll = 0, hover = 0, show = 0, visHooked = 0, hoverHooked = 0 }
    for _ in pairs(pollWatch) do n.poll = n.poll + 1 end
    for _ in pairs(hoverWatch) do n.hover = n.hover + 1 end
    for _ in pairs(showWatch) do n.show = n.show + 1 end
    for _ in pairs(visHooked) do n.visHooked = n.visHooked + 1 end
    for _ in pairs(hoverHooked) do n.hoverHooked = n.hoverHooked + 1 end
    return n
end

--- 区域普查（诊断用，`/mui perf mem` 打一行）。占用大头是引擎对象（框 / region / 贴图），
--- Lua 表通常只占零头 —— 所以先数对象，再谈优化。
--- `themed` 是本层认领过的框（弱键）；`backdrop` 是其中真挂了 SetBackdrop 的：本客户端一次
--- `SetBackdrop` 铺 9 张边缘贴图（八边 + 底），是**每框固定成本**，数字大了就该换轻量边框。
--- `named` = 全量扫描里名字以 MonetUI 开头的框（我们自己造的）；`regions` = 它们的直接 region 数，
--- 不含"挂在暴雪框上我们加的贴图" —— 那部分只能按 themed / backdrop 估。
function Widget:Census()
    local c = { themed = 0, backdrop = 0, named = 0, regions = 0, frames = 0, themedRegions = 0, top = {} }
    -- 主题框身上的 region 才是"我方开销"的真正分母：这些是暴雪窗口（我们换皮的对象），
    -- 它们身上的 region 一半是暴雪的、一半是我们加的，但两种情况都计在 MonetUI 名下。
    -- 以前只数"我方命名框"（229 个 / 1435 个 region），漏掉了 1540 个主题框身上的那一大坨。
    local worst, families = {}, {}
    for f in pairs(themed) do
        c.themed = c.themed + 1
        -- 归我们管的轻量底衬（两张贴图）；以前这里是 Marked(f,"backdrop") 的九宫格计数。
        if surfaces[f] then c.backdrop = c.backdrop + 1 end
        local okN, n = pcall(function() return select("#", f:GetRegions()) end)
        if okN and type(n) == "number" then
            c.themedRegions = c.themedRegions + n
            if n >= 10 then worst[#worst + 1] = { frame = f, n = n } end
        end
        -- 按"控件族"归组：名字去掉尾部数字（MerchantItem1 → MerchantItem），匿名框借父名。
        -- 目的：一眼看出这些 region 是"几十个窗口各一点"，还是"某一族控件刷出来的"。
        local fam
        local okName, name = pcall(f.GetName, f)
        if okName and type(name) == "string" and name ~= "" then
            fam = (name:gsub("%d+$", ""))
        else
            local okP, p = pcall(f.GetParent, f)
            if okP and p then
                local okPN, pn = pcall(p.GetName, p)
                if okPN and type(pn) == "string" and pn ~= "" then fam = (pn:gsub("%d+$", "")) end
            end
        end
        fam = (fam and fam ~= "" and fam) or "匿名"
        local g = families[fam]
        if not g then g = { frames = 0, regions = 0 }; families[fam] = g end
        g.frames = g.frames + 1
        if okN and type(n) == "number" then g.regions = g.regions + n end
    end
    local famRows = {}
    for fam, g in pairs(families) do famRows[#famRows + 1] = { label = fam, frames = g.frames, n = g.regions } end
    table.sort(famRows, function(a, b) return a.n > b.n end)
    c.families = {}
    for i = 1, math.min(#famRows, 10) do c.families[i] = famRows[i] end
    table.sort(worst, function(a, b) return a.n > b.n end)
    for i = 1, math.min(#worst, 8) do
        c.top[i] = { label = Widget:FrameLabel(worst[i].frame), n = worst[i].n }
    end
    if type(EnumerateFrames) == "function" then
        local f = EnumerateFrames()
        while f do
            c.frames = c.frames + 1
            local ok, name = pcall(f.GetName, f)
            if ok and type(name) == "string" and #name >= 7 and name:sub(1, 7) == "MonetUI" then
                c.named = c.named + 1
                if type(f.GetRegions) == "function" then
                    local okR, n = pcall(function() return select("#", f:GetRegions()) end)
                    if okR and type(n) == "number" then c.regions = c.regions + n end
                end
            end
            f = EnumerateFrames(f)
        end
    end
    return c
end


-- tools/harness/run.lua
-- 离线 harness 的驱动：按 MonetUI.toc + 各 *.xml 的真实顺序把插件**跑起来**，
-- 然后在六种受限窗口里执行所有刷新路径，边跑边让 api_stub.lua 记账。
--
-- 五类断言分别落在：
--   一  加载期 + 首次 Apply（ADDON_LOADED / PLAYER_LOGIN / PLAYER_ENTERING_WORLD）：
--      编译错、运行时抛错、被 pcall 吞掉后 print 出来的失败，全记 A0 / A0p / L 红。
--   二  六类受限窗口 × 全部刷新路径：未被守卫就写暴雪对象 = A2 红（自己 pcall 包住的记 guarded，不算红）。
--   三  往暴雪对象直接写字段 / HookScript / hooksecurefunc = A3 / A3h 红（stub 里记）。
--   四  α 继承体检：被我们挂过背板的容器，**动画收敛后**有效 α 必须 > 0 = A4 红；
--       中途各阶段的 α0 多是逐拍逼近的中间态（InfoBar 呼吸、Toast 淡入），只记 A4t 黄。
--   四b 受限写入被继承型保护（A2i）打断的脚本记 A0b 黄：一条离线没有判据的猜测不配两条红。
--   五  Skin:Need 的命中 / 缺席台账 → 离线 ✗ 清单 = 上线首日目标清单（A5，不算 FAIL）。
--
-- 这一层不改任何发行代码：只读文件、只往沙箱 env 里灌东西。

local ADDON_NAME = "MonetUI"

local Run = {}

---------------------------------------------------------------- 小工具
local function slash(p) return (tostring(p):gsub("\\", "/")) end
local function dirOf(p) return (p:match("^(.-)[^/]*$") or "") end
local function join(a, b)
    if b:sub(1, 1) == "/" then return b end
    -- 两头都可能有斜杠：拼出 `Modules//Groups.lua` 的话，报错里的 file:line 就多了个空格，
    -- 照着它去 grep 会 grep 不到，白耽误一次定位。
    local base = slash(a):gsub("/+$", "")
    return base .. "/" .. slash(b):gsub("^/+", "")
end
local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

--- Lua 5.1 与 5.2+ 的 `load`/环境参数不兼容；主 harness 两边都要走同一漏斗。
local function compileWithEnv(src, name, env)
    if type(setfenv) == "function" and type(loadstring) == "function" then
        local chunk, err = loadstring(src, name)
        if chunk and env then setfenv(chunk, env) end
        return chunk, err
    end
    return load(src, name, "t", env)
end

--- 从 "abs/path.lua:123: message" 里拆出 file / line / msg
local function splitError(msg, fallbackFile)
    local m = tostring(msg)
    local file, line, rest = m:match("^(.-):(%d+):(.*)$")
    if file then return file, tonumber(line), rest:match("^%s*(.-)%s*$") end
    return fallbackFile, nil, m
end

---------------------------------------------------------------- toc / xml
function Run.ParseToc(text)
    local entries, savedVars = {}, {}
    for raw in text:gmatch("[^\r\n]+") do
        local line = raw:match("^%s*(.-)%s*$")
        if line ~= "" and line:sub(1, 1) ~= "#" then
            entries[#entries + 1] = slash(line)
        else
            local sv = line:match("^#-SavedVariables%s*:%s*(.+)$")
            if sv then
                for name in sv:gmatch("[A-Za-z0-9_]+") do savedVars[name] = true end
            end
        end
    end
    return entries, savedVars
end

--- 读一份 xml：只认 <Include file> / <Script file>（本仓的自有 xml 一个控件都不声明）。
--- 出现别的元素标签就记一条 harness 缺口 —— 那意味着"自有 xml 里开始声明控件了"，
--- 这份驱动得先长出手，不能当没看见。
function Run.ParseXml(path, root, rep)
    local src = readFile(path)
    if not src then
        rep:Add("L", "red", "L:missing-xml:" .. slash(path), { file = path, msg = "xml 读不到" })
        return {}
    end
    src = src:gsub("<!%-%-.-%-%->", "")
    local order, seenTag = {}, {}
    -- Lua 模式**没有 `|` 分支**（`(Include|Script)` 是字面量），所以先抓任意标签名再判。
    for tag, attr in src:gmatch("<(%a+)([^>]*)>") do
        if tag == "Include" or tag == "Script" then
            local file = attr:match('file%s*=%s*"([^"]*)"')
            if file then
                order[#order + 1] = { tag = tag, file = slash(file) }
            end
        end
    end
    for name in src:gmatch("<([A-Za-z][A-Za-z0-9_%.]*)[%s>/]") do
        if not (name == "Ui" or name == "Include" or name == "Script" or name == "Interface"
            or name == "Group" or name == "Frames" or name == "Layers" or name == "Regions") then
            seenTag[name] = true
        end
    end
    for name in pairs(seenTag) do
        rep:Add("H", "warn", "H:xml-widget:" .. name, {
            file = path, msg = string.format("自有 xml %s 里出现控件标签 <%s>，驱动层还没实现它", slash(path), name),
        })
    end
    return order, src
end

---------------------------------------------------------------- 驱动
--- @param opts { root, report, engine, world, samples={绝对路径}, loadedLoD=nil|{[名]=bool}, quiet }
function Run.Main(opts)
    local rep = opts.report
    local root = slash(opts.root)
    local R = { rep = rep, gaps = {} }
    R.engine = opts.engine

    ---------------------------------------------------------------- 替身与世界
    local ApiStub = dofile(join(root, "tools/harness/api_stub.lua"))
    local Frames = dofile(join(root, "tools/harness/frames.lua"))
    local api = ApiStub.New({ engine = opts.engine, report = rep })
    local env = api.env
    R.api = api

    -- --secrets：机密值**常开**跑一遍（默认只在六类受限窗口里开）。普通路径上
    -- Secrets.Bool/Number 的落回、"保留上次状态"、type() 判不出的机密串都会真的经过一次；
    -- 只开不关：被夹在中间清掉就退回默认模式，那这趟就白跑了。
    if opts.secrets then
        api.world.secrets = true
        api.world.secretsHeld = true
        rep:Add("H", "info", "H:secrets-held", {
            msg = "--secrets：机密值常开（HasSecretRestrictions 恒真、C_* 返回的标量都是机密）",
        })
    end

    local W = opts.world
    local F = Frames.New({ api = api, W = W, loadedLoD = opts.loadedLoD })
    F.InstantiateAll()
    R.frames = F
    R.objectCount = F.objects

    -- SavedVariables：真客户端在加载前就把它作为（可能为空的）全局建好
    local tocText = readFile(join(root, "MonetUI.toc"))
    if not tocText then
        rep:Add("L", "red", "L:missing-toc", { file = root, msg = "MonetUI.toc 读不到" })
        return R
    end
    local entries, savedVars = Run.ParseToc(tocText)
    for name in pairs(savedVars) do api.declaredGlobals[name] = true end
    api.declaredGlobals[ADDON_NAME] = true

    -- 聊天框：FrameXML 里 ChatFrame1..N 是 C++/运行期建的，世界数据没有声明。
    -- 客户端一定给得出这几个对象，所以离线必须补上 —— 用 rawget 探测，别把"替身补的"
    -- 记成"世界里没有的全局"。
    for i = 1, 10 do
        local name = "ChatFrame" .. i
        if not rawget(env, name) and not api.BYNAME[name] then
            api.NewObject("Frame", name, env.UIParent, { blizzard = true })
        end
    end
    if not rawget(env, "ChatFrame") and not api.BYNAME.ChatFrame then
        api.NewObject("Frame", "ChatFrame", env.UIParent, { blizzard = true })
    end
    if not rawget(env, "DEFAULT_CHAT_FRAME") then
        rawset(env, "DEFAULT_CHAT_FRAME", api.BYNAME.ChatFrame1 or api.NewObject("Frame", "ChatFrame1", env.UIParent, { blizzard = true }))
    end

    ---------------------------------------------------------------- 沙箱命名空间
    local ns = {}
    R.ns = ns
    rawset(env, "MonetUIDB", nil)

    ---------------------------------------------------------------- 加载（断言一）
    local loadedFiles, loadedSet = {}, {}
    local function loadLua(abs)
        local rel = abs:sub(#root + 2)
        if loadedSet[abs] then
            rep:Add("L", "warn", "L:dup:" .. rel, { file = abs, msg = "同一份 lua 被列了两次：" .. rel })
            return
        end
        loadedSet[abs] = true
        loadedFiles[#loadedFiles + 1] = rel
        local src = readFile(abs)
        if not src then
            rep:Add("L", "red", "L:unreadable:" .. rel, { file = abs, msg = "文件读不到（清单与磁盘不一致）" })
            return
        end
        local chunk, err = compileWithEnv(src, "@" .. abs, env)
        if not chunk then
            local f, l, m = splitError(err, abs)
            rep:Add("L", "red", "L:compile:" .. rel, {
                file = f, line = l, msg = "编译失败：" .. m, phase = "load",
            })
            return
        end
        local ok, runtime = pcall(chunk, ADDON_NAME, ns)
        if not ok then
            local f, l, m = splitError(runtime, abs)
            rep:Add("L", "red", "L:runtime:" .. rel .. ":" .. tostring(l), {
                file = f, line = l, msg = "加载期抛错：" .. m, phase = "load",
            })
        end
    end

    local function loadEntry(rel, baseDir, depth)
        if depth > 8 then
            rep:Add("L", "warn", "L:xml-depth", { msg = "xml 递归超过 8 层，疑似 Include 成环" })
            return
        end
        local abs = join(baseDir, rel)
        local ext = rel:match("%.([A-Za-z0-9]+)$")
        if ext == "xml" then
            local order = Run.ParseXml(abs, root, rep)
            for _, item in ipairs(order) do
                local targetDir = dirOf(abs)
                if item.tag == "Include" then
                    loadEntry(item.file, targetDir, depth + 1)
                else
                    loadLua(join(targetDir, item.file))
                end
            end
        elseif ext == "lua" then
            loadLua(abs)
        elseif ext == "toc" then
            rep:Add("L", "warn", "L:toc-in-toc", { msg = "清单里又列了 .toc：" .. rel })
        else
            rep:Add("L", "warn", "L:unknown-ext:" .. tostring(ext), { msg = "清单里的陌生后缀：" .. rel })
        end
    end

    rep:Phase("load")
    for _, rel in ipairs(entries) do loadEntry(rel, root, 0) end
    R.loadedFiles = loadedFiles

    -- 清单里有、磁盘上没有（或大小写不一致）：真客户端会报"无法加载"，这里必须红
    for _, rel in ipairs(entries) do
        local abs = join(root, rel)
        local probe = io.open(abs, "rb")
        if probe then probe:close()
        else
            rep:Add("L", "red", "L:not-on-disk:" .. rel, { file = abs, msg = "toc 列了但磁盘上没有：" .. rel })
        end
    end

    ---------------------------------------------------------------- print 拦截（吞掉的失败）
    local FAIL_PATTERNS = {
        { "界面美化.*应用失败", "A0p" },
        { "模块 .* 初始化失败", "A0p" },
        { "模块 .* 切换失败", "A0p" },
        { "主题刷新失败", "A0p" },
        { "事件处理器失败", "A0p" },
        -- EventBus 自己的失败口径是 `EventBus '<事件>': <err>`（只打第一条，之后静默）——
        -- 不认这一条，事件回调里的抛错就完全不进账（银行阶段第一次建窗失败就是这么消失的）。
        { "EventBus '.*':", "A0p" },
        { "AfterCombat '.*':", "A0p" },
        { "配色引擎.*失败", "A0p" },
        { "读取.*失败", "A0p" },
    }
    api.reportLine = function(line, file, l)
        for _, spec in ipairs(FAIL_PATTERNS) do
            if line:find(spec[1]) then
                -- 同一刀已经在断言二记过账（A6 红 / A2i 黄）时，这里只留痕迹不再记第二条红：
                -- 一条写入配两条红会把"真正独立的那几条"埋掉。认的是"这条 print 提到的框
                -- 就是上一次被拒的那个"，不是随便一个陈旧 lastDeny。
                local d = api.lastDeny
                local dup = d and (d.cls == "A6" or d.cls == "A2i")
                    and d.frame and line:find(tostring(d.frame), 1, true) ~= nil
                rep:Add(spec[2], dup and "warn" or "red", string.format("A0p:%s:%s:%s", tostring(file), tostring(l), line:sub(1, 80)), {
                    file = file, line = l, msg = (dup and "（同一条写入已在断言二记" or "被 pcall 吞掉、只 print 出来的失败：") .. line,
                    why = dup and ("根因 " .. d.cls .. " 已记在断言二，这条只是它被吞掉的痕迹") or nil,
                })
                return
            end
        end
    end

    ---------------------------------------------------------------- 阶段执行器
    local function dispatch(event, ...)
        rep:Phase("event:" .. event)
        api:Dispatch(event, ...)
    end

    local function bootSequence()
        if opts.restrictedBoot then
            local t = env.Enum and env.Enum.AddOnRestrictionType
                and tonumber(env.Enum.AddOnRestrictionType[opts.restrictedBoot])
            if not t then
                rep:Add("B", "red", "B:unknown-class:" .. opts.restrictedBoot, {
                    msg = "受限首启类别不存在：" .. tostring(opts.restrictedBoot),
                })
                return
            end
            api.restrictions[opts.restrictedBoot] = true
            api.SetRestricted(true)
            R.restrictedBootType = t
        end
        dispatch("ADDON_LOADED", ADDON_NAME)
        dispatch("PLAYER_LOGIN")
        dispatch("PLAYER_ENTERING_WORLD", true, false)
        api:Pump(opts.restrictedBoot == "Map" and 6 or 2, 0.5)
    end

    --- 受限写入被拒时，同一条写入已在断言二记过账；这里记的是"它把整条路径打断了"。
    -- 打断源若是 A2i（保护只从父框继承、离线没有判据），这一条也停在水位以下：
    -- 否则一个未经证实的模型猜测会变成两条红（写入 + 中断），把真的红埋掉。
    local function blockAware(m)
        if type(m) == "string" and m:find("ADDON_ACTION_BLOCKED") then
            local d = api.lastDeny
            if d and d.cls == "A2i" then
                return "warn", "A0b", m .. "（打断源是继承型保护，见断言二 A2i 的黄）"
            end
        end
        return "red", "A0", m
    end

    ---------------------------------------------------------------- 断言一：首启
    rep:Phase("boot")
    local okBoot, bootErr = pcall(bootSequence)
    if not okBoot then
        local f, l, m = splitError(bootErr, "run.lua")
        local level, cls, msg = blockAware(m)
        rep:Add(cls, level, cls .. ":boot:" .. tostring(l), { file = f, line = l, msg = "首启序列抛错：" .. msg })
    end

    if R.restrictedBootType then
        rep:Phase("restricted-boot")
        local ab = ns:GetModule("ActionBars")
        local uf = ns:GetModule("UnitFrames")
        local mapBoot = opts.restrictedBoot == "Map"
        local deferred = ab and uf and not ab._initialized and not uf._initialized
        if (mapBoot and (not ab or not uf or not ab._initialized or not uf._initialized or not ab.ready))
            or (not mapBoot and not deferred) then
            rep:Add("B", "red", "B:boot-lifecycle:" .. opts.restrictedBoot, {
                msg = string.format("%s 受限首启后 ActionBars._initialized=%s ready=%s / UnitFrames._initialized=%s",
                    opts.restrictedBoot, tostring(ab and ab._initialized), tostring(ab and ab.ready),
                    tostring(uf and uf._initialized)),
            })
        end
        local made = 0
        for index = 1, 8 do
            if api.byName["MonetUIBar" .. index] then made = made + 1 end
        end
        for _, name in ipairs({ "MonetUIBarPet", "MonetUIBarStance" }) do
            if api.byName[name] then made = made + 1 end
        end
        for _, unit in ipairs({ "Player", "Target", "Targettarget", "Focus", "Pet" }) do
            if api.byName["MonetUI" .. unit .. "Frame"] then made = made + 1 end
        end
        if (mapBoot and made ~= 15) or (not mapBoot and made ~= 0) then
            rep:Add("B", "red", "B:boot-frames:" .. opts.restrictedBoot, {
                msg = opts.restrictedBoot .. " 受限首启创建了 " .. made .. " 个动作条/单位框，预期 "
                    .. (mapBoot and "15" or "0"),
            })
        end
        if mapBoot then
            local complete, secureButtons, secureBad = 0, 0, 0
            for barIndex = 1, 8 do
                local bar = ab and ab.bars and ab.bars["Bar" .. barIndex]
                if bar and bar.complete then complete = complete + 1 end
                if bar and bar.frame and bar.buttons then
                    local page = tonumber(bar.frame:GetAttribute("actionpage"))
                    for index, button in ipairs(bar.buttons) do
                        secureButtons = secureButtons + 1
                        local expected = page and ((page - 1) * 12 + index) or -1
                        if button:GetID() ~= 0 or button:GetAttribute("type") ~= "action"
                            or button:GetAttribute("typerelease") ~= "actionrelease"
                            or button:GetAttribute("action") ~= expected
                            or button:GetAttribute("_childupdate-mui-page") == nil
                            or button:GetAttribute("_childupdate-mui-kind") == nil
                            or button:GetAttribute("_childupdate-mui-keydown") == nil then
                            secureBad = secureBad + 1
                        end
                    end
                end
            end
            for _, key in ipairs({ "BarPet", "BarStance" }) do
                local bar = ab and ab.bars and ab.bars[key]
                if bar and bar.complete then complete = complete + 1 end
            end
            if complete ~= 10 or secureButtons ~= 96 or secureBad ~= 0 then
                rep:Add("B", "red", "B:map-boot-incomplete", {
                    msg = string.format("Map 首启动作条完成=%d，按钮=%d，异常=%d", complete, secureButtons, secureBad),
                })
            end
            for _, name in ipairs({ "PlayerFrame", "MainActionBar" }) do
                local frame = api.byName[name]
                if not frame or api.EffectiveAlpha(frame) > 0.001 then
                    rep:Add("B", "red", "B:map-blizzard-visible:" .. name, {
                        msg = string.format("Map 首启后 %s 缺失或仍可见（alpha=%s）",
                            name, frame and tostring(api.EffectiveAlpha(frame)) or "nil"),
                    })
                end
            end
            local bagBar = api.byName.BagsBar
            if bagBar and bagBar:IsShown() then
                rep:Add("B", "red", "B:map-bagbar-visible", { msg = "Map 首启后暴雪背包条仍显示" })
            end
        end
        R.restrictedBootPending = true
    end

    ---------------------------------------------------------------- 刷新路径清单
    --- 每个模块的公开刷新入口（名字约定：Apply / Refresh / Update / Redraw / UpdateAll …）
    local REFRESH_NAMES = {
        "Apply", "ApplyAll", "Refresh", "RefreshAll", "Update", "UpdateAll", "Redraw",
        "UpdateLayout", "ApplyFont", "ApplySkin", "Skin", "ThemeChanged", "OnThemeChanged",
        "Reset", "Restore", "RestoreAll",
    }
    local function moduleRefreshers()
        local list = {}
        if type(ns.GetModuleOrder) ~= "function" then return list end
        for _, name in ipairs(ns:GetModuleOrder()) do
            local m = ns:GetModule(name)
            if type(m) == "table" then
                for _, fnName in ipairs(REFRESH_NAMES) do
                    local fn = m[fnName]
                    if type(fn) == "function" then
                        list[#list + 1] = { module = name, fnName = fnName, fn = fn, m = m }
                    end
                end
            end
        end
        return list
    end

    local function runRefreshers(tag)
        local refresherList = moduleRefreshers()
        for _, item in ipairs(refresherList) do
            rep:Phase(string.format("refresh[%s]:%s.%s", tag, item.module, item.fnName))
            local ok, err = pcall(item.fn, item.m)
            if not ok then
                local f, l, m = splitError(err, "run.lua")
                local level, cls, msg = blockAware(m)
                rep:Add(cls, level, string.format("%s:%s.%s:%s:%s", cls, item.module, item.fnName, tostring(f), tostring(l)), {
                    file = f, line = l, guarded = (level ~= "red"),
                    msg = string.format("模块 %s 的 %s 在 %s 阶段抛错：%s", item.module, item.fnName, tag, msg),
                })
            end
            R.refreshCalls = (R.refreshCalls or 0) + 1
        end
        -- 界面美化引擎的全量 Apply（历史上最贵的一条路径）
        local skins = type(ns.GetModule) == "function" and ns:GetModule("Skins") or nil
        if skins and type(skins.ApplyAll) == "function" then
            rep:Phase("refresh[" .. tag .. "]:Skins.ApplyAll")
            local ok, err = pcall(skins.ApplyAll, skins)
            if not ok then
                local f, l, m = splitError(err, "run.lua")
                local level, cls, msg = blockAware(m)
                rep:Add(cls, level, cls .. ":Skins.ApplyAll:" .. tostring(l), { file = f, line = l, msg = "Skins:ApplyAll 抛错：" .. msg })
            end
            R.refreshCalls = (R.refreshCalls or 0) + 1
        end
    end

    --- 主题切换：换 source / 换区域，逼 Color 与所有订阅 MONETUI_THEME_CHANGED 的模块重算
    local function themeSwitches(tag)
        if type(ns.RefreshTheme) ~= "function" then return end
        local db = ns.DB and ns:DB()
        local theme = db and db.theme
        local sources = { "monet", "zone", "custom", "auto" }
        for _, src in ipairs(sources) do
            rep:Phase(string.format("theme[%s]:%s", tag, src))
            if theme then theme.source = src end
            local ok, err = pcall(ns.RefreshTheme, "harness-" .. src)
            if not ok then
                local f, l, m = splitError(err, "run.lua")
                local level, cls, msg = blockAware(m)
                rep:Add(cls, level, cls .. ":theme:" .. src .. ":" .. tostring(l), { file = f, line = l, msg = "换主题抛错：" .. msg })
            end
        end
        if theme then theme.source = nil end
        pcall(ns.RefreshTheme, "harness")
    end

    --- 任务追踪：api_stub 的 C_QuestLog 现在给 5 条日志（4 条观看、1 条未观看），
    --- 这里驱动公开入口（HandleCommand）并把框体状态读回来，证明几条新路径真的跑了：
    ---   ① 只看观看列表（未观看的那条不出现）；
    ---   ② 目标计数写进文本（`(3/10)`）；
    ---   ③ 区域分组开启后有区域标题 + 该区域任务数；
    ---   ④ 点区域标题收起该区（任务行隐藏），再点一次展开。
    --- 只读生成对象的状态，不去 require 产品内部表 —— 读到的就是玩家屏幕上那一份。
    local function questPass(tag)
        local M = type(ns.GetModule) == "function" and ns:GetModule("QuestTracker") or nil
        if not (M and type(M.HandleCommand) == "function") then
            rep:Add("H", "warn", "H:questtracker-missing", { msg = "拿不到 QuestTracker 模块：任务追踪这条线没被驱动到" })
            return
        end
        rep:Phase("quest[" .. tag .. "]")

        local function fail(key, msg)
            rep:Add("A0", "red", "A0:quest:" .. tag .. ":" .. key, { msg = msg })
        end
        -- 当前世界里某个文本的框体状态（可能多份：池里的旧串也在）。shown 任一即算"在屏上"。
        -- 文本里允许带 |cffRRGGBB...|r 富文本色码（进度数字按进度渐变，见 QuestTracker 的 ProgressRGB）：
        -- 比对前先剥掉色码，断言的仍是玩家读到的字面文字。
        local function plainText(s)
            return (tostring(s):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))
        end
        local function textState(want)
            local any, shown = false, false
            for _, obj in ipairs(api.allObjects) do
                local st = api.stateOf(obj)
                if st and st.text and plainText(st.text) == want then
                    any = true
                    if st.shown then shown = true end
                end
            end
            return any, shown
        end

        local ok, err = pcall(M.HandleCommand, M, "")
        if not ok then return fail("diag", "HandleCommand('') 抛错：" .. tostring(err)) end
        api:Pump(2, 0.2)

        local function expectText(label, want, wantShown)
            local any, shown = textState(want)
            if not any then return fail(label, "文本没画出来：" .. want) end
            if wantShown ~= nil and shown ~= wantShown then
                return fail(label, string.format("文本显示状态不符（期望 %s）：%s", tostring(wantShown), want))
            end
        end

        expectText("watch", "清剿狼群", true)
        expectText("watch2", "铁匠的委托", true)
        expectText("counter", "杀死林地狼 (3/10)", true)
        -- 未观看的那条根本不该被建出来（轮到它 = 观看过滤失效）
        local unwatchedAny = textState("（未观看）闲谈")
        if unwatchedAny then fail("unwatched", "未观看的日志条目被画出来了：观看过滤失效") end

        -- 已完成沉底（默认开）：已完成那条的 y 必须更靠下（oy 更负）。
        local function yOf(want)
            for _, obj in ipairs(api.allObjects) do
                local st = api.stateOf(obj)
                if st and st.text == want and st.shown and st.points and st.points[1] then
                    return st.points[1].oy
                end
            end
        end
        local yActive, yDone = yOf("清剿狼群"), yOf("失落的补给")
        if not (yActive and yDone) then
            fail("done-last", "拿不到两条任务的 y 偏移，沉底没法验证")
        elseif not (yDone < yActive) then
            fail("done-last", string.format("已完成没沉底：未完成 y=%s / 已完成 y=%s", tostring(yActive), tostring(yDone)))
        else
            -- 关掉再开：关掉后回到日志序（已完成那条排在第二条，y 比第一条更靠下但比第三条靠上）
            pcall(M.HandleCommand, M, "done off")
            api:Pump(2, 0.2)
            local yOff = yOf("失落的补给")
            if not (yOff and yOff > yDone) then
                fail("done-off", "关掉沉底后顺序没回到日志序（y=" .. tostring(yOff) .. "）")
            end
            pcall(M.HandleCommand, M, "done")
            api:Pump(2, 0.2)
        end

        -- 区域分组：Z 钮的公开入口，开 → 读标题 → 点标题收起 → 读任务行
        pcall(M.HandleCommand, M, "zone on")
        api:Pump(2, 0.2)
        -- 区域标题现在拆成两颗字体串：名字在左（"- 测试区域"）、任务计数右对齐单独一颗（"(3)"）——
        -- 对应 Andromeda 式分区头（名字干净 + 数量另置）。桩里 870 / 871 同名时会合并成一个 4 条
        -- 的桶，计数串就是 "(4)"。
        local headerText = "- 测试区域"
        local hAny, hShown = textState(headerText)
        local countShown = select(2, textState("(3)")) or select(2, textState("(4)"))
        -- 文本画在标题按钮的子字体串上，脚本挂在父按钮上：从文本对象往上找带 OnClick 的那一层。
        local function clickWhere(pred)
            for _, obj in ipairs(api.allObjects) do
                local st = api.stateOf(obj)
                if st and st.text and st.shown and pred(st.text) then
                    local node = obj
                    for _ = 1, 4 do
                        local nst = node and api.stateOf(node)
                        if not nst then break end
                        if nst.scripts and nst.scripts.OnClick then
                            local okc, errc = pcall(nst.scripts.OnClick, node)
                            return true, okc, errc
                        end
                        node = nst.parent
                    end
                end
            end
            return false
        end
        local function clickText(want) return clickWhere(function(t) return t == want end) end

        if not (hAny and hShown) then
            fail("zone-header", "区域标题没画出来（期望 " .. headerText .. "）")
        else
            if not countShown then
                fail("zone-count", "区域标题的任务计数没画出来（期望 (3) 或 (4)）")
            end
            local clicked, okc, errc = clickText(headerText)
            if not clicked then
                fail("zone-click", "区域标题没有 OnClick（折叠入口不存在）")
            elseif not okc then
                fail("zone-click", "点区域标题抛错：" .. tostring(errc))
            else
                api:Pump(2, 0.2)
                local _, titleShown = textState("清剿狼群")
                if titleShown then
                    fail("zone-fold", "点了区域标题，任务行还在显示（折叠没生效）")
                else
                    -- 再点一次展开，恢复默认状态，后面的阶段看到的仍是完整列表。
                    -- 收起后标题文字变成 "+ …"，所以按"区域名 + 前导 +/-"找，不写死标签。
                    clickWhere(function(t)
                        return (t:sub(1, 1) == "+" or t:sub(1, 1) == "-") and t:find("测试区域", 1, true) ~= nil
                    end)
                    api:Pump(2, 0.2)
                    local _, backShown = textState("清剿狼群")
                    if not backShown then fail("zone-unfold", "再点一次区域标题，任务行没有回来") end
                end
            end
        end
        pcall(M.HandleCommand, M, "zone off")
        api:Pump(1, 0.2)
    end

    --- 自家框的 OnShow 重绘：等价于"玩家把这个窗口打开一次"
    local function onShowPass(tag)
        rep:Phase("onshow[" .. tag .. "]")
        for _, obj in ipairs(api.allObjects) do
            local st = api.stateOf(obj)
            if st and not st.blizzard and st.shown then
                local fn = st.scripts and st.scripts.OnShow
                if fn then
                    api.scriptsRun = api.scriptsRun
                    local ok, err = pcall(fn, obj)
                    if not ok then
                        local f, l, m = splitError(err, "run.lua")
                        local level, cls, msg = blockAware(m)
                        -- 键里带上是哪个框：78 个不同框的同一行抛错合成一条，读数就全错了
                        local frame = tostring(st.name or (st.kind .. "(" ..
                            tostring((st.parent and api.stateOf(st.parent) or {}).name or "匿名") .. ")"))
                        rep:Add(cls, level, string.format("%s:onshow:%s:%s:%s", cls, frame, tostring(f), tostring(l)), {
                            file = f, line = l, frame = frame,
                            msg = "OnShow 重绘抛错：" .. msg,
                        })
                    end
                end
            end
        end
    end

    local SWEEP_EVENTS = {
        "UNIT_HEALTH", "UNIT_MAXHEALTH", "UNIT_POWER_UPDATE", "UNIT_DISPLAYPOWER",
        "UNIT_AURA", "UNIT_ENTERED_VEHICLE",
        "GROUP_ROSTER_UPDATE", "RAID_ROSTER_UPDATE", "PLAYER_TARGET_CHANGED",
        "NAME_PLATE_UNIT_ADDED", "NAME_PLATE_UNIT_REMOVED",
        "ZONE_CHANGED_NEW_AREA", "MAP_CHALLENGE_MODE_UPDATED",
        "PLAYER_EQUIPMENT_CHANGED", "INVENTORY_UPDATE",
        "UNIT_PET", "SPEC_CHANGED", "PLAYER_SPECIALIZATION_CHANGED",
        "ADDON_LOADED", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
        "MONETUI_RESTRICTION_CHANGED",
    }
    local UNITS = { "player", "target", "nameplate1", "party1", "raid10", "focus" }

    local function eventSweep(tag)
        for _, event in ipairs(SWEEP_EVENTS) do
            -- 只投**世界承认**的事件：C_EventUtils.IsEventValid 的答案来自 API 文档，
            -- 产品代码拿它当门，投不存在的事件等于替我们改了判据。
            local valid = env.C_EventUtils and env.C_EventUtils.IsEventValid
                and env.C_EventUtils:IsEventValid(event)
            if valid then
                for _, unit in ipairs(UNITS) do
                    if event:find("^UNIT_") or event:find("^NAME_PLATE") then
                        api:Dispatch(event, unit)
                    end
                end
                api:Dispatch(event, ADDON_NAME)
                api:Dispatch(event)
                R.eventDispatches = (R.eventDispatches or 0) + 1
            else
                rep:Add("H", "info", "H:event-not-valid:" .. event, {
                    msg = string.format("%s 阶段跳过 %s：本客户端事件表里没有这个名字", tag, event),
                })
            end
        end
        api:Pump(1.5, 0.5)
    end

    ---------------------------------------------------------------- 断言四：α 继承体检
    --- 有效 α 归零时，往上找"最后一笔把它抹掉"的写入位置：可能是自己，也可能是某个祖先
    --- （实机那个 bug 就是根面板 Strip 把 43 个 inset 窗口整批带到 α0，报子件名没用）。
    local function alphaCulprit(obj)
        local node, hops, faint = obj, 0, nil
        while node and hops < 60 do
            local s = api.stateOf(node)
            if not s then break end
            if s.alphaAt then return s.alphaAt, s end
            if not faint and (s.alpha or 1) <= 0.001 then faint = s end
            node = s.parent
            hops = hops + 1
        end
        return nil, faint
    end

    --- 人造一次"鼠标进入"：光标指向祖先、沿父链补派 OnEnter，泵一拍让轮询与逐拍逼近跑完，
    --- 再读有效 α；离开后恢复。离线没有鼠标，而本仓大量条是"静息 α0、悬停才亮"的设计
    --- （InfoBar 的 mouseover 静息目标就是 0，宠物/姿态条 SetupHoverOnly 同款），
    --- 只按最终 α 判红会把设计冤枉成缺陷 —— 这条补判让它自证"悬停真能亮"。
    local function hoverRetest(obj)
        local chain, node, hops = {}, obj, 0
        while node and hops < 20 do
            chain[#chain + 1] = node
            local s = api.stateOf(node)
            node = s and s.parent
            hops = hops + 1
        end
        api.cursorOver = chain[#chain] or obj
        for i = #chain, 1, -1 do
            local s = api.stateOf(chain[i])
            local fn = s and s.scripts and s.scripts.OnEnter
            if fn then api.runScript(fn, "OnEnter[hover]", chain[i]) end
        end
        api:Pump(1.5, 0.1)
        local a = api.EffectiveAlpha(obj)
        for i = #chain, 1, -1 do
            local s = api.stateOf(chain[i])
            local fn = s and s.scripts and s.scripts.OnLeave
            if fn then api.runScript(fn, "OnLeave[hover]", chain[i]) end
        end
        api.cursorOver = nil
        api:Pump(0.5, 0.1)
        return a
    end

    --- 祖先里有没有暴雪对象：有 ⇒ 我们是在**暴雪窗口内部**挂的层，
    --- 被 Skin:Fade 剥掉的正是暴雪原美术（按设计就该 α0）。
    local function hasBlizzardAncestor(obj)
        local node, hops = api.stateOf(obj) and api.stateOf(obj).parent, 0
        while node and hops < 40 do
            local s = api.stateOf(node)
            if not s then break end
            if s.blizzard then return true end
            node = s.parent
            hops = hops + 1
        end
        return false
    end

    local function alphaAudit(tag, final)
        rep:Phase("alpha[" .. tag .. "]")
        -- 断言四的口径是"**最终**有效 α > 0"（背板白挂的那种）。动画中间态 —— InfoBar 的
        -- blockAlpha 从 0 起步、Toast 入场淡入 —— 不是缺陷，所以中途各阶段只记 A4t 黄，
        -- 红只在本文件末尾"把时间推到收敛"之后的那一次判定里出（final = true）。
        local cls, level = final and "A4" or "A4t", final and "red" or "warn"
        local label = api.labelOfState or function(s) return tostring(s.name or s.kind) end
        local checked, bad = 0, 0
        for _, obj in ipairs(api.allObjects) do
            local st = api.stateOf(obj)
            if st and not st.blizzard and st.backdrop and st.shown then
                local visible = true
                local okVis, res = pcall(function() return obj:IsVisible() end)
                if okVis then visible = res and true or false end
                if visible then
                    checked = checked + 1
                    local a = api.EffectiveAlpha(obj)
                    if type(a) == "number" and a <= 0.001 then
                        bad = bad + 1
                        local chain, node, hops = {}, obj, 0
                        while node and hops < 20 do
                            local s = api.stateOf(node)
                            if not s then break end
                            chain[#chain + 1] = string.format("%s(α=%.3f)", label(s), s.alpha or 1)
                            node = s.parent
                            hops = hops + 1
                        end
                        local culprit, cs = alphaCulprit(obj)
                        local f, l = "?", "?"
                        local who = "查不到写入点（父链各自 α 都 >0，是逐级累乘衰减）"
                        if culprit then
                            f = culprit.file or "?"
                            l = culprit.line or "?"
                            who = string.format("%s 的 %s 把它写成 α=%s",
                                cs and label(cs) or "?", tostring(culprit.op), tostring(culprit.value))
                            if culprit.guarded then who = who .. "（这一刀外面套着 pcall）" end
                        elseif cs then
                            who = string.format("%s 自身 α=%s（写入点未记账）", label(cs), tostring(cs.alpha))
                        end
                        local cls2, level2, note = cls, level, ""
                        if final then
                            -- 最终态的 α0 有两种是**按设计**的，各自降级、但都留名可查：
                            --   A4s 剥的是暴雪窗口内部的原始美术（Skin:Fade 就是干这个的）
                            --   A4h 人造悬停后能亮（hover-only 条的静息态）
                            -- 都不放宽"自家窗口挂完背板还是看不见"这一条：那仍然红。
                            local stripped = culprit and tostring(culprit.file or ""):find("Utils/Skin.lua", 1, true)
                                and tostring(culprit.op) == "SetAlpha"
                                and (tonumber(culprit.value) or 1) <= 0.001
                                and hasBlizzardAncestor(obj)
                            local hovered = nil
                            if not stripped then
                                hovered = hoverRetest(obj)
                            end
                            if stripped then
                                cls2, level2, note = "A4s", "warn", "（判据：Utils/Skin.lua 的 Fade 剥的是暴雪窗口里的原美术，α0 是目的）"
                            elseif type(hovered) == "number" and hovered > 0.001 then
                                cls2, level2, note = "A4h", "warn",
                                    string.format("（人造悬停后有效 α=%s —— 悬停才亮的条，不是白挂）", string.format("%.3f", hovered))
                            end
                        end
                        rep:Add(cls2, level2, string.format("%s:%s:%s", cls2, label(st), table.concat(chain, "<")), {
                            file = f, line = l, frame = label(st),
                            msg = string.format("挂过背板的容器 %s 有效 α=%s —— 父链：%s；原因：%s%s",
                                label(st), string.format("%.4f", a),
                                table.concat(chain, " ← "), who, note),
                        })
                    end
                end
            end
        end
        R.alphaChecked = (R.alphaChecked or 0) + checked
        return checked, bad
    end

    --- 把时间推到收敛再做唯一的红判定：插值动画（InfoBar 的 blockAlpha 逐拍逼近、Toast 淡入）
    -- 中间态是 0 不代表"背板白挂"。30 秒仿真、0.1 一拍，够这类逐拍逼近走完。
    local function settleAndAudit(tag)
        api:Pump(30, 0.1)
        return alphaAudit(tag, true)
    end

    ---------------------------------------------------------------- 受限场景
    local ENUM_STATE = { Inactive = 0, Activating = 1, Active = 2 }
    local function typeValue(name)
        local t = env.Enum and env.Enum.AddOnRestrictionType
        return t and tonumber(t[name]) or nil
    end

    -- 银行阶段（Modules/Bags）：事件层只有 BANKFRAME_OPENED / BANKFRAME_CLOSED 两条 ——
    -- 打开时 Rebuild("bank") 扫银行容器并**条件停车**暴雪 BankFrame（判据是 bankDrawn>0）；
    -- 关闭时收我们的银行窗、把暴雪框放开。`HandleCommand("bank")` / `("bank off")` 是公开
    -- 入口，拿来把"强制重建 / 放开"两条路径也真跑一遍（不必碰模块的 local）。
    -- 为什么非加不可：集成道 11-04 grep 过，BANKFRAME 与 HandleCommand 在 harness 里零命中，
    -- 银行这条线等于一行没跑，`red=0` 对那次改动是假绿。
    local function bankWindowsShown()
        -- 走替身的名字账本（api.byName），不要 pairs(env)：新建框的全局登记由 CreateFrame 写，
        -- 而这本账是唯一"建过什么名字"的单一来源。
        local shown, made = 0, 0
        for name, f in pairs(api.byName or {}) do
            if type(name) == "string" and name:find("^MonetUIBagWindow_bank_") then
                made = made + 1
                if type(f) == "table" and type(f.IsShown) == "function" and f:IsShown() then shown = shown + 1 end
            end
        end
        return shown, made
    end

    local function bankPass(tag)
        rep:Phase("bank-open[" .. tag .. "]")
        api:Dispatch("BANKFRAME_OPENED")
        api:Pump(1, 0.5)
        rep:Phase("bank-cmd[" .. tag .. "]")
        local M = type(ns.GetModule) == "function" and ns:GetModule("Bags") or nil
        if M and type(M.HandleCommand) == "function" then
            local ok, err = pcall(M.HandleCommand, M, "bank")
            if not ok then
                -- 公开入口直接抛错：根因通常已经被 EventBus 那条 A0p 记过（它只打第一次），
                -- 这里按阶段留痕，避免"自由阶段到底红没红"因为 EventBus 的静默而看不见。
                rep:Add("A0p", "warn", "A0p:bank-cmd:" .. tag, {
                    msg = "Bags:HandleCommand('bank') 在 " .. tag .. " 抛错：" .. tostring(err),
                    why = "同一条根因在 EventBus 的 A0p 里；这里只是各阶段的入口证据",
                })
            end
            api:Pump(1, 0.5)
        else
            rep:Add("H", "warn", "H:bank-cmd-missing:" .. tag, {
                msg = "拿不到 Bags 模块的 HandleCommand：银行的公开入口没被驱动到",
            })
        end
        -- 收口证据："我们真画出了银行物品"的等价观察是**有 bank_ 窗在显示**；那之后
        -- ParkBlizzardBank(bankDrawn>0) 才会动暴雪 BankFrame（alpha 0 + 整树关鼠标，绝不 Hide）。
        -- 受限阶段停车会排队到脱战，所以那时只记数、不判；自由阶段才要求它已经停好。
        local shown, made = bankWindowsShown()
        local bank = env.BankFrame
        local alpha = (bank and api.EffectiveAlpha) and api.EffectiveAlpha(bank) or nil
        local mouse = (bank and type(bank.IsMouseEnabled) == "function") and bank:IsMouseEnabled() or nil
        -- 覆盖证据进 meta（报告只印 red/warn 明细，info 行看不见）：每阶段"银行窗建/显 +
        -- BankFrame 的 alpha/mouse"，就是"银行路径真跑到了哪一步"的实测值。
        R.bankPasses = R.bankPasses or {}
        R.bankPasses[tag] = { made = made, shown = shown, alpha = alpha, mouse = mouse }
        if tag == "plain" then
            if shown == 0 then
                rep:Add("H", "warn", "H:bank-empty", {
                    msg = "银行扫描没造出物品（bankDrawn=0）：条件停车与 bank: 窗等于没覆盖",
                })
            elseif alpha and alpha > 0.001 then
                rep:Add("H", "warn", "H:bank-not-parked", {
                    msg = "银行窗有货，但暴雪 BankFrame 没被停车（alpha=" .. tostring(alpha) .. "）",
                })
            end
        end
        rep:Phase("bank-close[" .. tag .. "]")
        api:Dispatch("BANKFRAME_CLOSED")
        api:Pump(0.5, 0.5)
        -- "bank off" 是另一条公开路径（收窗 + 放开暴雪框 + C_Bank.CloseBankFrame），
        -- 和关闭事件不是同一条代码，单独跑一遍。
        if M and type(M.HandleCommand) == "function" then
            local ok, err = pcall(M.HandleCommand, M, "bank off")
            if not ok then
                rep:Add("A0p", "warn", "A0p:bank-off:" .. tag, {
                    msg = "Bags:HandleCommand('bank off') 在 " .. tag .. " 抛错：" .. tostring(err),
                })
            end
            api:Pump(0.5, 0.5)
        end
    end

    local CLASSES = { "Combat", "Encounter", "ChallengeMode", "PvPMatch", "Map", "Chat" }

    --- 设置面板（C3 惰性建页）：首开只建当前页，其余页必须能按需建出来。
    --- 静态闸门完全看不见这条路径 —— 半成品的惰性化（占位没摆 / EnsurePage 没接）
    --- 只会在这里以"page.body 是 nil"的形式抛出来，实机则是打开面板就空白。
    local function configPass(tag)
        local Cfg = ns.Config
        if type(Cfg) ~= "table" or type(Cfg.Build) ~= "function" then
            rep:Add("H", "warn", "H:config-missing:" .. tag, { msg = "ns.Config 不存在：设置面板没被驱动" })
            return
        end
        rep:Phase("config-build[" .. tag .. "]")
        local ok, err = pcall(Cfg.Build, Cfg)
        if not ok then
            rep:Add("A0", "red", "A0:config-build:" .. tag, {
                msg = "Config:Build() 抛错：" .. tostring(err),
            })
            return
        end
        local stats = Cfg.Stats and Cfg:Stats() or nil
        if not stats or stats.pages == 0 then
            rep:Add("H", "warn", "H:config-pages:" .. tag, { msg = "设置面板一页都没有：Build 没登记占位" })
            return
        end
        R.config = R.config or {}
        R.config[tag] = stats
        if stats.built ~= 1 then
            rep:Add("A0", "red", "A0:config-eager:" .. tag, {
                msg = string.format("首开已建 %d 页（应为 1）：惰性建页没生效", stats.built),
            })
        end

        rep:Phase("config-pages[" .. tag .. "]")
        local keys = Cfg.PageKeys and Cfg:PageKeys() or {}
        for _, key in ipairs(keys) do
            local okp, errp = pcall(Cfg.SelectPageByKey, Cfg, key)
            if not okp then
                rep:Add("A0", "red", "A0:config-page:" .. tostring(key) .. ":" .. tag, {
                    msg = "打开页「" .. tostring(key) .. "」抛错：" .. tostring(errp),
                })
            end
        end
        local after = Cfg.Stats and Cfg:Stats() or {}
        if (after.built or 0) ~= stats.pages then
            rep:Add("A0", "red", "A0:config-unbuilt:" .. tag, {
                msg = string.format("逐页走过之后只建出 %d/%d 页", after.built or 0, stats.pages),
            })
        end
        R.config[tag .. ":after"] = after

        -- C2 跨页搜索：索引必须覆盖全部页，查询要能命中，点结果必须真的切页并滚动。
        local S = ns.ConfigSearch
        if type(S) ~= "table" or type(S.Query) ~= "function" then
            rep:Add("H", "warn", "H:search-missing:" .. tag, { msg = "ns.ConfigSearch 不存在：跨页搜索没加载" })
        else
            rep:Phase("config-search[" .. tag .. "]")
            local okq, res = pcall(S.Query, S, "主题")
            local hits = okq and type(res) == "table" and res or {}
            if not okq then
                rep:Add("A0", "red", "A0:search-query:" .. tag, { msg = "Search:Query 抛错：" .. tostring(res) })
            elseif #hits == 0 then
                rep:Add("A0", "red", "A0:search-empty:" .. tag, { msg = "查「主题」一条都没命中" })
            else
                local top = hits[1].row
                if top.page ~= "theme" then
                    rep:Add("A0", "red", "A0:search-rank:" .. tag, {
                        msg = string.format("查「主题」首条落在 %s（应为 theme）", tostring(top.page)),
                    })
                end
                local okg, errg = pcall(S.Go, S, top)
                if not okg then
                    rep:Add("A0", "red", "A0:search-go:" .. tag, { msg = "Search:Go 抛错：" .. tostring(errg) })
                elseif Cfg.CurrentPage and Cfg:CurrentPage() ~= top.page then
                    rep:Add("A0", "red", "A0:search-jump:" .. tag, {
                        msg = string.format("点结果后停在第 %s 页（应为 %s）",
                            tostring(Cfg:CurrentPage()), tostring(top.page)),
                    })
                end
            end
            -- 空查询：不建页、不出结果。
            local okz, zero = pcall(S.Query, S, "   ")
            if okz and type(zero) == "table" and #zero ~= 0 then
                rep:Add("A0", "red", "A0:search-blank:" .. tag, { msg = "空查询返回了 " .. #zero .. " 条" })
            end
            R.search = { hits = #hits, first = hits[1] and hits[1].row.page or "?" }

            -- 浮层本身：Open 要能建出来并显示（EditBox / 结果行 / 主题重涂都在这条路径上）。
            if type(S.Open) == "function" then
                local oko, erro = pcall(S.Open, S, "配色")
                if not oko then
                    rep:Add("A0", "red", "A0:search-open:" .. tag, { msg = "Search:Open 抛错：" .. tostring(erro) })
                elseif not (S.frame and S.frame:IsShown()) then
                    rep:Add("A0", "red", "A0:search-shown:" .. tag, { msg = "Search:Open 之后浮层没显示" })
                elseif S.edit and S.edit:GetText() ~= "配色" then
                    rep:Add("A0", "red", "A0:search-text:" .. tag, { msg = "Search:Open 没把关键字填进输入框" })
                end
                -- 浮层必须压在正文之上：底衬比正文低一级时实机看到的是"透明浮层 + 字叠字"。
                local panelFrame = Cfg.GetFrame and Cfg:GetFrame()
                if S.frame and panelFrame and S.frame.GetFrameLevel then
                    local overLv = S.frame:GetFrameLevel() or 0
                    local panelLv = panelFrame:GetFrameLevel() or 0
                    if overLv <= panelLv then
                        rep:Add("A0", "red", "A0:search-level:" .. tag, {
                            msg = string.format("搜索浮层级 %d 没压过面板 %d（底衬会被正文文字穿透）", overLv, panelLv),
                        })
                    end
                    -- 高度必须按"显示条数"收：命中几十条时用 #hits 会算出比面板还高的一截。
                    if S.frame.GetHeight and (S.frame:GetHeight() or 0) > (panelFrame:GetHeight() or 0) then
                        rep:Add("A0", "red", "A0:search-tall:" .. tag, {
                            msg = string.format("搜索浮层高 %.0f 超过面板 %.0f（高度没按显示条数封顶）",
                                S.frame:GetHeight() or 0, panelFrame:GetHeight() or 0),
                        })
                    end
                end
                if S.Close then pcall(S.Close, S) end
            end
        end
        -- 回到第一页并收面板，别让后续阶段的字号 / 排版判断看到一块没关的 DIALOG 层。
        if keys[1] then pcall(Cfg.SelectPageByKey, Cfg, keys[1]) end
        if Cfg.Hide then pcall(Cfg.Hide, Cfg) end
        api:Pump(1, 0.5)
    end

    -- Core 的 AfterCombat 排空挂在这些派发上（Core.lua:556 regen-enabled / :661-664 限制解除）。
    -- 排空窗口要标出来，否则"排空里写受保护框"会和"平时缺守卫"混成同一类 A2 —— 两者修法不同：
    -- 前者要 C_Timer.After(0, …) 挪一拍，后者要补守卫。派发抛错也要把旗子放回去。
    local function inFlushWindow(fn)
        api.world.flushWindow = true
        local ok, err = pcall(fn)
        api.world.flushWindow = false
        if not ok then error(err, 0) end
    end

    local function enterClass(cls)
        local tv = typeValue(cls)
        if not tv then
            rep:Add("H", "warn", "H:enum-type:" .. cls, { msg = "AddOnRestrictionType." .. cls .. " 在文档枚举里没有值" })
            return nil
        end
        -- 真客户端：事件在**生效之前**发，所以派发时 IsAddOnRestrictionActive 还是 false
        api:Dispatch("ADDON_RESTRICTION_STATE_CHANGED", tv, ENUM_STATE.Activating)
        api.restrictions[cls] = true
        if cls == "Combat" then
            -- 同一枚探针的另一半：PLAYER_REGEN_DISABLED 派发当拍 InCombatLockdown() 还是
            -- **false**，标志在派发之后才翻。所以先派事件、后置 lockdown ——
            -- 反过来会把"事件里读实时标志"的写法测成假的可用。
            api:Dispatch("PLAYER_REGEN_DISABLED")
            -- 开关是**点号**函数（api_stub.lua 的 `function api.SetLockdown(on)`）。
            -- 写成冒号会把 api 表当 on 传进来 —— 表为真，于是 `SetLockdown(false)` 反而置 true，
            -- 且 `SetRestricted(any)` 永远 true：解除后整段测试仍停在"受限 + 战斗锁定"里，
            -- 根因 (b) 那一批红（leave:Combat 里 restricted=true）就是这么被自己造出来的。
            api.SetLockdown(true)
        end
        api.SetRestricted(true)
        api.world.secrets = true
        api:Dispatch("ADDON_RESTRICTION_STATE_CHANGED", tv, ENUM_STATE.Active)
        return tv
    end

    local function leaveClass(cls, tv)
        if not tv then return end
        -- 解除方向：事件在**解除之后**才发（AGENTS 的 ADDON_RESTRICTION_STATE_CHANGED 口径），
        -- 所以先把状态拿掉、再派 Inactive 事件 —— 之前是先派事件再清状态，
        -- 于是挂在 Inactive 上的 Core 排空（Core.lua:661-664）跑在"还不自由"的一拍里。
        api.restrictions[cls] = nil
        local any = false
        for _ in pairs(api.restrictions) do any = true end
        api.SetRestricted(any)
        if not any and not api.world.secretsHeld then api.world.secrets = false end
        -- 这一派发里 Core 也会排空（限制解除那条，Core.lua:661-664），同样算排空窗口
        inFlushWindow(function() api:Dispatch("ADDON_RESTRICTION_STATE_CHANGED", tv, ENUM_STATE.Inactive) end)
        if cls == "Combat" then
            -- 但战斗的**原始标志**不等状态：InCombatLockdown() 在 PLAYER_REGEN_ENABLED 派发
            -- 之后才翻（Core.lua:505 引的 2026-10-27 实机探针："enabled 里还是 true"）。
            -- 原来这里先 SetLockdown(false) 再派事件，替身就比客户端宽松：
            -- FlushAfterCombat 挂在 regen-enabled 上，真客户端那一拍写安全按钮是要被拒的，
            -- 替身放行 ⇒ 根因 (b) 那批红被这一行藏掉（假绿）。现在照实机排：派完才翻。
            inFlushWindow(function() api:Dispatch("PLAYER_REGEN_ENABLED") end)
            api.SetLockdown(false)
        end
    end

    if R.restrictedBootPending then
        local cls = opts.restrictedBoot
        rep:Phase("restricted-boot:release:" .. cls)
        leaveClass(cls, R.restrictedBootType)
        api:Pump(3, 0.5)
        local ab = ns:GetModule("ActionBars")
        local uf = ns:GetModule("UnitFrames")
        local complete = 0
        for _, bar in pairs(ab and ab.bars or {}) do
            if bar.complete then complete = complete + 1 end
        end
        local units = 0
        for _, unit in ipairs({ "Player", "Target", "Targettarget", "Focus", "Pet" }) do
            if api.byName["MonetUI" .. unit .. "Frame"] then units = units + 1 end
        end
        local restored = ab and uf and uf._initialized and ab._initialized and ab.ready
            and complete == 10 and units == 5
        local secureButtons, secureBad = 0, 0
        local secureSample = ""
        for barIndex = 1, 8 do
            local key = "Bar" .. barIndex
            local bar = ab and ab.bars and ab.bars[key]
            if bar and bar.frame and bar.buttons then
                local page = tonumber(bar.frame:GetAttribute("actionpage"))
                for index, button in ipairs(bar.buttons) do
                    secureButtons = secureButtons + 1
                    local expected = page and ((page - 1) * 12 + index) or -1
                    local ok = button:GetID() == 0
                        and button:GetAttribute("type") == "action"
                        and button:GetAttribute("typerelease") == "actionrelease"
                        and button:GetAttribute("action") == expected
                        and button:GetAttribute("_childupdate-mui-page") ~= nil
                        and button:GetAttribute("_childupdate-mui-kind") ~= nil
                        and button:GetAttribute("_childupdate-mui-keydown") ~= nil
                        and bar.frame:GetAttribute("_onstate-page") ~= nil
                    local writes = api.STATE[button].secureAttrs or {}
                    for _, attr in ipairs({ "action", "type", "typerelease", "checkselfcast",
                            "checkfocuscast", "checkmouseovercast", "useOnKeyDown" }) do
                        if not writes[attr] then ok = false end
                    end
                    if button:GetAttribute("checkselfcast") ~= true
                        or button:GetAttribute("checkfocuscast") ~= true
                        or button:GetAttribute("checkmouseovercast") ~= true
                        or type(button:GetAttribute("useOnKeyDown")) ~= "boolean" then
                        ok = false
                    end
                    if not ok then
                        secureBad = secureBad + 1
                        if secureSample == "" then
                            secureSample = string.format("；样本 %s#%d page=%s expected=%s id=%s type=%s release=%s action=%s pageChild=%s kindChild=%s keydownChild=%s onState=%s children=%s parent=%s execute=%s childUpdate=%s",
                                key, index, tostring(page), tostring(expected), tostring(button:GetID()),
                                tostring(button:GetAttribute("type")), tostring(button:GetAttribute("typerelease")),
                                tostring(button:GetAttribute("action")),
                                tostring(button:GetAttribute("_childupdate-mui-page") ~= nil),
                                tostring(button:GetAttribute("_childupdate-mui-kind") ~= nil),
                                tostring(button:GetAttribute("_childupdate-mui-keydown") ~= nil),
                                tostring(bar.frame:GetAttribute("_onstate-page") ~= nil),
                                tostring(bar.frame:GetNumChildren()), tostring(button:GetParent() == bar.frame),
                                tostring(type(bar.frame.Execute)), tostring(type(bar.frame.ChildUpdate)))
                        end
                    end
                end
                local nextPage = (page or bar.def.page) + 1
                local pageOK = pcall(bar.frame.Execute, bar.frame,
                    ("self:SetAttribute('actionpage', %d); self:ChildUpdate('mui-page', %d)"):format(nextPage, nextPage))
                for index, button in ipairs(bar.buttons) do
                    if button:GetAttribute("action") ~= (nextPage - 1) * 12 + index then
                        pageOK = false
                    end
                end
                pcall(bar.frame.Execute, bar.frame,
                    ("self:SetAttribute('actionpage', %d); self:ChildUpdate('mui-page', %d)"):format(page or bar.def.page, page or bar.def.page))
                if not pageOK then secureBad = secureBad + 1 end
            end
        end
        if secureButtons ~= 96 or secureBad ~= 0 then
            restored = false
            rep:Add("B", "red", "B:secure-attrs:" .. cls, {
                msg = string.format("%s 普通动作条按钮=%d，安全属性/片段异常=%d%s", cls, secureButtons, secureBad, secureSample),
            })
        end
        if not restored then
            local prints = {}
            for _, line in ipairs(api.prints) do
                if line:find("动作条", 1, true) then prints[#prints + 1] = line end
            end
            local barState = {}
            for key, bar in pairs(ab and ab.bars or {}) do
                barState[#barState + 1] = string.format("%s[frame=%s,unavailable=%s,header=%s,complete=%s]",
                    key, tostring(bar.frame ~= nil), tostring(bar.unavailable),
                    tostring(bar.headerReady), tostring(bar.complete))
            end
            table.sort(barState)
            rep:Add("B", "red", "B:not-restored:" .. cls, {
                msg = string.format("%s 解禁后动作条完成=%d ready=%s initialized=%s，单位框=%d restricted=%s lockdown=%s；%s；%s",
                    cls, complete, tostring(ab and ab.ready), tostring(ab and ab._initialized), units,
                    tostring(ns:IsRestricted()), tostring(env.InCombatLockdown()),
                    table.concat(prints, " / "), table.concat(barState, " ")),
            })
        end
        R.restrictedBootResult = { complete = complete, units = units }
    end

    rep:Phase("restricted-sweep")
    for _, cls in ipairs(CLASSES) do
        -- 阶段名细分到 enter / pump / leave：脱战排空（FlushAfterCombat）跑在
        -- PLAYER_REGEN_ENABLED 派发当拍，那一拍的 lockdown 是什么值决定红怎么修
        -- —— 只看"restricted:Combat"这个粗标签分不出"战斗中没守卫"和"脱战排空排早了"。
        rep:Phase("enter:" .. cls)
        local tv = enterClass(cls)
        local label = "restricted:" .. cls
        rep:Phase(label)
        eventSweep(label)
        runRefreshers(label)
        themeSwitches(label)
        onShowPass(label)
        -- 银行在每一种受限窗口里也要开一次：换窗口后 BankFrame 的停车/放开是条件路径，
        -- 只在自由阶段跑等于放过"战斗里开银行"这一整类时序问题。
        bankPass(label)
        alphaAudit(label)
        rep:Phase(label .. ":pump")
        api:Pump(1, 0.5)
        rep:Phase("leave:" .. cls)
        leaveClass(cls, tv)
        rep:Phase(label)
    end

    -- 全清之后再跑一遍明文路径：脱战后的 AfterCombat 队列在这里排空
    rep:Phase("plain")
    eventSweep("plain")
    runRefreshers("plain")
    themeSwitches("plain")
    questPass("plain")
    onShowPass("plain")
    -- 自由阶段的银行：开 → 命令重建 → 关，并核"停车真的发生了"（alpha 0 + 关鼠标）
    bankPass("plain")
    -- 设置面板：Build 一次 + 14 页逐页首次进入（C3 惰性建页的运行时判据）
    configPass("plain")
    api:Pump(3, 0.5)
    alphaAudit("plain")
    -- 断言四的红只在这里出（动画收敛之后仍然 α0 的挂背板容器才算"美化白挂"）
    settleAndAudit("final")

    ---------------------------------------------------------------- 断言五：Need 台账
    local function needLedger()
        local Skin = ns.Skin
        if not Skin or not Skin.targets then
            rep:Add("H", "warn", "H:no-ledger", { msg = "ns.Skin.targets 不存在：断言五没跑起来（加载失败？）" })
            return
        end
        local misses, hits = {}, 0
        for scope, byPath in pairs(Skin.targets) do
            for path, led in pairs(byPath) do
                if led.hits and led.hits > 0 then hits = hits + 1 end
                if (led.misses or 0) > 0 and (led.hits or 0) == 0 then
                    misses[#misses + 1] = { scope = scope, path = path, misses = led.misses, shape = led.shape }
                end
            end
        end
        table.sort(misses, function(a, b)
            if a.path == b.path then return tostring(a.scope) < tostring(b.scope) end
            return a.path < b.path
        end)
        for _, m in ipairs(misses) do
            -- 这个世界里到底有没有它？有 → 大概率是 LoD 没加载或运行时才有；没有 → 真 ✗
            local head = m.path:match("^[^%.]+")
            local known = head and F.HasGlobal(head)
            local provider = head and F.ProvidedBy(head)
            rep:Add("A5", known and "warn" or "info",
                string.format("A5:%s:%s:%s", tostring(m.scope), m.path, known and "inWorld" or "absent"), {
                    path = m.path, scope = m.scope, misses = m.misses, shape = m.shape,
                    inWorld = known and true or false, lod = provider,
                    msg = string.format("✗ %s.%s 缺席 %d 次（世界里%s%s）",
                        tostring(m.scope), m.path, m.misses,
                        known and "有这个名字" or "查不到",
                        provider and ("，属 LoD 插件 " .. provider) or ""),
                })
        end
        R.ledgerMisses = #misses
        R.ledgerHits = hits
    end
    needLedger()

    ---------------------------------------------------------------- 样例（假绿自检）
    if opts.samples and #opts.samples > 0 then
        for _, abs in ipairs(opts.samples) do
            abs = slash(abs)
            rep:Phase("sample:" .. abs)
            local src = readFile(abs)
            if not src then
                rep:Add("L", "red", "L:sample-missing:" .. abs, { file = abs, msg = "样例文件读不到" })
            else
                local chunk, err = compileWithEnv(src, "@" .. abs, env)
                if not chunk then
                    local f, l, m = splitError(err, abs)
                    rep:Add("L", "red", "L:sample-compile:" .. abs, { file = f, line = l, msg = "样例编译失败：" .. m })
                else
                    local ok, runtime = pcall(chunk, ADDON_NAME, ns)
                    if not ok then
                        local f, l, m = splitError(runtime, abs)
                        rep:Add("L", "red", "L:sample-runtime:" .. abs .. ":" .. tostring(l), {
                            file = f, line = l, msg = "样例加载期抛错：" .. m,
                        })
                    end
                end
            end
        end
        -- 样例的破坏动作必须**真的被驱动一次**才算证明断言会红：
        -- 样例把自己注册成模块（ns:Register("HarnessSample…", M) + M:Apply），
        -- 于是 runRefreshers / 受限窗口都会走到它。
        runRefreshers("sample")
        onShowPass("sample")
        pcall(function() if type(ns.RefreshTheme) == "function" then ns:RefreshTheme("harness-sample") end end)
        alphaAudit("sample")
        local previousDev = ns.dev
        ns.dev = true
        for _, cls in ipairs(CLASSES) do
            local tv = enterClass(cls)
            runRefreshers("sample:" .. cls)
            alphaAudit("sample:" .. cls)
            leaveClass(cls, tv)
        end
        ns.dev = previousDev
        -- 样例里"Strip 后不回 α"的那一刀必须在收敛态仍然 α0 才算把断言四打红
        settleAndAudit("sample-final")
        needLedger()
    end

    ---------------------------------------------------------------- 收尾统计
    ---------------------------------------------------------------- 缺席名字分档
    -- "读了但世界里没有"必须是分档结论，不能是一坨 407：三档的处置完全不同 ——
    --   lod     ：某个 LoD 插件真会提供这个全局（离线没加载那个包，属预期，不是缺陷）；
    --   child   ：FrameXML 里只作为 `$parentXxx` 子件出现，客户端运行期按父名算出来 ——
    --             它不是 XML 的全局声明，转储里当然查不到（`CharacterFrame.CloseButton` 一类）；
    --   unknown ：两档都不是 —— 拼写错 / GameRule 关掉 / 运行期 CreateFrame 造出来的真实盲区，
    --             这才是要人眼过一遍的那批。
    local function tierUnknownGlobals(unknown)
        local out = { lod = {}, child = {}, unknown = {}, n = { lod = 0, child = 0, unknown = 0 } }
        local lodNames, childNames = {}, {}
        for _, list in pairs(W.lod or {}) do
            for _, idx in ipairs(list) do
                local r = W.rows[idx]
                local nm = r and r[2] and W.strings[r[2]]
                if nm then lodNames[nm] = true end
            end
        end
        -- 子件名要沿宿主链拼：`$parent` 可能套好几层，按行号记忆化解析。
        local resolved = {}
        local function resName(idx, depth)
            local hit = resolved[idx]
            if hit ~= nil then return hit or nil end
            if depth > 12 then return nil end
            local r = W.rows[idx]
            if not r then return nil end
            local nm = r[2] and W.strings[r[2]] or nil
            if not nm then resolved[idx] = false; return nil end
            local outName = nm
            if nm:sub(1, 7) == "$parent" then
                local hostIdx = r[4]
                local host = hostIdx and hostIdx > 0 and resName(hostIdx, depth + 1) or nil
                outName = host and (host .. nm:sub(8)) or nil
            end
            resolved[idx] = outName or false
            return outName
        end
        for idx = 1, #W.rows do
            local nm = resName(idx, 0)
            if nm and nm ~= "" then childNames[nm] = true end
        end
        for name in pairs(unknown or {}) do
            if lodNames[name] then out.lod[name] = true
            elseif childNames[name] then out.child[name] = true
            else out.unknown[name] = true end
        end
        for _, k in ipairs({ "lod", "child", "unknown" }) do
            for _ in pairs(out[k]) do out.n[k] = out.n[k] + 1 end
        end
        return out
    end

    R.gaps = {
        stubGaps = api.stubGaps,
        gapMethods = api.gapMethods,
        unknownApi = api.unknownApi,
        enumGaps = api.enumGaps,
        helperGaps = api.helperGaps,
        unknownGlobals = api.unknownGlobals,
        unknownTiers = tierUnknownGlobals(api.unknownGlobals),
    }
    R.prints = api.prints
    R.scriptsRun = api.scriptsRun
    R.restrictionReds = nil
    return R
end

---------------------------------------------------------------- CLI
-- 直接 `lua tools/harness/run.lua --root=…` 也能跑；run.js 就是这么起的。
local function cli(args)
    local root, sampleDir, maxRows, selftest, secrets, restrictedBoot
    for _, a in ipairs(args) do
        root = a:match("^%-%-root=(.+)$") or root
        sampleDir = a:match("^%-%-samples=(.+)$") or sampleDir
        maxRows = tonumber(a:match("^%-%-max=(%d+)$")) or maxRows
        restrictedBoot = a:match("^%-%-restricted%-boot=(%a+)$") or restrictedBoot
        if a == "--selftest" then selftest = true end
        if a == "--secrets" then secrets = true end
    end
    if not root then
        local here = debug.getinfo(1, "S").source:sub(2)
        root = dirOf(dirOf(dirOf(here)))
    end
    root = slash(root)

    local Report = dofile(join(root, "tools/harness/report.lua"))
    local engine = dofile(join(root, "tools/harness/engine-api.lua"))
    local world = dofile(join(root, "tools/harness/world-data.lua"))
    local rep = Report.New()

    local samples = {}
    if sampleDir then
        sampleDir = slash(sampleDir)
        -- Lua 标准库没有目录枚举：把已知样例名排进来（新增样例要同步这里）
        local known = {
            "bad-write-blizzard-field.lua", "bad-strip-alpha.lua", "bad-combat-write.lua",
            "bad-hookscript.lua", "bad-secret-math.lua", "bad-aftercombat-write.lua",
        }
        for _, name in ipairs(known) do
            local abs = join(sampleDir, name)
            if readFile(abs) then samples[#samples + 1] = abs end
        end
    end

    local R = Run.Main({
        root = root, report = rep, engine = engine, world = world, samples = samples,
        secrets = secrets,
        restrictedBoot = restrictedBoot,
    })

    local bp = R.bankPasses or {}
    local function bankMeta()
        if not bp.plain then return nil end
        local function one(tag, short)
            local b = bp[tag]
            if not b then return (short or tag) .. " 未跑" end
            return string.format("%s 建%d/显%d α=%s mouse=%s",
                short or tag, b.made, b.shown, tostring(b.alpha), tostring(b.mouse))
        end
        local list = {}
        for _, cls in ipairs({ "Combat", "Encounter", "ChallengeMode", "PvPMatch", "Map", "Chat" }) do
            list[#list + 1] = one("restricted:" .. cls, cls:sub(1, 4))
        end
        return "银行：" .. one("plain", "自由") .. " · 受限 " .. table.concat(list, " ")
    end

    -- C3 惰性建页的读数：首开建了几页 / 逐页走过之后建了几页 / 首开耗时。
    local cfgPass = R.config or {}
    local function configMeta()
        local a = cfgPass.plain
        if not a then return "设置面板：未跑（configPass 没执行）" end
        local b = cfgPass["plain:after"] or {}
        return string.format("设置面板：页 %d · 首开已建 %d · 逐页后已建 %d · 首开 %.1f ms",
            a.pages or 0, a.built or 0, b.built or 0, a.firstBuildMs or 0)
    end
    local function searchMeta()
        local s = R.search
        if not s then return "跨页搜索：未跑" end
        return string.format("跨页搜索：查「主题」%d 条 · 首条 %s", s.hits or 0, tostring(s.first))
    end

    print(rep:Render({
        max = maxRows or 12,
        gaps = R.gaps,
        meta = {
            string.format("API 快照：Forever %s · Lua %s",
                tostring(R.engine and R.engine.clientVersion or "?"),
                tostring(R.engine and R.engine.luaVersion or "?")),
            string.format("世界：%s 分支 · 实例化 %d 个暴雪对象（%d 个有全局名）",
                tostring(world.branch), R.objectCount or 0, R.frames and R.frames.named or 0),
            string.format("加载：%d 份文件（toc + xml 顺序）· 事件投递 %d 次 · 脚本运行 %d 次 · 刷新调用 %d 次",
                #(R.loadedFiles or {}), R.eventDispatches or 0, R.scriptsRun or 0, R.refreshCalls or 0),
            string.format("α 体检：%d 个挂过背板的容器 · Need 台账：命中 %d 条 / 缺席 %d 条",
                R.alphaChecked or 0, R.ledgerHits or 0, R.ledgerMisses or 0),
            bankMeta(),
            configMeta(),
            searchMeta(),
            R.restrictedBootResult and string.format("受限首启 %s：解禁后动作条 %d/10 · 单位框 %d/5",
                tostring(restrictedBoot), R.restrictedBootResult.complete, R.restrictedBootResult.units) or nil,
            samples[1] and ("样例：" .. #samples .. " 份（--selftest 用来证明断言确实会红）") or nil,
        },
    }))

    local s = rep:Summary()
    print(string.format("HARNESS_RESULT red=%d warn=%d guarded=%d info=%d places=%d objects=%d files=%d",
        s.reds, s.warns, s.guarded, s.infos, s.places, R.objectCount or 0, #(R.loadedFiles or {})))

    if selftest then
        -- 每个样例都该把它那一类的红打出来；打不出来 = 断言是假的（假绿自检）。
        local EXPECT = {
            { "A3", "bad-write-blizzard-field", "断言三：往暴雪对象写字段" },
            { "A4", "HarnessSampleInset", "断言四：带背板容器 α=0" },
            { "A2", "bad-combat-write", "断言二：受限窗口未守卫写入" },
            { "A3h", "NamePlateDriverFrame", "断言三：HookScript 暴雪框" },
            { "A0", "bad-secret-math", "断言一：机密值裸比较" },
            { "A6", "bad-aftercombat-write", "断言二：regen 派发当拍直接写受保护框" },
        }
        print("== 假绿自检（样例 -> 期望的红）==")
        local failed = 0
        for _, want in ipairs(EXPECT) do
            local hit = false
            for _, row in ipairs(rep.rows) do
                if row.level == "red" and row.cls == want[1] then
                    local d = row.detail or {}
                    if tostring(d.file or ""):find(want[2], 1, true)
                        or tostring(d.frame or ""):find(want[2], 1, true)
                        or tostring(row.key or ""):find(want[2], 1, true) then
                        hit = true
                        break
                    end
                end
            end
            print(string.format("  %-4s %-28s %s", hit and "OK" or "MISS", want[2], want[3]))
            if not hit then failed = failed + 1 end
        end
        print(failed == 0 and "自检：每条断言都有坏样例能打红（含 A6 排空时序）。"
            or string.format("自检：有 %d 类断言打不红 —— harness 本身有问题，先修 harness。", failed))
        os.exit(failed == 0 and 0 or 2)
    end
    os.exit(s.fails and 1 or 0)
end

if ... then
    local args = { ... }
    if type(args[1]) == "string" and args[1]:sub(1, 2) == "--" then
        local ok, err = pcall(cli, args)
        if not ok then
            io.stderr:write("harness 自身出错：" .. tostring(err) .. "\n")
            os.exit(3)
        end
    end
end

return Run

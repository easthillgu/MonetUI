-- Config/Widgets.lua
-- 配置面板的绑定工厂；在 SimpleConfig.lua 之前加载。
local ADDON_NAME, ns = ...

local Widgets = {}
ns.ConfigWidgets = Widgets

-- setter 函数 → 绑定元数据（弱键旁表：函数本身不能挂字段，也不往任何对象写字段）。
Widgets._meta = setmetatable({}, { __mode = "k" })
function Widgets.Meta(setter)
    return type(setter) == "function" and Widgets._meta[setter] or nil
end

local warned = {}
local function Warn(path, why)
    if warned[path] then return end
    warned[path] = true
    print("|cffff6b6b[MonetUI]|r 配置路径 " .. tostring(path) .. " " .. why .. "（同一路径只提示一次）")
end

-- 值比较：数字留 1e-3 容差，布尔按值，表递归（顺序无关）。MergeDefaults 首登就把默认写进
-- 存档（Core.lua:395），所以"改过"只能按值比，不能按键是否存在判断。
local function SameValue(a, b, depth)
    if depth and depth > 8 then return true end
    if type(a) == "number" and type(b) == "number" then
        return math.abs(a - b) <= 1e-3
    end
    if type(a) ~= type(b) then return false end
    if type(a) ~= "table" then return a == b end
    for k, v in pairs(a) do
        if not SameValue(v, b[k], (depth or 0) + 1) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

--- 这一项是否被改过（当前存档值 vs DEFAULTS 的默认值）。
function Widgets.IsChanged(path, get)
    -- 没传 getter 时直接从 DB 按路径取当前值（给 ctx.IsChanged / 页尾还原用）。
    local current
    if get then
        current = get()
    else
        local db = ns:DB()
        for seg in string.gmatch(path, "[^%.]+") do
            if type(db) ~= "table" then return false end
            db = db[seg]
        end
        current = db
    end
    -- 从 DEFAULTS 取默认：复用 Bind 的路径拆分规则（单段 / 两级 / 三级）。
    local node = ns.DEFAULTS or {}
    for seg in string.gmatch(path, "[^%.]+") do
        if type(node) ~= "table" then return false end
        node = node[seg]
    end
    return not SameValue(current, node)
end

--- Bind("scalar" | "section.key" | "section.sub.key", opts) -> get, set
-- 把控件绑到 ns:DB() 的同名叶子；缺省值读 ns.DEFAULTS（与 MergeDefaults 后的存档一致）。
-- 顶层标量（numberFormat）直接写 db[key]；三级路径对应 groupFrames.party.enabled 这类嵌套表。
-- opts.fallback 只在面板的历史兜底值与 DEFAULTS 不同时用（团队框宽度 72 ≠ 默认 48）。
-- opts.get / opts.set 接模块自有读写器；opts.apply 是写完后的即时刷新。
-- opts.depends = function() return 父级开关是否为开 end —— 只对父项有意义的子项（阈值 / 位置 / 尺寸）
-- 由面板工厂据此降亮并封鼠标（SimpleConfig 的依赖表），关掉父项时不再让玩家以为改了有用。
--
-- 构建期就校验路径：过去内联 getter 里写错一个键，读出来是 nil —— 复选框显示"没勾"、
-- 下拉显示空、setter 还会在存档里多出一个没人读的键，全程零报错。现在拼错就当场
-- 一次性 print，离线闸门 tools/bind-path-gate.js 还会把它变成硬失败。
function Widgets.Bind(path, opts)
    opts = opts or {}
    local parts = {}
    local a, b, c = string.match(path, "^([%w_]+)%.([%w_]+)%.([%w_]+)$")
    if a then
        parts = { a, b, c }
    else
        local d, e = string.match(path, "^([%w_]+)%.([%w_]+)$")
        if d then
            parts = { d, e }
        else
            local s = string.match(path, "^[%w_]+$")
            if s then parts = { s } end
        end
    end

    local parent = ns.DEFAULTS or {}
    for i = 1, #parts - 1 do
        if type(parent) ~= "table" then parent = nil break end
        parent = parent[parts[i]]
    end
    local leaf = parts[#parts]
    local valid = type(parent) == "table" and parent[leaf] ~= nil
    if valid and #parts == 1 then valid = type(parent[leaf]) ~= "table" end
    if not valid then
        Warn(path, "不是 DEFAULTS 里存在的标量 / section.key / section.sub.key")
    end

    local function Walk(db)
        local node = db
        for i = 1, #parts - 1 do
            if type(node) ~= "table" then return nil end
            node = node[parts[i]]
        end
        return node
    end

    local function get()
        if not valid then return nil end
        if opts.get then return opts.get() end   -- 模块自有读取器（Color:GetBorderKey / minimap:GetSettings 等）
        local node = Walk(ns:DB())
        local stored
        if type(node) == "table" then stored = node[leaf] end
        if stored ~= nil then return stored end
        if opts.fallback ~= nil then return opts.fallback end
        return parent[leaf]
    end

    local function set(value)
        if not valid then return end
        if opts.set then
            -- 模块自有写入器（SetModuleEnabled / skins:SetPanelEnabled 等）自己落盘。
            opts.set(value)
        else
            local db = ns:DB()
            local node = db
            for i = 1, #parts - 1 do
                if type(node[parts[i]]) ~= "table" then node[parts[i]] = {} end
                node = node[parts[i]]
            end
            node[leaf] = value
        end
        if opts.apply then opts.apply(value) end
        -- 改动标记行尾小点靠这个事件即时刷新（面板自己订阅，模块侧零改动）。
        if ns.EventBus and ns.EventBus.Fire then
            ns.EventBus:Fire("MONETUI_SETTING_CHANGED", path, value)
        end
    end

    -- C5：元数据走弱键旁表（本客户端的函数不能挂字段，且这也是项目一贯的 Mark 口径）。
    -- 页面工厂拿 getter/setter 时无需改调用签名，Widgets.Meta(setter) 就能接上改动标记与右键还原。
    local default = valid and parent[leaf] or nil
    local meta = {
        path = path,
        default = default,
        -- 子项依赖（父开关关掉时这一行降亮、不可点）；由面板工厂读取，页面只写 opts.depends。
        depends = type(opts.depends) == "function" and opts.depends or nil,
        isChanged = function() return Widgets.IsChanged(path, get) end,
        reset = function()
            if not valid then return end
            -- 默认值可能是表（如 anchor），要拷一份，别把 DEFAULTS 的表直接写进存档共享引用。
            local d = default
            if type(d) == "table" then
                local copy = {}
                for k, v in pairs(d) do copy[k] = v end
                d = copy
            end
            set(d)
        end,
    }
    Widgets._meta[set] = meta

    return get, set
end

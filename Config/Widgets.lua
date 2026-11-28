-- Config/Widgets.lua
-- 配置面板的绑定工厂；在 SimpleConfig.lua 之前加载。
local ADDON_NAME, ns = ...

local Widgets = {}
ns.ConfigWidgets = Widgets

local warned = {}
local function Warn(path, why)
    if warned[path] then return end
    warned[path] = true
    print("|cffff6b6b[MonetUI]|r 配置路径 " .. tostring(path) .. " " .. why .. "（同一路径只提示一次）")
end

--- Bind("scalar" | "section.key" | "section.sub.key", opts) -> get, set
-- 把控件绑到 ns:DB() 的同名叶子；缺省值读 ns.DEFAULTS（与 MergeDefaults 后的存档一致）。
-- 顶层标量（numberFormat）直接写 db[key]；三级路径对应 groupFrames.party.enabled 这类嵌套表。
-- opts.fallback 只在面板的历史兜底值与 DEFAULTS 不同时用（团队框宽度 72 ≠ 默认 48）。
-- opts.get / opts.set 接模块自有读写器；opts.apply 是写完后的即时刷新。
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
    end

    return get, set
end

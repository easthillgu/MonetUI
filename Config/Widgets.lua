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

--- Bind("section.key" | "topLevelScalar", { apply = fn }) -> get, set
-- 把控件绑到 ns:DB() 的同名叶子；缺省值读 ns.DEFAULTS（与 MergeDefaults 后的存档一致）。
-- 顶层标量（如 numberFormat）直接写 db[key]，不走分区表。
--
-- 构建期就校验路径：过去内联 getter 里写错一个键，读出来是 nil —— 复选框显示"没勾"、
-- 下拉显示空、setter 还会在存档里多出一个没人读的键，全程零报错。现在拼错就当场
-- 一次性 print，离线闸门 tools/bind-path-gate.js 还会把它变成硬失败。
function Widgets.Bind(path, opts)
    opts = opts or {}
    local sectionName, key = string.match(path, "^([%w_]+)%.([%w_]+)$")
    local scalarName
    if not sectionName then scalarName = string.match(path, "^[%w_]+$") end
    local defaults = ns.DEFAULTS or {}
    local section = sectionName and defaults[sectionName]
    local scalar = scalarName and defaults[scalarName]
    local valid = false

    if sectionName then
        if type(section) ~= "table" then
            Warn(path, "的分区不在 DEFAULTS 里")
        elseif section[key] == nil then
            Warn(path, "的键不在 DEFAULTS 里")
        else
            valid = true
        end
    elseif scalarName and scalar ~= nil and type(scalar) ~= "table" then
        valid = true
    else
        Warn(path, "不是 DEFAULTS 里存在的 section.key 或顶层标量")
    end

    local function get()
        if not valid then return nil end
        if opts.get then return opts.get() end   -- 模块自有读取器（Color:GetBorderKey / skins:GetFontKey 等）
        local db = ns:DB()
        if scalarName then
            local stored = db[scalarName]
            if stored ~= nil then return stored end
            return scalar
        end
        local stored = db[sectionName] and db[sectionName][key]
        if stored ~= nil then return stored end
        return section and section[key]
    end

    local function set(value)
        if not valid then return end
        if opts.set then
            -- 模块自有写入器（SetModuleEnabled / skins:SetPanelEnabled 等）自己落盘。
            opts.set(value)
        else
            local db = ns:DB()
            if scalarName then
                db[scalarName] = value
            else
                db[sectionName] = db[sectionName] or {}
                db[sectionName][key] = value
            end
        end
        if opts.apply then opts.apply(value) end
    end

    return get, set
end

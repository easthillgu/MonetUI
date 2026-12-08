-- Config/Profiles.lua
-- 配置档（profiles）+ 文本分享的数据层。**只动存档，不碰界面**；UI 在 Config/Pages/Profile.lua。
--
-- 结构（不改现有布局，所有模块照旧读 ns:DB() 的根表）：
--   MonetUIDB               ← 仍是被所有模块直接读写的"当前配置档活表"
--   MonetUIDB.profile       ← 当前配置档名（字符串）
--   MonetUIDB.profiles      ← { [名字] = <该档的设置快照，稀疏：只存 != 默认值的键> }
-- 元键（profile / profiles / schema）永远不进快照，否则会自我嵌套。
--
-- 切档 = 把目标档的键灌进根表，然后 **ReloadUI**。不试图热切换：`ns:Setting` 会缓存
-- 各 section 的表引用（Core.lua settingTables），换表不重载等于一半模块还指着旧表。
-- 登出前 Core 的 PLAYER_LOGOUT 会 StripDefaults（注册更早 ⇒ 先跑），我们随后快照，
-- 于是落盘的快照天然是稀疏的。

local ADDON_NAME, ns = ...

local P = {}
ns.Profiles = P

local META = { profile = true, profiles = true, schema = true }
local DEFAULT_NAME = "默认"
local PREFIX = "!MUI1!"
local MAX_NAME = 24
local MAX_IMPORT = 200000   -- 分享串长度上限：再长一定是贴错了东西

local function DB() return ns:DB() end

-- ---------------------------------------------------------------- 基础工具

local function DeepCopy(value, seen)
    if type(value) ~= "table" then return value end
    seen = seen or {}
    if seen[value] then return seen[value] end
    local out = {}
    seen[value] = out
    for k, v in pairs(value) do
        out[DeepCopy(k, seen)] = DeepCopy(v, seen)
    end
    return out
end
P.DeepCopy = function(value) return DeepCopy(value, nil) end

--- 稀疏化：丢掉与默认值相同的键、丢空表。`defaults` 是同一层的 DEFAULTS 子树。
local function Sparse(value, defaults, depth)
    if type(value) ~= "table" then
        if value == defaults then return nil end
        return value
    end
    if depth > 16 then return nil end
    local defs = type(defaults) == "table" and defaults or nil
    local out, any = {}, false
    for k, v in pairs(value) do
        local kept = Sparse(v, defs and defs[k] or nil, depth + 1)
        if kept ~= nil then out[k] = kept any = true end
    end
    if not any then return nil end
    return out
end

local function Sanitize(name)
    local text = tostring(name or "")
    text = text:gsub("[%c]", "")
    text = text:match("^%s*(.-)%s*$") or ""
    if #text > MAX_NAME then text = text:sub(1, MAX_NAME) end
    return text
end

--- 当前的活设置（含元键以外的全部根键）。
function P:Snapshot()
    local out = {}
    for k, v in pairs(DB()) do
        if not META[k] then out[k] = DeepCopy(v, nil) end
    end
    return out
end

function P:Current()
    local db = DB()
    local name = db.profile
    if type(name) ~= "string" or name == "" then return DEFAULT_NAME end
    return name
end

--- 登录后跑一次：补齐 profile / profiles，并保证当前档有一份快照。
function P:Prepare()
    local db = DB()
    if type(db.profiles) ~= "table" then db.profiles = {} end
    if type(db.profile) ~= "string" or db.profile == "" then db.profile = DEFAULT_NAME end
    if type(db.profiles[db.profile]) ~= "table" then
        db.profiles[db.profile] = Sparse(self:Snapshot(), ns.DEFAULTS, 0) or {}
    end
end

function P:List()
    local names = {}
    for name in pairs(type(DB().profiles) == "table" and DB().profiles or {}) do
        if type(name) == "string" then names[#names + 1] = name end
    end
    table.sort(names)
    return names
end

function P:Exists(name)
    local profiles = DB().profiles
    return type(profiles) == "table" and type(profiles[name]) == "table"
end

--- 把活表存成 name 的快照（默认存当前档）。不发 UI 事件、不重载。
function P:Save(name)
    local db = DB()
    if type(db.profiles) ~= "table" then db.profiles = {} end
    name = name or self:Current()
    db.profiles[name] = Sparse(self:Snapshot(), ns.DEFAULTS, 0) or {}
    return db.profiles[name]
end

--- 把 name 的键灌进活表（内存态）。调用方负责 ReloadUI。
function P:Apply(name)
    local db = DB()
    if not self:Exists(name) then return false, "没有这个配置档：" .. tostring(name) end
    local copy = DeepCopy(db.profiles[name], nil)
    for k in pairs(db) do
        if not META[k] then db[k] = nil end
    end
    for k, v in pairs(copy or {}) do db[k] = v end
    db.profile = name
    return true
end

--- 切档：先把活表存回旧档，再灌新档。
function P:Switch(name)
    name = Sanitize(name)
    if name == "" then return false, "配置档名不能为空" end
    local current = self:Current()
    if name == current then return false, "已经是这个配置档了" end
    if not self:Exists(name) then return false, "没有这个配置档：" .. name end
    self:Save(current)
    local ok, err = self:Apply(name)
    if not ok then return false, err end
    return true
end

--- 新建一个档并切过去。
--- `from` 给了就复制那个档；`blank` 为真则从默认值起（空快照）；否则复制当前活设置。
function P:Create(name, from, blank)
    name = Sanitize(name)
    if name == "" then return false, "配置档名不能为空" end
    if self:Exists(name) then return false, "已经有一个叫「" .. name .. "」的配置档" end
    local db = DB()
    if type(db.profiles) ~= "table" then db.profiles = {} end
    if from and self:Exists(from) then
        db.profiles[name] = DeepCopy(db.profiles[from], nil)
    elseif blank then
        db.profiles[name] = {}
    else
        self:Save(self:Current())
        db.profiles[name] = DeepCopy(db.profiles[self:Current()], nil)
    end
    local ok, err = self:Switch(name)
    if not ok then return false, err end
    return true
end

function P:Rename(oldName, newName)
    oldName, newName = Sanitize(oldName), Sanitize(newName)
    if newName == "" then return false, "新名字不能为空" end
    if oldName == newName then return false, "名字没变" end
    if not self:Exists(oldName) then return false, "没有这个配置档：" .. oldName end
    if self:Exists(newName) then return false, "已经有一个叫「" .. newName .. "」的配置档" end
    local db = DB()
    db.profiles[newName] = db.profiles[oldName]
    db.profiles[oldName] = nil
    if db.profile == oldName then db.profile = newName end
    return true
end

function P:Delete(name)
    name = Sanitize(name)
    if not self:Exists(name) then return false, "没有这个配置档：" .. name end
    if name == self:Current() then return false, "不能删当前正在用的配置档（先切到别的档）" end
    if #self:List() <= 1 then return false, "至少要留一个配置档" end
    DB().profiles[name] = nil
    return true
end

-- ---------------------------------------------------------------- 文本分享
-- 自写序列化（不引第三方库）：AceSerializer 那套"^标记 + ^ 自身转义"的最小版。
--   ^Z nil / ^B true / ^b false / ^N<num>^N / ^S<str>^S / ^T…^E 表

local function Encode(value, out)
    local kind = type(value)
    if kind == "boolean" then
        out[#out + 1] = value and "^B" or "^b"
    elseif kind == "number" then
        out[#out + 1] = "^N" .. tostring(value) .. "^N"
    elseif kind == "string" then
        out[#out + 1] = "^S" .. value:gsub("%^", "^^") .. "^S"
    elseif kind == "table" then
        out[#out + 1] = "^T"
        for k, v in pairs(value) do
            Encode(k, out)
            Encode(v, out)
        end
        out[#out + 1] = "^E"
    else
        out[#out + 1] = "^Z"
    end
end

--- 从 text 的 i 处读一个值。返回 value, nextIndex, err。
local function Decode(text, i, depth)
    if depth > 24 then return nil, i, "嵌套过深" end
    local tag = text:sub(i + 1, i + 1)
    if tag == "" then return nil, i, "数据提前结束" end
    i = i + 2

    if tag == "T" then
        local out = {}
        while true do
            local nextTag = text:sub(i + 1, i + 1)
            if nextTag == "" then return nil, i, "表没有闭合（串被截断？）" end
            if nextTag == "E" and text:sub(i, i) == "^" then return out, i + 2 end
            local k, v
            k, i = Decode(text, i, depth + 1)
            v, i = Decode(text, i, depth + 1)
            if k == nil then return nil, i, "表的键读不出来" end
            out[k] = v
        end
    elseif tag == "S" then
        local buf, from = {}, i
        while true do
            local caret = text:find("^", from, true)
            if not caret then return nil, i, "字符串没有闭合" end
            buf[#buf + 1] = text:sub(from, caret - 1)
            local nxt = text:sub(caret + 1, caret + 1)
            if nxt == "^" then
                buf[#buf + 1] = "^"
                from = caret + 2
            elseif nxt == "S" then
                return table.concat(buf), caret + 2
            else
                return nil, i, "字符串里有非法转义"
            end
        end
    elseif tag == "N" then
        local stop = text:find("^N", i, true)
        if not stop then return nil, i, "数字没有闭合" end
        local num = tonumber(text:sub(i, stop - 1))
        if num == nil then return nil, i, "数字格式不对" end
        return num, stop + 2
    elseif tag == "B" then
        return true, i
    elseif tag == "b" then
        return false, i
    elseif tag == "Z" then
        return nil, i
    end
    return nil, i, "未知标记：" .. tostring(tag)
end

function P:Serialize(value)
    local out = {}
    Encode(value, out)
    return PREFIX .. table.concat(out)
end

function P:Deserialize(text)
    if type(text) ~= "string" then return nil, "不是一个字符串" end
    text = text:match("^%s*(.-)%s*$") or ""
    if #text > MAX_IMPORT then return nil, "串太长了（上限 " .. MAX_IMPORT .. " 字符）" end
    if text:sub(1, #PREFIX) ~= PREFIX then return nil, "不是 MonetUI 配置串（开头应为 " .. PREFIX .. "）" end
    local value, index, err = Decode(text, #PREFIX + 1, 0)
    if value == nil then return nil, err or "解析失败" end
    if type(value) ~= "table" then return nil, "串里不是一张设置表" end
    if index <= #text then
        local rest = text:sub(index):gsub("%s", "")
        if rest ~= "" then return nil, "串末尾有多余内容" end
    end
    return value
end

--- 导出当前活设置（稀疏）。
function P:Export()
    return self:Serialize(Sparse(self:Snapshot(), ns.DEFAULTS, 0) or {})
end

--- 导入：只收 DEFAULTS 里认识的顶层键；成功返回 true, 被忽略的个数, 举例名字。
function P:Import(text)
    local data, err = self:Deserialize(text)
    if not data then return false, err end

    local defaults = ns.DEFAULTS or {}
    local accepted, ignored, examples = 0, 0, {}
    local filtered = {}
    for k, v in pairs(data) do
        if type(k) == "string" and defaults[k] ~= nil then
            filtered[k] = v
            accepted = accepted + 1
        else
            ignored = ignored + 1
            if #examples < 4 and type(k) == "string" then examples[#examples + 1] = k end
        end
    end
    if accepted == 0 then return false, "串里没有任何本插件认识的设置（版本不同？）" end

    self:Save(self:Current())   -- 覆盖前先把当前档留一份
    local db = DB()
    for k in pairs(db) do
        if not META[k] then db[k] = nil end
    end
    for k, v in pairs(filtered) do db[k] = DeepCopy(v, nil) end
    return true, ignored, table.concat(examples, "、")
end

-- ---------------------------------------------------------------- 生命周期

ns.EventBus:Register("PLAYER_LOGIN", function()
    P:Prepare()
end)

-- Core 的 PLAYER_LOGOUT（StripDefaults）注册得更早，派发按注册序 ⇒ 我们拿到的是稀疏后的活表。
ns.EventBus:Register("PLAYER_LOGOUT", function()
    if type(_G.MonetUIDB) == "table" then
        P:Save()
    end
end)

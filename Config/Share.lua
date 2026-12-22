-- Config/Share.lua
-- A8 轻量版（docs/ANALYSIS-EUI-FEATURES-2026-12-22.md）：配置导出 / 导入。
--
-- 口径（刻意做小）：
--   · **只做一次性的字符串交换**，不做多 profile、不做按专精自动切换、不做迁移层；
--   · 白名单 = `ns.DEFAULTS` 的顶层键 + `mover`（位置服务存在 db.mover 里、不在 DEFAULTS）。
--     诊断账本（compatReport / initStats 之类）与任何未列出的键既不导出、导入时也拒收；
--   · 格式是**一行一条扁平路径**，人类可读、可 diff：
--         MonetUI-Share-1
--         modules.Chat=true
--         toast.duration=8
--         mover.pos.unitframePlayer.x=123.5
--         shifter.CharacterFrame={"x":..}  ← 实际是 shifter.CharacterFrame.x=.. 这样的叶子
--     空表写成 `path={}`。
--   · 导入是**合并**语义：只写文件里出现的叶子，不动其它设置；导入后提示 /reload。
--     这样"朋友发我一份"不会把接收方没提到的设置清空。
--
-- 不引第三方库（本仓不引外部库），序列化与解析都在本文件里，纯 Lua 5.1，可离线自测
-- （tools/test-share.lua）。

local ADDON_NAME, ns = ...

local Share = { VERSION = 1, HEADER = "MonetUI-Share-1" }
ns.ConfigShare = Share

-- ============================================================================
-- 白名单
-- ============================================================================

local function AllowedTop()
    local set = { mover = true }          -- 位置服务（Mover）存这里，不在 DEFAULTS 里
    local defaults = ns.DEFAULTS
    if type(defaults) == "table" then
        for key in pairs(defaults) do
            if type(key) == "string" then set[key] = true end
        end
    end
    return set
end

-- ============================================================================
-- 序列化
-- ============================================================================

-- 为什么不用 string.format("%q")：Lua 5.1 的 %q 会把换行写成「反斜杠 + 真换行」，
-- 我们的格式是**一行一条**，那会把一条拆成两条（离线自测 tools/test-share.lua 抓过这个）。
-- 这里自己转义，保证输出串里绝不含真换行。
local ESCAPES = {
    ["\\"] = "\\\\", ['"'] = '\\"', ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}

local function Quote(text)
    local escaped = text:gsub('[\\"\r\n\t]', ESCAPES)
    -- 其余控制字符（0x00–0x1F）写成 \ddd，保持"一行一条"且可逆。
    escaped = escaped:gsub("[%z\1-\31]", function(char)
        return string.format("\\%03d", string.byte(char))
    end)
    return '"' .. escaped .. '"'
end

local function Flatten(value, prefix, out)
    local kind = type(value)
    if kind == "table" then
        local wrote = false
        for key, child in pairs(value) do
            local name
            if type(key) == "string" then
                name = key
            elseif type(key) == "number" then
                name = tostring(key)
            end
            if name then
                wrote = true
                local path = (prefix == "") and name or (prefix .. "." .. name)
                Flatten(child, path, out)
            end
        end
        if not wrote and prefix ~= "" then out[#out + 1] = prefix .. "={}" end
        return
    end
    if prefix == "" then return end

    if kind == "string" then
        out[#out + 1] = prefix .. "=" .. Quote(value)
    elseif kind == "number" then
        -- 整数写成整数、小数保留（1.0 与 1 在 Lua 5.1 里是同一个数，不必特殊处理）。
        out[#out + 1] = prefix .. "=" .. tostring(value)
    elseif kind == "boolean" then
        out[#out + 1] = prefix .. "=" .. (value and "true" or "false")
    end
    -- function / userdata 一律跳过（不是设置）
end

--- 导出当前设置。返回一个多行字符串（首行是版本头）。
function Share:Export()
    local db = ns:DB()
    local lines = { Share.HEADER }
    if type(db) ~= "table" then return lines[1] end

    local allowed = AllowedTop()
    local keys = {}
    for key in pairs(allowed) do
        if type(db[key]) ~= "nil" then keys[#keys + 1] = key end
    end
    table.sort(keys)

    for i = 1, #keys do
        Flatten(db[keys[i]], keys[i], lines)
    end
    return table.concat(lines, "\n")
end

-- ============================================================================
-- 解析
-- ============================================================================

--- `%q` 产出的转义串 → 原串（\n \t \r \\ \" 与 \ddd）。
local function Unquote(text)
    local out, i, last = {}, 2, #text - 1
    while i <= last do
        local c = text:sub(i, i)
        if c == "\\" then
            local n = text:sub(i + 1, i + 1)
            if n == "n" then out[#out + 1] = "\n"; i = i + 2
            elseif n == "t" then out[#out + 1] = "\t"; i = i + 2
            elseif n == "r" then out[#out + 1] = "\r"; i = i + 2
            elseif n == "\\" then out[#out + 1] = "\\"; i = i + 2
            elseif n == '"' then out[#out + 1] = '"'; i = i + 2
            elseif n:match("%d") then
                local digits = text:sub(i + 1, i + 3)
                local byte = tonumber(digits)
                if byte then out[#out + 1] = string.char(byte); i = i + 4 else i = i + 2 end
            else
                out[#out + 1] = n
                i = i + 2
            end
        else
            out[#out + 1] = c
            i = i + 1
        end
    end
    return table.concat(out)
end

local function ParseValue(text)
    if text == "true" then return true end
    if text == "false" then return false end
    if text == "{}" then return {} end
    if text:sub(1, 1) == '"' then return Unquote(text) end
    local number = tonumber(text)
    if number then return number end
    return nil
end

--- 一条 `a.b.c=value` → 写进 root。返回 true = 写入，false = 跳过。
local function SetPath(root, path, value)
    local parts, count = {}, 0
    for segment in path:gmatch("[^.]+") do
        count = count + 1
        parts[count] = segment
    end
    if count == 0 then return false end

    local node = root
    for i = 1, count - 1 do
        local key = parts[i]
        if key:match("^%d+$") then key = tonumber(key) else
            if key:find("^__") then return false end   -- 元表键一律不认
        end
        if type(node[key]) ~= "table" then node[key] = {} end
        node = node[key]
    end

    local last = parts[count]
    if last:match("^%d+$") then last = tonumber(last) else
        if last:find("^__") then return false end
    end
    node[last] = value
    return true
end

--- 导入一段导出串（合并语义）。返回 applied, skipped, 错误说明（有错时第三个为字符串）。
function Share:Import(text)
    if type(text) ~= "string" then return 0, 0, "没有内容" end
    text = text:gsub("\r", "")

    local allowed = AllowedTop()
    local db = ns:DB()
    if type(db) ~= "table" then return 0, 0, "存档尚未就绪" end

    local applied, skipped = 0, 0
    local sawHeader = false

    for line in text:gmatch("[^\n]+") do
        line = line:gsub("^%s+", ""):gsub("%s+$", "")
        if line == Share.HEADER then
            sawHeader = true
        elseif line ~= "" and not line:match("^#") then
            local path, raw = line:match("^([%w%._]+)%s*=%s*(.*)$")
            if not path then
                skipped = skipped + 1
            else
                local top = path:match("^[^.]+")
                local value = ParseValue(raw)
                if not sawHeader then
                    return 0, 0, "缺少版本头（第一行应是 " .. Share.HEADER .. "）"
                elseif not allowed[top] then
                    skipped = skipped + 1          -- 白名单外的顶层键：拒收
                elseif value == nil then
                    skipped = skipped + 1
                elseif not SetPath(db, path, value) then
                    skipped = skipped + 1
                else
                    applied = applied + 1
                end
            end
        end
    end

    if not sawHeader then return 0, 0, "缺少版本头（第一行应是 " .. Share.HEADER .. "）" end
    return applied, skipped
end

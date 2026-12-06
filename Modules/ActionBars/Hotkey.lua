-- Modules/ActionBars/Hotkey.lua
-- P4.4a：从 ActionBars.lua 原样搬出的键名缩写与热键文字。排在 ActionBars.lua 之后，靠 ns.AB。
local ADDON_NAME, ns = ...
local AB = ns.AB
if not AB then return end
local Toggle     = AB.Toggle
local BindingFor = AB.BindingFor

--- 快捷键太长会顶出按钮（SHIFT-1、MOUSEWHEELUP…），缩成 s1 / MU 这类写法。
--- 修饰键和按键**分两段处理**（不能一条 gsub 链）：链式替换会跨段命中 —— `BUTTON` → M 把
--- LEFTBUTTON 拼成 LEFTM，追加 UP/DOWN 又会把 PAGEDOWN 缩成 PAGED。先按 `-` 切段，
--- 修饰段查前缀表、按键段查 token 表，认不出的一段原样留着。
local KEY_MODIFIER = {
    SHIFT = "s", CTRL = "c", CONTROL = "c", ALT = "a", META = "m", COMMAND = "m",
}
local KEY_TOKEN = {
    MOUSEWHEELUP = "MU", MOUSEWHEELDOWN = "MD",
    LEFTBUTTON = "LMB", RIGHTBUTTON = "RMB", MIDDLEBUTTON = "MMB",
    LEFTBRACKET = "[", RIGHTBRACKET = "]", APOSTROPHE = "'", BACKSLASH = "\\",
    SEMICOLON = ";", COMMA = ",", PERIOD = ".", SLASH = "/", MINUS = "-", EQUALS = "=",
    PLUS = "+", MULTIPLY = "*", DIVIDE = "/",
    PAGEUP = "PgU", PAGEDOWN = "PgD", INSERT = "Ins", DELETE = "Del",
    BACKSPACE = "Bk", ESCAPE = "Esc", ENTER = "En", TAB = "Tab",
    UP = "U", DOWN = "D", LEFT = "L", RIGHT = "R",
    SPACE = "Sp", CAPSLOCK = "CL",
}

--- 一个绑定段（切掉 `-` 之后的最短单位）→ 短写法。
local function ShortenKeyPart(seg)
    local token = KEY_TOKEN[seg]
    if token then return token end
    -- "词 + 后缀"：侧键 BUTTON4、小键盘 NUMPAD7。只认以它开头的段，后缀继续查同一张表
    -- （NUMPADENTER → N + En，NUMPADSLASH → N + /）。
    local rest = seg:match("^BUTTON(.+)$")
    if rest then return "M" .. ShortenKeyPart(rest) end
    rest = seg:match("^NUMPAD(.+)$")
    if rest then return "N" .. ShortenKeyPart(rest) end
    return seg
end

local function ShortenKey(text)
    if type(text) ~= "string" or text == "" then return text end
    if RANGE_INDICATOR and text == RANGE_INDICATOR then return text end

    local out = {}
    for seg in text:gmatch("[^%-]+") do
        out[#out + 1] = KEY_MODIFIER[seg] or ShortenKeyPart(seg)
    end
    if #out == 0 then return text end
    -- 段间**不加**分隔符：带连字符的 `s-1` 在 12px 下更容易顶出按钮，SHIFT-MINUS 会读成 "s--"。
    return table.concat(out, "")
end

--- 把热键写在按钮角上（没有绑定、或面板里关了就藏起来）。
local function SetHotkey(button)
    if not button or not button.hotkey then return end
    local key = Toggle("showHotkey") and BindingFor(button.bindName) or nil
    if key then
        pcall(button.hotkey.SetText, button.hotkey, ShortenKey(key))
        pcall(button.hotkey.Show, button.hotkey)
        -- 底衬显隐与文字同步（审查员 P1 判例）；nil 前置：实参求值在 pcall 之外。
        if button.hotkeyPill then pcall(button.hotkeyPill.SetShown, button.hotkeyPill, true) end
    else
        pcall(button.hotkey.SetText, button.hotkey, "")
        pcall(button.hotkey.Hide, button.hotkey)
        if button.hotkeyPill then pcall(button.hotkeyPill.SetShown, button.hotkeyPill, false) end
    end
end

AB.SetHotkey = SetHotkey

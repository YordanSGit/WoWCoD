-- WoWCoD: shared core (hit markers from Pulen's Kit 0.7.8, standalone).
--
-- Forever runs a modern client with "secret values": in combat many API
-- returns (auras, cooldowns, health, combat amounts) come back as secrets
-- that cannot be compared, stored, concatenated or used as keys. Anything
-- from the game goes through ns.Num / ns.Str / ns.Plain before use, and
-- risky calls are wrapped in ns.Try.
--
-- Display only: never casts, targets, moves or uses items. No protected
-- functions are called.

local addonName, ns = ...
ns.name = addonName
ns.version = "1.1.0"
ns.title = "WoWCoD"
_G.WoWCoD = ns -- for /dump and debugging only

local issecretvalue = _G.issecretvalue

---------------------------------------------------------------------------
-- Secret-safe helpers
---------------------------------------------------------------------------

function ns.IsSecret(v)
    if type(issecretvalue) ~= "function" then return false end
    local ok, res = pcall(issecretvalue, v)
    if not ok then return true end
    return res and true or false
end

function ns.Plain(v)
    if v == nil or ns.IsSecret(v) then return nil end
    return v
end

function ns.Num(v)
    if type(v) ~= "number" or ns.IsSecret(v) then return nil end
    if v ~= v then return nil end
    return v
end

function ns.Str(v)
    if type(v) ~= "string" or ns.IsSecret(v) then return nil end
    return v
end

function ns.Yes(v)
    if v == nil or ns.IsSecret(v) then return false end
    return v and true or false
end

local function Resolve(fn)
    if type(fn) == "function" then return fn end
    if type(fn) ~= "string" then return nil end
    local cur = _G
    for part in fn:gmatch("[^%.]+") do
        if type(cur) ~= "table" then return nil end
        cur = cur[part]
    end
    return type(cur) == "function" and cur or nil
end

local function Pack(ok, ...)
    if not ok then return end
    return ...
end

function ns.Try(fn, ...)
    local f = Resolve(fn)
    if not f then return end
    return Pack(pcall(f, ...))
end

function ns.Has(fn) return Resolve(fn) ~= nil end

---------------------------------------------------------------------------
-- Events: handlers run in pcall; errors kept in WoWCoDDB.errors.
---------------------------------------------------------------------------

local events = CreateFrame("Frame")
local handlers = {}

local function Report(err)
    err = tostring(err)
    if ns.debug then ns.Print("|cffff5555error:|r " .. err) end
    ns.lastError = err
    local db = ns.db
    if type(db) == "table" then
        db.errors = type(db.errors) == "table" and db.errors or {}
        local list = db.errors
        local last = list[#list]
        if last and last.e == err then
            last.n = (last.n or 1) + 1
            last.t = date and date("%Y-%m-%d %H:%M:%S") or last.t
        else
            list[#list + 1] = { e = err, t = date and date("%Y-%m-%d %H:%M:%S") or nil, v = ns.version }
            while #list > 30 do table.remove(list, 1) end
        end
    end
end
ns.Report = Report

local units = {} -- [event] = list of units when every handler names one, else false

events:SetScript("OnEvent", function(_, event, ...)
    local list = handlers[event]
    if not list then return end
    local first = ...
    local hidden = first ~= nil and ns.IsSecret(first)
    local only = hidden and units[event] and #units[event] == 1 and units[event][1] or nil
    for i = 1, #list do
        local h = list[i]
        local ok, err = true, nil
        if not h.unit then
            ok, err = pcall(h.fn, event, ...)
        elseif hidden then
            if only and h.unit == only then ok, err = pcall(h.fn, event, only, select(2, ...)) end
        elseif first == h.unit then
            ok, err = pcall(h.fn, event, ...)
        end
        if not ok then Report(event .. ": " .. tostring(err)) end
    end
end)

local function Register(event)
    pcall(events.UnregisterEvent, events, event)
    local u = units[event]
    if u and #u >= 1 and #u <= 2 then
        return pcall(events.RegisterUnitEvent, events, event, u[1], u[2])
    end
    return pcall(events.RegisterEvent, events, event)
end

function ns.On(event, fn, unit)
    local fresh = not handlers[event]
    if fresh then handlers[event] = {}; units[event] = {} end
    local u = units[event]
    if u then
        if unit then
            local seen = false
            for _, x in ipairs(u) do if x == unit then seen = true end end
            if not seen then u[#u + 1] = unit end
        else
            units[event] = false
        end
    end
    if not Register(event) then
        if fresh then handlers[event] = nil; units[event] = nil end
        Report("cannot register " .. event)
        return false
    end
    table.insert(handlers[event], { fn = fn, unit = unit })
    return true
end

function ns.After(seconds, fn)
    C_Timer.After(seconds, function()
        local ok, err = pcall(fn)
        if not ok then Report("timer: " .. tostring(err)) end
    end)
end

---------------------------------------------------------------------------
-- Combat state
---------------------------------------------------------------------------

ns.inCombat = false
local afterCombat = {}

function ns.OnCombatEnd(fn)
    if not ns.inCombat and not InCombatLockdown() then
        local ok, err = pcall(fn)
        if not ok then Report(err) end
        return
    end
    afterCombat[#afterCombat + 1] = fn
end

ns.On("PLAYER_REGEN_DISABLED", function() ns.inCombat = true end)
ns.On("PLAYER_REGEN_ENABLED", function()
    ns.inCombat = false
    local list = afterCombat
    afterCombat = {}
    for _, fn in ipairs(list) do
        local ok, err = pcall(fn)
        if not ok then Report(err) end
    end
end)

---------------------------------------------------------------------------
-- Saved data: "global" -> WoWCoDDB, "char" -> WoWCoDCharDB.
-- Settings live in ns.db.opt[key] (see ns.Option).
---------------------------------------------------------------------------

local defaults = { global = {}, char = {} }

local function Fill(dst, src)
    for k, v in pairs(src) do
        if type(v) == "table" then
            if type(dst[k]) ~= "table" then dst[k] = {} end
            Fill(dst[k], v)
        elseif dst[k] == nil then
            dst[k] = v
        end
    end
end

function ns.Defaults(scope, tbl)
    Fill(defaults[scope], tbl)
    if scope == "global" and ns.db then Fill(ns.db, tbl) end
    if scope == "char" and ns.cdb then Fill(ns.cdb, tbl) end
end

ns.options = {}
ns.optionGroups = {}
function ns.Option(o)
    assert(o.key and o.label and o.group, "option needs key, label, group")
    o.kind = o.kind or "toggle"
    ns.options[#ns.options + 1] = o
    if not ns.optionGroups[o.group] then
        ns.optionGroups[o.group] = true
        ns.optionGroups[#ns.optionGroups + 1] = o.group
    end
    if o.kind ~= "button" then
        defaults.global.opt = defaults.global.opt or {}
        if defaults.global.opt[o.key] == nil then defaults.global.opt[o.key] = o.default end
        if ns.db and ns.db.opt[o.key] == nil then ns.db.opt[o.key] = o.default end
    end
end

function ns.Get(key)
    if not ns.db then
        for _, o in ipairs(ns.options) do if o.key == key then return o.default end end
        return nil
    end
    return ns.db.opt[key]
end

function ns.Set(key, value)
    ns.db.opt[key] = value
    for _, o in ipairs(ns.options) do
        if o.key == key and o.onChange then
            local ok, err = pcall(o.onChange, value)
            if not ok then Report(err) end
        end
    end
end

---------------------------------------------------------------------------
-- First load: copy the hit marker settings, frame positions and best
-- score from Pulen's Kit (0.7.x), read from its data in memory. Its saved
-- file is never written by us. Runs once per account / per character.
---------------------------------------------------------------------------

local function ImportFromKit()
    local kit = type(_G.PulensKitDB) == "table" and _G.PulensKitDB or nil
    local kitChar = type(_G.PulensKitCharDB) == "table" and _G.PulensKitCharDB or nil
    local took = false
    if not ns.db.importedFromKit and kit then
        ns.db.importedFromKit = true
        if type(kit.opt) == "table" then
            for k, v in pairs(kit.opt) do
                if type(k) == "string" and k:match("^hm") and type(v) ~= "table" then
                    ns.db.opt[k] = v
                    took = true
                end
            end
        end
        if type(kit.frames) == "table" then
            for _, key in ipairs({ "hitMarker", "streakBanner" }) do
                local p = kit.frames[key]
                if type(p) == "table" then
                    local copy = {}
                    for k, v in pairs(p) do if type(v) ~= "table" then copy[k] = v end end
                    ns.db.frames[key] = copy
                    took = true
                end
            end
        end
        if kit.hmTraceOff then ns.db.hmTraceOff = true end
        if kit.hmMode then ns.db.hmMode = kit.hmMode end
    end
    if not ns.cdb.importedFromKit and kitChar then
        ns.cdb.importedFromKit = true
        local best = ns.Num(kitChar.hmBest)
        if best and best > (ns.cdb.hmBest or 0) then ns.cdb.hmBest = best; took = true end
    end
    if took then ns.importedNote = true end
end

---------------------------------------------------------------------------
-- Modules: :OnLoad() at ADDON_LOADED (saved data ready), :OnLogin() at
-- PLAYER_LOGIN.
---------------------------------------------------------------------------

ns.modules = {}
function ns.Module(name)
    local m = ns.modules[name]
    if not m then
        m = { name = name }
        ns.modules[name] = m
        ns.modules[#ns.modules + 1] = m
    end
    return m
end

local function RunAll(method)
    for _, m in ipairs(ns.modules) do
        if type(m[method]) == "function" then
            local ok, err = pcall(m[method], m)
            if not ok then Report(m.name .. ":" .. method .. ": " .. tostring(err)) end
        end
    end
end

ns.On("ADDON_LOADED", function(_, name)
    if name ~= addonName then return end
    WoWCoDDB = type(WoWCoDDB) == "table" and WoWCoDDB or {}
    WoWCoDCharDB = type(WoWCoDCharDB) == "table" and WoWCoDCharDB or {}
    ns.db, ns.cdb = WoWCoDDB, WoWCoDCharDB
    ns.db.opt = type(ns.db.opt) == "table" and ns.db.opt or {}
    ns.db.frames = type(ns.db.frames) == "table" and ns.db.frames or {}
    local ok, err = pcall(ImportFromKit)
    if not ok then Report("import: " .. tostring(err)) end
    Fill(ns.db, defaults.global)
    Fill(ns.cdb, defaults.char)
    ns.debug = ns.db.debug
    RunAll("OnLoad")
end)

ns.On("PLAYER_LOGIN", function()
    ns.inCombat = InCombatLockdown() and true or false
    RunAll("OnLogin")
    if ns.importedNote then
        ns.After(6, function() ns.Print("copied your hit marker settings from Pulen's Kit. /hits for settings, /hits help for commands.") end)
    elseif not ns.db.hintShown then
        ns.After(6, function() ns.Print("/hits for settings, /hits help for commands.") end)
    end
    ns.db.hintShown = true
    -- Pulen's Kit has its own copy of these hit markers: say so if both are on.
    local kit = type(_G.PulensKitDB) == "table" and type(_G.PulensKitDB.opt) == "table" and _G.PulensKitDB.opt
    if kit and kit.hmEnabled ~= false and ns.Get("hmEnabled") ~= false then
        ns.After(8, function()
            ns.Print("Pulen's Kit's own hit markers are on too, so you'd see and hear every marker twice. "
                .. "Untick one: /pk > Hit markers > \"Hit markers and score\", or /hits > \"Hit markers and score\".")
        end)
    end
end)

---------------------------------------------------------------------------
-- Output
---------------------------------------------------------------------------

local PREFIX = "|cffff4040WoWCoD:|r "
function ns.Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. tostring(msg))
end

---------------------------------------------------------------------------
-- Movable frames: ns.MakeMovable(frame, key) restores and saves position
-- and scale in ns.db.frames[key]. /hits unlock shows a blue box to drag.
---------------------------------------------------------------------------

ns.movables = {}
ns.moverLabels = {}

function ns.RestorePosition(frame, key, point, x, y)
    local p = ns.db.frames[key]
    frame:ClearAllPoints()
    if p and p.point then
        frame:SetPoint(p.point, UIParent, p.rel or p.point, p.x or 0, p.y or 0)
    else
        frame:SetPoint(point or "CENTER", UIParent, point or "CENTER", x or 0, y or 0)
    end
    frame:SetScale((p and p.scale) or 1)
end

local function SavePosition(frame, key)
    local pt, _, rel, fx, fy = frame:GetPoint(1)
    local saved = ns.db.frames[key] or {}
    saved.point, saved.rel, saved.x, saved.y = pt, rel, fx, fy
    ns.db.frames[key] = saved
end

local function MakeMover(frame, key)
    local m = CreateFrame("Frame", nil, frame, BackdropTemplateMixin and "BackdropTemplate" or nil)
    m:SetPoint("TOPLEFT", -6, 6)
    m:SetPoint("BOTTOMRIGHT", 6, -6)
    m:SetFrameStrata("DIALOG")
    if m.SetBackdrop then
        m:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
        m:SetBackdropColor(0.1, 0.45, 0.9, 0.25)
        m:SetBackdropBorderColor(0.35, 0.7, 1, 1)
    end
    local label = m:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("BOTTOM", m, "TOP", 0, 2)
    label:SetText(ns.moverLabels[key] or key)
    local hint = m:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    hint:SetPoint("TOP", m, "BOTTOM", 0, -2)
    hint:SetText("Drag to move. Right-click to lock.")
    hint:SetAlpha(0.8)
    m:EnableMouse(true)
    m:RegisterForDrag("LeftButton")
    m:SetScript("OnDragStart", function() if not InCombatLockdown() then frame:StartMoving() end end)
    m:SetScript("OnDragStop", function() frame:StopMovingOrSizing(); SavePosition(frame, key) end)
    m:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" and ns.commands.lock then ns.commands.lock.fn("") end
    end)
    m:Hide()
    frame.mover = m
end

function ns.MakeMovable(frame, key, point, x, y)
    ns.movables[key] = frame
    frame:SetMovable(true)
    frame:SetClampedToScreen(true)
    MakeMover(frame, key)
    ns.RestorePosition(frame, key, point, x, y)
    if ns.testMode then frame.mover:Show() end
end

function ns.SetTestMode(on)
    ns.testMode = on and true or false
    for _, f in pairs(ns.movables) do
        if f.mover then f.mover:SetShown(ns.testMode) end
        if type(f.ShowTest) == "function" then
            local ok, err = pcall(f.ShowTest, f, ns.testMode)
            if not ok then Report(err) end
        end
    end
end

---------------------------------------------------------------------------
-- Spell names (secret-safe)
---------------------------------------------------------------------------

function ns.SpellName(id)
    local n = ns.Try("C_Spell.GetSpellName", id)
    if not ns.Str(n) then
        local info = ns.Try("C_Spell.GetSpellInfo", id)
        n = type(info) == "table" and info.name or ns.Try(GetSpellInfo, id)
    end
    return ns.Str(n)
end

---------------------------------------------------------------------------
-- Slash command: /hits (settings), /hits help, /hits <word>
---------------------------------------------------------------------------

ns.commands = {}
function ns.Command(word, help, fn)
    ns.commands[word] = { help = help, fn = fn }
end

ns.Command("unlock", "Show the marker and the killstreak banner so you can drag them", function()
    ns.SetTestMode(true)
    ns.Print("Unlocked: drag the blue boxes. Right-click one, or type /hits lock, when done.")
end)

ns.Command("lock", "Lock the frames again", function()
    ns.SetTestMode(false)
    ns.Print("Locked.")
end)

ns.Command("resetpos", "Put the marker and banner back at their default spots (after /reload)", function()
    ns.db.frames = {}
    ns.Print("Positions reset. /reload to put them back at their default spots.")
end)

ns.Command("debug", "Toggle error messages in chat", function()
    ns.db.debug = not ns.db.debug
    ns.debug = ns.db.debug
    ns.Print("Debug " .. (ns.debug and "on" or "off") .. (ns.lastError and (". Last error: " .. ns.lastError) or ""))
end)

SLASH_WOWCOD1 = "/hits"
SLASH_WOWCOD2 = "/phm"
SlashCmdList.WOWCOD = function(msg)
    msg = (msg or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
    local word, rest = msg:match("^(%S+)%s*(.*)$")
    if word and ns.commands[word] then
        ns.commands[word].fn(rest)
    elseif word == "help" then
        ns.Print("commands:")
        ns.Print("  /hits - settings")
        for w, c in pairs(ns.commands) do ns.Print("  /hits " .. w .. " - " .. c.help) end
    else
        if ns.OpenOptions then ns.OpenOptions() end
    end
end

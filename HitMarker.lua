-- WoWCoD 1.0.0 (standalone copy of Pulen's Kit 0.7.8's hit markers):
-- hit markers and score (Pulen's Kit 0.7.0; 0.7.1 kills, DoT hits, sounds;
-- 0.7.3 popups fixed for Forever, kill confirmed tiers; 0.7.4 own animation
-- and Call of Duty style text).
--
-- A shooter-style hit marker in the middle of the screen when your damage
-- lands (four short white bars in an X, a crisp tick sound), a red X for a
-- kill, and arcade-style score popups: +10 a hit, +100 a kill, combo and
-- multi-kill bonuses, a killstreak reward ladder with a banner, a running
-- session score in combat and your best session saved per character. All
-- art and sounds are our own: the X is drawn with the client's Line regions
-- (no image file), the sounds are made by tools/make_hit_sounds.py
-- (Media/*.ogg; the game only finds new files after a full restart).
--
-- Forever gives addons no combat log, so "you hit it" is pieced together:
--  * Direct hits: a damaging cast of yours (UNIT_SPELLCAST_SUCCEEDED, the
--    spell table below) opens a short window; the next UNIT_COMBAT on
--    "target" in it is your hit (1.5 s; 2.2 s for spells that fly, as Shadow
--    Bolt from 36 yd takes ~1.8 s). When its action is readable, heals and
--    energize are skipped and misses / resists / immunes show a small grey
--    X; when its school is readable it has to match the spell's.
--  * DoTs you apply (Corruption, Agony, Siphon Life): a marker 0.4 s after
--    the cast unless a miss or resist comes in first.
--  * Channels (Drain Life, Drain Soul, Wrack...): while you channel, target
--    damage counts as one hit per tick interval.
--  * Wand: each Shoot cast as above; if the client sends no per-shot event,
--    target damage while auto-shoot is on counts, at most once per wand speed.
--  * Anything else on the target while you fight is probably a DoT tick
--    (yours or the demon's; physical hits are ignored): a marker, a lighter
--    sound, +5 and a step of the combo ("Markers on DoT ticks", on).
--  * Forever can hide the spell (and unit) of your casts in a fight: a cast
--    with a hidden spell at an enemy waits for the next hit like any other.
--  * If UNIT_COMBAT never fires for the target (nothing 3 s after a cast),
--    markers follow your casts instead (spells that fly: after 0.6 s;
--    channels: on their tick times). The mode is kept for the session:
--    /hits status.
-- Kills, from whichever of these signals come (merged into one kill when
-- they arrive within 2 s; a GUID counts once):
--  * PARTY_KILL (killer, victim): the killer is you (your demon's kills
--    count as yours), or hidden while you're not in a group;
--  * UNIT_DIED of a mob you fought (by GUID) in the last 20 s;
--  * the XP line: readable, the game's "X dies, you gain N experience."
--    patterns (COMBATLOG_XPGAIN_*); hidden (Forever hides it in a fight),
--    any XP line while you fight that isn't a quest turn-in's;
--  * your target dying within 20 s of you hurting it.
-- Kill confirmed: +100, elite +500, boss +1,000 (skull level, world boss, a
-- boss frame, or an ENCOUNTER_END / BOSS_KILL win right after a kill).
-- What it saw and decided goes in a short trace (WoWCoDDB.hmTrace).
-- Killstreak rewards: kills without dying unlock a ladder of rewards (plain
-- military names, Yordan's pick) shown as a banner. Labels only: nothing in
-- the game changes.
--
-- Values from the game go through ns.Num / ns.Str / ns.Yes; nothing secret
-- is compared, stored or joined. Display only: never casts, targets or moves.

local _, ns = ...
local M = ns.Module("HitMarker")

---------------------------------------------------------------------------
-- Tuning
---------------------------------------------------------------------------

local MEDIA = "Interface\\AddOns\\WoWCoD\\Media\\"
local FONT = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
local DOT = "\194\183"     -- middle dot

local HIT_WINDOW = 1.5     -- s after a cast: the next target hit is yours
local FLY_WINDOW = 2.2     -- the same for spells that fly
local DOT_WAIT = 0.4       -- a DoT you apply shows after this unless a miss comes in
local FLY_DELAY = 0.6      -- cast mode: marker this long after a spell that flies
local MODE_WAIT = 3        -- s after a cast with no UNIT_COMBAT at all: cast mode
local MARK_GAP = 0.15      -- s between markers
local TICK_GAP = 0.4       -- s between DoT tick markers
local SOUND_GAP = 0.12     -- s between hit sounds
local COMBO_GAP = 2.5      -- hits this close build a combo
local MULTI_GAP = 4        -- kills this close make a multi-kill
local ENGAGED_FOR = 20     -- your target dying this soon after you hurt it is your kill
local SAME_KILL = 2        -- s: signals of one kill (kill event, XP, death) arrive this close
local QUEST_XP = 3         -- s after a quest turn-in: its XP is no kill
local SCORE_FADE = 5       -- s after combat the score fades

local PTS_HIT, PTS_TICK, PTS_KILL = 10, 5, 100
-- Kill confirmed, by what died: normal +100, elite (and rare elite) +500,
-- boss (skull level, world boss, a boss frame or the end of an encounter) +1,000.
local TIERS = {
    { pts = 100, text = "KILL CONFIRMED", color = "ffffff" },
    { pts = 500, text = "ELITE KILL CONFIRMED", color = "ff9b30" },
    { pts = 1000, text = "BOSS KILL CONFIRMED", color = "ff3b3b" },
}
local BOSS_WAIT = 5 -- s: an encounter's end this soon after a kill makes it a boss kill
local COMBOS = { [5] = 50, [10] = 150, [20] = 400 }   -- then every 10 more hits: +400
local MULTI = { [2] = { "DOUBLE KILL", 50 }, [3] = { "TRIPLE KILL", 100 } }
local MULTI_MORE = { "MULTI KILL", 200 }               -- 4 or more

-- Killstreak reward ladder: kills in a row without dying (PLAYER_DEAD or a
-- new session resets it).
-- key: the reward's own sound, Media\custom\streaks\<key>.ogg (Yordan's
-- files, only on his PC); missing: streak.ogg.
local LADDER = {
    { n = 3, name = "UAV", pts = 100, key = "uav" },
    { n = 4, name = "Care Package", pts = 150, key = "care_package" },
    { n = 5, name = "Predator Missile", pts = 250, key = "predator_missile" },
    { n = 7, name = "Attack Helicopter", pts = 400, key = "attack_helicopter" },
    { n = 9, name = "Strafe Run", pts = 600, key = "strafe_run" },
    { n = 12, name = "AC-130", pts = 850, key = "ac130" },
    { n = 15, name = "Juggernaut", pts = 1100, key = "juggernaut" },
    { n = 17, name = "Osprey Gunner", pts = 1500, key = "osprey_gunner" },
    { n = 25, name = "Tactical Nuke", pts = 2500, key = "nuke", alts = 2 },
}
local rewardAt = {}
for _, r in ipairs(LADDER) do rewardAt[r.n] = r end

-- Damaging spells, classic IDs best rank first (unknown Forever IDs are
-- matched by name, below). kind: "direct" lands at once, "fly" is a missile,
-- "dot" does no damage at once, "wand". school: 4 fire, 32 shadow.
local SPELLS = {
    { kind = "fly", school = 32, ids = { 25307, 11661, 11660, 11659, 7641, 1106, 1088, 705, 695, 686 } }, -- Shadow Bolt
    { kind = "fly", school = 4, ids = { 17924, 6353 } },                                 -- Soul Fire
    { kind = "fly", school = 32, ids = { 17926, 17925, 6789 } },                         -- Death Coil
    { kind = "direct", school = 4, ids = { 25309, 11668, 11667, 11665, 2941, 1094, 707, 348 } }, -- Immolate
    { kind = "direct", school = 4, ids = { 17923, 17922, 17921, 17920, 17919, 5676 } },  -- Searing Pain
    { kind = "direct", school = 32, ids = { 18871, 18870, 18869, 18868, 18867, 17877 } }, -- Shadowburn
    { kind = "direct", school = 4, ids = { 18932, 18931, 18930, 17962 } },               -- Conflagrate
    { kind = "dot", school = 32, ids = { 25311, 11672, 11671, 7648, 6223, 6222, 172 } }, -- Corruption
    { kind = "dot", school = 32, ids = { 11713, 11712, 11711, 6217, 1014, 980, 603 } },  -- Agony, Doom
    { kind = "dot", school = 32, ids = { 18881, 18880, 18879, 18265 } },                 -- Siphon Life
    { kind = "wand", ids = { 5019 } },                                                    -- Shoot
}
-- Channels: ticks over seconds (WarlockBar's CHANNELS plus the AoE ones).
local CHANNELS = {
    { ticks = 5, seconds = 5, school = 32, ids = { 11700, 11699, 7651, 709, 699, 689 } }, -- Drain Life
    { ticks = 5, seconds = 15, school = 32, ids = { 11675, 8289, 8288, 1120 } },         -- Drain Soul
    { ticks = 6, seconds = 6, school = 32, ids = { 1316697 } },                          -- Wrack (Forever)
    { ticks = 4, seconds = 8, school = 4, ids = { 11678, 11677, 6219, 5740 } },          -- Rain of Fire
    { ticks = 15, seconds = 15, school = 4, ids = { 11684, 11683, 1949 } },              -- Hellfire
}

-- UNIT_COMBAT actions (when readable): no damage, or a miss (grey X).
local IGNORE = { HEAL = true, ENERGIZE = true, INTERRUPT = true }
local MISSES = { MISS = true, DODGE = true, PARRY = true, BLOCK = true, RESIST = true, IMMUNE = true,
    EVADE = true, DEFLECT = true, REFLECT = true, ABSORB = true }
local FULLY = { RESIST = true, BLOCK = true, ABSORB = true } -- "WOUND" with amount 0 and this flag

-- The game's kill-XP strings (enUS: "%s dies, you gain %d experience." and
-- the group / raid / rested variants). Quest XP uses other strings.
local XP_NAMED = { "COMBATLOG_XPGAIN_FIRSTPERSON", "COMBATLOG_XPGAIN_FIRSTPERSON_GROUP",
    "COMBATLOG_XPGAIN_FIRSTPERSON_RAID" }
for _, n in ipairs({ 1, 2, 4, 5 }) do
    for _, suffix in ipairs({ "", "_GROUP", "_RAID" }) do
        XP_NAMED[#XP_NAMED + 1] = "COMBATLOG_XPGAIN_EXHAUSTION" .. n .. suffix
    end
end
local XP_UNNAMED = { "COMBATLOG_XPGAIN_FIRSTPERSON_UNNAMED", "COMBATLOG_XPGAIN_FIRSTPERSON_UNNAMED_GROUP",
    "COMBATLOG_XPGAIN_FIRSTPERSON_UNNAMED_RAID" }
local XP_FALLBACK = "%s dies, you gain %d experience."

---------------------------------------------------------------------------
-- Options
---------------------------------------------------------------------------

local Apply, ApplyLook, Demo -- (below)
local function Refresh() if Apply then Apply() end end
local G = "Hit markers"

ns.Option{ key = "hmEnabled", label = "Hit markers and score", group = G, default = true, onChange = Refresh,
    tip = "A marker in the middle of the screen when your damage lands, a red one for kills, and score popups." }
ns.Option{ key = "hmSoundHit", label = "Sound on hits", group = G, default = true }
ns.Option{ key = "hmSoundKill", label = "Sound on kills and streaks", group = G, default = true }
ns.Option{ key = "hmDotHits", label = "Markers on DoT ticks", group = G, default = true,
    tip = "Your DoTs' damage on your target counts too: a marker, a lighter sound and +5, and it builds your combo. "
        .. "(Damage no cast of yours explains, when you're fighting on your own: yours or your demon's.)" }
local STYLE_NAMES = { "Crisp", "Heavy", "Classic (0.7.0)", "My own files" }
ns.Option{ key = "hmSoundStyle", label = "Hit sound", group = G, kind = "slider", default = 1,
    min = 1, max = 4, step = 1, names = STYLE_NAMES,
    tip = "Crisp: a sharp shooter-style tick. Heavy: punchier, with a low thump. Classic: the 0.7.0 sounds. "
        .. "My own files: hit.ogg, kill.ogg, tick.ogg and streak.ogg that you put in "
        .. "Interface\\AddOns\\WoWCoD\\Media\\custom\\ (the game finds new files after a restart; "
        .. "any missing one falls back to Crisp).",
    onChange = function() if M.Preview then M.Preview() end end }
ns.Option{ key = "hmPopups", label = "Score popups (+10, KILL, combos)", group = G, default = true, onChange = Refresh }
ns.Option{ key = "hmScore", label = "Session score in combat", group = G, default = true, onChange = Refresh,
    tip = "Your score since login under the marker, with your killstreak. Fades 5 s after combat. Best session: /hits status." }
ns.Option{ key = "hmStreaks", label = "Killstreak rewards", group = G, default = true, onChange = Refresh,
    tip = "Kills in a row without dying unlock a reward banner and bonus points: 3 UAV, 4 Care Package, "
        .. "5 Predator Missile, 7 Attack Helicopter, 9 Strafe Run, 12 AC-130, 15 Juggernaut, 17 Osprey Gunner, 25 Tactical Nuke. "
        .. "Names only: nothing in the game changes." }
ns.Option{ key = "hmVolHit", label = "Hit marker volume", group = G, kind = "slider", default = 100,
    min = 0, max = 100, step = 10, fmt = "%d%%",
    tip = "Hit and DoT tick sounds. On top of the game's Sound Effects volume (or Master, below).",
    onChange = function() if M.PreviewHit then M.PreviewHit() end end }
ns.Option{ key = "hmVolKill", label = "Kill and killstreak volume", group = G, kind = "slider", default = 100,
    min = 0, max = 100, step = 10, fmt = "%d%%",
    tip = "Kill sounds, multi-kill and killstreak sounds and voice lines.",
    onChange = function() if M.PreviewKill then M.PreviewKill() end end }
ns.Option{ key = "hmStreakVoices", label = "Killstreak voice lines", group = G, default = true,
    tip = "Each killstreak reward plays its own sound when there's a file for it in "
        .. "Interface\\AddOns\\WoWCoD\\Media\\custom\\streaks\\ (uav.ogg, care_package.ogg, "
        .. "predator_missile.ogg, attack_helicopter.ogg, strafe_run.ogg, ac130.ogg, juggernaut.ogg, "
        .. "osprey_gunner.ogg, nuke.ogg; nuke2.ogg too and one of the two plays at random). Without one: the usual streak sound." }
ns.Option{ key = "hmStreakReset", label = "Reset the killstreak after", group = G, kind = "slider", default = 30,
    min = 0, max = 120, step = 5, fmt = "%d min", names = { [0] = "Never (only when you die)" },
    tip = "The killstreak starts over this many minutes after its first kill, so the rewards come back "
        .. "round every session. Dying still resets it at once. Your score is kept.",
    onChange = function() if M.RearmStreak then M.RearmStreak() end end }
ns.Option{ key = "hmTestStreak", label = "Test a killstreak", group = G, kind = "slider", default = 1,
    min = 1, max = 9, step = 1,
    names = { "UAV (3)", "Care Package (4)", "Predator Missile (5)", "Attack Helicopter (7)", "Strafe Run (9)",
        "AC-130 (12)", "Juggernaut (15)", "Osprey Gunner (17)", "Tactical Nuke (25)" },
    tip = "Move it to see and hear that killstreak: its banner and its sound (your voice line if you have one). "
        .. "Doesn't change your score. /hits streaks plays them all.",
    onChange = function(v) if M.TestStreak then M.TestStreak(v) end end }
ns.Option{ key = "hmTestAll", label = "Test all killstreaks", group = G, kind = "button",
    tip = "Every killstreak's banner and sound, one after another (about 30 s).",
    run = function() if M.TestAllStreaks then M.TestAllStreaks() end end }
ns.Option{ key = "hmMaster", label = "Play sounds on the Master channel", group = G, default = false,
    tip = "Off: the Sound Effects channel, so the game's Effects volume slider sets how loud they are." }
ns.Option{ key = "hmSize", label = "Marker size", group = G, kind = "slider", default = 100,
    min = 50, max = 200, step = 5, fmt = "%d%%", onChange = function() if ApplyLook then ApplyLook() end end }
ns.Option{ key = "hmAlpha", label = "Marker opacity", group = G, kind = "slider", default = 90,
    min = 20, max = 100, step = 5, fmt = "%d%%", onChange = function() if ApplyLook then ApplyLook() end end }
ns.Option{ key = "hmTest", label = "Test: hit, kill, streak", group = G, kind = "button",
    tip = "Plays a few hits, a combo, two kills and a killstreak banner. Doesn't change your score.",
    run = function() if Demo then Demo() end end }

ns.Defaults("char", { hmBest = 0 })
ns.moverLabels.hitMarker = "Hit marker and score"
ns.moverLabels.streakBanner = "Killstreak banner"

---------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------

local S = { score = 0, hits = 0, ticks = 0, misses = 0, kills = 0, viaEvent = 0, viaCast = 0,
    viaXP = 0, viaDeath = 0, merged = 0, combo = 0, comboAt = -99, bestCombo = 0,
    multi = 0, killAt = -99, streak = 0, bestStreak = 0, rewards = 0, newBest = false }
M.S = S -- for /dump and tests

local mode = "unknown"     -- "event" (UNIT_COMBAT seen), "cast" (none came) or "unknown"
local pending = {}         -- casts waiting for their hit: { kind, school, key, untilT, done }
local combatSeen = 0       -- UNIT_COMBAT events on the target this session
local chan                 -- { def, endT, interval, last, token, key }
local chanToken = 0
local wand = { on = false, shotAt = -99, last = -99 }
local lastMark, lastTick, lastSound = -99, -99, -99
local engaged, killed = {}, {} -- [target key] = GetTime()
local rankOf = {}          -- [target key] = 1 normal, 2 elite, 3 boss (seen while you fought it)
local lastEngage = -99
local targetSerial = 0
local recent = {}          -- kills of the last SAME_KILL s: { t, srcs = { [src] = true }, guid, name }
local deadGUID = {}        -- [GUID] = GetTime() of a kill already counted
local questAt = -99        -- last quest turn-in (its XP is no kill)
local odd = {}             -- unknown readable UNIT_COMBAT actions, for /hits status
local bestAtStart
local named, unnamed       -- kill-XP patterns

local anchor, layer, hitMark, killMark, scoreF, banner, watch
local pool, active = {}, {}
local testing = false

local function On() return ns.Get("hmEnabled") ~= false end

-- A short log of what the hit and kill detection saw and decided (the last
-- 400 lines, in WoWCoDDB.hmTrace, written when you log out or /reload),
-- so the next fix can be made from what really happened in Forever.
-- /hits trace on|off (on by default while this part is new).
local TRACE_MAX = 400
local traceStart = GetTime and GetTime() or 0
local function Trace(fmt, ...)
    local db = ns.db
    if type(db) ~= "table" or db.hmTraceOff then return end
    local ok, line = pcall(string.format, fmt, ...)
    if not ok then return end
    db.hmTrace = type(db.hmTrace) == "table" and db.hmTrace or {}
    local list = db.hmTrace
    list[#list + 1] = string.format("%.1f %s", (GetTime() - traceStart), line)
    while #list > TRACE_MAX do table.remove(list, 1) end
end
M.Trace = Trace

-- "x" for a hidden value, else the value (for the trace).
local function V(v)
    if v == nil then return "nil" end
    if ns.IsSecret(v) then return "x" end
    return tostring(v)
end

local function InCombat()
    return ns.inCombat or ns.Yes(ns.Try(UnitAffectingCombat, "player"))
end

local function Fmt(n)
    n = math.floor((tonumber(n) or 0) + 0.5)
    if type(BreakUpLargeNumbers) == "function" then
        local ok, s = pcall(BreakUpLargeNumbers, n)
        if ok and type(s) == "string" then return s end
    end
    local s = tostring(n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (s:gsub("^,", ""):gsub("^%-,", "-"))
end

local function Gold(n) return "|cffffd100+" .. Fmt(n) .. "|r" end
local function White(s) return "|cffffffff" .. s .. "|r" end
local function TierText(t) return "|cff" .. t.color .. t.text .. "|r  |cffffd23f+" .. Fmt(t.pts) .. "|r" end
local KILL_TEXT = TierText(TIERS[1])

local function NextReward(streak)
    for _, r in ipairs(LADDER) do
        if r.n > streak then return r, r.n - streak end
    end
end

-- "Streak 4 · next: Predator Missile (1)"
local function StreakLine(streak)
    streak = streak or S.streak
    if ns.Get("hmStreaks") == false then return "Streak " .. streak end
    local r, need = NextReward(streak)
    if not r then return "Streak " .. streak .. " " .. DOT .. " all rewards earned" end
    return string.format("Streak %d %s next: %s (%d)", streak, DOT, r.name, need)
end
M.StreakLine = StreakLine

---------------------------------------------------------------------------
-- Spells
---------------------------------------------------------------------------

local spellOf, chanOf, byName = {}, {}, {}
for _, s in ipairs(SPELLS) do for _, id in ipairs(s.ids) do spellOf[id] = s end end
for _, c in ipairs(CHANNELS) do for _, id in ipairs(c.ids) do chanOf[id] = c end end

-- Forever renamed or renumbered some spells: an unknown ID with the name of
-- a known one counts as that one (names come from the game: any language).
local function LearnNames()
    for _, list in ipairs({ SPELLS, CHANNELS }) do
        for _, def in ipairs(list) do
            for _, id in ipairs(def.ids) do
                local n = ns.SpellName(id)
                if n and not byName[n] then byName[n] = def end
            end
        end
    end
end

-- spell def, channel def (one of them) or nothing.
local function Lookup(id)
    if spellOf[id] then return spellOf[id], nil end
    if chanOf[id] then return nil, chanOf[id] end
    local n = ns.SpellName(id)
    local def = n and byName[n]
    if not def then return end
    if def.ticks then chanOf[id] = def return nil, def end
    spellOf[id] = def
    return def, nil
end

local function SchoolOk(want, got)
    if want == nil or got == nil then return true end
    if bit and bit.band then return bit.band(want, got) ~= 0 end
    return want == got
end

---------------------------------------------------------------------------
-- Kill-XP patterns
---------------------------------------------------------------------------

local MAGIC = "[%^%$%(%)%%%.%[%]%*%+%-%?]"

-- A game format string as an anchored Lua pattern: "%s dies, you gain %d
-- experience." -> "^(.-) dies, you gain ([%d%.,]+) experience%.$". open:
-- no end anchor (extra bonus text after it still matches). Returns the
-- pattern and which capture holds the first %s (the mob's name).
local function Pattern(fmt, open)
    local parts, i, caps, nameAt = { "^" }, 1, 0, nil
    while i <= #fmt do
        local flags, conv = fmt:match("^%%([%d%$%.%-%+ #]*)([%a%%])", i)
        if conv then
            if conv == "%" then
                parts[#parts + 1] = "%%"
            elseif conv == "s" then
                caps = caps + 1
                nameAt = nameAt or caps
                parts[#parts + 1] = "(.-)"
            else
                caps = caps + 1
                parts[#parts + 1] = "([%d%.,]+)"
            end
            i = i + 2 + #flags
        else
            local c = fmt:sub(i, i)
            if c:find(MAGIC) then c = "%" .. c end
            parts[#parts + 1] = c
            i = i + 1
        end
    end
    if not open then parts[#parts + 1] = "$" end
    return table.concat(parts), nameAt
end
M.Pattern = Pattern

local function BuildPatterns()
    named, unnamed = {}, {}
    local seen = {}
    local function Add(list, fmt, open)
        if type(fmt) ~= "string" or fmt == "" or ns.IsSecret(fmt) then return end
        local pat, nameAt = Pattern(fmt, open)
        if seen[pat] then return end
        seen[pat] = true
        list[#list + 1] = { pat = pat, nameAt = nameAt }
    end
    for _, g in ipairs(XP_NAMED) do Add(named, _G[g]) end
    local main = ns.Str(_G.COMBATLOG_XPGAIN_FIRSTPERSON) or XP_FALLBACK
    Add(named, main, true) -- any other bonus text after the kill line
    if main ~= XP_FALLBACK then Add(named, XP_FALLBACK, true) end
    for _, g in ipairs(XP_UNNAMED) do Add(unnamed, _G[g]) end
end

-- true, mob name or nil, unnamed form
local function MatchKill(text)
    if not named then BuildPatterns() end
    for _, p in ipairs(named) do
        local caps = { text:match(p.pat) }
        if caps[1] ~= nil then
            local name = p.nameAt and caps[p.nameAt] or nil
            return true, (name ~= "" and name or nil), false
        end
    end
    for _, p in ipairs(unnamed) do
        if text:match(p.pat) then return true, nil, true end
    end
    return false
end
M.MatchKill = MatchKill

---------------------------------------------------------------------------
-- Animation: our own, frame by frame. (0.7.0-0.7.3 used the client's
-- animation groups; in Forever the popups and banner then never showed,
-- although nothing failed. A plain OnUpdate works on every client.)
---------------------------------------------------------------------------

local tweens = {}  -- [frame] = { t0, life, fn, done }
local driver       -- the frame whose OnUpdate drives them (made in Create)
local driving = false

local function Ease(x)
    if x <= 0 then return 0 elseif x >= 1 then return 1 end
    return 1 - (1 - x) * (1 - x)
end

local function Drive()
    local now = GetTime()
    local finished
    for obj, tw in pairs(tweens) do
        local ok, err = pcall(tw.fn, obj, now - tw.t0)
        if not ok then
            tweens[obj] = nil
            if ns.Report then ns.Report("HitMarker anim: " .. tostring(err)) end
        elseif now - tw.t0 >= tw.life then
            tweens[obj] = nil
            if tw.done then
                finished = finished or {}
                finished[#finished + 1] = { tw.done, obj }
            end
        end
    end
    if finished then
        for _, d in ipairs(finished) do
            local ok, err = pcall(d[1], d[2])
            if not ok and ns.Report then ns.Report("HitMarker anim end: " .. tostring(err)) end
        end
    end
    if next(tweens) == nil and driver then
        driving = false
        driver:SetScript("OnUpdate", nil)
    end
end

-- fn(frame, seconds since start) sets alpha / scale / position each frame
-- for `life` seconds; done(frame) runs once at the end.
local function Tween(obj, life, fn, done)
    tweens[obj] = { t0 = GetTime(), life = life, fn = fn, done = done }
    fn(obj, 0)
    if driver and not driving then
        driving = true
        driver:SetScript("OnUpdate", Drive)
    end
end
M.Drive = Drive -- for tests

local function StopTween(obj) if obj then tweens[obj] = nil end end

---------------------------------------------------------------------------
-- Drawing: the X
---------------------------------------------------------------------------

local DIRS = { { 1, 1 }, { 1, -1 }, { -1, -1 }, { -1, 1 } }
local DIAG = math.sqrt(0.5)

-- r1..r2: bar from / to (px from the centre along the diagonal), w: thickness,
-- peak: start opacity, pop: start scale, then popT / hold / fade seconds.
local STYLE = {
    hit  = { r1 = 6, r2 = 15, w = 2.5, c = { 1, 1, 1 }, peak = 1, pop = 1.35, popT = 0.05, hold = 0.03, fade = 0.2 },
    tick = { r1 = 5, r2 = 13, w = 2.2, c = { 1, 1, 1 }, peak = 0.85, pop = 1.2, popT = 0.04, hold = 0.02, fade = 0.16 },
    miss = { r1 = 5, r2 = 11, w = 2, c = { 0.6, 0.6, 0.6 }, peak = 0.85, pop = 1.1, popT = 0.04, hold = 0.06, fade = 0.2 },
    kill = { r1 = 7, r2 = 21, w = 3.5, c = { 1, 0.16, 0.12 }, peak = 1, pop = 1.6, popT = 0.08, hold = 0.3, fade = 0.35 },
}

-- Call of Duty style text: a bold condensed face (Barlow Condensed, SIL
-- Open Font License, Media\Fonts\), then the game's own narrow Arial, then
-- its standard font. A new font file is only found after a game restart.
local FONT_DIR = "Interface\\AddOns\\WoWCoD\\Media\\Fonts\\"
local FONTS = {
    bold = { FONT_DIR .. "BarlowCondensed-Bold.ttf", "Fonts\\ARIALN.TTF", FONT },
    heavy = { FONT_DIR .. "BarlowCondensed-ExtraBold.ttf", "Fonts\\ARIALN.TTF", FONT },
}
local fontBroken = {} -- [path] = true: set but draws nothing

local function SetFont(fs, size, heavy, fallback)
    local set = false
    for _, path in ipairs(heavy and FONTS.heavy or FONTS.bold) do
        if not fontBroken[path] then
            local ok, res = pcall(fs.SetFont, fs, path, size, "OUTLINE")
            if ok and res ~= false and fs:GetFont() then set = path break end
        end
    end
    if not set then pcall(fs.SetFontObject, fs, fallback or "GameFontNormalLarge") end
    pcall(fs.SetShadowOffset, fs, 2, -2)
    pcall(fs.SetShadowColor, fs, 0, 0, 0, 0.85)
    return set
end

-- Sets the text; a font that draws nothing (width 0) is dropped for the next one.
local function SetText(fs, text, size, heavy)
    fs:SetText(text)
    if text ~= "" and (fs:GetStringWidth() or 0) <= 0 then
        local cur = fs:GetFont()
        if cur then fontBroken[cur] = true end
        SetFont(fs, size, heavy)
        fs:SetText(text)
    end
end

-- A Line region when the client has them, else a rotated plain texture.
local function NewBar(f, drawLayer)
    if type(f.CreateLine) == "function" then
        local ok, line = pcall(f.CreateLine, f, nil, drawLayer)
        if ok and line then line.isLine = true return line end
    end
    return f:CreateTexture(nil, drawLayer)
end

local function PlaceBar(bar, f, dx, dy, r1, r2, w)
    if bar.isLine then
        bar:SetStartPoint("CENTER", f, dx * r1 * DIAG, dy * r1 * DIAG)
        bar:SetEndPoint("CENTER", f, dx * r2 * DIAG, dy * r2 * DIAG)
        bar:SetThickness(w)
    else
        local mid = (r1 + r2) / 2 * DIAG
        bar:ClearAllPoints()
        bar:SetPoint("CENTER", f, "CENTER", dx * mid, dy * mid)
        bar:SetSize(r2 - r1, w)
        bar:SetRotation((dx * dy > 0) and math.pi / 4 or -math.pi / 4)
    end
end

local Sample -- (below)

local function MakeMark()
    local f = CreateFrame("Frame", nil, layer)
    f:SetSize(64, 64)
    f:SetPoint("CENTER")
    f.bars, f.shades = {}, {}
    for i = 1, 4 do
        f.shades[i] = NewBar(f, "ARTWORK") -- dark edge so it reads on snow too
        f.shades[i]:SetColorTexture(0, 0, 0, 0.55)
        f.bars[i] = NewBar(f, "OVERLAY")
    end
    f:Hide()
    return f
end

local function Style(f, kind)
    local s = STYLE[kind]
    if f.kind ~= kind then
        f.kind = kind
        for i, d in ipairs(DIRS) do
            pcall(PlaceBar, f.bars[i], f, d[1], d[2], s.r1, s.r2, s.w)
            pcall(PlaceBar, f.shades[i], f, d[1], d[2], s.r1 - 1, s.r2 + 1, s.w + 2)
            f.bars[i]:SetColorTexture(s.c[1], s.c[2], s.c[3], 1)
        end
    end
    return s
end

-- Pop in (scale down from s.pop), hold, then shrink a little and fade.
local function Flash(f, kind)
    if not f then return end
    local s = Style(f, kind)
    f:Show()
    Tween(f, s.popT + s.hold + s.fade, function(o, t)
        local sc, a
        if t < s.popT then
            sc, a = s.pop + (1 - s.pop) * Ease(t / s.popT), s.peak
        elseif t < s.popT + s.hold then
            sc, a = 1, s.peak
        else
            local x = math.min(1, (t - s.popT - s.hold) / s.fade)
            sc, a = 1 - 0.25 * x, s.peak * (1 - x)
        end
        o:SetScale(math.max(0.05, sc))
        o:SetAlpha(math.max(0, a))
    end, function(o)
        o:Hide()
        o:SetScale(1)
        if testing and Sample then pcall(Sample, true) end
    end)
end

---------------------------------------------------------------------------
-- Drawing: score popups (pooled), session score, killstreak banner
---------------------------------------------------------------------------

local MAX_POPUPS, MAX_BIG, LINE = 8, 4, 30
local YELLOW = "|cffffd23f"   -- the shooter-game score yellow
local PTS_SIZE, BIG_SIZE = 22, 28

local function Release(p)
    StopTween(p)
    p:Hide()
    for i = #active, 1, -1 do if active[i] == p then table.remove(active, i) end end
    pool[#pool + 1] = p
end

local function NewPopup()
    local p = CreateFrame("Frame", nil, anchor)
    p:SetSize(4, 4)
    p.fs = p:CreateFontString(nil, "OVERLAY")
    p:Hide()
    return p
end

local function Acquire()
    local p = table.remove(pool)
    if not p then
        if #active >= MAX_POPUPS then
            p = table.remove(active, 1) -- the oldest makes way
            StopTween(p)
        else
            p = NewPopup()
        end
    end
    active[#active + 1] = p
    return p
end

-- Points ("+10") float up right of the X: 0.8 s.
local function FloatPoints(p)
    Tween(p, 0.8, function(o, t)
        local y = 6 + 20 * Ease(t / 0.8)
        o:ClearAllPoints()
        o:SetPoint("LEFT", anchor, "CENTER", 26, y)
        o:SetAlpha(t < 0.4 and 1 or math.max(0, 1 - (t - 0.4) / 0.4))
    end, Release)
end

-- Event text (KILL CONFIRMED, COMBO...) slams in above the X, holds, fades: 2 s.
local function Slam(p)
    Tween(p, 2.0, function(o, t)
        local sc, a
        if t < 0.12 then
            sc, a = 1.8 - 0.8 * Ease(t / 0.12), math.min(1, t / 0.06)
        elseif t < 1.55 then
            sc, a = 1, 1
        else
            sc, a = 1, math.max(0, 1 - (t - 1.55) / 0.45)
        end
        o:SetScale(sc)
        o:ClearAllPoints()
        o:SetPoint("BOTTOM", anchor, "CENTER", 0, (34 + o.slot * LINE) / sc)
        o:SetAlpha(a)
    end, Release)
end

-- text: finished text with colour codes, or nil for "+value" points (quick
-- hits add up in one popup). big: the event lane above the X.
local function Popup(text, big, value, force)
    if not anchor or (not force and ns.Get("hmPopups") == false) then return end
    local now = GetTime()
    if not big and not text and value then
        for _, q in ipairs(active) do
            if not q.big and q.value and now - q.born < 0.45 then
                q.value = q.value + value
                SetText(q.fs, YELLOW .. "+" .. Fmt(q.value) .. "|r", PTS_SIZE, false)
                q.born = now
                FloatPoints(q)
                return
            end
        end
    end
    if big then
        for i = #active, 1, -1 do
            local q = active[i]
            if q.big then
                q.slot = q.slot + 1
                if q.slot >= MAX_BIG then Release(q) end
            end
        end
    end
    local p = Acquire()
    p.big, p.born, p.slot = big and true or false, now, 0
    p.value = (not big and not text) and value or nil
    local size = big and BIG_SIZE or PTS_SIZE
    if p.size ~= size then
        p.size = size
        SetFont(p.fs, size, big, big and "GameFontNormalHuge" or "GameFontNormalLarge")
    end
    p.fs:ClearAllPoints()
    if big then p.fs:SetPoint("BOTTOM", p, "BOTTOM", 0, 0) else p.fs:SetPoint("LEFT", p, "LEFT", 0, 0) end
    p.fs:SetTextColor(1, 1, 1)
    SetText(p.fs, text or (YELLOW .. "+" .. Fmt(value or 0) .. "|r"), size, big)
    p:SetScale(1)
    p:Show()
    if big then Slam(p) else FloatPoints(p) end
end

local function ClearPopups()
    for i = #active, 1, -1 do Release(active[i]) end
end

local scoreToken = 0
local function FadeScoreLater()
    scoreToken = scoreToken + 1
    local tok = scoreToken
    ns.After(SCORE_FADE, function()
        if tok ~= scoreToken or not scoreF or testing or ns.inCombat then return end
        if scoreF:IsShown() then
            Tween(scoreF, 0.6, function(o, t) o:SetAlpha(math.max(0, 1 - t / 0.6)) end,
                function(o) if not testing then o:Hide() end end)
        end
    end)
end

local function ShowScore()
    if not scoreF or testing then return end
    if not On() or ns.Get("hmScore") == false then scoreF:Hide() return end
    StopTween(scoreF)
    SetText(scoreF.fs, "SCORE  " .. YELLOW .. Fmt(S.score) .. "|r", 20, true)
    SetText(scoreF.sub, StreakLine():upper(), 14, false)
    scoreF:SetAlpha(1)
    scoreF:Show()
    if not ns.inCombat then FadeScoreLater() end
end

-- Killstreak banner: slams in (scale 1.35 -> 1), holds, fades: 3 s.
local function Banner(r, n)
    if not banner then return end
    local c = banner.c
    SetText(c.name, r.name:upper(), 44, true)
    SetText(c.sub, n .. " KILL STREAK!", 20, false)
    SetText(c.pts, "+" .. Fmt(r.pts), 18, false)
    c:Show()
    Tween(c, 3.0, function(o, t)
        local sc, a
        if t < 0.15 then
            sc, a = 1.35 - 0.35 * Ease(t / 0.15), math.min(1, t / 0.1)
        elseif t < 2.5 then
            sc, a = 1, 1
        else
            sc, a = 1, math.max(0, 1 - (t - 2.5) / 0.5)
        end
        o:SetScale(sc)
        o:SetAlpha(a)
    end, function(o)
        o:Hide()
        o:SetScale(1)
        if testing and Sample then pcall(Sample, true) end
    end)
end

-- What's really on screen a moment later (for the trace): shown, visible,
-- effective alpha, where, and how wide the text drew.
local function Seen(f, fs)
    if not f then return "none" end
    local vis = ns.Yes(ns.Try(f.IsVisible, f))
    local a = ns.Num(ns.Try(f.GetEffectiveAlpha, f)) or -1
    local x, y = ns.Try(f.GetCenter, f)
    local w = fs and ns.Num(ns.Try(fs.GetStringWidth, fs)) or -1
    local font = fs and ns.Str((ns.Try(fs.GetFont, fs))) or "-"
    return string.format("vis=%s a=%.2f at=%d,%d w=%d font=%s", tostring(vis), a,
        math.floor(ns.Num(x) or -1), math.floor(ns.Num(y) or -1), math.floor(w), font:match("[^\\/]+$") or font)
end

local function TraceDraw(what)
    ns.After(0.3, function()
        local last = active[#active]
        Trace("draw %s: banner %s | popup %s | score %s", what, Seen(banner and banner.c, banner and banner.c.name),
            Seen(last, last and last.fs), Seen(scoreF, scoreF and scoreF.fs))
    end)
end

---------------------------------------------------------------------------
-- Sounds
---------------------------------------------------------------------------

-- Sound files by style (hmSoundStyle): 1 Crisp, 2 Heavy, 3 Classic (the
-- 0.7.0 set), 4 your own files in Media\custom\ (any missing one: Crisp).
local SUFFIX = { "", "_heavy", "_classic" }

local function PlayFile(path)
    local ok, will = pcall(PlaySoundFile, path, ns.Get("hmMaster") and "Master" or "SFX")
    return ok and will and true or false
end

-- Volume (the game can't set a sound's volume): quieter copies of every
-- file in a v10 ... v90 folder next to it; 100% is the file itself, 0% is
-- silence. Hits and ticks follow "Hit marker volume", kills, streaks and
-- voice lines "Kill and killstreak volume".
local function Vol(name)
    local key = (name == "hit" or name == "tick") and "hmVolHit" or "hmVolKill"
    local v = math.floor((tonumber(ns.Get(key)) or 100) / 10 + 0.5) * 10
    return math.max(0, math.min(100, v))
end

local function At(dir, v) return v >= 100 and dir or (dir .. "v" .. v .. "\\") end
M.At = At

local function Play(name, force)
    if not force and ns.Get("sound") == false then return end
    local v = Vol(name)
    if v <= 0 then return end
    local style = math.floor(tonumber(ns.Get("hmSoundStyle")) or 1)
    if style == 4 and PlayFile(At(MEDIA .. "custom\\", v) .. name .. ".ogg") then return end
    if name == "streak" then PlayFile(At(MEDIA, v) .. "streak.ogg") return end
    PlayFile(At(MEDIA, v) .. name .. (SUFFIX[style] or "") .. ".ogg")
end

local function HitSound(name)
    if ns.Get("hmSoundHit") == false then return end
    local now = GetTime()
    if now - lastSound < SOUND_GAP then return end
    lastSound = now
    Play(name)
end

local function KillSound(name)
    if ns.Get("hmSoundKill") == false then return end
    Play(name)
end

-- A killstreak reward: its own voice line if there's a file for it, else streak.ogg.
local function RewardSound(r, force)
    if not force and (ns.Get("hmSoundKill") == false or ns.Get("sound") == false) then return end
    local v = Vol("streak")
    if v <= 0 then return end
    if r and r.key and ns.Get("hmStreakVoices") ~= false then
        local dir = At(MEDIA .. "custom\\streaks\\", v)
        -- alts: more clips as <key>2.ogg ... <key>N.ogg, one picked at random
        local pick = (r.alts or 1) > 1 and math.random(r.alts) or 1
        if pick > 1 and PlayFile(dir .. r.key .. pick .. ".ogg") then return end
        if PlayFile(dir .. r.key .. ".ogg") then return end
    end
    Play("streak", force)
end

---------------------------------------------------------------------------
-- Score
---------------------------------------------------------------------------

local function AddScore(n)
    S.score = S.score + n
    if ns.cdb and S.score > (ns.cdb.hmBest or 0) then
        ns.cdb.hmBest = S.score
        if not S.newBest and (bestAtStart or 0) > 0 then
            S.newBest = true
            Popup(White("NEW BEST") .. "  |cffffd100" .. Fmt(S.score) .. "|r", true)
        end
    end
    ShowScore()
end

---------------------------------------------------------------------------
-- Targets you fought
---------------------------------------------------------------------------

local function TargetKey()
    return ns.Str(ns.Try(UnitGUID, "target")) or ("t" .. targetSerial)
end

local function Hostile(unit)
    if not ns.Yes(ns.Try(UnitExists, unit)) then return false end
    local a = ns.Try(UnitCanAttack, "player", unit)
    if a == nil or ns.IsSecret(a) then return true end
    return a and true or false
end

local Kill, Poll, Safe, KillTier, Upgrade -- (below)

local function WakeWatch()
    if watch and not watch.on then
        watch.on = true
        watch.acc = 0
        watch:SetScript("OnUpdate", Poll)
    end
end

-- 1 normal, 2 elite, 3 boss: a skull-level or world-boss mob, or one that
-- is on a boss frame (boss1..5).
local function UnitRank(unit)
    if not ns.Yes(ns.Try(UnitExists, unit)) then return nil end
    local cls = ns.Str((ns.Try(UnitClassification, unit)))
    local level = ns.Num((ns.Try(UnitLevel, unit)))
    if cls == "worldboss" or level == -1 then return 3 end
    local guid = ns.Str((ns.Try(UnitGUID, unit)))
    if guid then
        for i = 1, 5 do
            if ns.Str((ns.Try(UnitGUID, "boss" .. i))) == guid then return 3 end
        end
    end
    if cls == "elite" or cls == "rareelite" then return 2 end
    return 1
end
M.UnitRank = UnitRank

-- key: target key (nil: the current target). refresh: only if you hurt it before.
local function Engage(key, refresh)
    if not key then
        if not ns.Yes(ns.Try(UnitExists, "target")) then return end
        key = TargetKey()
    end
    if refresh and not engaged[key] then return end
    local now = GetTime()
    engaged[key] = now
    lastEngage = now
    if not rankOf[key] and key == TargetKey() then rankOf[key] = UnitRank("target") end
    WakeWatch()
end

-- Your target is dead and you hurt it in the last 8 s: your kill (once per target).
local function CheckDeath()
    if not anchor or not On() then return end
    if not ns.Yes(ns.Try(UnitExists, "target")) then return end
    local key = TargetKey()
    local t = engaged[key]
    if not t or killed[key] or GetTime() - t > ENGAGED_FOR then return end
    local dead = ns.Yes(ns.Try(UnitIsDead, "target"))
    if not dead then dead = ns.Num(ns.Try(UnitHealth, "target")) == 0 end
    if not dead or ns.Yes(ns.Try(UnitIsFeignDeath, "target")) then return end
    killed[key] = GetTime()
    Kill("death", ns.Str((ns.Try(UnitName, "target"))), ns.Str((ns.Try(UnitGUID, "target"))))
end

function Poll(self, elapsed)
    self.acc = (self.acc or 0) + elapsed
    if self.acc < 0.25 then return end
    self.acc = 0
    local ok, busy = pcall(function()
        CheckDeath()
        local now, any = GetTime(), false
        for k, t in pairs(engaged) do
            if now - t > 60 then engaged[k] = nil elseif now - t <= ENGAGED_FOR then any = true end
        end
        for k, t in pairs(killed) do if now - t > 600 then killed[k] = nil end end
        for k, t in pairs(deadGUID) do if now - t > 600 then deadGUID[k] = nil end end
        for k in pairs(rankOf) do if not engaged[k] and not killed[k] then rankOf[k] = nil end end
        return any
    end)
    if not ok or not busy then
        self.on = false
        self:SetScript("OnUpdate", nil)
    end
end

---------------------------------------------------------------------------
-- Hits, ticks, misses, kills
---------------------------------------------------------------------------

-- Drawing never stops the score: a failing call is logged (WoWCoDDB.errors).
function Safe(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok and ns.Report then ns.Report("HitMarker draw: " .. tostring(err)) end
end

local lastKill -- the newest kill record

-- What died: the rank seen while you fought it (by GUID), else your target
-- if it's the one dying, else a normal kill. rank: known by the caller.
function KillTier(guid, src, rank)
    local t = rank or (guid and rankOf[guid]) or nil
    if not t and (src == "death" or not guid) then
        local key = TargetKey()
        if ns.Yes(ns.Try(UnitIsDead, "target")) or src == "death" then t = rankOf[key] or UnitRank("target") end
    end
    return math.max(1, math.min(3, t or 1))
end

-- A kill turned out to be an elite or a boss: the difference in points.
function Upgrade(k, tier)
    local extra = TIERS[tier].pts - TIERS[k.tier].pts
    k.tier = tier
    if tier == 2 then S.elites = (S.elites or 0) + 1 elseif tier == 3 then S.bosses = (S.bosses or 0) + 1 end
    Trace("kill upgraded to tier %d (+%d)", tier, extra)
    AddScore(extra)
    Safe(Popup, TierText(TIERS[tier]), true)
end

-- Hits and ticks build one combo: each 2.5 s of steady damage adds to it.
local function Combo(now)
    if now - S.comboAt <= COMBO_GAP then S.combo = S.combo + 1 else S.combo = 1 end
    S.comboAt = now
    if S.combo > S.bestCombo then S.bestCombo = S.combo end
    local bonus = COMBOS[S.combo] or ((S.combo > 20 and S.combo % 10 == 0) and 400 or nil)
    if bonus then Safe(Popup, White("COMBO x" .. S.combo) .. "  " .. Gold(bonus), true) end
    return bonus or 0
end

-- how: "event" (UNIT_COMBAT matched) or "cast" (from the cast alone).
local function Hit(how, key)
    if not anchor or not On() then return end
    local now = GetTime()
    Engage(key)
    S.hits = S.hits + 1
    if how == "event" then S.viaEvent = S.viaEvent + 1 else S.viaCast = S.viaCast + 1 end
    local mark = now - lastMark >= MARK_GAP
    if mark then lastMark = now end
    local bonus = Combo(now)
    AddScore(PTS_HIT + bonus)
    if mark then
        HitSound("hit")
        Safe(Flash, hitMark, "hit")
    end
    Safe(Popup, nil, false, PTS_HIT)
end

-- Damage on your target that no cast of yours explains while you fight:
-- your DoTs (or your demon's spells). It means you're fighting this mob.
local function Tick()
    Engage()
    if ns.Get("hmDotHits") == false then return end
    local now = GetTime()
    if now - lastTick < TICK_GAP or now - lastMark < MARK_GAP then return end
    lastTick, lastMark = now, now
    S.ticks = S.ticks + 1
    local bonus = Combo(now)
    AddScore(PTS_TICK + bonus)
    HitSound("tick")
    Safe(Flash, hitMark, "tick")
    Safe(Popup, nil, false, PTS_TICK)
end

local function Miss()
    S.misses = S.misses + 1
    local now = GetTime()
    if now - lastMark < MARK_GAP then return end
    lastMark = now
    Flash(hitMark, "miss")
    Popup("|cff9d9d9dMISS|r", false)
end

-- One kill reaches us as up to four signals within a moment: the game's
-- kill event (PARTY_KILL), the mob's death (UNIT_DIED), the XP line and your
-- target dying. src: "party", "died", "xp" or "death". A signal joins a kill
-- of the last 2 s that has no signal of its kind yet (GUIDs and names must
-- agree when both are known), so two mobs dying together are two kills.
-- A GUID is counted once. Returns true if this was a new kill.
-- Killstreak reset: the streak starts over hmStreakReset minutes after its
-- first kill (0 = only on death). A timer does it on time; the check in
-- Kill() catches it if the timer was late.
local streakRun = 0
local function ResetMinutes()
    return math.max(0, math.floor(tonumber(ns.Get("hmStreakReset")) or 30))
end
local function ResetStreak(why)
    if S.streak <= 0 then return end
    Trace("streak reset (%s): %d -> 0", why, S.streak)
    S.streak, S.multi = 0, 0
    S.streakStart = nil
    Safe(Popup, "|cffaaaaaaKILLSTREAK RESET|r", false)
    if scoreF and scoreF:IsShown() then ShowScore() end
end
local function StreakWindow(now)
    local m = ResetMinutes()
    if m > 0 and S.streak > 0 and S.streakStart and now - S.streakStart >= m * 60 then ResetStreak("time") end
end
local function StartStreakTimer(now)
    streakRun = streakRun + 1
    S.streakStart = now
    local m = ResetMinutes()
    if m <= 0 then return end
    local run = streakRun
    local left = m * 60 - (GetTime() - now)
    if left <= 0 then ResetStreak(m .. " min") return end
    ns.After(left, function()
        if run == streakRun and S.streak > 0 then ResetStreak(m .. " min") end
    end)
end
-- the setting changed mid-streak: count from the streak's first kill again
M.RearmStreak = function()
    if S.streak > 0 and S.streakStart then StartStreakTimer(S.streakStart) end
end

function Kill(src, name, guid, rank)
    if not anchor or not On() then return false end
    local now = GetTime()
    if guid and deadGUID[guid] then
        Trace("kill %s: already counted", src)
        return false
    end
    for i = #recent, 1, -1 do
        if now - recent[i].t > SAME_KILL then table.remove(recent, i) end
    end
    local tier = KillTier(guid, src, rank)
    for _, k in ipairs(recent) do
        if not k.srcs[src] and (guid == nil or k.guid == nil or guid == k.guid)
            and (name == nil or k.name == nil or name == k.name) then
            k.srcs[src] = true
            k.guid = k.guid or guid
            k.name = k.name or name
            if guid then deadGUID[guid] = now end
            S.merged = S.merged + 1
            Trace("kill %s: same kill", src)
            if tier > k.tier then Upgrade(k, tier) end
            return false
        end
    end
    local rec = { t = now, srcs = { [src] = true }, name = name, guid = guid, tier = tier }
    recent[#recent + 1] = rec
    lastKill = rec
    if guid then deadGUID[guid] = now end
    if src == "xp" then S.viaXP = S.viaXP + 1
    elseif src == "party" or src == "died" then S.viaEvent2 = (S.viaEvent2 or 0) + 1
    else S.viaDeath = S.viaDeath + 1 end
    Trace("KILL by %s (%s) tier %d streak %d", src, tostring(name or "?"), tier, S.streak + 1)
    S.kills = S.kills + 1
    StreakWindow(now)
    if tier == 2 then S.elites = (S.elites or 0) + 1 elseif tier == 3 then S.bosses = (S.bosses or 0) + 1 end
    S.streak = S.streak + 1
    if S.streak == 1 then StartStreakTimer(now) end
    if S.streak > S.bestStreak then S.bestStreak = S.streak end
    if now - S.killAt <= MULTI_GAP then S.multi = S.multi + 1 else S.multi = 1 end
    S.killAt = now
    lastMark = now
    local bonus, fanfare, multi = TIERS[tier].pts, false, nil
    if S.multi >= 2 then
        multi = MULTI[S.multi] or MULTI_MORE
        bonus = bonus + multi[2]
        fanfare = true
    end
    local r = rewardAt[S.streak]
    if r and ns.Get("hmStreaks") == false then r = nil end
    if r then
        S.rewards = S.rewards + 1
        bonus = bonus + r.pts
    end
    AddScore(bonus)
    -- sounds and drawing after the points are in
    KillSound("kill")
    Safe(Flash, killMark, "kill")
    Safe(Popup, TierText(TIERS[tier]), true)
    if multi then Safe(Popup, White(multi[1]) .. "  " .. Gold(multi[2]), true) end
    TraceDraw(r and "streak" or "kill")
    if r then
        Safe(Banner, r, S.streak)
        ns.After(0.2, function() RewardSound(r) end)
    elseif fanfare then
        ns.After(0.2, function() KillSound("streak") end)
    end
    return true
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local function SetMode(m)
    if mode == m then return end
    Trace("mode %s -> %s", mode, m)
    mode = m
    if ns.db then ns.db.hmMode = m end
end

-- A cast whose spell is hidden (Forever can hide it in a fight): any spell
-- of yours at an enemy; its hit is the next one on your target, any school.
local ANY = { kind = "any" }

local function OnCast(_, unit, _, spellID)
    if ns.Str(unit) ~= "player" or not anchor or not On() then return end
    local id = ns.Num(spellID)
    local s
    if id then
        s = Lookup(id)
        if not s then return end -- (channels: CHANNEL_START; buffs, Life Tap...)
    else
        s = ANY
        if mode == "cast" then return end -- can't tell a hit from a buff without the event
    end
    Trace("cast %s %s", V(spellID), s.kind)
    local now = GetTime()
    if s.kind == "wand" then wand.shotAt = now end
    if not Hostile("target") or ns.Yes(ns.Try(UnitIsDead, "target")) then return end
    local key = TargetKey()
    Engage(key)
    local fly = s.kind == "fly" or s.kind == "wand"
    if mode == "cast" then
        ns.After((s.kind == "dot" and DOT_WAIT) or (fly and FLY_DELAY) or 0.05, function() Hit("cast", key) end)
        return
    end
    local p = { kind = s.kind, school = s.school, key = key,
        untilT = now + ((s.kind == "dot" and DOT_WAIT + 0.1) or ((fly or s.kind == "any") and FLY_WINDOW) or HIT_WINDOW) }
    pending[#pending + 1] = p
    if s.kind == "dot" then
        ns.After(DOT_WAIT, function()
            if p.done then return end -- a miss came in
            p.done = true
            Hit("cast", p.key)
        end)
    elseif mode == "unknown" and s ~= ANY then
        local seen = combatSeen
        ns.After(MODE_WAIT, function()
            if mode == "unknown" and combatSeen == seen and ns.Yes(ns.Try(UnitExists, "target")) then
                SetMode("cast")
            end
        end)
    end
end

-- The oldest waiting cast this event belongs to (misses: any kind; hits: not DoTs).
local function Take(now, school, miss)
    local keep, found = {}, nil
    for _, p in ipairs(pending) do
        if not p.done and p.untilT >= now then
            if not found and (miss or p.kind ~= "dot") and SchoolOk(p.school, school) then
                found = p
                p.done = true
            else
                keep[#keep + 1] = p
            end
        end
    end
    pending = keep
    return found
end

local function WandSpeed()
    local speed = ns.Num((ns.Try(UnitRangedDamage, "player")))
    if speed and speed >= 0.5 and speed <= 5 then return speed end
    return 1.5
end

local function OnCombat(_, unit, action, flag, amount, school)
    if ns.Str(unit) ~= "target" or not anchor then return end
    combatSeen = combatSeen + 1
    SetMode("event")
    if not On() then return end
    local now = GetTime()
    local act = ns.Str(action)
    if act and IGNORE[act] then return end
    local miss = (act and MISSES[act]) and true or false
    if act == "WOUND" and ns.Num(amount) == 0 and FULLY[ns.Str(flag) or ""] then miss = true end
    if act and act ~= "WOUND" and not miss then odd[act] = (odd[act] or 0) + 1 end
    local sc = ns.Num(school)
    -- 1. a cast of yours waiting for its hit
    local p = Take(now, sc, miss)
    if p then
        Trace("combat %s %s -> %s (%s)", V(action), V(school), miss and "miss" or "hit", p.kind)
        if miss then Miss() else Hit("event", p.key) end
        return
    end
    if miss then return end -- someone else's miss
    -- 2. a channel tick
    if chan and now <= chan.endT + 0.5 and now - chan.last >= chan.interval * 0.6 and SchoolOk(chan.def.school, sc) then
        chan.last = now
        Hit("event", chan.key)
        return
    end
    -- 3. wand shots, when the client sends no Shoot cast per shot
    if wand.on and now - wand.shotAt > 3 and now - wand.last >= WandSpeed() * 0.8 then
        wand.last = now
        Hit("event")
        return
    end
    -- 4. probably a DoT tick (yours or the demon's); physical is melee
    if sc == 1 or not InCombat() or not Hostile("target") then
        Trace("combat %s %s -> skip", V(action), V(school))
        return
    end
    Trace("combat %s %s -> tick", V(action), V(school))
    Tick()
end

local function ChannelTimes()
    local _, _, _, startMs, endMs = ns.Try(UnitChannelInfo, "player")
    startMs, endMs = ns.Num(startMs), ns.Num(endMs)
    if startMs and endMs and endMs > startMs then return startMs / 1000, (endMs - startMs) / 1000 end
end

local function ChannelSet(spellID, update)
    if not anchor or not On() then return end
    local id = ns.Num(spellID)
    local def
    if id then
        local _, c = Lookup(id)
        def = c
    end
    if update then
        if chan and (not def or def == chan.def) then
            local st, d = ChannelTimes()
            if st then chan.endT = st + d end
        end
        return
    end
    if not def or not Hostile("target") then chan = nil return end
    local st, d = ChannelTimes()
    if not st then st, d = GetTime(), def.seconds end
    chanToken = chanToken + 1
    chan = { def = def, endT = st + d, interval = d / def.ticks, last = GetTime(), token = chanToken, key = TargetKey() }
    Engage(chan.key)
    if mode == "cast" then
        local tok, c = chanToken, chan
        for k = 1, def.ticks do
            ns.After(k * c.interval, function()
                if chan == c and chan.token == tok and GetTime() <= c.endT + 0.2 then Hit("cast", c.key) end
            end)
        end
    end
end

-- The last tick can land just after the stop: keep the channel 0.5 s.
local function ChannelStop()
    if chan then chan.endT = math.min(chan.endT, GetTime()) end
end

-- Forever hides the XP line's text in a fight. A hidden one while you fight
-- (and not just after a quest turn-in) is a kill all the same.
local function Fighting(now)
    return InCombat() or now - lastEngage <= ENGAGED_FOR
end

local function OnXP(_, msg)
    if not anchor or not On() then return end
    local now = GetTime()
    local text = ns.Str(msg)
    if not text then
        local ok = Fighting(now) and now - questAt > QUEST_XP
        Trace("xp hidden -> %s", ok and "kill" or "skip")
        if ok then Kill("xp") end
        return
    end
    local ok, name, isUnnamed = MatchKill(text)
    Trace("xp '%s' -> %s", text, ok and "kill" or "no")
    if not ok then return end
    if isUnnamed and not Fighting(now) then return end
    Kill("xp", name)
end

-- The game's kill event: (killer GUID, victim GUID). Yours when the killer
-- is you (your demon's kills are reported as yours); when the killer is
-- hidden, yours if you're not in a group.
local function Grouped()
    return ns.Yes(ns.Try(IsInGroup)) or ns.Yes(ns.Try(IsInRaid))
end

local function OnPartyKill(_, killer, victim)
    if not anchor or not On() then return end
    local k, v = ns.Str(killer), ns.Str(victim)
    local me = ns.Str(ns.Try(UnitGUID, "player"))
    local mine
    if k then mine = (me ~= nil and k == me) else mine = not Grouped() end
    Trace("partykill %s %s -> %s", k and (k == me and "me" or "other") or "x", v and "guid" or "x",
        mine and "kill" or "skip")
    if mine then Kill("party", nil, v) end
end

-- A mob died: yours if you fought it (by GUID) in the last 20 s.
local function OnUnitDied(_, guid)
    if not anchor or not On() then return end
    local g = ns.Str(guid)
    if not g then return end
    local t = engaged[g]
    if not t or GetTime() - t > ENGAGED_FOR then return end
    Trace("died engaged mob -> kill")
    Kill("died", nil, g)
end

local function OnTarget()
    targetSerial = targetSerial + 1
    pending = {}
    CheckDeath()
end

local function OnDead()
    Trace("you died: streak %d -> 0", S.streak)
    S.streak, S.combo, S.multi = 0, 0, 0
    S.streakStart = nil
    if scoreF and scoreF:IsShown() then ShowScore() end
end

ns.On("UNIT_SPELLCAST_SUCCEEDED", OnCast, "player")
ns.On("UNIT_SPELLCAST_CHANNEL_START", function(_, unit, _, id)
    if ns.Str(unit) == "player" then ChannelSet(id, false) end
end, "player")
ns.On("UNIT_SPELLCAST_CHANNEL_UPDATE", function(_, unit, _, id)
    if ns.Str(unit) == "player" then ChannelSet(id, true) end
end, "player")
ns.On("UNIT_SPELLCAST_CHANNEL_STOP", function(_, unit)
    if ns.Str(unit) == "player" then ChannelStop() end
end, "player")
ns.On("UNIT_COMBAT", OnCombat, "target")
ns.On("UNIT_HEALTH", CheckDeath, "target")
ns.On("UNIT_FLAGS", CheckDeath, "target")
ns.On("PLAYER_TARGET_CHANGED", OnTarget)
ns.On("START_AUTOREPEAT_SPELL", function() wand.on = true end)
ns.On("STOP_AUTOREPEAT_SPELL", function() wand.on = false end)
ns.On("CHAT_MSG_COMBAT_XP_GAIN", OnXP)
ns.On("PARTY_KILL", OnPartyKill)
ns.On("UNIT_DIED", OnUnitDied)
ns.On("QUEST_TURNED_IN", function() questAt = GetTime() end)

-- A boss encounter you were in ended in a win: the kill just before it was
-- the boss (upgrade it), else count a boss kill now.
local function OnEncounterEnd(event, ...)
    if not anchor or not On() then return end
    local ok
    if event == "ENCOUNTER_END" then ok = select(5, ...) else ok = 1 end
    ok = ns.Plain(ok)
    if ok ~= 1 and ok ~= true then return end
    local now = GetTime()
    Trace("%s win", event)
    if lastKill and now - lastKill.t <= BOSS_WAIT then
        if lastKill.tier < 3 then Upgrade(lastKill, 3) end
    elseif InCombat() or now - lastEngage <= ENGAGED_FOR then
        Kill("boss", nil, nil, 3)
    end
end
ns.On("ENCOUNTER_END", OnEncounterEnd)
ns.On("BOSS_KILL", OnEncounterEnd)
ns.On("PLAYER_DEAD", OnDead)
ns.On("PLAYER_REGEN_DISABLED", function()
    if anchor and On() and ns.Get("hmScore") ~= false then ShowScore() end
end)
ns.On("PLAYER_REGEN_ENABLED", function()
    S.combo = 0
    if scoreF and scoreF:IsShown() and not testing then FadeScoreLater() end
end)

---------------------------------------------------------------------------
-- Frames, unlock mode, test
---------------------------------------------------------------------------

local function Text(parent, size, heavy, fallback, r, g, b)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    SetFont(fs, size, heavy, fallback)
    fs:SetTextColor(r or 1, g or 1, b or 1)
    return fs
end

local function MakeScore()
    scoreF = CreateFrame("Frame", nil, anchor)
    scoreF:SetSize(4, 4)
    scoreF:SetPoint("TOP", anchor, "CENTER", 0, -34)
    scoreF.fs = Text(scoreF, 20, true, "GameFontNormalLarge")
    scoreF.fs:SetPoint("TOP", scoreF, "TOP", 0, 0)
    scoreF.sub = Text(scoreF, 14, false, "GameFontHighlightSmall", 0.92, 0.92, 0.92)
    scoreF.sub:SetPoint("TOP", scoreF.fs, "BOTTOM", 0, -1)
    scoreF:Hide()
end

-- Call of Duty style splash: a dark band, the reward's name big and white,
-- "3 KILL STREAK!" in score yellow, the bonus under it, a thin yellow rule.
local function MakeBanner()
    banner = CreateFrame("Frame", "WoWCoDStreakBanner", UIParent)
    banner:SetSize(420, 100)
    banner:SetFrameStrata("HIGH")
    local c = CreateFrame("Frame", nil, banner)
    c:SetSize(420, 100)
    c:SetPoint("CENTER", banner, "CENTER", 0, 0)
    local band = c:CreateTexture(nil, "BACKGROUND")
    band:SetColorTexture(0, 0, 0, 0.5)
    band:SetPoint("TOPLEFT", c, "TOPLEFT", 0, -6)
    band:SetPoint("BOTTOMRIGHT", c, "BOTTOMRIGHT", 0, 6)
    local rule = c:CreateTexture(nil, "BORDER")
    rule:SetColorTexture(1, 0.82, 0.25, 0.9)
    rule:SetHeight(2)
    rule:SetPoint("BOTTOMLEFT", band, "BOTTOMLEFT", 30, 0)
    rule:SetPoint("BOTTOMRIGHT", band, "BOTTOMRIGHT", -30, 0)
    c.name = Text(c, 44, true, "GameFontNormalHuge", 1, 1, 1)
    c.name:SetPoint("TOP", c, "TOP", 0, -8)
    c.sub = Text(c, 20, false, "GameFontNormalLarge", 1, 0.82, 0.25)
    c.sub:SetPoint("TOP", c.name, "BOTTOM", 0, 0)
    c.pts = Text(c, 18, false, "GameFontNormal", 1, 1, 1)
    c.pts:SetPoint("TOP", c.sub, "BOTTOM", 0, -1)
    c:Hide()
    banner.c = c
    ns.MakeMovable(banner, "streakBanner", "TOP", 0, -150)
end

-- Unlock mode: everything drawn still, with sample numbers, to place it.
function Sample(on)
    if not anchor then return end
    if on then
        StopTween(hitMark)
        Style(hitMark, "hit")
        hitMark:SetScale(1)
        hitMark:SetAlpha(1)
        hitMark:Show()
        StopTween(scoreF)
        SetText(scoreF.fs, "SCORE  " .. YELLOW .. Fmt(1250) .. "|r", 20, true)
        SetText(scoreF.sub, StreakLine(4):upper(), 14, false)
        scoreF:SetAlpha(1)
        scoreF:Show()
        SetText(anchor.sHit, YELLOW .. "+10|r", PTS_SIZE, false)
        anchor.sHit:Show()
        SetText(anchor.sBig, KILL_TEXT, BIG_SIZE, true)
        anchor.sBig:Show()
        local c = banner.c
        StopTween(c)
        SetText(c.name, LADDER[1].name:upper(), 44, true)
        SetText(c.sub, LADDER[1].n .. " KILL STREAK!", 20, false)
        SetText(c.pts, "+" .. Fmt(LADDER[1].pts), 18, false)
        c:SetScale(1)
        c:SetAlpha(1)
        c:Show()
    else
        StopTween(hitMark) hitMark:Hide()
        StopTween(killMark) killMark:Hide()
        StopTween(scoreF) scoreF:Hide()
        anchor.sHit:Hide()
        anchor.sBig:Hide()
        StopTween(banner.c)
        banner.c:Hide()
        if ns.inCombat then ShowScore() end
    end
end

local function ShowTest(_, on)
    testing = on and true or false
    Sample(testing)
end

local function Create()
    anchor = CreateFrame("Frame", "WoWCoDAnchor", UIParent)
    anchor:SetSize(64, 64)
    anchor:SetFrameStrata("HIGH")
    driver = CreateFrame("Frame", nil, UIParent)
    layer = CreateFrame("Frame", nil, anchor)
    layer:SetSize(64, 64)
    layer:SetPoint("CENTER")
    hitMark = MakeMark()
    killMark = MakeMark()
    killMark:SetFrameLevel(hitMark:GetFrameLevel() + 2)
    MakeScore()
    anchor.sHit = Text(anchor, PTS_SIZE, false, "GameFontNormalLarge", 1, 1, 1)
    anchor.sHit:SetPoint("LEFT", anchor, "CENTER", 26, 6)
    anchor.sHit:Hide()
    anchor.sBig = Text(anchor, BIG_SIZE, true, "GameFontNormalHuge", 1, 1, 1)
    anchor.sBig:SetPoint("BOTTOM", anchor, "CENTER", 0, 34)
    anchor.sBig:Hide()
    watch = CreateFrame("Frame", nil, anchor)
    ns.MakeMovable(anchor, "hitMarker", "CENTER", 0, -30)
    MakeBanner()
    anchor.ShowTest = ShowTest
    banner.ShowTest = ShowTest
end

ApplyLook = function()
    if not layer then return end
    local size = math.max(50, math.min(200, tonumber(ns.Get("hmSize")) or 100))
    local alpha = math.max(20, math.min(100, tonumber(ns.Get("hmAlpha")) or 90))
    layer:SetScale(size / 100)
    layer:SetAlpha(alpha / 100)
end

Apply = function()
    if not anchor then return end
    ApplyLook()
    if testing then return end
    if not On() then
        pending, chan = {}, nil
        StopTween(hitMark) hitMark:Hide()
        StopTween(killMark) killMark:Hide()
        StopTween(banner.c) banner.c:Hide()
        scoreF:Hide()
        ClearPopups()
        return
    end
    if ns.Get("hmPopups") == false then ClearPopups() end
    if ns.Get("hmStreaks") == false then StopTween(banner.c) banner.c:Hide() end
    if ns.Get("hmScore") == false then scoreF:Hide()
    elseif ns.inCombat or scoreF:IsShown() then ShowScore() end
end

-- The settings button and /hits test: hits, a combo, two kills and the
-- first reward banner, with sounds. Your score is not touched.
Demo = function()
    if not anchor then return end
    local function H()
        Flash(hitMark, "hit")
        Play("hit", true)
        Popup(nil, false, PTS_HIT, true)
    end
    H()
    ns.After(0.3, H)
    ns.After(0.6, function() H() Popup(White("COMBO x5") .. "  " .. Gold(50), true, nil, true) end)
    ns.After(1.1, function()
        Flash(killMark, "kill")
        Play("kill", true)
        Popup(KILL_TEXT, true, nil, true)
    end)
    ns.After(1.8, function()
        Flash(killMark, "kill")
        Play("kill", true)
        Popup(KILL_TEXT, true, nil, true)
        Popup(White("DOUBLE KILL") .. "  " .. Gold(50), true, nil, true)
        ns.After(0.2, function()
            RewardSound(LADDER[1], true)
            Banner(LADDER[1], LADDER[1].n)
        end)
    end)
end

function M:OnLoad()
    Create()
    ApplyLook()
end

function M:OnLogin()
    BuildPatterns()
    LearnNames()
    bestAtStart = ns.cdb and ns.cdb.hmBest or 0
    if ns.testMode then ShowTest(nil, true) end
end

---------------------------------------------------------------------------
-- /hits status, test, streaks, reset, trace
---------------------------------------------------------------------------

local MODE_TEXT = {
    event = "hits come from the game's UNIT_COMBAT events on your target",
    cast = "no UNIT_COMBAT events came for your target, so markers follow your casts",
    unknown = "not known yet (cast a damage spell at an enemy)",
}

local function Status()
    if not named then BuildPatterns() end
    local last = (mode == "unknown" and ns.db and ns.db.hmMode) and (" (last time: " .. tostring(ns.db.hmMode) .. ")") or ""
    ns.Print("Hit markers" .. (On() and "" or " |cffff5555(off)|r") .. ": " .. MODE_TEXT[mode] .. last .. ".")
    ns.Print(string.format("  Session: %s points, %d hits (%d from hit events, %d from casts), %d DoT tick markers, %d misses.",
        Fmt(S.score), S.hits, S.viaEvent, S.viaCast, S.ticks, S.misses))
    ns.Print(string.format("  Kills: %d (%d elite, %d boss; %d from kill events, %d from XP, %d from your target dying; %d signals merged). Best combo %d.",
        S.kills, S.elites or 0, S.bosses or 0, S.viaEvent2 or 0, S.viaXP, S.viaDeath, S.merged, S.bestCombo))
    ns.Print(string.format("  %s. Best streak this session %d, %d rewards.", StreakLine(), S.bestStreak, S.rewards))
    ns.Print("  Best session score (this character): " .. Fmt(ns.cdb and ns.cdb.hmBest or 0) .. ".")
    ns.Print(string.format("  Kill lines: %d named + %d unnamed patterns from the game's XP strings. Sounds: %s channel.",
        #named, #unnamed, ns.Get("hmMaster") and "Master" or "Effects"))
    local list = {}
    for a, n in pairs(odd) do list[#list + 1] = a .. " x" .. n end
    if #list > 0 then ns.Print("  Other hit actions seen (counted as hits): " .. table.concat(list, ", ")) end
end

-- Settings tests: one killstreak (banner + sound), or all of them in turn.
local testToken = 0
M.TestStreak = function(i)
    if not anchor then return end
    local r = LADDER[math.floor(tonumber(i) or 1)]
    if not r then return end
    testToken = testToken + 1
    local tok = testToken
    ns.After(0.15, function() -- the slider settles first
        if tok ~= testToken then return end
        Safe(Banner, r, r.n)
        RewardSound(r, true)
    end)
end
M.TestAllStreaks = function()
    if not anchor then return end
    testToken = testToken + 1
    local tok = testToken
    for i, r in ipairs(LADDER) do
        ns.After((i - 1) * 3.4, function()
            if tok ~= testToken then return end
            Safe(Banner, r, r.n)
            RewardSound(r, true)
        end)
    end
end

local previewAt = -99
M.PreviewHit = function()
    if not anchor or GetTime() - previewAt < 0.25 then return end
    previewAt = GetTime()
    Play("hit", true)
end
M.PreviewKill = function()
    if not anchor or GetTime() - previewAt < 0.25 then return end
    previewAt = GetTime()
    Play("kill", true)
end

M.Preview = function()
    if not anchor then return end
    Play("hit", true)
    ns.After(0.35, function() Play("hit", true) end)
    ns.After(0.9, function() Play("kill", true) end)
end

ns.Command("status", "How hits are detected, your score and best", function() Status() end)
ns.Command("test", "Show a test: hits, a kill, a killstreak", function() Demo() end)
ns.Command("streaks", "Show every killstreak reward in turn (about 30 s)", function() M.TestAllStreaks() end)
ns.Command("reset", "Clear this character's best session score", function()
    if ns.cdb then ns.cdb.hmBest = 0 end
    bestAtStart = 0
    ns.Print("Best session score cleared.")
end)
ns.Command("trace", "trace on|off: keep a detection trace for fixes", function(rest)
    local arg = (rest or ""):match("^(%S+)")
    if ns.db then
        if arg == "off" then ns.db.hmTraceOff = true elseif arg == "on" then ns.db.hmTraceOff = nil end
        ns.Print("Hit marker trace " .. (ns.db.hmTraceOff and "off" or "on") .. " ("
            .. #(ns.db.hmTrace or {}) .. " lines kept for the next fix).")
    end
end)

-- WoWCoD: the settings page, built from the ns.Option registry.
-- Esc > Options > AddOns > WoWCoD, or /hits.

local _, ns = ...

ns.Option{ key = "unlockBtn", label = "Unlock and move the marker", group = "Hit markers", kind = "button",
    tip = "Shows the marker and the killstreak banner in blue boxes you can drag. Right-click a box to lock again.",
    run = function() ns.commands.unlock.fn("") end }

local panel = CreateFrame("Frame")
panel.name = ns.title
panel:Hide()
local scroll = CreateFrame("ScrollFrame", nil, panel, "UIPanelScrollFrameTemplate")
scroll:SetPoint("TOPLEFT", 8, -8)
scroll:SetPoint("BOTTOMRIGHT", -30, 8)
local content = CreateFrame("Frame", nil, scroll)
content:SetSize(560, 10)
scroll:SetScrollChild(content)
local controls, built = {}, false

local function Tooltip(widget, text)
    if not text then return end
    widget:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(text, 1, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    widget:SetScript("OnLeave", GameTooltip_Hide)
end

local function MakeToggle(o, y)
    local cb = CreateFrame("CheckButton", nil, content, "UICheckButtonTemplate")
    cb:SetPoint("TOPLEFT", 16, y)
    local label = cb.Text or cb.text or cb:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    if not (cb.Text or cb.text) then label:SetPoint("LEFT", cb, "RIGHT", 4, 0) end
    label:SetText(o.label)
    cb:SetScript("OnClick", function(self) ns.Set(o.key, self:GetChecked() and true or false) end)
    cb.Refresh = function(self) self:SetChecked(ns.Get(o.key) and true or false) end
    Tooltip(cb, o.tip)
    return cb, 28
end

local function MakeSlider(o, y)
    local holder = CreateFrame("Frame", nil, content)
    holder:SetPoint("TOPLEFT", 20, y)
    holder:SetSize(420, 40)
    local label = holder:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    label:SetPoint("TOPLEFT", 0, 0)
    local s = CreateFrame("Slider", nil, holder, BackdropTemplateMixin and "BackdropTemplate" or nil)
    s:SetPoint("TOPLEFT", 0, -18)
    s:SetSize(220, 14)
    s:SetOrientation("HORIZONTAL")
    if s.SetBackdrop then
        s:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
        s:SetBackdropColor(0.1, 0.1, 0.1, 0.8)
        s:SetBackdropBorderColor(0.4, 0.4, 0.4, 1)
    end
    s:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
    s:SetMinMaxValues(o.min or 0, o.max or 100)
    s:SetValueStep(o.step or 1)
    s:SetObeyStepOnDrag(true)
    local fmt = o.fmt or "%s"
    local function Show(v)
        local text = (type(o.names) == "table" and o.names[v]) or string.format(fmt, v)
        label:SetText(o.label .. ": |cffffd100" .. text .. "|r")
    end
    s:SetScript("OnValueChanged", function(_, v, user)
        local step = o.step or 1
        v = math.floor(v / step + 0.5) * step
        Show(v)
        if user then ns.Set(o.key, v) end
    end)
    holder.Refresh = function()
        local v = ns.Get(o.key) or o.default or 0
        s:SetValue(v)
        Show(v)
    end
    Tooltip(s, o.tip)
    return holder, 46
end

local function MakeButton(o, y)
    local b = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
    b:SetPoint("TOPLEFT", 20, y)
    b:SetSize(200, 22)
    b:SetText(o.label)
    b:SetScript("OnClick", function() if o.run then o.run() end end)
    Tooltip(b, o.tip)
    return b, 30
end

local function Build()
    if built then return end
    built = true
    local title = content:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -8)
    title:SetText(ns.title .. " " .. ns.version)
    local sub = content:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -4)
    sub:SetText("Shows information only. Never casts, targets or moves for you. /hits help for commands.")
    local y = -50
    for _, group in ipairs(ns.optionGroups) do
        if #ns.optionGroups > 1 then
            local h = content:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            h:SetPoint("TOPLEFT", 12, y)
            h:SetText(group)
            y = y - 22
        end
        for _, o in ipairs(ns.options) do
            if o.group == group then
                local w, height
                if o.kind == "slider" then w, height = MakeSlider(o, y)
                elseif o.kind == "button" then w, height = MakeButton(o, y)
                else w, height = MakeToggle(o, y) end
                controls[#controls + 1] = w
                y = y - height
            end
        end
        y = y - 10
    end
    content:SetHeight(-y + 20)
end

panel:SetScript("OnShow", function()
    Build()
    for _, c in ipairs(controls) do if c.Refresh then c:Refresh() end end
end)

local category
local function Register()
    if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
        category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
        Settings.RegisterAddOnCategory(category)
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(panel)
    end
end

function ns.OpenOptions()
    if InCombatLockdown() then ns.Print("Settings open after combat.") end
    ns.OnCombatEnd(function()
        if category and Settings and Settings.OpenToCategory then
            local id = category.GetID and category:GetID() or category.ID
            Settings.OpenToCategory(id)
        elseif InterfaceOptionsFrame_OpenToCategory then
            InterfaceOptionsFrame_OpenToCategory(panel)
            InterfaceOptionsFrame_OpenToCategory(panel)
        end
    end)
end

local m = ns.Module("Options")
function m:OnLoad() ns.Try(Register) end

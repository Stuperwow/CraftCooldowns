-- CraftCooldowns
-- Tracks long profession cooldowns (Mooncloth, transmutes, Salt Shaker, Forever's new ones...)
-- for every character on your account and pops up a reminder when one is ready - on whichever
-- character you're playing. /ccd shows them all.
--
-- Cooldowns are read straight from the game (no hard-coded durations, since Forever changed them):
--   * when you craft something that starts a long cooldown,
--   * when you open a profession window (every recipe with a cooldown),
--   * when you use an item with a long cooldown (Salt Shaker),
--   * and at login for anything this character has tracked before.

local ADDON_NAME = ...
local db, me
local IsSecret = issecretvalue or function() return false end

local function Print(msg) print("|cffffb84dCraftCooldowns|r: " .. msg) end

-- Well-known cooldown spells/items to check at login even before you've crafted them.
local KNOWN_SPELLS = {
	18560, -- Mooncloth
	17187, -- Transmute: Arcanite
	17559, 17560, 17561, 17562, 17563, 17564, 17565, 17566, -- essence/elemental transmutes
	11479, 11480, -- Iron to Gold, Mithril to Truesilver
}
local KNOWN_ITEMS = { 15846 } -- Salt Shaker

------------------------------------------------------------------------
-- Helpers
------------------------------------------------------------------------

local function MyName()
	local first, surname = UnitName("player")
	if type(surname) == "string" and surname ~= "" then return first .. " " .. surname end
	return first
end

local function Fmt(sec)
	if sec <= 0 then return "|cff40ff40Ready!|r" end
	local d = math.floor(sec / 86400)
	local h = math.floor((sec % 86400) / 3600)
	local m = math.floor((sec % 3600) / 60)
	if d > 0 then return ("%dd %dh"):format(d, h) end
	if h > 0 then return ("%dh %dm"):format(h, m) end
	return ("%dm"):format(math.max(1, m))
end

local function SpellName(id)
	if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(id) end
	return GetSpellInfo and (GetSpellInfo(id))
end

local function SpellIcon(id)
	if C_Spell and C_Spell.GetSpellTexture then return C_Spell.GetSpellTexture(id) end
	return GetSpellTexture and GetSpellTexture(id)
end

local function Knows(id)
	if IsPlayerSpell then
		local ok, v = pcall(IsPlayerSpell, id)
		if ok and v then return true end
	end
	if C_SpellBook and C_SpellBook.IsSpellKnown then
		local ok, v = pcall(C_SpellBook.IsSpellKnown, id)
		if ok and v then return true end
	end
	return false
end

-- Seconds left on a spell's cooldown (nil if unknown/secret)
local function SpellRemaining(id)
	local start, duration
	if C_Spell and C_Spell.GetSpellCooldown then
		local ok, cd = pcall(C_Spell.GetSpellCooldown, id)
		if ok and cd then start, duration = cd.startTime, cd.duration end
	elseif GetSpellCooldown then
		local ok, s, d = pcall(GetSpellCooldown, id)
		if ok then start, duration = s, d end
	end
	if start == nil or IsSecret(start) or IsSecret(duration) then return nil end
	if duration == 0 then return 0, 0 end
	return math.max(0, start + duration - GetTime()), duration
end

local function ItemRemaining(id)
	local f = (C_Container and C_Container.GetItemCooldown) or GetItemCooldown
	if not f then return nil end
	local ok, start, duration = pcall(f, id)
	if not ok or start == nil or IsSecret(start) then return nil end
	if duration == 0 then return 0, 0 end
	return math.max(0, start + duration - GetTime()), duration
end

-- Transmutes share one cooldown, so they're tracked as one entry.
local function KeyFor(name)
	if name and name:find("^Transmute") then return "Transmute" end
	return name
end

------------------------------------------------------------------------
-- Recording
------------------------------------------------------------------------

local function CharData()
	local c = db.chars[me]
	if not c then
		c = { cds = {} }
		db.chars[me] = c
	end
	c.class = select(2, UnitClass("player"))
	c.lastSeen = time()
	return c
end

-- remaining = seconds left, duration = full cooldown length
local function Record(name, remaining, duration, info)
	if not name or not remaining then return end
	local key = KeyFor(name)
	local c = CharData()
	local e = c.cds[key]
	if remaining <= 0 then
		-- Ready now. Only matters if we were already tracking it.
		if e and e.readyAt > time() then e.readyAt = time() end
		return
	end
	if (duration or remaining) < db.minHours * 3600 then return end -- short cooldowns aren't worth a reminder
	local readyAt = time() + math.floor(remaining + 0.5)
	if not e then
		e = {}
		c.cds[key] = e
	end
	e.notified = nil -- old versions used this; reminders now repeat until the craft is done
	e.readyAt = readyAt
	e.name = key
	e.recipe = name
	e.spellID = info and info.spellID or e.spellID
	e.itemID = info and info.itemID or e.itemID
	e.icon = info and info.icon or e.icon
	e.prof = info and info.prof or e.prof
end

local function CheckSpell(id, prof)
	local name = SpellName(id)
	if not name then return end
	local rem, dur = SpellRemaining(id)
	-- Only trust a running cooldown. Forever's client reports 0 for profession recipes even
	-- while they're on cooldown, so a 0 must never mark something ready early - readiness
	-- comes from the saved ready time (or the profession window itself).
	if not rem or rem <= 0 then return end
	Record(name, rem, dur, { spellID = id, icon = SpellIcon(id), prof = prof })
end

local function CheckItem(id)
	local rem, dur = ItemRemaining(id)
	if rem == nil then return end
	local name = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or ("item " .. id)
	local icon = C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id)
	if rem == 0 then
		local e = db.chars[me] and db.chars[me].cds[name]
		if e and e.readyAt > time() and GetItemCount and GetItemCount(id) > 0 then e.readyAt = time() end
		return
	end
	Record(name, rem, dur, { itemID = id, icon = icon, prof = "Item" })
end

-- Read every recipe's cooldown from the open profession window. Recipes that share an entry
-- (transmutes) keep the LONGEST remaining time, so a ready 1-hour transmute can't mark the shared
-- Arcanite-style cooldown ready early.
local function ScanProfession()
	local best = {} -- key -> { name, remaining, info }
	local function Add(name, cd, info)
		if not name or not cd or IsSecret(cd) then return end
		local key = KeyFor(name)
		local b = best[key]
		if not b or cd > b.remaining then best[key] = { name = name, remaining = cd, info = info } end
	end
	local done = false
	-- Modern profession UI
	if C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs and C_TradeSkillUI.GetRecipeCooldown then
		local prof
		if C_TradeSkillUI.GetBaseProfessionInfo then
			local ok, p = pcall(C_TradeSkillUI.GetBaseProfessionInfo)
			prof = ok and p and p.professionName
		end
		local ok, ids = pcall(C_TradeSkillUI.GetAllRecipeIDs)
		if ok and ids and #ids > 0 then
			done = true
			for _, rid in ipairs(ids) do
				local okI, info = pcall(C_TradeSkillUI.GetRecipeInfo, rid)
				if okI and info and info.learned then
					local okC, cd = pcall(C_TradeSkillUI.GetRecipeCooldown, rid)
					if okC then Add(info.name, cd or 0, { spellID = rid, icon = info.icon, prof = prof }) end
				end
			end
		end
	end
	-- Classic profession UI
	if not done and GetNumTradeSkills and GetTradeSkillCooldown then
		local prof = GetTradeSkillLine and GetTradeSkillLine()
		for i = 1, GetNumTradeSkills() do
			local name, kind = GetTradeSkillInfo(i)
			if kind ~= "header" then
				Add(name, GetTradeSkillCooldown(i) or 0, { icon = GetTradeSkillIcon and GetTradeSkillIcon(i), prof = prof })
			end
		end
	end
	for _, b in pairs(best) do Record(b.name, b.remaining, nil, b.info) end
end

local function LoginScan()
	for _, id in ipairs(KNOWN_SPELLS) do
		if Knows(id) then CheckSpell(id) end
	end
	for _, id in ipairs(KNOWN_ITEMS) do
		if GetItemCount and GetItemCount(id) > 0 then CheckItem(id) end
	end
	local c = db.chars[me]
	if c then
		for _, e in pairs(c.cds) do
			if e.spellID and Knows(e.spellID) then CheckSpell(e.spellID, e.prof) end
			if e.itemID then CheckItem(e.itemID) end
		end
	end
end

------------------------------------------------------------------------
-- Reminder popup
------------------------------------------------------------------------

local popup
local RefreshWindow -- forward
local hiddenUntilLogin = {} -- [entry] = readyAt you clicked OK on (this session only)
local snoozeUntil = {}      -- [entry] = GetTime() to show it again

local function AllReady()
	local list = {}
	local now = time()
	for char, c in pairs(db.chars) do
		for _, e in pairs(c.cds) do
			if not e.ignored and e.readyAt <= now then
				list[#list + 1] = { char = char, e = e }
			end
		end
	end
	table.sort(list, function(a, b)
		if a.char ~= b.char then return a.char == me or (b.char ~= me and a.char < b.char) end
		return a.e.name < b.e.name
	end)
	return list
end

local function CreatePopup()
	popup = CreateFrame("Frame", "CraftCooldownsPopup", UIParent, "BackdropTemplate")
	popup:SetFrameStrata("DIALOG")
	popup:SetWidth(380)
	popup:SetClampedToScreen(true)
	popup:SetMovable(true)
	popup:EnableMouse(true)
	popup:RegisterForDrag("LeftButton")
	popup:SetScript("OnDragStart", popup.StartMoving)
	popup:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		local p, _, rp, x, y = self:GetPoint()
		db.popupPos = { p, rp, x, y }
	end)
	if popup.SetBackdrop then
		popup:SetBackdrop({
			bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
			edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
			tile = true, tileSize = 32, edgeSize = 24,
			insets = { left = 6, right = 6, top = 6, bottom = 6 },
		})
	end
	local p = db.popupPos
	if p then popup:SetPoint(p[1], UIParent, p[2], p[3], p[4]) else popup:SetPoint("TOP", UIParent, "TOP", 0, -200) end
	popup.icon = popup:CreateTexture(nil, "ARTWORK")
	popup.icon:SetSize(28, 28)
	popup.icon:SetPoint("TOPLEFT", 16, -14)
	popup.icon:SetTexture("Interface\\AddOns\\CraftCooldowns\\CraftCooldowns.tga")
	popup.title = popup:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	popup.title:SetPoint("LEFT", popup.icon, "RIGHT", 8, 0)
	popup.title:SetText("Crafting cooldowns ready")
	local close = CreateFrame("Button", nil, popup, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", -4, -4)
	popup.ok = CreateFrame("Button", nil, popup, "UIPanelButtonTemplate")
	popup.ok:SetSize(110, 22)
	popup.ok:SetPoint("BOTTOMRIGHT", -16, 14)
	popup.ok:SetText("OK")
	popup.ok:SetScript("OnClick", function()
		for _, it in ipairs(popup.items or {}) do hiddenUntilLogin[it.e] = it.e.readyAt end
		popup:Hide()
		if RefreshWindow then RefreshWindow() end
	end)
	popup.ok:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText("OK")
		GameTooltip:AddLine("Hides these until your next login. They keep coming back at every login until you do the craft.", 1, 1, 1, true)
		GameTooltip:Show()
	end)
	popup.ok:SetScript("OnLeave", GameTooltip_Hide)
	popup.later = CreateFrame("Button", nil, popup, "UIPanelButtonTemplate")
	popup.later:SetSize(150, 22)
	popup.later:SetPoint("RIGHT", popup.ok, "LEFT", -6, 0)
	popup.later:SetText("Remind me in 1 hour")
	popup.later:SetScript("OnClick", function()
		for _, it in ipairs(popup.items or {}) do snoozeUntil[it.e] = GetTime() + 3600 end
		popup:Hide()
	end)
	popup.lines = {}
	popup:Hide()
end

-- A pop-up can appear right where you're clicking. Ignore clicks on its buttons for a moment
-- so a stray click can't dismiss it before you've seen it.
local guardCount = 0
local function GuardButtons()
	popup.ok:Disable()
	popup.later:Disable()
	guardCount = guardCount + 1
	local g = guardCount
	C_Timer.After(1.5, function()
		if guardCount == g then popup.ok:Enable(); popup.later:Enable() end
	end)
end

local function ShowPopup(list)
	if not db.popups or #list == 0 then return end
	if not popup then CreatePopup() end
	popup.items = list
	local y = -52
	for i, it in ipairs(list) do
		local l = popup.lines[i]
		if not l then
			l = CreateFrame("Frame", nil, popup)
			l:SetSize(340, 22)
			l.icon = l:CreateTexture(nil, "ARTWORK")
			l.icon:SetSize(20, 20)
			l.icon:SetPoint("LEFT", 0, 0)
			l.text = l:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
			l.text:SetPoint("LEFT", l.icon, "RIGHT", 8, 0)
			l.text:SetPoint("RIGHT", 0, 0)
			l.text:SetJustifyH("LEFT")
			popup.lines[i] = l
		end
		l.icon:SetTexture(it.e.icon or 134400)
		l.text:SetText(("|cffffffff%s|r  |cff888888on|r  |cffffd200%s|r%s"):format(it.e.name, it.char,
			it.char == me and "  |cff40ff40(you)|r" or ""))
		l:ClearAllPoints()
		l:SetPoint("TOPLEFT", popup, "TOPLEFT", 22, y)
		l:Show()
		y = y - 24
	end
	for i = #list + 1, #popup.lines do popup.lines[i]:Hide() end
	popup:SetHeight(-y + 46)
	popup:Show()
	GuardButtons()
	if db.sound ~= false then PlaySound(SOUNDKIT and SOUNDKIT.UI_PROFESSIONS_WINDOW_OPEN or 8959, "Master") end
end

local shownThisSession = {} -- [entry] = readyAt already announced this session

-- Ready cooldowns, minus any you've hidden until next login or snoozed.
local function CheckReady(atLogin)
	if not db then return end
	local due, fresh = {}, {}
	for _, it in ipairs(AllReady()) do
		local e = it.e
		local hidden = hiddenUntilLogin[e] == e.readyAt
		local snoozed = snoozeUntil[e] and GetTime() < snoozeUntil[e]
		if not hidden and not snoozed then
			if snoozeUntil[e] then snoozeUntil[e] = nil; shownThisSession[e] = nil end -- snooze is over: show again
			due[#due + 1] = it
			if shownThisSession[e] ~= e.readyAt then fresh[#fresh + 1] = it; shownThisSession[e] = e.readyAt end
		end
	end
	if #fresh > 0 then
		for _, it in ipairs(fresh) do Print(("|cff40ff40ready|r - %s on %s."):format(it.e.name, it.char)) end
		ShowPopup(due)
	end
	if RefreshWindow then RefreshWindow() end
end

------------------------------------------------------------------------
-- Overview window
------------------------------------------------------------------------

local win, rows = nil, {}

local function Row(i)
	local r = rows[i]
	if r then return r end
	r = CreateFrame("Frame", nil, win.child)
	r:SetSize(500, 22)
	r.bg = r:CreateTexture(nil, "BACKGROUND")
	r.bg:SetAllPoints()
	r.icon = r:CreateTexture(nil, "ARTWORK")
	r.icon:SetSize(18, 18)
	r.icon:SetPoint("LEFT", 6, 0)
	r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	r.name:SetPoint("LEFT", r.icon, "RIGHT", 6, 0)
	r.name:SetWidth(200)
	r.name:SetJustifyH("LEFT")
	r.time = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	r.time:SetPoint("LEFT", r.name, "RIGHT", 6, 0)
	r.time:SetWidth(120)
	r.time:SetJustifyH("LEFT")
	r.when = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	r.when:SetPoint("LEFT", r.time, "RIGHT", 4, 0)
	r.when:SetWidth(120)
	r.when:SetJustifyH("LEFT")
	r.del = CreateFrame("Button", nil, r, "UIPanelCloseButton")
	r.del:SetSize(20, 20)
	r.del:SetPoint("RIGHT", -2, 0)
	r.del:SetScript("OnClick", function(self)
		local p = self:GetParent()
		if p.entry then
			db.chars[p.char].cds[p.entry.name] = nil
		elseif p.char then
			db.chars[p.char] = nil
			Print("forgot " .. p.char .. ".")
		end
		RefreshWindow()
	end)
	r.del:SetScript("OnEnter", function(self)
		local p = self:GetParent()
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(p.entry and "Stop tracking this cooldown" or "Forget this character")
		GameTooltip:Show()
	end)
	r.del:SetScript("OnLeave", GameTooltip_Hide)
	rows[i] = r
	return r
end

RefreshWindow = function()
	if not win or not win:IsShown() then return end
	local now = time()
	local chars = {}
	for name in pairs(db.chars) do chars[#chars + 1] = name end
	table.sort(chars, function(a, b) return a == me or (b ~= me and a < b) end)
	local i, y = 0, 0
	for _, char in ipairs(chars) do
		local c = db.chars[char]
		i = i + 1
		local r = Row(i)
		r.entry, r.char = nil, char
		r.icon:Hide()
		local color = RAID_CLASS_COLORS and c.class and RAID_CLASS_COLORS[c.class]
		r.name:SetText((color and ("|c" .. (color.colorStr or "ffffffff")) or "|cffffd200") .. char .. "|r" .. (char == me and "  |cff888888(you)|r" or ""))
		r.time:SetText("")
		r.when:SetText(c.lastSeen and ("seen " .. (now - c.lastSeen < 3600 and "now" or (Fmt(now - c.lastSeen):gsub("|c%x+", ""):gsub("|r", "") .. " ago"))) or "")
		r.bg:SetColorTexture(0.3, 0.25, 0.1, 0.35)
		r.del:Show()
		r:ClearAllPoints()
		r:SetPoint("TOPLEFT", 0, -y)
		r:Show()
		y = y + 23
		local list = {}
		for _, e in pairs(c.cds) do list[#list + 1] = e end
		table.sort(list, function(a, b) return a.readyAt < b.readyAt end)
		if #list == 0 then
			i = i + 1
			local rr = Row(i)
			rr.entry, rr.char = nil, nil
			rr.icon:Hide()
			rr.name:SetText("   |cff888888no cooldowns tracked yet|r")
			rr.time:SetText(""); rr.when:SetText("")
			rr.del:Hide()
			rr.bg:SetColorTexture(1, 1, 1, 0.03)
			rr:ClearAllPoints(); rr:SetPoint("TOPLEFT", 0, -y); rr:Show()
			y = y + 23
		end
		for _, e in ipairs(list) do
			i = i + 1
			local rr = Row(i)
			rr.entry, rr.char = e, char
			rr.icon:SetTexture(e.icon or 134400)
			rr.icon:Show()
			rr.name:SetText(e.name .. (e.prof and ("  |cff888888" .. e.prof .. "|r") or ""))
			rr.time:SetText(Fmt(e.readyAt - now))
			rr.when:SetText(e.readyAt > now and date("%a %I:%M %p", e.readyAt) or "")
			rr.del:Show()
			rr.bg:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.03 or 0.07)
			rr:ClearAllPoints(); rr:SetPoint("TOPLEFT", 0, -y); rr:Show()
			y = y + 23
		end
	end
	for k = i + 1, #rows do rows[k]:Hide() end
	win.child:SetHeight(math.max(1, y))
	win.empty:SetShown(#chars == 0)
	win.popups:SetChecked(db.popups)
end

local function CreateWindow()
	win = CreateFrame("Frame", "CraftCooldownsFrame", UIParent, "BasicFrameTemplateWithInset")
	win:SetSize(540, 380)
	win:SetPoint("CENTER")
	win:SetFrameStrata("HIGH")
	win:SetClampedToScreen(true)
	win:SetMovable(true)
	win:EnableMouse(true)
	win:RegisterForDrag("LeftButton")
	win:SetScript("OnDragStart", win.StartMoving)
	win:SetScript("OnDragStop", win.StopMovingOrSizing)
	if win.TitleText then win.TitleText:SetText("CraftCooldowns - all characters") end
	tinsert(UISpecialFrames, "CraftCooldownsFrame")

	local sf = CreateFrame("ScrollFrame", "CraftCooldownsScroll", win, "UIPanelScrollFrameTemplate")
	sf:SetPoint("TOPLEFT", 12, -30)
	sf:SetPoint("BOTTOMRIGHT", -32, 42)
	win.child = CreateFrame("Frame", nil, sf)
	win.child:SetSize(500, 1)
	sf:SetScrollChild(win.child)
	win.empty = win.child:CreateFontString(nil, "OVERLAY", "GameFontDisable")
	win.empty:SetPoint("TOPLEFT", 8, -10)
	win.empty:SetWidth(470)
	win.empty:SetJustifyH("LEFT")
	win.empty:SetText("Nothing tracked yet.\n\nLog in on each crafter once and open their profession window (or craft a cooldown recipe). After that their cooldowns show here on every character.")

	win.popups = CreateFrame("CheckButton", nil, win, "UICheckButtonTemplate")
	win.popups:SetSize(22, 22)
	win.popups:SetPoint("BOTTOMLEFT", 14, 12)
	for _, k in ipairs({ "Text", "text" }) do
		local t = win.popups[k]
		if type(t) == "table" and t.SetText then t:SetText("") end
	end
	local pl = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	pl:SetPoint("LEFT", win.popups, "RIGHT", 2, 0)
	pl:SetText("Pop up when a cooldown is ready")
	win.popups:SetScript("OnClick", function(self) db.popups = self:GetChecked() and true or false end)

	local scan = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
	scan:SetSize(110, 22)
	scan:SetPoint("BOTTOMRIGHT", -12, 12)
	scan:SetText("Check now")
	scan:SetScript("OnClick", function() LoginScan(); CheckReady(false); RefreshWindow() end)

	win:SetScript("OnShow", RefreshWindow)
	win:Hide()
	-- Keep the countdowns ticking while it's open
	local acc = 0
	win:SetScript("OnUpdate", function(_, el)
		acc = acc + el
		if acc > 15 then acc = 0; RefreshWindow() end
	end)
end

------------------------------------------------------------------------
-- Events & slash
------------------------------------------------------------------------

local pendingItemUse
local ev = CreateFrame("Frame")
-- Some of these events only exist on certain clients; registering a missing one throws an
-- error, so each is registered safely and simply skipped if Forever doesn't have it.
local function Listen(event, unit)
	if unit then
		if not pcall(ev.RegisterUnitEvent, ev, event, unit) then pcall(ev.RegisterEvent, ev, event) end
	else
		pcall(ev.RegisterEvent, ev, event)
	end
end
for _, e in ipairs({ "ADDON_LOADED", "PLAYER_LOGIN", "TRADE_SKILL_SHOW", "TRADE_SKILL_UPDATE",
	"TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_DATA_SOURCE_CHANGED", "SPELL_UPDATE_COOLDOWN", "BAG_UPDATE_COOLDOWN" }) do
	Listen(e)
end
Listen("UNIT_SPELLCAST_SUCCEEDED", "player")
ev:SetScript("OnEvent", function(self, event, arg1, arg2, arg3)
	if event == "ADDON_LOADED" then
		if arg1 ~= ADDON_NAME then return end
		CraftCooldownsDB = CraftCooldownsDB or {}
		db = CraftCooldownsDB
		db.chars = db.chars or {}
		if db.popups == nil then db.popups = true end
		db.minHours = db.minHours or 3
		return
	end
	if not db then return end
	if event == "PLAYER_LOGIN" then
		me = MyName()
		CharData()
		LoginScan()
		-- Give the UI a moment, then show everything that's ready on any character.
		C_Timer.After(6, function() CheckReady(true) end)
		C_Timer.NewTicker(30, function() CheckReady(false) end)
		return
	end
	if not me then return end
	if event == "UNIT_SPELLCAST_SUCCEEDED" then
		if arg1 ~= "player" then return end
		local spellID = arg3
		if type(spellID) == "number" and not IsSecret(spellID) then
			-- Cooldown shows up a moment after the cast
			C_Timer.After(1, function()
				CheckSpell(spellID)
				-- Only read recipes while a profession window is open; closed, it can report stale zeros.
				local pf = ProfessionsFrame or TradeSkillFrame
				if pf and pf:IsShown() then ScanProfession() end
				if pendingItemUse then CheckItem(pendingItemUse); pendingItemUse = nil end
				if win and win:IsShown() then RefreshWindow() end
			end)
		end
	elseif event:find("^TRADE_SKILL") then
		ScanProfession()
		if win and win:IsShown() then RefreshWindow() end
	elseif event == "BAG_UPDATE_COOLDOWN" then
		for _, id in ipairs(KNOWN_ITEMS) do
			if GetItemCount and GetItemCount(id) > 0 then CheckItem(id) end
		end
	end
end)

-- Remember long-cooldown items you use (Salt Shaker and anything else).
if C_Container and C_Container.UseContainerItem then
	hooksecurefunc(C_Container, "UseContainerItem", function(bag, slot)
		local info = C_Container.GetContainerItemInfo(bag, slot)
		if info and info.itemID then
			local id = info.itemID
			C_Timer.After(1, function()
				local rem, dur = ItemRemaining(id)
				if rem and dur and dur >= (db and db.minHours or 3) * 3600 then CheckItem(id) end
			end)
		end
	end)
end

SLASH_CRAFTCOOLDOWNS1 = "/ccd"
SLASH_CRAFTCOOLDOWNS2 = "/craftcd"
SlashCmdList.CRAFTCOOLDOWNS = function(msg)
	msg = strtrim(msg or ""):lower()
	if msg == "" then
		if not win then CreateWindow() end
		win:SetShown(not win:IsShown())
	elseif msg == "popup" then
		db.popups = not db.popups
		Print("ready pop-ups " .. (db.popups and "on." or "off (you'll still get a line in chat)."))
	elseif msg == "sound" then
		db.sound = db.sound == false
		Print("sound " .. (db.sound and "on." or "off."))
	elseif msg == "list" then
		local now = time()
		for char, c in pairs(db.chars) do
			for _, e in pairs(c.cds) do Print(("%s - %s: %s"):format(char, e.name, Fmt(e.readyAt - now))) end
		end
	elseif msg == "test" then
		ShowPopup({ { char = me, e = { name = "Mooncloth", icon = 132889, readyAt = 0 } } })
	elseif msg:match("^min") then
		local h = tonumber(msg:match("^min%s+([%d%.]+)"))
		if h then db.minHours = h; Print(("tracking cooldowns of %g hours or longer."):format(h)) end
	else
		Print("/ccd - all characters' cooldowns   /ccd list   /ccd popup   /ccd sound   /ccd test   /ccd min <hours>")
	end
end

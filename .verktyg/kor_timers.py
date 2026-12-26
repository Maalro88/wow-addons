# Kör addonens timers och event-hanterare i en låtsas-WoW med rimliga värden
# (hälsa, mana, target, namnplattor …) och skriver ut alla fel som uppstår.
# Fångar fel som bara händer medan man spelar (inte bara vid start).
# Kör: python -I .verktyg/kor_timers.py
import sys, io, os
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, 'lupa_pkg'))
from lupa import lua51
root = os.path.dirname(here)
L = lua51.LuaRuntime()
L.execute(r'''
-- universellt objekt: alla metoder finns och returnerar nil (eller sig självt för Create*)
local U = {}
local Umt = {}
Umt.__index = function(t, k)
  -- egna fält (små bokstäver) finns inte förrän de sätts; metoder (Stor bokstav) finns alltid
  if type(k) ~= "string" or not k:find("^[A-Z]") then return nil end
  return function(self, ...)
    if type(k) == "string" and (k:find("^Create") or k:find("^Get.*Texture$")) then return setmetatable({}, Umt) end
    if k == "GetWidth" or k == "GetHeight" then return 100 end
    if k == "GetCenter" then return 500, 400 end
    if k == "GetLeft" or k == "GetBottom" then return 10 end
    if k == "GetTop" or k == "GetRight" then return 200 end
    if k == "GetScale" or k == "GetEffectiveScale" or k == "GetAlpha" then return 1 end
    if k == "GetStringWidth" or k == "GetStringHeight" then return 40 end
    if k == "GetFrameLevel" then return 1 end
    if k == "GetNumPoints" then return 0 end
    if k == "GetVerticalScroll" or k == "GetVerticalScrollRange" then return 0 end
    if k == "GetName" then return nil end
    if k == "IsShown" or k == "IsVisible" then return rawget(self, "_shown") ~= false end
    if k == "Show" then rawset(self, "_shown", true) return end
    if k == "Hide" then rawset(self, "_shown", false) return end
    if k == "GetScript" then return nil end
    if k == "GetText" then return "x" end
    if k == "GetChecked" then return false end
    if k == "GetZoom" then return 2 end
    if k == "GetChildren" or k == "GetRegions" then return end
    return nil
  end
end
function NewObj() return setmetatable({}, Umt) end

TICKERS, AFTERS, EVENTS, SCRIPTS = {}, {}, {}, {}
local frameMt = {}
frameMt.__index = function(t, k)
  if k == "RegisterEvent" then return function(self, e) EVENTS[#EVENTS+1] = { f = self, e = e } end end
  if k == "SetScript" or k == "HookScript" then return function(self, s, fn) if fn then SCRIPTS[#SCRIPTS+1] = { f = self, s = s, fn = fn } end end end
  return Umt.__index(t, k)
end
CreateFrame = function() return setmetatable({}, frameMt) end
C_Timer = {
  NewTicker = function(_, fn) TICKERS[#TICKERS+1] = fn return NewObj() end,
  After = function(_, fn) AFTERS[#AFTERS+1] = fn end,
  NewTimer = function(_, fn) AFTERS[#AFTERS+1] = fn return NewObj() end,
}
local T = 1000
GetTime = function() T = T + 0.1 return T end
time = os.time
date = os.date
debugstack = function() return "" end
geterrorhandler = function() return function() end end
seterrorhandler = function() end
hooksecurefunc = function() end
wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
tinsert, tremove = table.insert, table.remove
strsplit = function(sep, s) local out = {} for p in (s .. sep):gmatch("(.-)%" .. sep) do out[#out+1] = p end return unpack(out) end
strtrim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
strmatch, strfind, strsub, strlower, strupper, format = string.match, string.find, string.sub, string.lower, string.upper, string.format
floor, ceil, abs, min, max = math.floor, math.ceil, math.abs, math.min, math.max
SlashCmdList, StaticPopupDialogs, UISpecialFrames = {}, {}, {}
RAID_CLASS_COLORS = { ROGUE = { r = 1, g = 0.96, b = 0.41 }, PALADIN = { r = 0.96, g = 0.55, b = 0.73 } }
CLASS_ICON_TCOORDS = { ROGUE = { 0, 0.25, 0, 0.25 }, PALADIN = { 0, 0.25, 0.5, 0.75 } }
STANDARD_TEXT_FONT = "font"
NUM_BAG_SLOTS = 4
UIParent = CreateFrame() WorldFrame = CreateFrame() Minimap = CreateFrame() GameTooltip = CreateFrame()
DEFAULT_CHAT_FRAME = { AddMessage = function() end }
-- enheter
local exists = { player = true, target = true, nameplate1 = true, nameplate2 = true, party1 = true }
UnitExists = function(u) return exists[u] or false end
UnitIsUnit = function(a, b) return a == b end
UnitHealth = function() return 80 end
UnitHealthMax = function() return 100 end
UnitPower = function() return 40 end
UnitPowerMax = function() return 100 end
UnitPowerType = function() return 3 end
UnitLevel = function() return 6 end
UnitName = function(u) return u == "player" and "The" or "Mob", nil end
UnitPVPName = function(u) return u == "player" and "The Reminder" or nil end
GetUnitName = function(u) return UnitName(u) end
UnitClass = function() return "Rogue", "ROGUE" end
UnitGUID = function(u) return "Creature-0-1-2-3-299-0000" .. u end
UnitIsPlayer = function(u) return u == "player" or u == "party1" end
UnitCanAttack = function(a, u) return u == "target" or u:find("nameplate") ~= nil end
UnitIsFriend = function(a, u) return not UnitCanAttack(a, u) end
UnitReaction = function() return 2 end
UnitClassification = function() return "normal" end
UnitIsDeadOrGhost = function() return false end
UnitIsDead = function() return false end
UnitAffectingCombat = function() return true end
UnitPlayerControlled = function(u) return u == "player" end
UnitFactionGroup = function(u) return "Alliance" end
UnitCreatureType = function() return "Beast" end
UnitInRange = function() return true, true end
UnitThreatSituation = function() return 1 end
UnitGetIncomingHeals = function() return 10 end
UnitIsPVP = function() return false end
GetPlayerFacing = function() return 1.2 end
GetComboPoints = function() return 3 end
bit = { band = function(a, b) return 0 end, bor = function(a, b) return 0 end, rshift = function(a) return 0 end, lshift = function(a) return 0 end }
GetBindingAction = function() return "" end
IsInRaid = function() return false end
GetCursorPosition = function() return 100, 100 end
GetBindingKey = function() return "SHIFT-N" end
SetOverrideBindingClick = function() end
ClearOverrideBindings = function() end
UnitStat = function() return 0 end
GetNumGroupMembers = function() return 0 end
C_ChatInfo = { RegisterAddonMessagePrefix = function() return true end, SendAddonMessage = function() end }
UnitXP = function() return 100 end
UnitXPMax = function() return 1000 end
GetXPExhaustion = function() return 0 end
GetNumLootItems = function() return 0 end
GetMoney = function() return 1000 end
IsInGuild = function() return false end
IsInGroup = function() return false end
GetZoneText = function() return "Elwynn" end
GetSubZoneText = function() return "" end
GetRealZoneText = GetZoneText
UnitIsTapDenied = function() return false end
SetBinding = function() end
SaveBindings = function() end
GetCurrentBindingSet = function() return 1 end
GetRaidTargetIndex = function() return nil end
IsShiftKeyDown = function() return false end
InCombatLockdown = function() return false end
IsIndoors = function() return false end
CheckInteractDistance = function() return true end
HasAction = function(s) return s <= 3 end
GetActionInfo = function(s) return "spell", 1752 end
IsActionInRange = function() return true end
GetSpellInfo = function(id) return "Sinister Strike", nil, 1, 0, 0, 5, id end
IsSpellInRange = function() return 1 end
GetCVar = function() return "1" end
SetCVar = function() end
SetPortraitTexture = function() end
RegisterUnitWatch = function() end
GetMacroIndexByName = function() return 0 end
GetNumMacros = function() return 0, 0 end
-- "hemliga" värden som Forever ger för andra enheter: går inte att räkna,
-- jämföra eller sätta ihop med text – bara skicka vidare till spelets funktioner
local Smt = {}
local function err() error("attempt to use a secret value", 2) end
Smt.__add, Smt.__sub, Smt.__mul, Smt.__div, Smt.__unm, Smt.__mod, Smt.__pow = err, err, err, err, err, err, err
Smt.__lt, Smt.__le, Smt.__concat, Smt.__len = err, err, err, err
Smt.__index = function() err() end
local function Secret() return setmetatable({ __secret = true }, Smt) end
issecretvalue = function(v) return type(v) == "table" and rawget(v, "__secret") == true end
SECRET_UNITS = os.getenv("SECRETS") == "1"
local function maybe(u, v) if SECRET_UNITS and u ~= "player" then return Secret() end return v end
local _UH, _UHM, _UP, _UPM, _UL, _UN, _UG, _UR = UnitHealth, UnitHealthMax, UnitPower, UnitPowerMax, UnitLevel, UnitName, UnitGUID, UnitReaction
UnitHealth = function(u) return maybe(u, _UH(u)) end
UnitHealthMax = function(u) return maybe(u, _UHM(u)) end
UnitPower = function(u, t) return maybe(u, _UP(u, t)) end
UnitPowerMax = function(u, t) return maybe(u, _UPM(u, t)) end
UnitLevel = function(u) return maybe(u, _UL(u)) end
UnitName = function(u) return maybe(u, (_UN(u))) end
UnitPVPName = function(u) return maybe(u, u == "player" and "The Reminder" or nil) end
GetUnitName = function(u) return UnitName(u) end
UnitGUID = function(u) return maybe(u, _UG(u)) end
UnitReaction = function(a, b) return maybe(a, _UR(a, b)) end
UnitClassification = function(u) return maybe(u, "normal") end
C_NamePlate = { GetNamePlateForUnit = function(u) if u:find("nameplate") or u == "target" then local p = CreateFrame() p.UnitFrame = CreateFrame() return p end end }
C_Map = {
  GetBestMapForUnit = function() return 1429 end,
  GetPlayerMapPosition = function() return { x = 0.5, y = 0.5 } end,
  GetWorldPosFromMapPos = function(m, p) return 0, { x = (p.x or 0.5) * 1000, y = (p.y or 0.5) * 1000 } end,
  HasUserWaypoint = function() return true end,
  GetUserWaypoint = function() return { uiMapID = 1429, position = { x = 0.6, y = 0.4 } } end,
}
CreateVector2D = function(x, y) return { x = x, y = y } end
C_QuestLog = { GetQuestsOnMap = function() return { { questID = 1, x = 0.52, y = 0.48 } } end, IsComplete = function() return true end, GetTitleForQuestID = function() return "A Net Disaster" end }
C_QuestLine = { GetAvailableQuestLines = function() return { { questID = 2, x = 0.55, y = 0.5, questName = "Bottles" } } end, RequestQuestLinesForMap = function() end }
C_Container = { GetContainerNumSlots = function() return 16 end, GetContainerNumFreeSlots = function() return 3 end }
C_UnitAuras = { GetAuraDataByIndex = function(u, i, f) if i == 1 then return { name = "Poison", icon = 1, duration = 12, expirationTime = T + 8, applications = 2 } end end }
C_TooltipInfo = { GetUnitDebuff = function() return { lines = { { leftText = "Poisoned. 7 Nature damage every 3 sec." } } } end }
C_AddOns = { GetAddOnMetadata = function() return "1.0" end }
C_CVar = { GetCVar = function() return "1" end, SetCVar = function() end }
CreateColor = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end
Enum = { PowerType = { ComboPoints = 4 } }
setmetatable(_G, { __index = function(t, k) return nil end })
''')
run = L.eval('''function(src, name, addon, ns)
  local f, err = loadstring(src, name)
  if not f then return "KOMPILERING: " .. err end
  local ok, e = pcall(f, addon, ns)
  return ok and "OK" or ("VID START: " .. tostring(e))
end''')
ns = L.eval('{}')
load_errors = []
for addon in ("ForeverKit",):
    toc = io.open(os.path.join(root, addon, addon + ".toc"), encoding="utf-8").read().splitlines()
    for line in toc:
        line = line.strip()
        if line.endswith(".lua"):
            src = io.open(os.path.join(root, addon, line), "rb").read().decode("utf-8")
            r = run(src, "@" + addon + "/" + line, addon, L.eval('{}'))
            if r != "OK": load_errors.append(addon + "/" + line + ": " + r)
# SavedVariables-tabeller som spelet skulle ladda
L.execute('DropLogDB = DropLogDB or {} FightLogDB = FightLogDB or {}')
drive = L.eval(r'''function()
  local errs, seen = {}, {}
  local function try(label, fn, ...)
    local ok, e = pcall(fn, ...)
    if not ok then
      local key = tostring(e)
      if not seen[key] then seen[key] = true errs[#errs+1] = label .. ": " .. key end
    end
  end
  -- 1) start-events (ADDON_LOADED, PLAYER_LOGIN, PLAYER_ENTERING_WORLD)
  for _, ev in ipairs({ "ADDON_LOADED", "VARIABLES_LOADED", "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD" }) do
    for _, s in ipairs(SCRIPTS) do
      if s.s == "OnEvent" then try("OnEvent " .. ev, s.fn, s.f, ev, ev == "ADDON_LOADED" and "ForeverKit" or nil) end
    end
    for _, s in ipairs(SCRIPTS) do
      if s.s == "OnEvent" then try("OnEvent " .. ev, s.fn, s.f, ev, ev == "ADDON_LOADED" and "ForeverKit" or nil) end
    end
  end
  -- 2) After-timers (kan lägga till fler) och tickers, flera varv
  for round = 1, 4 do
    local a = AFTERS AFTERS = {}
    for _, fn in ipairs(a) do try("C_Timer.After", fn) end
    for i, fn in ipairs(TICKERS) do try("ticker#" .. i, fn) end
  end
  -- 3) vanliga spel-events
  for _, ev in ipairs({ "PLAYER_TARGET_CHANGED", "UNIT_HEALTH", "UNIT_POWER_UPDATE", "PLAYER_REGEN_DISABLED",
      "PLAYER_REGEN_ENABLED", "NAME_PLATE_UNIT_ADDED", "UNIT_AURA", "BAG_UPDATE_DELAYED", "UPDATE_MOUSEOVER_UNIT",
      "UNIT_SPELLCAST_SUCCEEDED", "LOOT_OPENED", "ZONE_CHANGED_NEW_AREA" }) do
    for _, s in ipairs(SCRIPTS) do
      if s.s == "OnEvent" then try("OnEvent " .. ev, s.fn, s.f, ev, "target") end
    end
  end
  for i, fn in ipairs(TICKERS) do try("ticker#" .. i, fn) end
  -- 3b) öppna fönstret: varje sida och inställningskategori
  if SlashCmdList.FIGHTLOG then
    try("slash /fl", SlashCmdList.FIGHTLOG, "")
    for t = 1, 12 do
      FightLogDB.tab = t
      for _, c in ipairs({ "delar", "strid", "ko", "fiender", "halsa", "kompass", "target", "data" }) do
        FightLogDB.setCat = c
        try("sida " .. t .. "/" .. c, function() SlashCmdList.FIGHTLOG("") SlashCmdList.FIGHTLOG("") end)
      end
    end
  end
  -- 3c) steg-för-steg-guiden: alla steg, och att ingen kryssruta saknas
  try("guiden", function()
    local miss, n = FK_SetupMissing()
    if miss ~= "" then error("guiden saknar: " .. miss) end
    for i = 0, n + 1 do FK_ShowSetup(i) end
  end)
  -- 4) OnUpdate-skript
  for _, s in ipairs(SCRIPTS) do
    if s.s == "OnUpdate" then try("OnUpdate", s.fn, s.f, 0.1) end
  end
  return errs
end''')
errs = drive()
for e in load_errors: print("FEL", e)
for i in range(1, len(errs) + 1): print("FEL", errs[i])
print("klart:", len(load_errors) + len(errs), "fel")

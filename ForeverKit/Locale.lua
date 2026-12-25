-- ForeverKit – språk. Engelska är standard; Svenska väljs i fönstret (/fk).
-- Valet sparas som en kontoinställning i spelet (finns redan när filerna laddas,
-- till skillnad från SavedVariables) och i DropLogDB.lang som reserv.
local CVAR = "foreverKitLang"
local lang = "en"
if C_CVar and C_CVar.RegisterCVar then pcall(C_CVar.RegisterCVar, CVAR, "en") end
do
  local ok, v = pcall(function() return C_CVar and C_CVar.GetCVar and C_CVar.GetCVar(CVAR) end)
  if ok and v == "sv" then lang = "sv" end
end
FK_LANG = lang
FK_EN = FK_EN or {}

-- All text i koden är skriven på svenska; FKL ger den engelska versionen
-- när språket är engelska (eller svenskan om det saknas en översättning).
function FKL(s)
  if FK_LANG == "en" and type(s) == "string" then return FK_EN[s] or s end
  return s
end

function FK_SetLanguage(l)
  if l ~= "sv" then l = "en" end
  DropLogDB = DropLogDB or {}
  DropLogDB.lang = l
  if C_CVar and C_CVar.SetCVar then pcall(C_CVar.SetCVar, CVAR, l) end
  ReloadUI()
end

-- Reserv om kontoinställningen inte fungerar: läs språket från sparad data.
local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:SetScript("OnEvent", function(self, _, name)
  if name ~= "ForeverKit" then return end
  self:UnregisterEvent("ADDON_LOADED")
  local saved = DropLogDB and DropLogDB.lang
  if saved and saved ~= FK_LANG then
    FK_LANG = saved
    if C_CVar and C_CVar.SetCVar then pcall(C_CVar.SetCVar, CVAR, saved) end
  end
end)

-- Delar som kan slås av och på (sparas i DropLogDB.mods; allt är på från början)
function FK_On(key)
  local m = DropLogDB and DropLogDB.mods
  return not (m and m[key] == false)
end
function FK_SetOn(key, on)
  DropLogDB = DropLogDB or {}
  DropLogDB.mods = DropLogDB.mods or {}
  DropLogDB.mods[key] = on and true or false
end

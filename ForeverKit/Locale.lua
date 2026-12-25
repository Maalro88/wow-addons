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

-- Omladdning: Forever blockerar ReloadUI() från addons. En säker knapp som kör
-- /reload fungerar (ett klick, eller Enter medan rutan är uppe).
local reloadFrame
function FK_Reload(text)
  if InCombatLockdown() then
    DEFAULT_CHAT_FRAME:AddMessage("|cffff8844ForeverKit:|r " .. (FK_LANG == "sv" and "skriv /reload efter striden." or "type /reload after combat."))
    return
  end
  if not reloadFrame then
    local f = CreateFrame("Frame", "ForeverKitReloadFrame", UIParent, "BackdropTemplate")
    f:SetSize(320, 96)
    f:SetPoint("CENTER", 0, 120)
    f:SetFrameStrata("DIALOG")
    if f.SetBackdrop then
      f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
      f:SetBackdropColor(0.06, 0.06, 0.08, 0.96)
      f:SetBackdropBorderColor(1, 0.53, 0.27, 0.9)
    end
    f.text = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    f.text:SetPoint("TOP", 0, -14)
    f.text:SetWidth(296)
    local b = CreateFrame("Button", "ForeverKitReloadButton", f, "SecureActionButtonTemplate,UIPanelButtonTemplate")
    b:SetSize(140, 24)
    b:SetPoint("BOTTOMLEFT", 16, 14)
    b:SetAttribute("type", "macro")
    b:SetAttribute("macrotext", "/reload")
    b:RegisterForClicks("AnyUp", "AnyDown")
    f.ok = b
    local c = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    c:SetSize(140, 24)
    c:SetPoint("BOTTOMRIGHT", -16, 14)
    c:SetScript("OnClick", function() f:Hide() end)
    f.cancel = c
    f:SetScript("OnShow", function(self)
      if not InCombatLockdown() then SetOverrideBindingClick(self, true, "ENTER", "ForeverKitReloadButton", "LeftButton") end
    end)
    f:SetScript("OnHide", function(self)
      if not InCombatLockdown() then ClearOverrideBindings(self) end
    end)
    reloadFrame = f
  end
  local sv = FK_LANG == "sv"
  reloadFrame.text:SetText((text and (text .. "\n") or "") .. (sv and "Ladda om gränssnittet nu?" or "Reload the interface now?"))
  reloadFrame.ok:SetText(sv and "Ladda om (Enter)" or "Reload (Enter)")
  reloadFrame.cancel:SetText(sv and "Senare" or "Later")
  reloadFrame:Hide()
  reloadFrame:Show()
end

function FK_SetLanguage(l)
  if l ~= "sv" then l = "en" end
  DropLogDB = DropLogDB or {}
  DropLogDB.lang = l
  if C_CVar and C_CVar.SetCVar then pcall(C_CVar.SetCVar, CVAR, l) end
  FK_Reload(l == "sv" and "Språket blir Svenska efter omladdning." or "The language becomes English after reloading.")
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

-- Typsnitt med reserv för andra alfabet: spelarnamn på ryska, koreanska eller
-- kinesiska blev rutor (□□□) med spelets vanliga typsnitt. En "font family"
-- väljer rätt typsnitt per tecken, som spelets egna texter gör.
local families = {}
function FK_SetFont(fs, size, flags)
  flags = flags or ""
  local key = size .. flags
  local fam = families[key]
  if fam == nil then
    fam = false
    if CreateFontFamily then
      local function M(alphabet, file) return { alphabet = alphabet, file = file, height = size, flags = flags } end
      local ok, obj = pcall(CreateFontFamily, "ForeverKitFont" .. size .. flags:gsub("%W", ""), {
        M("roman", STANDARD_TEXT_FONT),
        M("russian", "Fonts\\FRIZQT___CYR.TTF"),
        M("korean", "Fonts\\2002.TTF"),
        M("simplifiedchinese", "Fonts\\ARKai_T.ttf"),
        M("traditionalchinese", "Fonts\\blei00d.TTF"),
      })
      if ok and obj then fam = obj end
    end
    families[key] = fam
  end
  if fam then fs:SetFontObject(fam) else fs:SetFont(STANDARD_TEXT_FONT, size, flags) end
end

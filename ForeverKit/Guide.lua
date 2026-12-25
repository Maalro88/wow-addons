------------------------------------------------------------------------
-- Guide för DropLog + FightLog: öppnas bara när du vill (/fl » Guide, högerklick på KartHUD-knappen, /guide)
-- och med /guide. Sidor till vänster, text till höger.
------------------------------------------------------------------------
local W, H, NAV_W = 640, 460, 150
local Y, G, O, B, GR = "|cffffd133", "|cff66ff77", "|cffff8844", "|cff66ccff", "|cff999999"
local function C(cmd) return "|cffffffff" .. cmd .. "|r" end

-- Versionen av ett addon (nil om det inte finns)
local function Ver(name)
  local get = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
  if not get then return nil end
  local ok, v = pcall(get, name, FKL"Version")
  return ok and v or nil
end

local PAGES = {
  { title = FKL"Välkommen", text = function()
    return Y .. FKL"Välkommen till ForeverKit!|r\n\n" ..
      B .. FKL"DropLog|r loggar vad som droppar och var, vad det är värt och hur många kills du behöver till nästa nivå. Här finns också kart-HUD:en och låsta items.\n\n" ..
      O .. FKL"FightLog|r tittar på dina fights och ger råd: vilken knapp du ska trycka, i vilken ordning, när buffar går ut och när du ska avbryta en caster. Det fungerar för alla klasser.\n\n" ..
      FKL"Klicka på sidorna till vänster för att se vad allt gör och vilka kommandon som finns.\n\n" ..
      GR .. FKL"Guiden öppnas aldrig av sig själv. Du hittar den i|r " .. C("/fl") .. GR .. FKL" (knappen Guide uppe till höger), med högerklick på KartHUD-knappen vid minikartan, eller med|r " .. C("/guide") .. GR .. ".|r"
  end },
  { title = "DropLog", text = function()
    return B .. FKL"DropLog – drops och värde|r\n\n" ..
      FKL"· Håll musen över en mob eller ett item: tooltipen visar drops, droprate, vendor- och AH-pris (med Auctionator) och var det droppar.\n" ..
      FKL"· Rutan vid din target visar vad mobben droppar, värde per kill och hur många kills till nästa nivå. Dra i rutan för att flytta den.\n" ..
      FKL"· Data delas automatiskt med guild och grupp.\n\n" ..
      Y .. "Kommandon|r\n" ..
      C("/droplog") .. " eller " .. C("/dl") .. FKL" – öppna/stäng fönstret\n" ..
      C(FKL"/dl <sök>") .. FKL" – sök på mob, kista/nod eller item\n" ..
      C(FKL"/dl karta <sök>") .. FKL" – visa platserna på världskartan (grön = du, gul = andra)\n" ..
      C(FKL"/dl karta av") .. FKL" – ta bort pinnarna\n" ..
      C(FKL"/dl vag <item>") .. FKL" – kartnål där itemet droppat\n" ..
      C(FKL"/dl ruta") .. " / " .. C(FKL"/dl ruta av") .. " / " .. C(FKL"/dl ruta reset") .. FKL" – target-rutan på, av, tillbaka till sin plats\n" ..
      C(FKL"/dl synk") .. " / " .. C(FKL"/dl synk av") .. " / " .. C(FKL"/dl synk glom") .. FKL" – synk på, av, glöm andras data\n" ..
      C(FKL"/dl reset ja") .. FKL" – radera ALL DropLog-data" ..
      "\n\n" .. Y .. "Chatthistorik|r\n" ..
      FKL"Allt du skriver i chatten sparas, även efter /reload och utloggning. " .. C(FKL"Pil upp/ner") .. FKL" i chattrutan bläddrar bland det du skrivit.\n" ..
      C("/rl") .. FKL" – ladda om (samma som /reload)\n" ..
      C("/chatthistorik") .. FKL" – antal sparade rader · " .. C(FKL"/chatthistorik rensa") .. " · " .. C(FKL"av") .. " · " .. C(FKL"på")
  end },
  { title = FKL"Farm-session", text = function()
    return B .. "Farm-session|r\n\n" ..
      FKL"Mät hur mycket du tjänar per timme: kills, guld, items och XP medan du farmar.\n\n" ..
      Y .. "Kommandon|r\n" ..
      C("/farm") .. FKL" – visa/dölj farm-rutan\n" ..
      C(FKL"/farm start") .. FKL" – starta en ny session\n" ..
      C(FKL"/farm paus") .. " / " .. C(FKL"/farm fortsätt") .. FKL" – pausa och fortsätt\n" ..
      C(FKL"/farm stopp") .. FKL" – avsluta och spara\n" ..
      C(FKL"/farm historik") .. FKL" – dina tidigare sessioner"
  end },
  { title = FKL"Kart-HUD", text = function()
    return B .. "Kart-HUD|r\n\n" ..
      FKL"Minikartan stor mitt på skärmen, genomskinlig, med pilen vid fötterna – så du ser quest-pinnar och noder runt dig utan att titta i hörnet.\n\n" ..
      Y .. "Kommandon|r\n" ..
      C(FKL"Shift + N") .. " eller " .. C("/hud") .. FKL" – visa/dölj (eller knappen vid minikartan)\n" ..
      C(FKL"/hud alfa 0") .. FKL" – bara pinnarna. Högre värde (t.ex. 30) visar terrängen och ört-/malmprickar\n" ..
      C(FKL"/hud storlek 60") .. FKL" – storlek i % av skärmens höjd (30–100)\n" ..
      C(FKL"/hud rotera") .. FKL" – kartan vrids med dig / norr uppåt\n" ..
      C(FKL"/hud pil 11") .. FKL" – hur långt under mitten pilen sitter\n" ..
      C(FKL"/hud områden") .. FKL" – visa/dölj de blå quest-områdena\n" ..
      C(FKL"/hud inne") .. FKL" – av/på: pinnar i en byggnad blir grå när du står utanför, gul-grå om du är inne och pinnen ute\n" ..
      C(FKL"/hud knapp") .. FKL" – flytta tillbaka knappen till minikartan\n\n" ..
      GR .. FKL"Annan tangent: Esc » Key Bindings » AddOns » KartHUD|r"
  end },
  { title = FKL"Väskan", text = function()
    return B .. FKL"Väskan|r\n\n" ..
      Y .. FKL"Låsa items|r\n" ..
      C(FKL"Alt + högerklick") .. FKL" på en sak i väskan – lås den, med ett meddelande om varför (valfritt).\n" ..
      FKL"En låst sak får ett hänglås, en rad i tooltipen, kan inte raderas och kan inte säljas av misstag hos en handlare.\n" ..
      C(FKL"Alt + högerklick") .. FKL" igen – lås upp.\n\n" ..
      Y .. FKL"Full väska|r\n" ..
      FKL"När väskan är full och looten är värd mer markeras de billigaste sakerna (1, 2, 3) med rött – de kan du kasta.\n" ..
      C(FKL"/dl vaska") .. " / " .. C(FKL"/dl vaska av") .. FKL" – slå på/av"
  end },
  { title = "FightLog", text = function()
    return O .. FKL"FightLog – dina fights|r\n\n" ..
      FKL"· Spellrådgivaren tänder den bästa knappen på din actionbar (grön = snabbast, guld = avslutar, lila = håll mobben borta, röd = avbryt).\n" ..
      FKL"· Ordningen räknas ut i förväg från dina knappar, spellbook, gear och talanger – och blir bättre ju mer du slåss.\n" ..
      FKL"· Efter varje fight: en rad i chatten med tid, skada och mana.\n\n" ..
      Y .. "Kommandon|r\n" ..
      C("/fl") .. FKL" – öppna analysen (Tips, Former, Öppningar, Abilities, Spells, Passiva, Fiender, Mana, Byggen)\n" ..
      C(FKL"/fl rad") .. FKL" – slå av/på spellrådgivaren\n" ..
      C(FKL"/fl ko") .. FKL" – slå av/på kö-rutan\n" ..
      C(FKL"/fl flytta") .. FKL" – flytta kö-rutan (och buff-barerna)\n" ..
      C(FKL"/fl tyst") .. FKL" – slå av/på raden i chatten efter varje fight\n" ..
      C(FKL"/fl cd") .. FKL" – visa vad FightLog vet om dina cooldowns\n" ..
      C(FKL"/fl reset ja") .. FKL" – radera alla fights\n\n" ..
      Y .. FKL"Inställningar|r: öppna " .. C("/fl") .. FKL" och klicka på kugghjulet längst till höger bland flikarna. Där slår du av/på allt med en klick."
  end },
  { title = FKL"Kö-ruta & barer", text = function()
    return O .. FKL"Kö-rutan|r (bredvid karaktären)\n\n" ..
      "· " .. Y .. FKL"NÄSTA|r – dina tre nästa knapptryck, med tangent. Grått = när manan räcker.\n" ..
      "· " .. Y .. FKL"GJORT|r – dina senaste attacker med bock om du följde rådet.\n" ..
      "· " .. FKL"|cffff4433AVBRYT!|r – mobben castar (helar sig), använd ditt avbrott.\n" ..
      "· " .. FKL"Prickarna: 1 = nära/melee, 2 = mellan, 3 = max räckvidd. " .. G .. FKL"Grönt|r ok, " .. O .. FKL"orange|r yttersta kanten, |cffff5555rött|r för långt bort. Targetar du en vän visas dina heals och buffar.\n" ..
      FKL"· Påminnelser om buffar som saknas, Seal/Aura (Paladin) och cooldowns att använda.\n\n" ..
      O .. FKL"Hälsa & party|r\n\n" ..
      FKL"Orange båge till vänster om karaktären = hälsa, båge till höger = mana/rage/energy. Spelarram nere till vänster med partyt staplat ovanför (klick = target). Ställ in i " .. C("/fl") .. FKL" » kugghjulet » Hälsa & party.\n\n" ..
      O .. FKL"Kompassbar|r (uppe i mitten)\n\n" ..
      FKL"Visar var din target är: mitten = rakt fram, ut mot kanterna = åt sidan, längst ut = bakom dig. Även fiender som slåss mot dig, väderstreck och din kartnål. Välj vad som visas i " .. C("/fl") .. FKL" » kugghjulet » Kompassbar.\n\n" ..
      O .. FKL"Över fienderna|r (namnplattorna, tangenten V)\n\n" ..
      FKL"Dina kombopoäng (Rogue, Druid i Cat Form) syns som 5 prickar över din target. Dina egna debuffs – gift, DoTs, roots – syns som ikoner med sekunder kvar över varje fiende.\n\n" ..
      O .. "Buff-barer|r\n\n" ..
      FKL"En bar per buff du själv kan sätta. Alla barer är lika långa och fylls från vänster till höger – full röd blinkande bar = " .. Y .. FKL"SÄTT IGEN|r.\n" ..
      C(FKL"Shift + dra") .. FKL" – flytta barerna."
  end },
  { title = FKL"Uppdatera", text = function()
    local v = Ver("ForeverKit") or "?"
    return B .. FKL"Versioner och uppdateringar|r\n\n" ..
      FKL"Du har " .. C("ForeverKit " .. v) .. ".\n\n" ..
      Y .. FKL"Ny version|r\n" ..
      FKL"Enklast: dubbelklicka på " .. C(FKL"Uppdatera addons.bat") .. FKL" (finns i zip-filen) med spelet stängt.\n\n" ..
      FKL"Eller för hand:\n" ..
      FKL"1. Ladda ner zip-filen från " .. C(FKL"github.com/Maalro88/wow-addons") .. FKL" (knappen Code » Download ZIP).\n" ..
      FKL"2. Packa upp den (högerklick » Extrahera alla).\n" ..
      FKL"3. Kopiera mappen " .. C("ForeverKit") .. " till " .. C(FKL"World of Warcraft\\_forever_\\Interface\\AddOns") .. FKL" och ersätt den gamla.\n" ..
      FKL"4. Starta om spelet.\n\n" ..
      FKL"Har någon i din guild eller grupp en nyare version säger ForeverKit till i chatten.\n\n" ..
      GR .. FKL"Dina egna data (drops, fights, låsta saker) sparas i spelets WTF-mapp och rörs aldrig av uppdateringen.|r"
  end },
}

local frame, current

local function ShowPage(i)
  current = i
  local p = PAGES[i]
  frame.heading:SetText(p.title)
  frame.body:SetText(p.text())
  frame.scroll:SetVerticalScroll(0)
  frame.content:SetHeight(frame.body:GetStringHeight() + 20)
  for j, b in ipairs(frame.nav) do
    b.sel:SetShown(j == i)
    b.label:SetTextColor(j == i and 1 or 0.8, j == i and 0.82 or 0.8, j == i and 0.2 or 0.8)
  end
  frame.prev:SetEnabled(i > 1)
  frame.next:SetText(i < #PAGES and FKL"Nästa »" or FKL"Stäng")
end

-- Esc stänger fönstret. (Inte via UISpecialFrames: det smittar spelets egen
-- Esc-hantering så att t.ex. ClearTarget blockeras – "has been blocked"-rutan.)
local function EscCloses(f)
  f:EnableKeyboard(true)
  if not InCombatLockdown() then f:SetPropagateKeyboardInput(true) end
  f:SetScript("OnKeyDown", function(self, key)
    if InCombatLockdown() then return end
    if key == "ESCAPE" then
      self:SetPropagateKeyboardInput(false)
      self:Hide()
    else
      self:SetPropagateKeyboardInput(true)
    end
  end)
  f:HookScript("OnHide", function(self)
    if not InCombatLockdown() then self:SetPropagateKeyboardInput(true) end
  end)
end

local function Create()
  local f = CreateFrame("Frame", "DropLogGuide", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  f:SetSize(W, H)
  f:SetPoint("CENTER")
  f:SetFrameStrata("DIALOG")
  f:SetMovable(true)
  f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", f.StopMovingOrSizing)
  f:SetClampedToScreen(true)
  if f.SetBackdrop then
    f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    f:SetBackdropColor(0.06, 0.06, 0.08, 0.96)
    f:SetBackdropBorderColor(0.3, 0.3, 0.35, 1)
  end
  EscCloses(f)

  local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", 14, -12)
  title:SetText(FKL"|cffff8844ForeverKit|r + |cffff8844FightLog|r  |cffbbbbbb– guide|r")
  local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", 2, 2)

  -- sidor till vänster
  f.nav = {}
  for i, p in ipairs(PAGES) do
    local b = CreateFrame("Button", nil, f)
    b:SetSize(NAV_W - 10, 24)
    b:SetPoint("TOPLEFT", 10, -44 - (i - 1) * 26)
    b.sel = b:CreateTexture(nil, "BACKGROUND")
    b.sel:SetAllPoints()
    b.sel:SetColorTexture(1, 0.82, 0.2, 0.15)
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.08)
    b.label = b:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    b.label:SetPoint("LEFT", 8, 0)
    b.label:SetText(p.title)
    b:SetScript("OnClick", function() ShowPage(i) end)
    f.nav[i] = b
  end
  local line = f:CreateTexture(nil, "ARTWORK")
  line:SetColorTexture(1, 1, 1, 0.1)
  line:SetPoint("TOPLEFT", NAV_W + 4, -40)
  line:SetPoint("BOTTOMLEFT", NAV_W + 4, 44)
  line:SetWidth(1)

  -- text till höger (rullbar)
  f.heading = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  f.heading:SetPoint("TOPLEFT", NAV_W + 18, -44)
  local scroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", NAV_W + 18, -72)
  scroll:SetPoint("BOTTOMRIGHT", -32, 48)
  local content = CreateFrame("Frame", nil, scroll)
  content:SetSize(W - NAV_W - 56, 10)
  scroll:SetScrollChild(content)
  local body = content:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  body:SetPoint("TOPLEFT")
  body:SetWidth(W - NAV_W - 60)
  body:SetJustifyH("LEFT")
  body:SetJustifyV("TOP")
  body:SetSpacing(3)
  f.scroll, f.content, f.body = scroll, content, body

  -- längst ner: visa inte vid start + bläddra
  local cb = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
  cb:SetSize(24, 24)
  cb:SetPoint("BOTTOMLEFT", 10, 12)
  local cbText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  cbText:SetPoint("LEFT", cb, "RIGHT", 2, 0)
  cbText:SetText("")
  cb:Hide()
  cb:SetScript("OnClick", function(self) DropLogDB.guideHide = self:GetChecked() and true or false end)
  f.cb = cb

  f.next = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  f.next:SetSize(100, 24)
  f.next:SetPoint("BOTTOMRIGHT", -12, 12)
  f.next:SetScript("OnClick", function()
    if current < #PAGES then ShowPage(current + 1) else f:Hide() end
  end)
  f.prev = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  f.prev:SetSize(100, 24)
  f.prev:SetPoint("RIGHT", f.next, "LEFT", -6, 0)
  f.prev:SetText(FKL"« Föregående")
  f.prev:SetScript("OnClick", function() if current > 1 then ShowPage(current - 1) end end)
  return f
end

local function ShowGuide(page)
  frame = frame or Create()
  frame.cb:SetChecked(DropLogDB and DropLogDB.guideHide or false)
  ShowPage(page or 1)
  frame:Show()
end
_G.DropLog_ShowGuide = ShowGuide

SLASH_DROPLOGGUIDE1 = "/guide"
SLASH_DROPLOGGUIDE2 = "/dlguide"
SlashCmdList.DROPLOGGUIDE = function()
  if frame and frame:IsShown() then frame:Hide() else ShowGuide() end
end

-- Vid start: visa guiden (om den inte är avstängd). Är den avstängd men en
-- ny version har kommit: bara en rad i chatten.
local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function()
  DropLogDB = DropLogDB or {}
  local ver = Ver("ForeverKit") or ""
  local newVer = DropLogDB.guideVer ~= ver
  DropLogDB.guideVer = ver
  -- inget öppnas av sig självt: guiden finns under /fl (knappen Guide),
  -- högerklick på KartHUD-knappen vid minikartan och /guide
end)

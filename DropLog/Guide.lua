------------------------------------------------------------------------
-- Guide för DropLog + FightLog: visas när spelet startar (går att stänga av)
-- och med /guide. Sidor till vänster, text till höger.
------------------------------------------------------------------------
local W, H, NAV_W = 640, 460, 150
local Y, G, O, B, GR = "|cffffd133", "|cff66ff77", "|cffff8844", "|cff66ccff", "|cff999999"
local function C(cmd) return "|cffffffff" .. cmd .. "|r" end

-- Versionen av ett addon (nil om det inte finns)
local function Ver(name)
  local get = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
  if not get then return nil end
  local ok, v = pcall(get, name, "Version")
  return ok and v or nil
end

local PAGES = {
  { title = "Välkommen", text = function()
    return Y .. "Välkommen till DropLog och FightLog!|r\n\n" ..
      B .. "DropLog|r loggar vad som droppar och var, vad det är värt och hur många kills du behöver till nästa nivå. Här finns också kart-HUD:en och låsta items.\n\n" ..
      O .. "FightLog|r tittar på dina fights och ger råd: vilken knapp du ska trycka, i vilken ordning, när buffar går ut och när du ska avbryta en caster. Det fungerar för alla klasser.\n\n" ..
      "Klicka på sidorna till vänster för att se vad allt gör och vilka kommandon som finns.\n\n" ..
      GR .. "Guiden visas när spelet startar. Vill du inte se den: kryssa i rutan nere till vänster. Du öppnar den när som helst med|r " .. C("/guide") .. GR .. ".|r"
  end },
  { title = "DropLog", text = function()
    return B .. "DropLog – drops och värde|r\n\n" ..
      "· Håll musen över en mob eller ett item: tooltipen visar drops, droprate, vendor- och AH-pris (med Auctionator) och var det droppar.\n" ..
      "· Rutan vid din target visar vad mobben droppar, värde per kill och hur många kills till nästa nivå. Dra i rutan för att flytta den.\n" ..
      "· Data delas automatiskt med guild och grupp.\n\n" ..
      Y .. "Kommandon|r\n" ..
      C("/droplog") .. " eller " .. C("/dl") .. " – öppna/stäng fönstret\n" ..
      C("/dl <sök>") .. " – sök på mob, kista/nod eller item\n" ..
      C("/dl karta <sök>") .. " – visa platserna på världskartan (grön = du, gul = andra)\n" ..
      C("/dl karta av") .. " – ta bort pinnarna\n" ..
      C("/dl vag <item>") .. " – kartnål där itemet droppat\n" ..
      C("/dl ruta") .. " / " .. C("/dl ruta av") .. " / " .. C("/dl ruta reset") .. " – target-rutan på, av, tillbaka till sin plats\n" ..
      C("/dl synk") .. " / " .. C("/dl synk av") .. " / " .. C("/dl synk glom") .. " – synk på, av, glöm andras data\n" ..
      C("/dl reset ja") .. " – radera ALL DropLog-data" ..
      "\n\n" .. Y .. "Chatthistorik|r\n" ..
      "Allt du skriver i chatten sparas, även efter /reload och utloggning. " .. C("Pil upp/ner") .. " i chattrutan bläddrar bland det du skrivit.\n" ..
      C("/rl") .. " – ladda om (samma som /reload)\n" ..
      C("/chatthistorik") .. " – antal sparade rader · " .. C("/chatthistorik rensa") .. " · " .. C("av") .. " · " .. C("på")
  end },
  { title = "Farm-session", text = function()
    return B .. "Farm-session|r\n\n" ..
      "Mät hur mycket du tjänar per timme: kills, guld, items och XP medan du farmar.\n\n" ..
      Y .. "Kommandon|r\n" ..
      C("/farm") .. " – visa/dölj farm-rutan\n" ..
      C("/farm start") .. " – starta en ny session\n" ..
      C("/farm paus") .. " / " .. C("/farm fortsätt") .. " – pausa och fortsätt\n" ..
      C("/farm stopp") .. " – avsluta och spara\n" ..
      C("/farm historik") .. " – dina tidigare sessioner"
  end },
  { title = "Kart-HUD", text = function()
    return B .. "Kart-HUD|r\n\n" ..
      "Minikartan stor mitt på skärmen, genomskinlig, med pilen vid fötterna – så du ser quest-pinnar och noder runt dig utan att titta i hörnet.\n\n" ..
      Y .. "Kommandon|r\n" ..
      C("Shift + N") .. " eller " .. C("/hud") .. " – visa/dölj (eller knappen vid minikartan)\n" ..
      C("/hud alfa 0") .. " – bara pinnarna. Högre värde (t.ex. 30) visar terrängen och ört-/malmprickar\n" ..
      C("/hud storlek 60") .. " – storlek i % av skärmens höjd (30–100)\n" ..
      C("/hud rotera") .. " – kartan vrids med dig / norr uppåt\n" ..
      C("/hud pil 11") .. " – hur långt under mitten pilen sitter\n" ..
      C("/hud områden") .. " – visa/dölj de blå quest-områdena\n" ..
      C("/hud inne") .. " – av/på: pinnar i en byggnad blir grå när du står utanför, gul-grå om du är inne och pinnen ute\n" ..
      C("/hud knapp") .. " – flytta tillbaka knappen till minikartan\n\n" ..
      GR .. "Annan tangent: Esc » Key Bindings » AddOns » KartHUD|r"
  end },
  { title = "Väskan", text = function()
    return B .. "Väskan|r\n\n" ..
      Y .. "Låsa items|r\n" ..
      C("Alt + högerklick") .. " på en sak i väskan – lås den, med ett meddelande om varför (valfritt).\n" ..
      "En låst sak får ett hänglås, en rad i tooltipen, kan inte raderas och kan inte säljas av misstag hos en handlare.\n" ..
      C("Alt + högerklick") .. " igen – lås upp.\n\n" ..
      Y .. "Full väska|r\n" ..
      "När väskan är full och looten är värd mer markeras de billigaste sakerna (1, 2, 3) med rött – de kan du kasta.\n" ..
      C("/dl vaska") .. " / " .. C("/dl vaska av") .. " – slå på/av"
  end },
  { title = "FightLog", text = function()
    return O .. "FightLog – dina fights|r\n\n" ..
      "· Spellrådgivaren tänder den bästa knappen på din actionbar (grön = snabbast, guld = avslutar, lila = håll mobben borta, röd = avbryt).\n" ..
      "· Ordningen räknas ut i förväg från dina knappar, spellbook, gear och talanger – och blir bättre ju mer du slåss.\n" ..
      "· Efter varje fight: en rad i chatten med tid, skada och mana.\n\n" ..
      Y .. "Kommandon|r\n" ..
      C("/fl") .. " – öppna analysen (Tips, Former, Öppningar, Abilities, Spells, Passiva, Fiender, Mana, Byggen)\n" ..
      C("/fl rad") .. " – slå av/på spellrådgivaren\n" ..
      C("/fl ko") .. " – slå av/på kö-rutan\n" ..
      C("/fl flytta") .. " – flytta kö-rutan (och buff-barerna)\n" ..
      C("/fl tyst") .. " – slå av/på raden i chatten efter varje fight\n" ..
      C("/fl cd") .. " – visa vad FightLog vet om dina cooldowns\n" ..
      C("/fl reset ja") .. " – radera alla fights\n\n" ..
      Y .. "Inställningar|r: öppna " .. C("/fl") .. " och klicka på kugghjulet längst till höger bland flikarna. Där slår du av/på allt med en klick."
  end },
  { title = "Kö-ruta & barer", text = function()
    return O .. "Kö-rutan|r (bredvid karaktären)\n\n" ..
      "· " .. Y .. "NÄSTA|r – dina tre nästa knapptryck, med tangent. Grått = när manan räcker.\n" ..
      "· " .. Y .. "GJORT|r – dina senaste attacker med bock om du följde rådet.\n" ..
      "· " .. "|cffff4433AVBRYT!|r – mobben castar (helar sig), använd ditt avbrott.\n" ..
      "· " .. "Prickarna: 1 = nära/melee, 2 = mellan, 3 = max räckvidd. " .. G .. "Grönt|r ok, " .. O .. "orange|r yttersta kanten, |cffff5555rött|r för långt bort. Targetar du en vän visas dina heals och buffar.\n" ..
      "· Påminnelser om buffar som saknas, Seal/Aura (Paladin) och cooldowns att använda.\n\n" ..
      O .. "Hälsa & party|r\n\n" ..
      "Orange båge till vänster om karaktären = hälsa, båge till höger = mana/rage/energy. Spelarram nere till vänster med partyt staplat ovanför (klick = target). Ställ in i " .. C("/fl") .. " » kugghjulet » Hälsa & party.\n\n" ..
      O .. "Kompassbar|r (uppe i mitten)\n\n" ..
      "Visar var din target är: mitten = rakt fram, ut mot kanterna = åt sidan, längst ut = bakom dig. Även fiender som slåss mot dig, väderstreck och din kartnål. Välj vad som visas i " .. C("/fl") .. " » kugghjulet » Kompassbar.\n\n" ..
      O .. "Över fienderna|r (namnplattorna, tangenten V)\n\n" ..
      "Dina kombopoäng (Rogue, Druid i Cat Form) syns som 5 prickar över din target. Dina egna debuffs – gift, DoTs, roots – syns som ikoner med sekunder kvar över varje fiende.\n\n" ..
      O .. "Buff-barer|r\n\n" ..
      "En bar per buff du själv kan sätta. Alla barer är lika långa och fylls från vänster till höger – full röd blinkande bar = " .. Y .. "SÄTT IGEN|r.\n" ..
      C("Shift + dra") .. " – flytta barerna."
  end },
  { title = "Uppdatera", text = function()
    local dl = Ver("DropLog") or "?"
    local fl = Ver("FightLog") or "–"
    return B .. "Versioner och uppdateringar|r\n\n" ..
      "Du har " .. C("DropLog " .. dl) .. " och " .. C("FightLog " .. fl) .. ".\n\n" ..
      Y .. "Ny version|r\n" ..
      "1. Ladda ner zip-filen från " .. C("github.com/Maalro88/wow-addons") .. " (knappen Code » Download ZIP).\n" ..
      "2. Packa upp den (högerklick » Extrahera alla).\n" ..
      "3. Kopiera mapparna " .. C("DropLog") .. " och " .. C("FightLog") .. " till " .. C("World of Warcraft\\_forever_\\Interface\\AddOns") .. " och ersätt de gamla.\n" ..
      "4. Starta om spelet.\n\n" ..
      "Har någon i din guild eller grupp en nyare version säger DropLog till i chatten.\n\n" ..
      GR .. "Dina egna data (drops, fights, låsta saker) sparas i spelets WTF-mapp och rörs aldrig av uppdateringen.|r"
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
  frame.next:SetText(i < #PAGES and "Nästa »" or "Stäng")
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
  title:SetText("|cff66ccffDropLog|r + |cffff8844FightLog|r  |cffbbbbbb– guide|r")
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
  cbText:SetText("Visa inte guiden när spelet startar")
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
  f.prev:SetText("« Föregående")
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
  local ver = (Ver("DropLog") or "") .. "/" .. (Ver("FightLog") or "")
  local newVer = DropLogDB.guideVer ~= ver
  DropLogDB.guideVer = ver
  C_Timer.After(4, function()
    if not DropLogDB.guideHide then
      ShowGuide()
    elseif newVer then
      DEFAULT_CHAT_FRAME:AddMessage("|cff66ccffDropLog|r: ny version (" .. ver:gsub("/", " · FightLog ") ..
        ") – skriv |cffffffff/guide|r för att se vad som finns.")
    end
  end)
end)

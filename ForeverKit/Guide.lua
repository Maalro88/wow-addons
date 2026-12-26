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
  local sb = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  sb:SetSize(140, 24)
  sb:SetPoint("BOTTOMLEFT", 10, 12)
  sb:SetText(FKL"Steg för steg")
  sb:SetScript("OnClick", function() f:Hide() FK_ShowSetup() end)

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

------------------------------------------------------------------------
-- Steg för steg: går igenom varje del och varje kryssruta, med varför man
-- vill ha den och vad som händer. Kryssrutorna är desamma som i Inställningar
-- (hämtas därifrån). Öppnas aldrig av sig själv vid start: bara från /fk
-- (Inställningar, Delar), guiden, eller första gången en ny spelare skriver /fk.
------------------------------------------------------------------------
;(function()
local STEPS = {
  { icon = "INV_Misc_Book_11", title = FKL"Rådgivaren",
    intro = FKL"Hjälper dig att välja rätt knapp i strid. Den trycker aldrig åt dig: du ser förslaget och bestämmer själv.",
    tip = FKL"Syns på dina egna actionbars när du har en fiende som target.",
    items = {
      { "advisor", FKL"Du slipper fundera på vilken attack som är bäst just nu. Bra när du är ny på klassen eller precis lärt dig något nytt." },
      { "interrupt", FKL"En mob som hinner hela sig gör striden mycket längre. Du får se när det är dags att stoppa den." },
      { "priority", FKL"Casters och helare gör mest skada på lång sikt, så de bör dö först när du har flera på dig." },
      { "control", FKL"Står mobben fast på avstånd tar du mindre skada. Gör bara något för klasser som har en rot." },
      { "chat", FKL"Du ser direkt om fighten gick bättre eller sämre än vanligt. Stäng av om du vill ha en lugnare chatt." },
    } },
  { icon = "INV_Misc_PocketWatch_01", title = FKL"Kö-rutan",
    intro = FKL"En liten ruta nära karaktären, så att du kan ha blicken kvar på striden.",
    tip = FKL"Shift+högerklick på rutan öppnar dess inställningar. Där kan du också flytta den.", frame = "FightLogQueue",
    items = {
      { "queue", FKL"Du ser flera attacker i förväg och kan planera, i stället för att bara se nästa knapp." },
      { "rangeOnTarget", FKL"Du slipper titta på två ställen för att veta om du står rätt." },
      { "rangeDots", FKL"Du ser om du når innan du trycker, så du slipper texten om att du är för långt bort." },
    } },
  { icon = "Spell_Nature_Regeneration", title = FKL"Buff-barer",
    intro = FKL"Håller koll på buffarna du själv kan sätta.",
    tip = FKL"Shift+dra flyttar barerna. Hur tidigt du blir påmind väljer du i Inställningar.", frame = "FightLogBuffBars",
    items = {
      { "buffBars", FKL"Det är lätt att missa att en buff gått ut mitt i en strid. En bar syns tydligare än en liten ikon." },
    } },
  { icon = "Ability_Hunter_SniperShot", title = FKL"Namnplattor",
    intro = FKL"Ramarna över huvudena på dem du möter.",
    tip = FKL"Tryck V i spelet om du inte ser några plattor över fienderna.",
    items = {
      { "plateStyle", FKL"Alla ramar ser likadana ut, och du ser snabbt vem som är fiende, neutral och vem du har som target." },
      { "friendPlates", FKL"Du ser hur andra spelare mår, till exempel om du vill heala eller buffa någon. Stäng av om det blir rörigt i städer." },
      { "plates", FKL"Du ser på själva fienden när det är dags att avsluta eller lägga om en debuff." },
    } },
  { icon = "INV_Misc_Bag_08", title = FKL"Bågar och ryggsäck",
    intro = FKL"Din hälsa och resurs som bågar runt karaktären.",
    tip = FKL"Tjocklek, höjd och avstånd ändrar du i Inställningar, Hälsa & party.", frame = "ARCS",
    items = {
      { "arcs", FKL"Du ser hälsan utan att titta ner i hörnet av skärmen." },
      { "arcsAlways", FKL"På om du alltid vill se dem. Av om du vill ha en renare skärm när du bara springer runt.", FKL"På: bågarna syns alltid. Av: bara i strid eller när hälsa eller resurs inte är full." },
      { "arcPredict", FKL"Du kan avgöra om du behöver heala själv, eller om en heal redan är på väg." },
      { "arcBag", FKL"Du ser när väskorna håller på att bli fulla innan du missar loot." },
      { "bagsAtArc", FKL"Allt ligger samlat på ett ställe och du slipper flytta musen till hörnet." },
    } },
  { icon = "INV_Shield_06", title = FKL"Spelar-, party- och target-ram",
    intro = FKL"Ramar i samma stil som resten, i stället för spelets egna.",
    tip = FKL"Shift+dra flyttar varje ram för sig, utanför strid.", frame = "FightLogUnits",
    items = {
      { "unitPanel", FKL"Du har dig själv och partyt samlat, och kan klicka på någon för att till exempel heala." },
      { "targetFrame", FKL"Du ser direkt om targeten är elite, vilken nivå den har och om den är en fiende." },
      { "hideBlizz", FKL"Utan den här får du dubbla ramar. Stäng av om du trivs bättre med spelets egna." },
    } },
  { icon = "INV_Misc_Spyglass_03", title = FKL"Kompassbaren",
    intro = FKL"En bar uppe i mitten som visar åt vilket håll saker finns.",
    tip = FKL"Shift+dra flyttar baren. Shift+högerklick öppnar dess inställningar.", frame = "FightLogCompass",
    items = {
      { "compass", FKL"Du hittar tillbaka till targeten eller questet utan att öppna kartan." },
      { "compassWithHud", FKL"Kartan och kompassen hör ihop när du letar efter något. Då räcker en knapptryckning." },
      { "compassAlways", FKL"Bra om du navigerar mycket. Annars är skärmen renare utan den.", FKL"På: baren syns hela tiden. Av: den visas när du har en target, slåss eller har en kartnål." },
      { "distYards", FKL"Spelets spells anges i yards. Välj meter om det känns naturligare.", FKL"På: avstånd visas i yards. Av: i meter." },
    } },
  { icon = "INV_Misc_Map_01", title = FKL"Vad kompassen visar",
    intro = FKL"Välj bara det du har nytta av, så blir baren lättare att läsa.",
    tip = FKL"Gäller bara när kompassbaren är på.", frame = "FightLogCompass",
    items = {
      { "compass_target", FKL"Du vet alltid åt vilket håll targeten är, även när den är bakom dig." },
      { "compass_names", FKL"Bra när flera mobs står nära varandra. Kan stängas av för en renare bar.", FKL"På: targetens namn står vid baren. Av: bara markören visas." },
      { "compass_arrow", FKL"Du ser både riktning och ungefär hur långt det är." },
      { "compass_enemies", FKL"Du märker om du får en till på dig innan det är för sent." },
      { "compass_quests", FKL"Du kan springa mot questet utan att titta på kartan hela tiden." },
      { "compass_pin", FKL"Sätt en nål på kartan och följ den som en vägvisare." },
      { "compass_dirs", FKL"Bra när någon säger att de är norr om dig.", FKL"På: N, Ö, S och V står på baren. Av: de är borta." },
      { "compass_degrees", FKL"För dig som vill ha exakt riktning. De flesta klarar sig utan." },
    } },
  { icon = "INV_Misc_Coin_01", title = FKL"Drops",
    intro = FKL"Minns vad som droppat, var och hur ofta.",
    tip = FKL"Ju mer du lootar, desto säkrare blir siffrorna.", frame = "DropLogTargetBox",
    items = {
      { "modDrops", FKL"Du ser vad som är värt att farma och vilka mobs som kan droppa det du letar efter." },
      { "modBox", FKL"Du får veta vad mobben kan droppa innan du slåss. Stäng av rutan om du bara vill ha siffrorna i tooltipen." },
    } },
  { icon = "INV_Misc_Map_01", title = FKL"KartHUD",
    intro = FKL"Kartan stor och genomskinlig mitt på skärmen.",
    tip = FKL"Shift+N visar och döljer den. Du kan också klicka på knappen vid minikartan.", frame = "KartHUDButton",
    items = {
      { "modHud", FKL"Du ser quests, örter och malm runt dig medan du springer, utan att titta i hörnet." },
    } },
  { icon = "INV_Misc_Key_03", title = FKL"Låsta items och chatt",
    intro = FKL"Två små hjälpmedel som sparar dig besvär.",
    tip = FKL"Alt+högerklick på en sak i väskan låser den. Gör samma sak igen för att låsa upp.",
    items = {
      { "modLocks", FKL"Skyddar gear, quest-saker och material du vill spara när du säljer snabbt hos en handlare." },
      { "modChat", FKL"Du slipper skriva om samma sak, till exempel när du letar grupp." },
    } },
  { icon = "Ability_Marksmanship", title = FKL"Tab och macron",
    intro = FKL"För dig som vill finslipa. Du klarar dig bra utan att röra något här.",
    tip = FKL"Själva macrona skapar du i Inställningar, Target & macron.",
    items = {
      { "tabCritters", FKL"Bara till nytta om du vill kunna markera små djur. Annars tar Tab lätt en kanin i stället för en fiende." },
      { "macroAuto", FKL"Macron hänger med när du går upp i nivå. Stäng av om du ändrar den för hand, annars skrivs din ändring över." },
    } },
}
local SW, SH = 620, 540
local ROW_W = SW - 60
local f, step = nil, 0
local rows, toggles, order = {}, {}, {}

-- blinkande ram runt delen på skärmen
local mark
local function ShowMark(target)
  if not mark then
    mark = CreateFrame("Frame", nil, UIParent)
    mark:SetFrameStrata("TOOLTIP")
    local function Edge(a, b, w, h)
      local e = mark:CreateTexture(nil, "OVERLAY")
      e:SetColorTexture(1, 0.53, 0.27, 1)
      e:SetPoint(a) e:SetPoint(b)
      if w then e:SetWidth(w) else e:SetHeight(h) end
    end
    Edge("TOPLEFT", "TOPRIGHT", nil, 3)
    Edge("BOTTOMLEFT", "BOTTOMRIGHT", nil, 3)
    Edge("TOPLEFT", "BOTTOMLEFT", 3)
    Edge("TOPRIGHT", "BOTTOMRIGHT", 3)
    mark:SetScript("OnUpdate", function(self) self:SetAlpha(0.55 + 0.45 * math.sin(GetTime() * 6)) end)
  end
  mark:ClearAllPoints()
  local ok = pcall(function()
    mark:SetPoint("TOPLEFT", target, "TOPLEFT", -6, 6)
    mark:SetPoint("BOTTOMRIGHT", target, "BOTTOMRIGHT", 6, -6)
  end)
  mark:SetShown(ok)
  return ok
end

local function StepFrame(s)
  if not s or not s.frame then return nil end
  if s.frame == "ARCS" then return ForeverKitSetupAPI and ForeverKitSetupAPI.arcs() end
  return _G[s.frame]
end

local function Row(i)
  local r = rows[i]
  if r then return r end
  r = CreateFrame("Frame", nil, f.content)
  r:SetWidth(ROW_W)
  r.bg = r:CreateTexture(nil, "BACKGROUND")
  r.bg:SetAllPoints()
  r.bg:SetColorTexture(1, 1, 1, 0.04)
  r.cb = CreateFrame("CheckButton", nil, r, "UICheckButtonTemplate")
  r.cb:SetSize(28, 28)
  r.cb:SetPoint("TOPLEFT", 6, -5)
  r.label = r:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  r.label:SetPoint("TOPLEFT", 40, -11)
  r.why = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  r.what = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  for _, fs in ipairs({ r.label, r.why, r.what }) do
    fs:SetWidth(ROW_W - 54)
    fs:SetJustifyH("LEFT")
    fs:SetSpacing(2)
  end
  r.why:SetPoint("TOPLEFT", r.label, "BOTTOMLEFT", 0, -6)
  r.what:SetPoint("TOPLEFT", r.why, "BOTTOMLEFT", 0, -5)
  rows[i] = r
  return r
end

local Paint
local function FillRow(r, item, y)
  local tg = toggles[item[1]]
  local on = tg.get() and true or false
  r.cb:SetChecked(on)
  r.cb:SetScript("OnClick", function(self)
    tg.set(self:GetChecked() and true or false)
    if ForeverKitSetupAPI then ForeverKitSetupAPI.refresh() end
    Paint(true)
  end)
  -- hela raden är klickbar
  r.label:SetText(tg.label .. (on and FKL"  |cff66ff77på|r" or FKL"  |cff999999av|r"))
  r.why:SetText(item[2] and (FKL"|cffffd133Varför:|r " .. item[2]) or "")
  local what = item[3] or tg.desc
  r.what:SetText(what and (FKL"|cff66ccffVad som händer:|r " .. what) or "")
  local h = 11 + r.label:GetStringHeight() + 6 + r.why:GetStringHeight() + 5 + r.what:GetStringHeight() + 10
  r:SetHeight(h)
  r.cb:SetHitRectInsets(0, -(ROW_W - 40), 0, -(h - 36))
  r:ClearAllPoints()
  r:SetPoint("TOPLEFT", 0, -y)
  r:Show()
  return y + h + 6
end

function Paint(keepScroll)
  local s = STEPS[step]
  local last = #STEPS + 1
  for _, r in ipairs(rows) do r:Hide() end
  local y = 0
  if s then
    f.icon:SetTexture("Interface\\Icons\\" .. s.icon)
    f.title:SetText(s.title)
    f.count:SetText(string.format(FKL"Steg %d av %d", step, #STEPS))
    f.intro:SetText(s.intro .. "\n|cff999999" .. s.tip .. "|r")
    f.body:SetText("")
    local n = 0
    for _, item in ipairs(s.items) do
      if toggles[item[1]] then
        n = n + 1
        y = FillRow(Row(n), item, y)
      end
    end
  elseif step == 0 then
    f.icon:SetTexture("Interface\\Icons\\INV_Misc_Map_01")
    f.title:SetText(FKL"Välkommen till ForeverKit")
    f.count:SetText("")
    f.intro:SetText(FKL"Vi går igenom varje del, en i taget. Du väljer själv vad du vill ha på skärmen.")
    f.body:SetText(FKL"Så fungerar det:\n\n1. Varje steg handlar om en del av ForeverKit.\n2. Under varje kryssruta står varför du kan vilja ha den och vad som händer.\n3. Klicka i eller ur. Ändringen sparas och syns direkt.\n4. Visa var pekar ut delen på skärmen.\n\nInget ändras om du bara bläddrar. Du kan stänga när du vill och öppna igen med /fk, Inställningar, Delar.\n\nForeverKit trycker aldrig på något åt dig.")
    y = f.body:GetStringHeight()
  else
    f.icon:SetTexture("Interface\\Icons\\INV_Misc_Gear_01")
    f.title:SetText(FKL"Klart!")
    f.count:SetText("")
    f.intro:SetText(FKL"Så här ser dina val ut nu. Klicka på Tillbaka om du vill ändra något.")
    local t = {}
    for _, st in ipairs(STEPS) do
      local on, off = {}, {}
      for _, item in ipairs(st.items) do
        local tg = toggles[item[1]]
        if tg then local l = tg.get() and on or off l[#l + 1] = tg.label end
      end
      t[#t + 1] = "|cffffd133" .. st.title .. "|r"
      if #on > 0 then t[#t + 1] = FKL"  |cff66ff77På:|r " .. table.concat(on, ", ") end
      if #off > 0 then t[#t + 1] = FKL"  |cff999999Av:|r |cff999999" .. table.concat(off, ", ") .. "|r" end
    end
    f.body:SetText(table.concat(t, "\n"))
    y = f.body:GetStringHeight()
  end
  f.content:SetHeight(y + 10)
  if not keepScroll then f.scroll:SetVerticalScroll(0) end
  f.bar:SetWidth(math.max(1, (SW - 2) * step / last))
  f.back:SetEnabled(step > 0)
  f.next:SetText(step == 0 and FKL"Börja" or step == last and FKL"Klar" or FKL"Nästa")
  f.show:SetShown(s ~= nil and s.frame ~= nil)
end

local function Create()
  f = CreateFrame("Frame", "ForeverKitSetup", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  f:SetSize(SW, SH)
  f:SetPoint("CENTER")
  f:SetFrameStrata("DIALOG")
  f:SetClampedToScreen(true)
  f:SetMovable(true)
  f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", f.StopMovingOrSizing)
  if f.SetBackdrop then
    f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    f:SetBackdropColor(0.06, 0.06, 0.08, 0.97)
    f:SetBackdropBorderColor(0.3, 0.3, 0.35, 1)
  end
  EscCloses(f)
  CreateFrame("Button", nil, f, "UIPanelCloseButton"):SetPoint("TOPRIGHT", 2, 2)
  f.bar = f:CreateTexture(nil, "ARTWORK")
  f.bar:SetColorTexture(1, 0.53, 0.27, 1)
  f.bar:SetPoint("TOPLEFT", 1, -1)
  f.bar:SetHeight(3)
  f.icon = f:CreateTexture(nil, "ARTWORK")
  f.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  f.icon:SetSize(36, 36)
  f.icon:SetPoint("TOPLEFT", 16, -16)
  f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  f.title:SetPoint("TOPLEFT", 62, -18)
  f.count = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.count:SetPoint("TOPRIGHT", -40, -20)
  f.count:SetTextColor(0.6, 0.6, 0.66)
  f.intro = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.intro:SetPoint("TOPLEFT", 62, -40)
  f.intro:SetWidth(SW - 90)
  f.intro:SetJustifyH("LEFT")
  f.intro:SetSpacing(2)
  f.scroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
  f.scroll:SetPoint("TOPLEFT", 16, -98)
  f.scroll:SetPoint("BOTTOMRIGHT", -34, 48)
  f.content = CreateFrame("Frame", nil, f.scroll)
  f.content:SetSize(ROW_W, 10)
  f.scroll:SetScrollChild(f.content)
  f.body = f.content:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  f.body:SetPoint("TOPLEFT")
  f.body:SetWidth(ROW_W - 10)
  f.body:SetJustifyH("LEFT")
  f.body:SetSpacing(4)
  local function Btn(w, onClick)
    local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    b:SetSize(w, 24)
    b:SetScript("OnClick", onClick)
    return b
  end
  f.next = Btn(110, function()
    if step > #STEPS then f:Hide() return end
    step = step + 1
    Paint()
  end)
  f.next:SetPoint("BOTTOMRIGHT", -12, 12)
  f.back = Btn(110, function() if step > 0 then step = step - 1 Paint() end end)
  f.back:SetPoint("RIGHT", f.next, "LEFT", -6, 0)
  f.back:SetText(FKL"Tillbaka")
  -- Visa var: göm guiden en stund och markera delen på skärmen
  f.show = Btn(130, function()
    local t = StepFrame(STEPS[step])
    if not t or not t:IsVisible() then
      f.hint:SetText(FKL"Syns inte just nu. Den är avstängd eller visas bara vid behov, till exempel i strid eller med en target.")
      return
    end
    if not ShowMark(t) then return end
    f.hint:SetText("")
    f:Hide()
    C_Timer.After(4, function() mark:Hide() f:Show() end)
  end)
  f.show:SetPoint("BOTTOMLEFT", 12, 12)
  f.show:SetText(FKL"Visa var")
  f.hint = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.hint:SetPoint("LEFT", f.show, "RIGHT", 8, 0)
  f.hint:SetWidth(SW - 130 - 226 - 50)
  f.hint:SetJustifyH("LEFT")
  f.next:HookScript("OnClick", function() f.hint:SetText("") end)
  f.back:HookScript("OnClick", function() f.hint:SetText("") end)
  f:Hide()
end

function FK_ShowSetup(at)
  if not ForeverKitSetupAPI then return end
  toggles, order = ForeverKitSetupAPI.toggles()
  if not f then Create() end
  step = at or 0
  f.hint:SetText("")
  Paint()
  f:Show()
end

-- för testet: kryssrutor i Inställningar som guiden saknar
function FK_SetupMissing()
  local have, miss = {}, {}
  for _, s in ipairs(STEPS) do for _, it in ipairs(s.items) do have[it[1]] = true end end
  local tg, ord = ForeverKitSetupAPI.toggles()
  for _, k in ipairs(ord) do if not have[k] then miss[#miss + 1] = k end end
  for k in pairs(have) do if not tg[k] then miss[#miss + 1] = "okänd: " .. k end end
  return table.concat(miss, ", "), #STEPS
end
end)()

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

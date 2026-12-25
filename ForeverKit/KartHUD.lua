-- KartHUD (del av DropLog): minikartan stor och genomskinlig mitt på skärmen.
-- Klick går rakt igenom kartan, så du spelar som vanligt. Örter/malm från
-- Find Herbs/Minerals, quest-pinnar och vägar syns utspridda runt karaktären.
local HUD = {}
_G.KartHUD = HUD

local hudFrame, button
local saved            -- minikartans läge innan HUD:en slogs på
local active = false

local function Print(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cff66ddaaKartHUD:|r " .. tostring(msg))
end

local function Cfg()
  DropLogDB = DropLogDB or {}
  DropLogDB.hud = DropLogDB.hud or {}
  local c = DropLogDB.hud
  c.alpha = c.alpha or 0        -- terrängens synlighet (0–1). 0 = bara pinnarna. Pinnar syns alltid fullt.
  if not c.v3 then              -- äldre standardvärden (50 % / 15 %) » nu bara pinnar
    if c.alpha == 0.5 or c.alpha == 0.15 then c.alpha = 0 end
    c.v2, c.v3 = true, true
  end
  c.size = c.size or 0.6        -- andel av skärmens höjd
  if c.rotate == nil then c.rotate = true end   -- kartan vrids med dig (som FarmHud)
  -- hur långt under skärmens mitt pilen ska sitta (andel av skärmhöjden) – vid fötterna
  c.y = c.y or 0.11
  return c
end


-- Knappar runt minikartan (addon-knappar, zoom, spårning, klocka) göms i HUD-läge.
-- Pinnar (quests, örter, malm …) får vara kvar – det är dem du vill se.
local function ShouldHide(child)
  if not child:IsShown() then return false end
  local name = child.GetName and child:GetName()
  if not name then return false end
  name = name:lower()
  if name:find("pin") then return false end
  return name:find("libdbicon") or name:find("minimap") or name:find("button")
    or name:find("gametime") or name:find("clock") or name:find("tracking")
end

-- Pinnar (quest-ikoner m.m. från addons) flyttas till ett eget lager ovanpå
-- kartan, så att terrängen kan tonas bort medan pinnarna syns fullt.
-- Spelets egna prickar (örter/malm) sitter ihop med terrängen och tonas med den.
local pinLayer, pinTicker

-- Stora ramar (kantringar, kompass, överlägg) är dekoration, inte pinnar
local function IsDecoration(child)
  local w, h = child:GetWidth() or 0, child:GetHeight() or 0
  -- pinnar är små ikoner (~10–30 px); allt större än en tredjedel av den
  -- vanliga minikartan (kantring, kompass, överlägg) räknas som dekoration
  local limit = math.max(40, (saved and saved.w or 140) * 0.3)
  return w > limit or h > limit
end

local function MovePins()
  if not saved then return end
  for _, child in ipairs({ Minimap:GetChildren() }) do
    if not saved.isHidden[child] and not saved.isMoved[child] then
      if IsDecoration(child) then
        if child:IsShown() then
          child:Hide()
          saved.hidden[#saved.hidden + 1] = child
        end
        saved.isHidden[child] = true
      else
        saved.isMoved[child] = true
        saved.moved[#saved.moved + 1] = child
        child:SetParent(pinLayer)   -- ankarpunkten mot Minimap behålls, så platsen stämmer
      end
    end
  end
end

-- Quest-, task- och arkeologiområden ("blobs"): blå kant, prickig ring, fyllnad.
-- Blizzard har inga funktioner för att läsa av värdena, så vi sätter
-- dem till 0 i HUD-läge och tillbaka till fullt synliga efteråt.
local BLOB_SETTERS = {
  "SetQuestBlobRingAlpha", "SetQuestBlobInsideAlpha", "SetQuestBlobOutsideAlpha",
  "SetTaskBlobRingAlpha", "SetTaskBlobInsideAlpha", "SetTaskBlobOutsideAlpha",
  "SetArchBlobRingAlpha", "SetArchBlobInsideAlpha", "SetArchBlobOutsideAlpha",
}
local BLOB_SCALARS = { "SetQuestBlobRingScalar", "SetTaskBlobRingScalar", "SetArchBlobRingScalar" }

local function SetBlobs(visible)
  local a = visible and 1 or 0
  for _, fn in ipairs(BLOB_SETTERS) do
    if Minimap[fn] then pcall(Minimap[fn], Minimap, a) end
  end
  for _, fn in ipairs(BLOB_SCALARS) do
    if Minimap[fn] then pcall(Minimap[fn], Minimap, visible and 1 or 0) end
  end
end

local function Enable()
  if active then return end
  local c = Cfg()
  saved = {
    parent = Minimap:GetParent(), points = {},
    w = Minimap:GetWidth(), h = Minimap:GetHeight(),
    scale = Minimap:GetScale(), alpha = Minimap:GetAlpha(),
    strata = Minimap:GetFrameStrata(), level = Minimap:GetFrameLevel(),
    mouse = Minimap:IsMouseEnabled(), zoom = Minimap:GetZoom(),
    rotate = GetCVar("rotateMinimap"),
    cluster = MinimapCluster and MinimapCluster:IsShown(),
    hidden = {}, isHidden = {}, moved = {}, isMoved = {}, regions = {},
  }
  -- minikartans egna texturer (kant, skugga, kompassring) göms också
  for _, r in ipairs({ Minimap:GetRegions() }) do
    if r:IsShown() then
      r:Hide()
      saved.regions[#saved.regions + 1] = r
    end
  end
  for i = 1, Minimap:GetNumPoints() do saved.points[i] = { Minimap:GetPoint(i) } end
  for _, child in ipairs({ Minimap:GetChildren() }) do
    if ShouldHide(child) then
      child:Hide()
      saved.hidden[#saved.hidden + 1] = child
      saved.isHidden[child] = true
    end
  end

  hudFrame = hudFrame or CreateFrame("Frame", "KartHUDFrame", UIParent)
  hudFrame:SetAllPoints(UIParent)
  hudFrame:SetFrameStrata("BACKGROUND")
  hudFrame:Show()

  local size = UIParent:GetHeight() * c.size
  Minimap:SetParent(hudFrame)
  Minimap:ClearAllPoints()
  Minimap:SetPoint("CENTER", hudFrame, "CENTER", 0, -UIParent:GetHeight() * c.y)   -- pilen vid fötterna
  Minimap:SetScale(1)
  Minimap:SetSize(size, size)
  Minimap:SetAlpha(c.alpha)
  Minimap:SetFrameStrata("BACKGROUND")
  Minimap:EnableMouse(false)            -- klick går igenom till världen
  -- Masken styr vad av terrängen som ritas. Forever verkar strunta i SetAlpha för
  -- terrängen, så på 0 % används en helt genomskinlig mask: ingen terräng alls.
  if c.alpha <= 0 then
    Minimap:SetMaskTexture("Interface\\AddOns\\ForeverKit\\media\\empty")
  else
    Minimap:SetMaskTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask")   -- rund kant
  end
  if c.rotate then SetCVar("rotateMinimap", "1") end
  if MinimapCluster then MinimapCluster:Hide() end   -- den tomma ramen uppe i hörnet
  if not c.areas then SetBlobs(false) end            -- inga blå quest-områden i HUD:en

  -- pinnlagret: samma plats som kartan, men alltid fullt synligt
  pinLayer = pinLayer or CreateFrame("Frame", "KartHUDPins", hudFrame)
  pinLayer:SetParent(hudFrame)
  pinLayer:ClearAllPoints()
  pinLayer:SetAllPoints(Minimap)
  pinLayer:SetFrameStrata("LOW")
  pinLayer:SetAlpha(1)
  pinLayer:Show()
  MovePins()
  -- addons skapar nya pinnar hela tiden (nya quests, noder): flytta upp dem också
  -- Spelet sätter tillbaka quest-områdena (blå linjer) när questloggen ändras
  -- eller du byter zon, så de göms igen varje halvsekund.
  pinTicker = C_Timer.NewTicker(0.5, function()
    MovePins()
    if not Cfg().areas then SetBlobs(false) end
  end)
  -- tvinga minikartan att rita om i nya storleken
  local z = Minimap:GetZoom()
  Minimap:SetZoom(z > 0 and z - 1 or z + 1)
  Minimap:SetZoom(z)

  active = true
  HUD.UpdateButton()
end

local function Disable()
  if not active or not saved then return end
  if pinTicker then pinTicker:Cancel() pinTicker = nil end
  if HUD.ResetPinLook then HUD.ResetPinLook() end
  for _, child in ipairs(saved.moved) do child:SetParent(Minimap) end
  if pinLayer then pinLayer:Hide() end
  Minimap:SetParent(saved.parent)
  Minimap:ClearAllPoints()
  for _, p in ipairs(saved.points) do Minimap:SetPoint(unpack(p)) end
  Minimap:SetScale(saved.scale)
  Minimap:SetSize(saved.w, saved.h)
  Minimap:SetAlpha(saved.alpha)
  Minimap:SetFrameStrata(saved.strata)
  Minimap:SetFrameLevel(saved.level)
  Minimap:EnableMouse(saved.mouse)
  Minimap:SetMaskTexture("Textures\\MinimapMask")
  SetCVar("rotateMinimap", saved.rotate or "0")
  for _, child in ipairs(saved.hidden) do child:Show() end
  for _, r in ipairs(saved.regions) do r:Show() end
  if MinimapCluster and saved.cluster then MinimapCluster:Show() end
  SetBlobs(true)   -- quest-områdena syns igen på vanliga minikartan
  local z = saved.zoom or Minimap:GetZoom()
  Minimap:SetZoom(z > 0 and z - 1 or z + 1)
  Minimap:SetZoom(z)
  if hudFrame then hudFrame:Hide() end
  active = false
  saved = nil
  HUD.UpdateButton()
end

function HUD.Toggle()
  if active then Disable() elseif FK_On("hud") then Enable() end
end
-- slås delen av i menyn: stäng HUD:en och göm knappen vid minikartan
function HUD.SetEnabled(on)
  if not on and active then Disable() end
  if button then button:SetShown(on and true or false) end
end
KartHUD_Toggle = HUD.Toggle   -- för tangentbindningen
function HUD.IsActive() return active end   -- FightLogs kompassbar visas när HUD:en är på

-- Ändra en inställning medan HUD:en är på: slå av och på igen
local function Reapply()
  if active then
    Disable()
    Enable()
  end
end

------------------------------------------------------------------------
-- Knapp vid minikartan (klick = visa/dölj, dra = flytta runt kanten)
------------------------------------------------------------------------
function HUD.UpdateButton()
  if not button then return end
  button.icon:SetDesaturated(not active)
  button.glow:SetShown(active)
end

local function CreateButton()
  local b = CreateFrame("Button", "KartHUDButton", UIParent)
  -- samma utseende som spelets egna runda knappar vid minikartan
  b:SetSize(31, 31)
  b:SetFrameStrata("MEDIUM")
  b:SetFrameLevel(8)
  b:SetMovable(true)
  b:SetClampedToScreen(true)
  b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  b:RegisterForDrag("LeftButton")

  b.glow = b:CreateTexture(nil, "BACKGROUND", nil, -1)
  b.glow:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask")
  b.glow:SetVertexColor(0.4, 0.87, 0.67, 0.7)
  b.glow:SetSize(26, 26)
  b.glow:SetPoint("TOPLEFT", 3, -3)
  local bg = b:CreateTexture(nil, "BACKGROUND")
  bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  bg:SetSize(20, 20)
  bg:SetPoint("TOPLEFT", 7, -5)
  b.icon = b:CreateTexture(nil, "ARTWORK")
  b.icon:SetTexture("Interface\\Icons\\INV_Misc_Map_01")
  b.icon:SetSize(18, 18)
  b.icon:SetPoint("TOPLEFT", 7, -6)
  if b.icon.SetMask then
    b.icon:SetMask("Interface\\CharacterFrame\\TempPortraitAlphaMask")
  else
    b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  end
  local ring = b:CreateTexture(nil, "OVERLAY")
  ring:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  ring:SetSize(53, 53)
  ring:SetPoint("TOPLEFT")
  b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

  -- plats: på minikartans kant (vinkel), som de andra knapparna. Knappen ankras
  -- mot skärmen så den står kvar när HUD:en flyttar kartan till mitten.
  local c = Cfg()
  local function PlaceAtAngle(deg)
    local mx, my = Minimap:GetCenter()
    if not mx then return end
    local s = Minimap:GetEffectiveScale() / UIParent:GetEffectiveScale()
    local r = (Minimap:GetWidth() / 2 + 10) * s
    local a = math.rad(deg)
    b:ClearAllPoints()
    b:SetPoint("CENTER", UIParent, "BOTTOMLEFT", mx * s + math.cos(a) * r, my * s + math.sin(a) * r)
  end
  b.PlaceAtAngle = PlaceAtAngle
  if c.btnAngle then
    PlaceAtAngle(c.btnAngle)
  else
    PlaceAtAngle(225)
  end
  -- dra runt kanten (Shift behövs inte längre, som spelets egna knappar)
  b:SetScript("OnUpdate", nil)
  b.dragUpdate = function(self)
    local mx, my = Minimap:GetCenter()
    local cx, cy = GetCursorPosition()
    local es = Minimap:GetEffectiveScale()
    local deg = math.deg(math.atan2(cy / es - my, cx / es - mx))
    c.btnAngle, c.btnPos = deg, nil
    PlaceAtAngle(deg)
  end

  b:SetScript("OnClick", function(_, mouse)
    if mouse == "RightButton" then
      if _G.DropLog_ShowGuide then _G.DropLog_ShowGuide() end
    else
      HUD.Toggle()
    end
  end)
  b:SetScript("OnDragStart", function(self)
    if HUD.IsActive() then return end           -- kartan står i mitten: vänta tills HUD:en är av
    self:SetScript("OnUpdate", self.dragUpdate)
  end)
  b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  b:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("KartHUD")
    GameTooltip:AddLine(FKL"Klick: stor genomskinlig karta mitt på skärmen", 1, 1, 1)
    GameTooltip:AddLine(FKL"Högerklick: guiden (allt som finns och hur det används)", 1, 1, 1)
    GameTooltip:AddLine(FKL"Dra: flytta knappen runt minikartan", 0.7, 0.7, 0.7)
    GameTooltip:AddLine(FKL"/hud hjälp – genomskinlighet, storlek, rotation", 0.7, 0.7, 0.7)
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  button = b
  HUD.UpdateButton()
end

------------------------------------------------------------------------
-- /hud
------------------------------------------------------------------------
BINDING_HEADER_KARTHUD = "KartHUD (ForeverKit)"
BINDING_NAME_KARTHUD_TOGGLE = FKL"Visa/dölj kart-HUD"

SLASH_KARTHUD1 = "/hud"
SlashCmdList.KARTHUD = function(msg)
  msg = strtrim(msg or ""):lower()
  local cmd, val = msg:match("^(%S+)%s*(%-?%d*)")
  local c = Cfg()
  if cmd == "alfa" or cmd == "alpha" then
    local v = tonumber(val)
    if v then c.alpha = math.max(0, math.min(100, v)) / 100 end
    Print(string.format(FKL"Terrängen: %d%% synlig (pinnarna syns alltid fullt). 0 = bara pinnar.", c.alpha * 100))
    Reapply()
  elseif cmd == "storlek" or cmd == "size" then
    local v = tonumber(val)
    if v then c.size = math.max(30, math.min(100, v)) / 100 end
    Print(string.format(FKL"Storlek: %d%% av skärmens höjd.", c.size * 100))
    Reapply()
  elseif cmd == "rotera" or cmd == "rotate" then
    c.rotate = not c.rotate
    Print(c.rotate and FKL"Kartan vrids med dig i HUD-läge." or FKL"Kartan är fast (norr uppåt) i HUD-läge.")
    Reapply()
  elseif cmd == "pil" or cmd == "y" then
    local v = tonumber(val)
    if v then c.y = math.max(-40, math.min(40, v)) / 100 end
    Print(string.format(FKL"Pilen sitter %d%% av skärmhöjden under mitten. Större tal = längre ner (t.ex. /hud pil 15).", c.y * 100))
    Reapply()
  elseif cmd == "omraden" or cmd == "områden" or cmd == "areas" then
    c.areas = not c.areas
    Print(c.areas and FKL"Quest-områdena (blå kant/ring) visas i HUD:en." or FKL"Quest-områdena döljs i HUD:en – bara pinnar.")
    Reapply()
  elseif cmd == "inne" or cmd == "inomhus" then
    c.indoorShade = c.indoorShade == false
    if c.indoorShade == false and HUD.ResetPinLook then HUD.ResetPinLook() end
    local n = 0
    for _ in pairs(DropLogDB.indoor or {}) do n = n + 1 end
    Print((c.indoorShade ~= false and FKL"Pinnar i byggnader tonas grått när du står utanför." or FKL"Pinnarna visas alltid som vanligt.")
      .. string.format(FKL" (%d platser inlärda)", n))
  elseif cmd == "test" then
    -- Testa varifrån något kommer: växla pinnlagret och terrängen var för sig
    if not active then Print(FKL"Öppna HUD:en först (Shift+N).") return end
    local step = (HUD.testStep or 0) % 3 + 1
    HUD.testStep = step
    if step == 1 then
      pinLayer:Hide()
      Minimap:SetAlpha(c.alpha)
      Print(FKL"Test 1/3: PINNLAGRET DOLT. Syns linjerna fortfarande? Då kommer de från minikartan. Skriv /hud test igen.")
    elseif step == 2 then
      pinLayer:Show()
      Minimap:Hide()
      Print(FKL"Test 2/3: MINIKARTAN DOLD (bara pinnar). Syns linjerna? Då kommer de från en pinne/ett addon. Skriv /hud test igen.")
    else
      Minimap:Show()
      pinLayer:Show()
      Print(FKL"Test 3/3: allt tillbaka som vanligt.")
    end
  elseif cmd == "debug" then
    Print(string.format(FKL"HUD %s · terräng %d%% · minikartans alfa nu %.2f · mask: %s",
      active and FKL"på" or FKL"av", c.alpha * 100, Minimap:GetAlpha(), c.alpha <= 0 and "genomskinlig" or "rund"))
    if saved then
      Print(string.format(FKL"Gömda ramar: %d · lyfta pinnar: %d · gömda texturer: %d",
        #saved.hidden, #saved.moved, #saved.regions))
      for i, ch in ipairs(saved.hidden) do
        if i > 12 then break end
        Print(string.format(FKL"  gömd: %s (%dx%d)", ch:GetName() or FKL"namnlös", ch:GetWidth() or 0, ch:GetHeight() or 0))
      end
    end
    for _, ch in ipairs({ Minimap:GetChildren() }) do
      Print(string.format(FKL"  kvar på kartan: %s (%dx%d) %s", ch:GetName() or FKL"namnlös",
        ch:GetWidth() or 0, ch:GetHeight() or 0, ch:IsShown() and "synlig" or "dold"))
    end
    Print(FKL"Tips: håll musen över en blå linje och skriv /fstack – då syns vilken ram som ritar den.")
  elseif cmd == "knapp" then
    c.btnPos, c.btnAngle = nil, nil
    if button then button:Hide() button = nil end
    CreateButton()
    Print(FKL"Knappen är tillbaka vid minikartan.")
  elseif cmd == "hjalp" or cmd == "hjälp" or cmd == "help" then
    Print(FKL"Shift+N eller /hud – visa/dölj")
    Print(FKL"/hud alfa 0 – bara pinnarna (standard). Högre värde (t.ex. 30) visar terrängen och spelets egna ört-/malmprickar")
    Print(FKL"/hud storlek 60 – storlek i % av skärmens höjd (30–100)")
    Print(FKL"/hud rotera – kartan vrids med dig / norr uppåt")
    Print(FKL"/hud pil 11 – hur långt under mitten pilen sitter (% av skärmhöjden), så den hamnar vid fötterna")
    Print(FKL"/hud områden – visa/dölj de blå quest-områdena i HUD:en (dolda som standard)")
    Print(FKL"/hud inne – av/på: pinnar i byggnader blir grå när du står utanför (lär sig var byggnaderna är när du går in)")
    Print(FKL"/hud knapp – flytta tillbaka knappen till minikartan")
    Print(FKL"Tangent: Esc » Key Bindings » AddOns » KartHUD")
  else
    HUD.Toggle()
  end
end

------------------------------------------------------------------------
-- Inne/ute: pinnar i en byggnad tonas när du står utanför.
-- Spelet säger inte om en pinne ligger inomhus, men det säger om DU är
-- inomhus (IsIndoors). Där du går inomhus/utomhus sparas rutor om 4 yd,
-- så kartan lär sig var byggnaderna finns. En pinnes plats räknas fram
-- från var den sitter på minikartan.
--   samma (båda inne eller båda ute) = gul som vanligt
--   pinnen inne, du ute              = grå
--   pinnen ute, du inne              = gul-grå
------------------------------------------------------------------------
do
  local CELL = 4
  -- minikartans bredd i yards per zoomnivå (0–5)
  local OUT_YD = { 466.67, 400, 333.33, 266.67, 200, 133.33 }
  local IN_YD  = { 300, 240, 180, 120, 80, 50 }

  local function Cells()
    DropLogDB = DropLogDB or {}
    DropLogDB.indoor = DropLogDB.indoor or {}
    return DropLogDB.indoor
  end

  local function PlayerWorld()
    if not (C_Map and C_Map.GetBestMapForUnit and C_Map.GetWorldPosFromMapPos) then return end
    local map = C_Map.GetBestMapForUnit("player")
    local pos = map and C_Map.GetPlayerMapPosition(map, "player")
    if not pos then return end
    local cont, w = C_Map.GetWorldPosFromMapPos(map, pos)
    if not cont or not w then return end
    return cont, w.x, w.y            -- x = norr, y = väster (yards)
  end

  local function Key(cont, x, y)
    return cont .. ":" .. math.floor(x / CELL) .. ":" .. math.floor(y / CELL)
  end

  -- true = inne, false = ute, nil = okänt (tittar även på rutorna runt om)
  local function IndoorAt(cont, x, y)
    local cells = Cells()
    local v = cells[Key(cont, x, y)]
    if v ~= nil then return v end
    local inside, outside = 0, 0
    for dx = -1, 1 do
      for dy = -1, 1 do
        local n = cells[Key(cont, x + dx * CELL, y + dy * CELL)]
        if n == true then inside = inside + 1 elseif n == false then outside = outside + 1 end
      end
    end
    if inside + outside == 0 then return nil end
    return inside > outside
  end

  local function Learn()
    local cont, x, y = PlayerWorld()
    if not cont then return end
    local inside = IsIndoors() and true or false
    Cells()[Key(cont, x, y)] = inside
  end

  local function SetLook(pin, mode)
    if pin.dlLook == mode then return end
    pin.dlLook = mode
    local desat, alpha = 0, 1
    if mode == "grey" then desat, alpha = 1, 0.55
    elseif mode == "half" then desat, alpha = 0.55, 0.85 end
    pin:SetAlpha(alpha)
    for _, r in ipairs({ pin:GetRegions() }) do
      if r.SetDesaturation then pcall(r.SetDesaturation, r, desat)
      elseif r.SetDesaturated then pcall(r.SetDesaturated, r, desat > 0.5) end
    end
  end

  local function ShadePins()
    if not active or not saved or Cfg().indoorShade == false then return end
    local cont, px, py = PlayerWorld()
    local facing = GetPlayerFacing and GetPlayerFacing()
    local meIn = IsIndoors() and true or false
    local mx, my = Minimap:GetCenter()
    if not cont or not mx then return end
    local ms = Minimap:GetEffectiveScale()
    local zoom = (Minimap:GetZoom() or 0) + 1
    local yd = ((meIn and IN_YD or OUT_YD)[zoom] or 300) / Minimap:GetWidth()
    local rotate = GetCVar("rotateMinimap") == "1"
    for _, pin in ipairs(saved.moved) do
      if pin:IsShown() then
        local cx, cy = pin:GetCenter()
        if cx then
          local s = pin:GetEffectiveScale()
          local right = (cx * s - mx * ms) / ms * yd     -- yards åt höger på kartan
          local up    = (cy * s - my * ms) / ms * yd     -- yards uppåt på kartan
          local north, west
          if rotate and facing then
            north = up * math.cos(facing) + right * math.sin(facing)
            west  = up * math.sin(facing) - right * math.cos(facing)
          else
            north, west = up, -right
          end
          local pinIn = IndoorAt(cont, px + north, py + west)
          local mode = "normal"
          if pinIn == true and not meIn then mode = "grey"
          elseif pinIn == false and meIn then mode = "half" end
          SetLook(pin, mode)
        end
      end
    end
  end

  function HUD.ResetPinLook()
    if not saved then return end
    for _, pin in ipairs(saved.moved) do SetLook(pin, "normal") end
  end

  C_Timer.NewTicker(0.5, function()
    Learn()
    if active then ShadePins() end
  end)
end

------------------------------------------------------------------------
-- Start / avslut
------------------------------------------------------------------------
local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("PLAYER_LOGOUT")
ev:SetScript("OnEvent", function(_, event)
  if event == "PLAYER_LOGIN" then
    CreateButton()
    if not FK_On("hud") then HUD.SetEnabled(false) end
    -- Shift+N som tangent, en gång (sedan bestämmer du själv i Key Bindings)
    local c = Cfg()
    -- hade KartHUD Shift+N tidigare men tangenten tappades (t.ex. vid bytet till
    -- ForeverKit, då åtgärden saknades en stund): ta tillbaka den
    if c.keySet and not InCombatLockdown() and GetBindingKey and not GetBindingKey("KARTHUD_TOGGLE") then
      SetBinding("SHIFT-N", "KARTHUD_TOGGLE")
      SaveBindings(GetCurrentBindingSet())
      Print(FKL"Shift+N visar/döljer kart-HUD:en igen.")
    end
    if not c.keySet and not InCombatLockdown() then
      local key = FKL"SHIFT-N"
      local before = GetBindingAction(key)
      if before == "" or before == "KARTHUD_TOGGLE" then
        SetBinding(key, "KARTHUD_TOGGLE")
        SaveBindings(GetCurrentBindingSet())
        Print(FKL"Shift+N visar/döljer kart-HUD:en.")
      else
        Print(string.format(FKL"Shift+N används redan till \"%s\" – välj en tangent i Esc » Key Bindings » AddOns » KartHUD, eller använd knappen vid minikartan.",
          _G["BINDING_NAME_" .. before] or before))
      end
      c.keySet = true
    end
  elseif event == "PLAYER_LOGOUT" then
    -- lägg tillbaka minikartan innan spelet sparar fönsterlägen (och vid /reload)
    Disable()
  end
end)

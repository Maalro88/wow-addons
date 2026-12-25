-- DropLog: loggar loot per källa (mob, kista/nod, fiske) + plats,
-- Forever kan ge "hemliga" värden för andra enheter: de går inte att jämföra eller räkna med
local function SafeV(v) if issecretvalue and issecretvalue(v) then return nil end return v end
-- visar droprate och delar data med guild/grupp som också har DropLog.
local ADDON = ...
local DL = {}
_G.DropLog = DL

local PREFIX = "DropLog"
local PROTO = "2"
local MAX_POINTS = 100        -- sparade platser per item och källa
local RECENT_TTL = 30 * 60    -- sekunder ett lik kommer ihåg vad det gav
local DAMAGED_TTL = 10 * 60
local DELTA_INTERVAL = 120    -- sekunder mellan utskick av ändringar

local db
local damaged = {}            -- [guid] = tid, mobs du/din grupp skadat
local names = {}              -- [guid] = namn (sessionscache)
local lootHandled = false     -- ett lootfönster räknas bara en gång
local lastCast                -- { name, t } senaste "Mining"/"Opening"-mål
local lastLoot                -- { keys, t } källor i senaste lootfönster (för pengar)
local itemIndexDirty = true
local itemIndex = {}          -- [itemID] = { [key] = true }
local queue = {}              -- addon-meddelanden att skicka
local replied = {}            -- [avsändare] = true, fått full data av oss

local KIND_LABEL = { mob = "", obj = " |cff88aa88[kista/nod]|r", fish = " |cff6699cc[fiske]|r" }

local function Print(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cffff8844ForeverKit:|r " .. tostring(msg))
end

------------------------------------------------------------------------
-- Hjälpfunktioner
------------------------------------------------------------------------
-- Källnyckel: "m<npcID>" mob, "g<objectID>" kista/nod, "f<mapID>" fiske
local function KeyFromGUID(guid)
  if not guid or (issecretvalue and issecretvalue(guid)) or type(guid) ~= "string" then return end
  local kind, _, _, _, _, id = strsplit("-", guid)
  if kind == "Creature" or kind == "Vehicle" then
    return "m" .. id, "mob", tonumber(id)
  elseif kind == "GameObject" then
    return "g" .. id, "obj", tonumber(id)
  end
end

local function PlayerPos()
  local mapID = C_Map.GetBestMapForUnit("player")
  if not mapID then return end
  local pos = C_Map.GetPlayerMapPosition(mapID, "player")
  if pos then
    local x, y = pos:GetXY()
    return mapID, math.floor(x * 1000 + 0.5) / 10, math.floor(y * 1000 + 0.5) / 10
  end
  return mapID
end

local mapNameCache = {}
local function MapName(mapID)
  if not mapID then return "?" end
  if mapNameCache[mapID] == nil then
    local info = C_Map.GetMapInfo(mapID)
    mapNameCache[mapID] = info and info.name or (FKL"Karta " .. mapID)
  end
  return mapNameCache[mapID]
end

local function IsPlaceholder(name)
  return not name or name:find("^NPC ") or name:find("^Objekt ")
end

local function GetSrc(key, kind, name)
  local s = db.src[key]
  if not s then
    s = { name = name, kind = kind, kills = 0, opened = 0, zones = {}, items = {}, gather = {} }
    db.src[key] = s
  end
  if name and IsPlaceholder(s.name) then s.name = name end
  return s
end

local function Denom(s)
  return math.max(s.kills or 0, s.opened or 0)
end

local function ItemLabel(itemID, rec)
  if rec and rec.link then return rec.link end
  local name = C_Item.GetItemNameByID and C_Item.GetItemNameByID(itemID)
  if not name and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(itemID) end
  return name or ("item:" .. itemID)
end

local function Pct(n, d)
  if not d or d == 0 then return "?" end
  return string.format("%.1f%%", n / d * 100)
end

------------------------------------------------------------------------
-- Priser: vendor (spelet) och auktion (Auctionator om det finns)
------------------------------------------------------------------------
local function VendorPrice(itemID)
  local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local sell = select(11, getInfo(itemID))
  return sell or 0
end

local function AuctionPrice(itemID)
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  if not api or not api.GetAuctionPriceByItemID then return end
  local ok, price = pcall(api.GetAuctionPriceByItemID, "DropLog", itemID)
  if ok then return price end
end

-- Det bästa du kan få för ett exemplar (sälj till vendor om AH är lägre)
local function BestPrice(itemID)
  return math.max(VendorPrice(itemID), AuctionPrice(itemID) or 0)
end

local function Money(copper)
  copper = math.floor((copper or 0) + 0.5)
  if GetCoinTextureString then return GetCoinTextureString(copper) end
  local g, s, c = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
  if g > 0 then return string.format(FKL"%dg %ds", g, s) end
  if s > 0 then return string.format(FKL"%ds %dc", s, c) end
  return c .. "c"
end

local function PriceText(itemID)
  local v, ah = VendorPrice(itemID), AuctionPrice(itemID)
  local parts = {}
  if v > 0 then parts[#parts + 1] = "v " .. Money(v) end
  if ah then parts[#parts + 1] = "ah " .. Money(ah) end
  if #parts == 0 then return "" end
  return "  |cff999999" .. table.concat(parts, "  ") .. "|r"
end

local function MarkDirty(key)
  db.dirty[key] = true
  itemIndexDirty = true
end

------------------------------------------------------------------------
-- Döda mobs
-- Forever låter inte addons läsa stridsloggen. Kills räknas i stället när
-- en mob du slagits mot (target, nameplate, hotlista) dör, när du får XP
-- från en död target, och som sista utväg när du lootar ett nytt lik.
------------------------------------------------------------------------
local killed = {}   -- [guid] = tid, redan räknade (en mob räknas bara en gång)

-- Räkna en kill. Returnerar true om den var ny.
function DL.CountKill(guid, name, skipNote)
  if not guid or killed[guid] then return false end
  local key, kind = KeyFromGUID(guid)
  if kind ~= "mob" then return false end
  killed[guid] = GetTime()
  damaged[guid] = nil
  name = name or names[guid]
  local s = GetSrc(key, kind, name)
  s.kills = s.kills + 1
  if not skipNote then DL.NoteKill(key, name) end
  DL.SessionKill(key, s.name)
  local mapID, x, y = PlayerPos()
  if mapID then
    s.zones[mapID] = (s.zones[mapID] or 0) + 1
    s.last = { mapID, x, y }
  end
  MarkDirty(key)
  if DL.box and DL.box:IsShown() and UnitGUID("target") == guid then DL.UpdateTargetBox() end
  return true
end

-- En fientlig mob som du (eller gruppen) slåss mot just nu
local function MarkEngaged(unit)
  if not unit or not UnitExists(unit) or UnitIsPlayer(unit) then return end
  if not UnitCanAttack("player", unit) or UnitIsDead(unit) then return end
  if UnitIsTapDenied and UnitIsTapDenied(unit) then return end   -- någon annans mob
  local guid = UnitGUID(unit)
  local _, kind = KeyFromGUID(guid)
  if kind ~= "mob" then return end
  if UnitAffectingCombat("player") or UnitAffectingCombat(unit) then
    damaged[guid] = GetTime()
    names[guid] = SafeV(UnitName(unit))
  end
end
DL.MarkEngaged = MarkEngaged

local function CheckDeath(unit)
  if not unit or not UnitExists(unit) or not UnitIsDead(unit) then return end
  local guid = UnitGUID(unit)
  if damaged[guid] and not (UnitIsTapDenied and UnitIsTapDenied(unit)) then
    DL.CountKill(guid, SafeV(UnitName(unit)))
  end
end
DL.CheckDeath = CheckDeath

-- Om stridsloggen ändå skulle vara läsbar: använd den också
local MINE_OR_GROUP = bit.bor(
  COMBATLOG_OBJECT_AFFILIATION_MINE,
  COMBATLOG_OBJECT_AFFILIATION_PARTY,
  COMBATLOG_OBJECT_AFFILIATION_RAID)

local function OnCombatLog()
  local ok, _, sub, _, _, _, srcFlags, _, dstGUID, dstName = pcall(CombatLogGetCurrentEventInfo)
  if not ok or type(sub) ~= "string" then return end
  if sub == "UNIT_DIED" or sub == "PARTY_KILL" then
    if damaged[dstGUID] then DL.CountKill(dstGUID, dstName) end
  elseif srcFlags and bit.band(srcFlags, MINE_OR_GROUP) ~= 0
      and (sub == "SWING_DAMAGE" or sub:find("_DAMAGE$")) then
    local _, kind = KeyFromGUID(dstGUID)
    if kind == "mob" then
      damaged[dstGUID] = GetTime()
      if dstName then names[dstGUID] = dstName end
    end
  end
end

------------------------------------------------------------------------
-- Erfarenhet (XP) per kill
------------------------------------------------------------------------
-- XP mäts direkt på XP-mätaren (UnitXP före/efter) och paras ihop med
-- mobben som just dog. Fungerar oberoende av språk och chattformat.
local recentKills = {}   -- { key, t }, senaste dödade
local xpState            -- XP-läget vid förra uppdateringen
local pendingGain        -- XP som kom innan vi visste vilken mob det var

local function SnapshotXP()
  xpState = { xp = UnitXP("player"), max = UnitXPMax("player"),
    lvl = UnitLevel("player"), exh = GetXPExhaustion() or 0 }
end

local function RecordXP(key, base, lvl)
  local s = key and db.src[key]
  if not s then return end
  s.xp = s.xp or {}
  local x = s.xp[lvl] or { sum = 0, n = 0 }
  x.sum, x.n = x.sum + base, x.n + 1
  s.xp[lvl] = x
  if DL.box and DL.box:IsShown() then DL.UpdateTargetBox() end
end

-- Anropas när en mob dör (stridsloggen) eller när ett nytt lik lootas
function DL.NoteKill(key)
  if pendingGain and GetTime() - pendingGain.t < 10 then
    RecordXP(key, pendingGain.base, pendingGain.lvl)
    pendingGain = nil
    return
  end
  table.insert(recentKills, 1, { key = key, t = GetTime() })
  if #recentKills > 10 then table.remove(recentKills) end
end

local function OnXPUpdate()
  if not xpState then SnapshotXP() return end
  local before = xpState
  local cur, lvl = UnitXP("player"), UnitLevel("player")
  SnapshotXP()
  local gained
  if lvl == before.lvl then
    gained = cur - before.xp
  elseif lvl == before.lvl + 1 then
    gained = (before.max - before.xp) + cur      -- levlade på denna kill
  end
  if not gained or gained <= 0 then return end
  DL.SessionXP(gained)

  -- Ta bort vilobonusen: utvilad ger dubbelt, max så mycket vila som fanns
  local base = gained
  if before.exh > 0 then base = math.max(gained / 2, gained - before.exh) end

  -- Vilken mob? 1) nyss död enligt stridsloggen 2) din döda target
  local now = GetTime()
  local k = recentKills[1]
  if k and now - k.t < 3 then
    table.remove(recentKills, 1)
    RecordXP(k.key, base, before.lvl)
    return
  end
  if UnitExists("target") and UnitIsDead("target") and not UnitIsPlayer("target") then
    local guid = UnitGUID("target")
    local key, kind = KeyFromGUID(guid)
    if kind == "mob" then
      DL.CountKill(guid, SafeV(UnitName("target")), true)   -- XP från den = din kill
      RecordXP(key, base, before.lvl)
      return
    end
  end
  -- 3) vänta på nästa kill/loot (t.ex. quest-XP hamnar aldrig här: den löper ut)
  pendingGain = { base = base, t = now, lvl = before.lvl }
end

-- Snitt-XP per kill för din nuvarande nivå (eller närmast lägre nivå som finns)
local function XPPerKill(own)
  if not own or not own.xp then return end
  local lvl = UnitLevel("player")
  for l = lvl, math.max(1, lvl - 5), -1 do
    local x = own.xp[l]
    if x and x.n > 0 then return x.sum / x.n, l end
  end
end

local function AtMaxLevel()
  local max = (GetMaxLevelForPlayerExpansion and GetMaxLevelForPlayerExpansion())
    or (GetMaxPlayerLevel and GetMaxPlayerLevel()) or 60
  return UnitLevel("player") >= max
end

-- Kills som behövs till nästa nivå. Utvilad: dubbel XP tills vilan tar slut.
local function KillsToLevel(xpPerKill)
  if not xpPerKill or xpPerKill <= 0 then return end
  local need = UnitXPMax("player") - UnitXP("player")
  local rested = GetXPExhaustion() or 0
  local kills = 0
  if rested > 0 then
    local restedKills = math.min(math.floor(rested / xpPerKill), math.ceil(need / (2 * xpPerKill)))
    kills = restedKills
    need = need - restedKills * 2 * xpPerKill
  end
  if need > 0 then kills = kills + math.ceil(need / xpPerKill) end
  return kills
end

-- Text: "Döda ~25 till nivå 9 · 46 XP/kill"
local function XPText(own)
  if AtMaxLevel() then return end
  local nextLvl = UnitLevel("player") + 1
  local xp, fromLvl = XPPerKill(own)
  if not xp then
    return string.format(FKL"%d XP kvar till nivå %d · döda en så räknas antalet ut",
      UnitXPMax("player") - UnitXP("player"), nextLvl)
  end
  if xp < 1 then return FKL"Ger ingen XP" end
  local kills = KillsToLevel(xp)
  local note = fromLvl ~= UnitLevel("player") and string.format(FKL" |cff999999(XP från nivå %d)|r", fromLvl) or ""
  return string.format(FKL"Döda |cffffffff~%d|r till nivå %d · %d XP/kill%s",
    kills, nextLvl, math.floor(xp + 0.5), note)
end

local function CharXPText()
  if AtMaxLevel() then return end
  local cur, max = UnitXP("player"), UnitXPMax("player")
  if max == 0 then return end
  local rested = GetXPExhaustion() or 0
  local restedText = rested > 0 and string.format(" · utvilad %d", rested) or ""
  return string.format(FKL"Nivå %d: %d / %d XP (%d%%) · %d kvar%s",
    UnitLevel("player"), cur, max, math.floor(cur / max * 100), max - cur, restedText)
end

------------------------------------------------------------------------
-- Loot
------------------------------------------------------------------------
local function ItemIDFromLink(link)
  return link and tonumber(link:match("item:(%d+)"))
end

local function NameFor(guid, kind, id)
  if kind == "mob" then
    if names[guid] then return names[guid] end
    if SafeV(UnitGUID("target")) == guid then return SafeV(UnitName("target")) end
    if SafeV(UnitGUID("mouseover")) == guid then return SafeV(UnitName("mouseover")) end
    return "NPC " .. id
  end
  if lastCast and GetTime() - lastCast.t < 15 then return lastCast.name end
  return FKL"Objekt " .. id
end

local function RecordDrop(s, itemID, qty, link, mapID, x, y)
  local rec = s.items[itemID]
  if not rec then
    rec = { n = 0, q = 0, pts = {} }
    s.items[itemID] = rec
  end
  rec.n = rec.n + 1
  rec.q = rec.q + qty
  if link then rec.link = link end
  DL.SessionItem(itemID, qty, link or rec.link)
  if mapID then
    table.insert(rec.pts, { mapID, x, y, time() })
    if #rec.pts > MAX_POINTS then table.remove(rec.pts, 1) end
  end
end

-- Läs lootfönstret: { [guid] = { [itemID] = { qty, link } } }
local function ReadLootWindow()
  local sources = {}
  for slot = 1, GetNumLootItems() do
    local link = GetLootSlotLink(slot)
    local itemID = ItemIDFromLink(link)
    local src = GetLootSourceInfo and { GetLootSourceInfo(slot) } or {}
    if #src == 0 and UnitExists("target") and UnitIsDead("target") then
      local _, _, q = GetLootSlotInfo(slot)
      src = { UnitGUID("target"), q or 1 }
    end
    for i = 1, #src, 2 do
      local guid, qty = src[i], src[i + 1] or 1
      if KeyFromGUID(guid) then
        sources[guid] = sources[guid] or {}
        if itemID then
          local c = sources[guid][itemID]
          if c then c[1] = c[1] + qty else sources[guid][itemID] = { qty, link } end
        end
      end
    end
  end
  return sources
end

local function OnFishing(mapID, x, y)
  if not mapID then return end
  local key = "f" .. mapID
  local s = GetSrc(key, "fish", FKL"Fiske: " .. MapName(mapID))
  s.opened = s.opened + 1
  lastLoot = { keys = { key }, t = GetTime() }
  s.last = { mapID, x, y }
  for slot = 1, GetNumLootItems() do
    local link = GetLootSlotLink(slot)
    local itemID = ItemIDFromLink(link)
    if itemID then
      local _, _, q = GetLootSlotInfo(slot)
      RecordDrop(s, itemID, q or 1, link, mapID, x, y)
    end
  end
  MarkDirty(key)
end

local function OnLoot()
  if lootHandled then return end
  lootHandled = true
  local mapID, x, y = PlayerPos()
  if IsFishingLoot and IsFishingLoot() then
    OnFishing(mapID, x, y)
    return
  end

  local now = time()
  local moneyKeys = {}
  lastLoot = { keys = moneyKeys, t = GetTime() }
  for guid, items in pairs(ReadLootWindow()) do
    local key, kind, id = KeyFromGUID(guid)
    local s = GetSrc(key, kind, NameFor(guid, kind, id))
    if mapID then s.last = { mapID, x, y } end
    if kind == "obj" then
      -- Kistor/noder: varje lootfönster är en öppning
      s.opened = s.opened + 1
      moneyKeys[#moneyKeys + 1] = key
      if mapID then s.zones[mapID] = (s.zones[mapID] or 0) + 1 end
      for itemID, c in pairs(items) do RecordDrop(s, itemID, c[1], c[2], mapID, x, y) end
    else
      local recent = db.recent[guid]
      if not recent then
        -- Första gången liket öppnas: riktig drop
        recent = { t = now, items = {} }
        db.recent[guid] = recent
        s.opened = s.opened + 1
        -- Ett lik du får loota är din kill (fångar även missade dödsfall)
        local isNew = DL.CountKill(guid, s.name, not pendingGain)
        if not isNew and pendingGain then DL.NoteKill(key) end
        moneyKeys[#moneyKeys + 1] = key
        for itemID, c in pairs(items) do
          RecordDrop(s, itemID, c[1], c[2], mapID, x, y)
          recent.items[itemID] = true
        end
      else
        -- Liket öppnat igen: nya items = flåning/samling
        for itemID, c in pairs(items) do
          if not recent.items[itemID] then
            recent.items[itemID] = true
            local g = s.gather[itemID] or { n = 0, q = 0 }
            g.n, g.q = g.n + 1, g.q + c[1]
            g.link = c[2] or g.link
            DL.SessionItem(itemID, c[1], g.link)
            s.gather[itemID] = g
          end
        end
      end
    end
    MarkDirty(key)
  end
  if DL.frame and DL.frame:IsShown() then DL.Refresh() end
  if db.mapFilter and WorldMapFrame and WorldMapFrame:IsShown() then DL.RefreshMapPins() end
  if DL.box and DL.box:IsShown() then DL.UpdateTargetBox() end
end

-- "You loot 1 Silver, 5 Copper" / "Your share of the loot is ..." (lokaliserat via globaler)
local function ParseCoins(msg)
  local function amount(fmt)
    if not fmt then return 0 end
    return tonumber(msg:match((fmt:gsub("%%d", "(%%d+)")))) or 0
  end
  return amount(GOLD_AMOUNT) * 10000 + amount(SILVER_AMOUNT) * 100 + amount(COPPER_AMOUNT)
end

local function OnMoneyLoot(msg)
  local copper = ParseCoins(msg)
  if copper <= 0 then return end
  DL.SessionMoney(copper)
  if not lastLoot or GetTime() - lastLoot.t > 5 or #lastLoot.keys == 0 then return end
  local share = copper / #lastLoot.keys
  for _, key in ipairs(lastLoot.keys) do
    local s = db.src[key]
    if s then
      s.money = (s.money or 0) + share
      MarkDirty(key)
    end
  end
  lastLoot.keys = {}   -- samma pengar ska inte räknas två gånger
end

local function Prune()
  local now, t = time(), GetTime()
  for guid, r in pairs(db.recent) do
    if now - r.t > RECENT_TTL then db.recent[guid] = nil end
  end
  for guid, ts in pairs(damaged) do
    if t - ts > DAMAGED_TTL then damaged[guid] = nil end
  end
  for guid, ts in pairs(killed) do
    if t - ts > DAMAGED_TTL then killed[guid] = nil end
  end
end

------------------------------------------------------------------------
-- Full väska: märk ut de billigaste sakerna när looten är värd mer
------------------------------------------------------------------------
local BAG_MARKS = 3
local bagHi = { active = false, marks = {} }
local hiButtons = {}

-- Alla synliga väskknappar: ["bag:slot"] = knapp (nya och gamla väskfönster)
local function BagButtons()
  local map = {}
  local box = _G.ContainerFrameContainer
  local frames = {}
  for _, f in ipairs(box and box.ContainerFrames or {}) do frames[#frames + 1] = f end
  if _G.ContainerFrameCombinedBags then frames[#frames + 1] = _G.ContainerFrameCombinedBags end
  for _, f in ipairs(frames) do
    if f:IsShown() and f.EnumerateValidItems then
      for _, b in f:EnumerateValidItems() do
        if b.GetBagID then map[b:GetBagID() .. ":" .. b:GetID()] = b end
      end
    end
  end
  for n = 1, (NUM_CONTAINER_FRAMES or 13) do
    local f = _G["ContainerFrame" .. n]
    if f and f:IsShown() and not f.EnumerateValidItems and f:GetName() then
      local bag = f:GetID()
      for i = 1, tonumber(f.size) or 36 do
        local b = _G[f:GetName() .. FKL"Item" .. i]
        if not b then break end
        map[bag .. ":" .. b:GetID()] = b
      end
    end
  end
  return map
end

local function GetHi(b)
  if not b.dlHi then
    local w = b:GetWidth()
    local t = b:CreateTexture(nil, "OVERLAY", nil, 7)
    t:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
    t:SetBlendMode("ADD")
    t:SetVertexColor(1, 0.15, 0.15)
    t:SetSize(w * 1.9, w * 1.9)
    t:SetPoint("CENTER")
    local fs = b:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
    fs:SetPoint("TOPLEFT", 3, -3)
    fs:SetTextColor(1, 0.3, 0.3)
    b.dlHi, b.dlRank = t, fs
  end
  return b.dlHi, b.dlRank
end

local function ApplyBagHighlights()
  for _, b in ipairs(hiButtons) do
    b.dlHi:Hide()
    b.dlRank:Hide()
    b.dlMark = nil
  end
  wipe(hiButtons)
  if not bagHi.active then return end
  local buttons = BagButtons()
  for _, m in ipairs(bagHi.marks) do
    local b = buttons[m.bag .. ":" .. m.slot]
    if b then
      local t, fs = GetHi(b)
      t:Show()
      fs:SetText(m.rank)
      fs:Show()
      b.dlMark = m
      hiButtons[#hiButtons + 1] = b
    end
  end
end

-- Fria platser i vanliga väskor (inte t.ex. örtväskor)
local function FreeSlots()
  local free = 0
  for bag = 0, NUM_BAG_SLOTS or 4 do
    local f, family = C_Container.GetContainerNumFreeSlots(bag)
    if (family or 0) == 0 then free = free + (f or 0) end
  end
  return free
end

-- Vad är en plats i väskan värd? nil = rör inte (questsaker, nycklar, hearthstone)
local function BagSlotValue(bag, slot)
  local info = C_Container.GetContainerItemInfo(bag, slot)
  if not info or not info.itemID then return end
  if db.locks and db.locks[info.itemID] then return end   -- låst: föreslå aldrig att kasta
  local q = C_Container.GetContainerItemQuestInfo and C_Container.GetContainerItemQuestInfo(bag, slot)
  if q and (q.isQuestItem or q.questID) then return end
  local vendor = VendorPrice(info.itemID)
  local ah = (not info.isBound) and AuctionPrice(info.itemID) or nil
  if (vendor == 0 or info.hasNoValue) and not ah then return end
  return math.max(vendor, ah or 0) * (info.stackCount or 1), info.hyperlink
end

function DL.CheckBags()
  if not db or not db.bagHelp then return end
  if FreeSlots() > 0 then
    if bagHi.active then
      bagHi.active = false
      ApplyBagHighlights()
    end
    return
  end

  -- Det mest värdefulla som ligger kvar i lootfönstret (eller förra gången)
  local bestLoot, bestLink = 0, nil
  if GetNumLootItems() > 0 then
    for slot = 1, GetNumLootItems() do
      local link = GetLootSlotLink(slot)
      local id = ItemIDFromLink(link)
      if id then
        local _, _, q = GetLootSlotInfo(slot)
        local v = BestPrice(id) * (q or 1)
        if v > bestLoot then bestLoot, bestLink = v, link end
      end
    end
  elseif bagHi.active then
    bestLoot, bestLink = bagHi.bestLoot, bagHi.bestLink
  end
  if bestLoot <= 0 then return end

  local cands = {}
  for bag = 0, NUM_BAG_SLOTS or 4 do
    local _, family = C_Container.GetContainerNumFreeSlots(bag)
    if (family or 0) == 0 then
      for slot = 1, C_Container.GetContainerNumSlots(bag) do
        local v, link = BagSlotValue(bag, slot)
        if v and v < bestLoot then
          cands[#cands + 1] = { bag = bag, slot = slot, value = v, link = link }
        end
      end
    end
  end
  table.sort(cands, function(a, b) return a.value < b.value end)

  local marks = {}
  for i = 1, math.min(BAG_MARKS, #cands) do
    cands[i].rank = i
    marks[i] = cands[i]
  end
  local isNew = not bagHi.active or bagHi.bestLink ~= bestLink
  bagHi = { active = #marks > 0, marks = marks, bestLoot = bestLoot, bestLink = bestLink, t = GetTime() }
  ApplyBagHighlights()

  if bagHi.active and isNew then
    local parts = {}
    for _, m in ipairs(marks) do
      parts[#parts + 1] = string.format("%d) %s %s", m.rank, m.link or "?", Money(m.value))
    end
    Print(string.format(FKL"Väskan är full. %s i looten är värd %s. Billigast att kasta: %s",
      bestLink or "?", Money(bestLoot), table.concat(parts, "  ")))
  end
end

-- Rad i tooltipen på en markerad sak i väskan
function DL.AddDiscardLine(tt)
  local owner = tt.GetOwner and tt:GetOwner()
  local m = owner and owner.dlMark
  if not m or not bagHi.active then return end
  tt:AddLine(string.format(FKL"|cffff5555DropLog: förslag att kasta #%d|r – värd %s, looten %s",
    m.rank, Money(m.value), Money(bagHi.bestLoot)), 1, 1, 1, true)
  tt:Show()
end

-- Håll markeringarna på plats när väskor öppnas/stängs; släpp efter 2 min
local function TickBagHighlights()
  if not bagHi.active then return end
  if GetTime() - bagHi.t > 120 then bagHi.active = false end
  ApplyBagHighlights()
end

------------------------------------------------------------------------
-- Låsta items: Alt + högerklick på en sak i väskan låser/låser upp den,
-- med ett meddelande om varför. Låsta saker får ett lås-märke, en rad i
-- tooltipen, föreslås aldrig att kasta, går inte att radera, och hos en
-- handlare ligger en sköld över dem så att de inte kan säljas av misstag.
-- Låset sitter på sorten (itemID), så det följer med när du flyttar saken.
------------------------------------------------------------------------
local merchantOpen = false
local LOCK_ICON = "Interface\\Buttons\\LockButton-Locked-Up"

local function LockOf(itemID) return FK_On("locks") and itemID and db.locks and db.locks[itemID] end
DL.LockOf = LockOf

local function SlotItemID(bag, slot)
  local info = C_Container.GetContainerItemInfo(bag, slot)
  return info and info.itemID, info and info.hyperlink
end

StaticPopupDialogs["DROPLOG_LOCK"] = {
  text = FKL"Lås %s\n\nVarför? (valfritt, visas i tooltipen)",
  button1 = FKL"Lås",
  button2 = FKL"Avbryt",
  hasEditBox = true,
  maxLetters = 120,
  OnAccept = function(self, data)
    local eb = (self.GetEditBox and self:GetEditBox()) or self.editBox or self.EditBox
    local msg = eb and eb:GetText() or ""
    db.locks = db.locks or {}
    db.locks[data.id] = { msg = (msg ~= "" and msg or nil), t = time() }
    Print(string.format(FKL"Låste %s%s", data.link or "?", msg ~= "" and (" – " .. msg) or ""))
    DL.RefreshLocks()
  end,
  EditBoxOnEnterPressed = function(self)
    local p = self:GetParent()
    local b1 = (p.GetButton1 and p:GetButton1()) or p.button1
    if b1 then b1:Click() end
  end,
  EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
  timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}

function DL.ToggleLock(bag, slot)
  local id, link = SlotItemID(bag, slot)
  if not id then return end
  if LockOf(id) then
    db.locks[id] = nil
    Print(FKL"Låste upp " .. (link or "?"))
    DL.RefreshLocks()
  else
    StaticPopup_Show("DROPLOG_LOCK", link or "?", nil, { id = id, link = link })
  end
end

-- Sköld över en låst sak hos handlaren: fångar klicket så den inte säljs
local function GetShield(b)
  if b.dlShield then return b.dlShield end
  local s = CreateFrame("Button", nil, b)
  s:SetAllPoints()
  s:SetFrameLevel(b:GetFrameLevel() + 10)
  s:RegisterForClicks("AnyUp")
  s.tex = s:CreateTexture(nil, "OVERLAY")
  s.tex:SetAllPoints()
  s.tex:SetColorTexture(0, 0, 0, 0.35)
  s:SetScript("OnClick", function(self, button)
    local bag, slot = self.bag, self.slot
    if button == "RightButton" and IsAltKeyDown() then DL.ToggleLock(bag, slot) return end
    local lock = LockOf(SlotItemID(bag, slot))
    Print(FKL"Låst – säljs inte" .. (lock and lock.msg and (": " .. lock.msg) or "") ..
      FKL". |cffaaaaaaAlt + högerklick låser upp.|r")
  end)
  s:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetBagItem(self.bag, self.slot)
    GameTooltip:Show()
  end)
  s:SetScript("OnLeave", function() GameTooltip:Hide() end)
  b.dlShield = s
  return s
end

-- Lås-märken på knapparna + klick-krok (Alt + högerklick) på nya knappar
function DL_RefreshLocksSafe() if DL.RefreshLocks then DL.RefreshLocks() end end
function DL.RefreshLocks()
  if not db then return end
  for key, b in pairs(BagButtons()) do
    if not b.dlLockHook then
      b.dlLockHook = true
      b:HookScript("OnClick", function(self, button)
        if button == "RightButton" and IsAltKeyDown() and not CursorHasItem() then
          local bag = self.GetBagID and self:GetBagID() or (self:GetParent() and self:GetParent():GetID())
          DL.ToggleLock(bag, self:GetID())
        end
      end)
    end
    local bag, slot = key:match("^(%-?%d+):(%d+)$")
    bag, slot = tonumber(bag), tonumber(slot)
    local locked = LockOf((SlotItemID(bag, slot)))
    if locked and not b.dlLockIcon then
      local t = b:CreateTexture(nil, "OVERLAY", nil, 6)
      t:SetTexture(LOCK_ICON)
      t:SetSize(16, 16)
      t:SetPoint("BOTTOMLEFT", 0, 0)
      b.dlLockIcon = t
    end
    if b.dlLockIcon then b.dlLockIcon:SetShown(locked and true or false) end
    -- skölden bara hos handlaren (och aldrig i strid – knapparna är skyddade då)
    if locked and merchantOpen and not InCombatLockdown() then
      local s = GetShield(b)
      s.bag, s.slot = bag, slot
      s:Show()
    elseif b.dlShield and not InCombatLockdown() then
      b.dlShield:Hide()
    end
  end
end

function DL.SetMerchantOpen(on)
  merchantOpen = on
  DL.RefreshLocks()
end

-- Radera: stoppa "Vill du förstöra ..."-rutan för låsta saker
local DELETE_POPUPS = { DELETE_ITEM = true, DELETE_GOOD_ITEM = true, DELETE_QUEST_ITEM = true, DELETE_GOOD_QUEST_ITEM = true }
hooksecurefunc("StaticPopup_Show", function(which)
  if not db or not DELETE_POPUPS[which] then return end
  local kind, id, link = GetCursorInfo()
  local lock = kind == "item" and LockOf(id)
  if not lock then return end
  StaticPopup_Hide(which)
  ClearCursor()   -- saken går tillbaka till sin plats
  Print(string.format(FKL"|cffff5555%s är låst och raderas inte|r%s. |cffaaaaaaAlt + högerklick i väskan låser upp.|r",
    link or FKL"Saken", lock.msg and (" – " .. lock.msg) or ""))
end)

-- Rad i tooltipen
function DL.AddLockLine(tt, itemID)
  local lock = LockOf(itemID)
  if not lock then return end
  tt:AddLine("|T" .. LOCK_ICON .. FKL":14:14|t |cffffd133Låst|r" .. (lock.msg and ("|cffffffff: " .. lock.msg .. "|r") or ""), 1, 1, 1, true)
  tt:AddLine(FKL"|cff888888Alt + högerklick i väskan låser upp|r")
  tt:Show()
end

------------------------------------------------------------------------
-- Synk med andra (guild + grupp)
------------------------------------------------------------------------
local function Channels()
  local t = {}
  if IsInGuild() then t[#t + 1] = "GUILD" end
  if IsInRaid() then t[#t + 1] = "RAID" elseif IsInGroup() then t[#t + 1] = "PARTY" end
  return t
end

local function Queue(msg, chan, target)
  if #queue < 5000 then queue[#queue + 1] = { msg = msg, chan = chan, target = target, tries = 0 } end
end

local function Clean(str)
  return (tostring(str or ""):gsub("[%^|,:]", ""))
end

-- Egen data för en källa som meddelanden (bara egna siffror skickas)
local function EncodeSrc(key, s)
  local last = s.last or {}
  local cur = table.concat({ "D", key, s.kind, Clean(s.name), s.kills or 0, s.opened or 0,
    last[1] or "", last[2] or "", last[3] or "", math.floor(s.money or 0) }, "^") .. "^"
  local msgs, empty = {}, true
  for itemID, rec in pairs(s.items) do
    local tok = itemID .. ":" .. rec.n .. ":" .. rec.q
    if #cur + #tok + 1 > 250 then
      msgs[#msgs + 1] = cur
      cur, empty = "I^" .. key .. "^", true
    end
    cur = cur .. (empty and "" or ",") .. tok
    empty = false
  end
  msgs[#msgs + 1] = cur
  return msgs
end

local function QueueSrc(key, chan, target)
  local s = db.src[key]
  if not s then return end
  for _, m in ipairs(EncodeSrc(key, s)) do Queue(m, chan, target) end
end

local function SendAllTo(target)
  for key in pairs(db.src) do QueueSrc(key, "WHISPER", target) end
end

local function SendDeltas()
  if not db.sync or not next(db.dirty) then return end
  local chans = Channels()
  for key in pairs(db.dirty) do
    for _, chan in ipairs(chans) do QueueSrc(key, chan) end
  end
  wipe(db.dirty)
end

------------------------------------------------------------------------
-- Versionskoll: hälsningen bär med dina versioner av DropLog och FightLog.
-- Har någon i guild/grupp en nyare version får du veta det i chatten.
------------------------------------------------------------------------
local function AddonVersion(name)
  local get = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
  local ok, v = pcall(get, name, FKL"Version")
  return ok and v or nil
end

-- "0.17.3" > "0.9.0"? jämför siffra för siffra
local function NewerVersion(a, b)
  if not a or not b then return false end
  local pa, pb = { strsplit(".", a) }, { strsplit(".", b) }
  for i = 1, math.max(#pa, #pb) do
    local x, y = tonumber(pa[i]) or 0, tonumber(pb[i]) or 0
    if x ~= y then return x > y end
  end
  return false
end

local function HelloMsg()
  return "H^" .. PROTO .. "^" .. (AddonVersion("ForeverKit") or "") .. "^" .. (AddonVersion("ForeverKit") or "")
end

local told = {}
local function CheckVersions(sender, dlv, flv)
  -- båda fälten bär ForeverKits version (äldre versioner skickade DropLog/FightLog: de är alltid äldre)
  for name, theirs in pairs({ ForeverKit = dlv }) do
    local mine = AddonVersion(name)
    if theirs and theirs ~= "" and NewerVersion(theirs, mine or "0") and not told[name .. theirs] then
      told[name .. theirs] = true
      Print(string.format(FKL"|cffffd133Ny version av %s finns: %s|r (du har %s, %s har den). " ..
        FKL"Ladda ner den från |cffffffffgithub.com/Maalro88/wow-addons|r (Code » Download ZIP) och lägg mappen ForeverKit i AddOns.", name, theirs, mine or "ingen", Ambiguate(sender, "none")))
    end
  end
end

local function SendHello()
  if not db.sync then return end
  for _, chan in ipairs(Channels()) do Queue(HelloMsg(), chan) end
end

local function PumpQueue()
  local item = queue[1]
  if not item then return end
  local r = C_ChatInfo.SendAddonMessage(PREFIX, item.msg, item.chan, item.target)
  if r == nil or r == true or r == 0 then
    table.remove(queue, 1)
  else
    item.tries = item.tries + 1
    if item.tries > 30 then table.remove(queue, 1) end
  end
end

local function ParseItems(str, into)
  for id, n, q in tostring(str or ""):gmatch("(%d+):(%d+):(%d+)") do
    into[tonumber(id)] = { n = tonumber(n), q = tonumber(q) }
  end
end

local function OnAddonMessage(prefix, msg, _, sender)
  if prefix ~= PREFIX or not db.sync then return end
  local short = Ambiguate(sender, "none")
  if short == UnitName("player") then return end
  local p = { strsplit("^", msg) }
  if p[1] == "H" then
    CheckVersions(sender, p[3], p[4])
    if not replied[sender] then
      replied[sender] = true
      C_Timer.After(math.random(2, 10), function()
        SendAllTo(sender)
        Queue(HelloMsg(), "WHISPER", sender)   -- be om deras data tillbaka (+ våra versioner)
      end)
    end
  elseif p[1] == "D" and p[2] then
    local peer = db.peers[short] or { src = {} }
    db.peers[short] = peer
    peer.t = time()
    local m = tonumber(p[7])
    local rec = { name = p[4], kind = p[3], k = tonumber(p[5]) or 0, o = tonumber(p[6]) or 0,
      money = tonumber(p[10]) or 0, items = {} }
    if m then rec.last = { m, tonumber(p[8]), tonumber(p[9]) } end
    ParseItems(p[11], rec.items)
    peer.src[p[2]] = rec
    itemIndexDirty = true
  elseif p[1] == "I" and p[2] then
    local peer = db.peers[short]
    local rec = peer and peer.src[p[2]]
    if rec then ParseItems(p[3], rec.items) itemIndexDirty = true end
  end
end

------------------------------------------------------------------------
-- Statistik (egen + andras)
------------------------------------------------------------------------
-- Returnerar egen källa och sammanslagen { name, kind, kills, opened, items, players, last }
local function Stats(key)
  local own = db.src[key]
  local all = { kills = 0, opened = 0, money = 0, items = {}, players = 0 }
  if own then
    all.name, all.kind, all.last = own.name, own.kind, own.last
    all.kills, all.opened, all.players = own.kills, own.opened, 1
    all.money = own.money or 0
    for id, rec in pairs(own.items) do all.items[id] = { n = rec.n, q = rec.q, link = rec.link } end
  end
  for _, peer in pairs(db.peers) do
    local r = peer.src[key]
    if r then
      all.players = all.players + 1
      all.kills, all.opened = all.kills + r.k, all.opened + r.o
      all.money = all.money + (r.money or 0)
      if IsPlaceholder(all.name) then all.name = r.name end
      all.kind = all.kind or r.kind
      all.last = all.last or r.last
      for id, rec in pairs(r.items) do
        local a = all.items[id]
        if a then a.n, a.q = a.n + rec.n, a.q + rec.q
        else all.items[id] = { n = rec.n, q = rec.q } end
      end
    end
  end
  return own, all
end

local function SortedItems(all)
  local list, d = {}, Denom(all)
  for itemID, rec in pairs(all.items) do
    list[#list + 1] = { id = itemID, rec = rec, rate = d > 0 and rec.n / d or 0 }
  end
  table.sort(list, function(a, b) return a.rate > b.rate end)
  return list
end

-- Förväntat värde per kill/öppning: (pengar + items × bästa pris) / antal
local function ValuePer(all)
  local d = Denom(all)
  if d == 0 then return 0, 0 end
  local items = 0
  for itemID, rec in pairs(all.items) do
    items = items + rec.q * BestPrice(itemID)
  end
  local coins = all.money / d
  return items / d + coins, coins
end

local function AllKeys()
  local keys = {}
  for key in pairs(db.src) do keys[key] = true end
  for _, peer in pairs(db.peers) do
    for key in pairs(peer.src) do keys[key] = true end
  end
  return keys
end

local function BuildItemIndex()
  if not itemIndexDirty then return end
  wipe(itemIndex)
  local function add(key, items)
    for itemID in pairs(items) do
      itemIndex[itemID] = itemIndex[itemID] or {}
      itemIndex[itemID][key] = true
    end
  end
  for key, s in pairs(db.src) do add(key, s.items) end
  for _, peer in pairs(db.peers) do
    for key, r in pairs(peer.src) do add(key, r.items) end
  end
  itemIndexDirty = false
end

local function TopZone(own, all)
  local best, bestN
  if own then
    for mapID, n in pairs(own.zones) do
      if not bestN or n > bestN then best, bestN = mapID, n end
    end
  end
  return best or (all.last and all.last[1])
end

local function OwnPart(own, itemID)
  if not own then return "" end
  local d = Denom(own)
  local rec = own.items[itemID]
  return string.format(" |cff999999· du %s (%d/%d)|r", Pct(rec and rec.n or 0, d), rec and rec.n or 0, d)
end

-- Delad data: droprate och värde räknas på allas kills, men antal kills och
-- drops visas bara för dina egna – ingen ser hur mycket någon annan dödat.
local function KillText(own, all, verb)
  verb = verb or FKL"dödat"
  local mine = own and Denom(own) or 0
  local shared = all.players > (own and 1 or 0)
  if mine > 0 and shared then return string.format(FKL"du har %s %d · droprate från delad data", verb, mine) end
  if mine > 0 then return string.format(FKL"du har %s %d", verb, mine) end
  return FKL"droprate från delad data"
end

-- "(3)" = hur många gånger DU fått saken (andras antal visas inte)
local function OwnCount(own, itemID)
  local rec = own and own.items[itemID]
  return rec and rec.n > 0 and string.format(" |cff999999(%d)|r", rec.n) or ""
end

------------------------------------------------------------------------
-- Tooltips
------------------------------------------------------------------------
local function ItemIcon(itemID)
  local icon = C_Item.GetItemIconByID and C_Item.GetItemIconByID(itemID)
  return icon and ("|T" .. icon .. ":14:14:0:0|t ") or ""
end

local function AddUnitLines(tt, unit)
  if not FK_On("drops") then return end
  if not unit or UnitIsPlayer(unit) then return end
  -- Din target visas redan i target-rutan: visa inte samma sak två gånger
  if DL.box and DL.box:IsShown() and UnitIsUnit(unit, "target") then return end
  local key, kind = KeyFromGUID(UnitGUID(unit))
  if kind ~= "mob" then return end
  local own, all = Stats(key)
  if all.players == 0 then return end
  local d = Denom(all)
  tt:AddLine("|cff66ccffDropLog:|r " .. KillText(own, all))
  local value, coins = ValuePer(all)
  if value > 0 then
    tt:AddLine(string.format(FKL"  Värde ≈ %s per kill |cff999999(varav pengar %s)|r", Money(value), Money(coins)), 1, 0.82, 0)
  end
  local xpText = XPText(own)
  if xpText then tt:AddLine("  " .. xpText, 0.6, 0.4, 1) end
  local list = SortedItems(all)
  -- Full vy är standard. Shift ger en kort lista om tooltipen blir för stor.
  local expanded = not IsShiftKeyDown()
  if not expanded then
    -- Kort läge: 6 vanligaste
    for i = 1, math.min(6, #list) do
      local e = list[i]
      tt:AddDoubleLine("  " .. ItemLabel(e.id, e.rec), Pct(e.rec.n, d) .. OwnCount(own, e.id), 1, 1, 1, 1, 1, 1)
    end
    if #list > 6 then
      tt:AddLine(string.format(FKL"  … +%d till · släpp Shift för hela listan", #list - 6), 0.6, 0.6, 0.6)
    end
  else
    -- Standard: hela listan med ikon, vendor/AH-pris och var
    local maxRows = 15
    for i = 1, math.min(maxRows, #list) do
      local e = list[i]
      tt:AddDoubleLine("  " .. ItemIcon(e.id) .. ItemLabel(e.id, e.rec),
        Pct(e.rec.n, d) .. OwnCount(own, e.id) .. PriceText(e.id), 1, 1, 1, 1, 1, 1)
    end
    if #list > maxRows then
      tt:AddLine(string.format(FKL"  … +%d till (/droplog)", #list - maxRows), 0.6, 0.6, 0.6)
    end
    local zone = TopZone(own, all)
    if zone then tt:AddLine(FKL"  Vanligast i: " .. MapName(zone), 0.8, 0.8, 0.8) end
    local last = all.last
    if last and last[2] then
      tt:AddLine(string.format(FKL"  Senast: %s %.1f, %.1f", MapName(last[1]), last[2], last[3]), 0.8, 0.8, 0.8)
    end
    local charXP = CharXPText()
    if charXP then tt:AddLine("  " .. charXP, 0.6, 0.4, 1) end
  end
  tt:Show()
end

local function AddItemLines(tt, itemID)
  if not FK_On("drops") then return end
  if not itemID then return end
  BuildItemIndex()
  local keys = itemIndex[itemID]
  if not keys then return end
  local list = {}
  for key in pairs(keys) do
    local own, all = Stats(key)
    local d = Denom(all)
    local n = all.items[itemID] and all.items[itemID].n or 0
    list[#list + 1] = { all = all, own = own, n = n, d = d, rate = d > 0 and n / d or 0 }
  end
  table.sort(list, function(a, b) return a.rate > b.rate end)
  tt:AddLine(FKL"|cff66ccffDropLog:|r var man får den")
  for i = 1, math.min(5, #list) do
    local e = list[i]
    local zone = e.all.last and (" |cff999999" .. MapName(e.all.last[1]) .. "|r") or ""
    tt:AddDoubleLine("  " .. (e.all.name or "?") .. (KIND_LABEL[e.all.kind] or "") .. zone,
      Pct(e.n, e.d) .. OwnCount(e.own, itemID), 1, 1, 1, 1, 1, 1)
  end
  if #list > 5 then tt:AddLine(string.format(FKL"  … +%d källor till", #list - 5), 0.6, 0.6, 0.6) end
  tt:Show()
end

local function HookTooltips()
  if TooltipDataProcessor and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, function(tt)
      if tt ~= GameTooltip or not tt.GetUnit then return end
      local _, unit = tt:GetUnit()
      AddUnitLines(tt, unit)
    end)
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tt, data)
      if tt ~= GameTooltip and tt ~= ItemRefTooltip then return end
      DL.AddDiscardLine(tt)
      DL.AddLockLine(tt, data and data.id)
      AddItemLines(tt, data and data.id)
    end)
  else
    GameTooltip:HookScript("OnTooltipSetUnit", function(tt)
      local _, unit = tt:GetUnit()
      AddUnitLines(tt, unit)
    end)
    GameTooltip:HookScript("OnTooltipSetItem", function(tt)
      DL.AddDiscardLine(tt)
      local _, link = tt:GetItem()
      DL.AddLockLine(tt, ItemIDFromLink(link))
      AddItemLines(tt, ItemIDFromLink(link))
    end)
  end
end

------------------------------------------------------------------------
-- Fönster /droplog
------------------------------------------------------------------------
local function BuildText(filter)
  filter = filter and filter:lower() or ""
  local rows = {}
  for key in pairs(AllKeys()) do
    local own, all = Stats(key)
    local match = filter == "" or (all.name or ""):lower():find(filter, 1, true)
    local only
    if not match then
      for itemID, rec in pairs(all.items) do
        if ItemLabel(itemID, rec):lower():find(filter, 1, true) then
          only = only or {}
          only[itemID] = true
        end
      end
    end
    if match or only then
      rows[#rows + 1] = { key = key, own = own, all = all, only = only }
    end
  end
  for _, r in ipairs(rows) do r.value = ValuePer(r.all) end
  if db.sortValue then
    table.sort(rows, function(a, b) return a.value > b.value end)
  else
    table.sort(rows, function(a, b) return Denom(a.all) > Denom(b.all) end)
  end

  local out = {}
  for _, r in ipairs(rows) do
    local own, all, d = r.own, r.all, Denom(r.all)
    local killText = KillText(own, all, all.kind == "mob" and FKL"dödat" or FKL"öppnat")
    local per = all.kind == "mob" and "kill" or FKL"öppning"
    local value = r.value > 0 and string.format("  |cffffd100≈ %s/%s|r", Money(r.value), per) or ""
    out[#out + 1] = string.format("|cffffd100%s|r%s  |cff999999%s · %s|r%s",
      all.name or r.key, KIND_LABEL[all.kind] or "", killText, MapName(TopZone(own, all)), value)
    for _, e in ipairs(SortedItems(all)) do
      if not r.only or r.only[e.id] then
        local where = ""
        local mine = own and own.items[e.id]
        local last = mine and mine.pts[#mine.pts]
        if last and last[2] then
          where = string.format("  |cff999999senast %s %.1f, %.1f|r", MapName(last[1]), last[2], last[3])
        end
        out[#out + 1] = string.format("   %s  |cffffffff%s|r%s%s%s",
          ItemLabel(e.id, e.rec), Pct(e.rec.n, d),
          all.players > 1 and OwnPart(own, e.id) or OwnCount(own, e.id), PriceText(e.id), where)
      end
    end
    if own and not r.only and next(own.gather) then
      for itemID, g in pairs(own.gather) do
        out[#out + 1] = string.format(FKL"   |cff88aa88samlat:|r %s  %d ggr, %d st", ItemLabel(itemID, g), g.n, g.q)
      end
    end
    out[#out + 1] = " "
  end
  if #out == 0 then
    out[1] = (filter == "") and FKL"Inget loggat än. Döda och loota något!" or FKL"Inga träffar."
  end
  return table.concat(out, "\n")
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

local function CreateWindow()
  local f = CreateFrame("Frame", "DropLogFrame", UIParent, "BasicFrameTemplateWithInset")
  f:SetSize(680, 480)
  f:SetPoint("CENTER")
  f:SetMovable(true)
  f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", f.StopMovingOrSizing)
  f:SetFrameStrata("HIGH")
  EscCloses(f)

  local title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  title:SetPoint("TOP", 0, -5)
  title:SetText("DropLog")

  local search = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
  search:SetSize(240, 20)
  search:SetPoint("TOPLEFT", 20, -32)
  search:SetAutoFocus(false)
  search:SetScript("OnTextChanged", function() DL.Refresh() end)
  search:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  f.search = search

  local sortBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  sortBtn:SetSize(130, 22)
  sortBtn:SetPoint("TOPRIGHT", -14, -30)
  sortBtn:SetScript("OnClick", function()
    db.sortValue = not db.sortValue
    DL.Refresh()
  end)
  f.sortBtn = sortBtn

  local mapBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  mapBtn:SetSize(110, 22)
  mapBtn:SetPoint("RIGHT", sortBtn, "LEFT", -6, 0)
  mapBtn:SetText(FKL"Visa på karta")
  mapBtn:SetScript("OnClick", function()
    local text = strtrim(search:GetText() or "")
    if text == "" then
      Print(FKL"Skriv en mob, kista eller item i sökrutan först.")
    else
      DL.ShowOnMap(text)
    end
  end)

  local hint = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  hint:SetPoint("LEFT", search, "RIGHT", 10, 0)
  hint:SetPoint("RIGHT", mapBtn, "LEFT", -8, 0)
  hint:SetJustifyH("LEFT")
  f.hint = hint

  local scroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 14, -60)
  scroll:SetPoint("BOTTOMRIGHT", -32, 12)
  local child = CreateFrame("Frame", nil, scroll)
  child:SetSize(630, 10)
  scroll:SetScrollChild(child)
  local text = child:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  text:SetPoint("TOPLEFT")
  text:SetWidth(630)
  text:SetJustifyH("LEFT")
  text:SetSpacing(2)
  f.text, f.child = text, child

  f:Hide()
  return f
end

function DL.Refresh()
  local f = DL.frame
  if not f then return end
  local peers = 0
  for _ in pairs(db.peers) do peers = peers + 1 end
  f.hint:SetText(string.format(FKL"Sök mob, kista eller item · %d andra · synk %s%s",
    peers, db.sync and FKL"på" or FKL"av", Auctionator and "" or FKL" · inget Auctionator"))
  f.sortBtn:SetText(db.sortValue and FKL"Sortera: värde" or FKL"Sortera: antal")
  f.text:SetText(BuildText(f.search:GetText()))
  f.child:SetHeight(f.text:GetStringHeight() + 10)
end

function DL.Toggle(filter)
  DL.frame = DL.frame or CreateWindow()
  if filter then
    DL.frame.search:SetText(filter)
    DL.frame:Show()
  elseif DL.frame:IsShown() then
    DL.frame:Hide()
    return
  else
    DL.frame:Show()
  end
  DL.Refresh()
end

------------------------------------------------------------------------
-- Waypoint till där ett item droppat
------------------------------------------------------------------------
local function Waypoint(query)
  query = query:lower()
  local best
  -- 1) egna exakta platser, nyast först
  for _, s in pairs(db.src) do
    for itemID, rec in pairs(s.items) do
      if ItemLabel(itemID, rec):lower():find(query, 1, true) then
        local p = rec.pts[#rec.pts]
        if p and p[2] and (not best or p[4] > best.p[4]) then
          best = { p = p, label = ItemLabel(itemID, rec), from = s.name }
        end
      end
    end
  end
  -- 2) annars andras senaste plats för källan
  if not best then
    for _, peer in pairs(db.peers) do
      for _, r in pairs(peer.src) do
        if r.last and r.last[2] then
          for itemID, rec in pairs(r.items) do
            if ItemLabel(itemID, rec):lower():find(query, 1, true) then
              best = { p = r.last, label = ItemLabel(itemID, rec), from = r.name }
            end
          end
        end
      end
    end
  end
  if not best then Print(FKL"Hittade ingen plats för \"" .. query .. "\".") return end
  local mapID, x, y = best.p[1], best.p[2], best.p[3]
  Print(string.format(FKL"%s från %s: %s %.1f, %.1f", best.label, best.from or "?", MapName(mapID), x, y))
  if C_Map.CanSetUserWaypointOnMap and C_Map.CanSetUserWaypointOnMap(mapID) and UiMapPoint then
    C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(mapID, x / 100, y / 100))
    Print(FKL"Kartnål satt.")
  end
end

------------------------------------------------------------------------
-- Pinnar på världskartan
------------------------------------------------------------------------
local MAX_PINS = 400
local PIN_OWN = "Interface\\COMMON\\Indicator-Green"
local PIN_PEER = "Interface\\COMMON\\Indicator-Yellow"
local pins, pinPool = {}, {}
local mapReady = false
local mapStatus

-- Alla platser som matchar sökningen (item- eller källnamn)
local function CollectPoints(filter)
  filter = filter:lower()
  local pts = {}
  local function hit(text) return text and text:lower():find(filter, 1, true) end
  for _, s in pairs(db.src) do
    local srcHit = hit(s.name)
    for itemID, rec in pairs(s.items) do
      local label = ItemLabel(itemID, rec)
      if srcHit or hit(label) then
        for _, p in ipairs(rec.pts) do
          if p[2] then
            pts[#pts + 1] = { m = p[1], x = p[2], y = p[3], when = p[4], label = label, from = s.name, own = true }
          end
        end
      end
    end
  end
  for peerName, peer in pairs(db.peers) do
    for _, r in pairs(peer.src) do
      if r.last and r.last[2] then
        local label = hit(r.name) and r.name
        if not label then
          for itemID, rec in pairs(r.items) do
            local l = ItemLabel(itemID, rec)
            if hit(l) then label = l break end
          end
        end
        if label then
          pts[#pts + 1] = { m = r.last[1], x = r.last[2], y = r.last[3], label = label,
            from = (r.name or "?") .. " (" .. peerName .. ")", own = false }
        end
      end
    end
  end
  -- nyaste först, så att de syns om taket nås
  table.sort(pts, function(a, b) return (a.when or 0) > (b.when or 0) end)
  return pts
end

-- Räkna om zonkoordinater till kartan som visas (t.ex. kontinent)
local function ToShownMap(mapID, x, y, shown)
  if mapID == shown then return x, y end
  local info = C_Map.GetMapInfo(shown)
  if not info or not Enum.UIMapType or info.mapType > Enum.UIMapType.Continent then return end
  local ok, cont, world = pcall(C_Map.GetWorldPosFromMapPos, mapID, CreateVector2D(x / 100, y / 100))
  if not ok or not world then return end
  local ok2, _, pos = pcall(C_Map.GetMapPosFromWorldPos, cont, world, shown)
  if not ok2 or not pos then return end
  local px, py = pos:GetXY()
  if px < 0 or px > 1 or py < 0 or py > 1 then return end
  return px * 100, py * 100
end

local function PinOnEnter(self)
  local i = self.info
  GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
  GameTooltip:AddLine(i.label)
  GameTooltip:AddLine(i.from or "?", 1, 1, 1)
  GameTooltip:AddLine(string.format("%s %.1f, %.1f", MapName(i.m), i.x, i.y), 0.6, 0.6, 0.6)
  if i.when then GameTooltip:AddLine(date(FKL"%Y-%m-%d %H:%M", i.when), 0.6, 0.6, 0.6) end
  if not i.own then GameTooltip:AddLine(FKL"Annan spelares senaste plats", 1, 0.82, 0) end
  GameTooltip:Show()
end

local function GetPin(parent)
  local p = table.remove(pinPool)
  if not p then
    p = CreateFrame("Button", nil, parent)
    p:SetSize(14, 14)
    p.tex = p:CreateTexture(nil, "OVERLAY")
    p.tex:SetAllPoints()
    p:SetScript("OnEnter", PinOnEnter)
    p:SetScript("OnLeave", function() GameTooltip:Hide() end)
  end
  p:SetFrameLevel(parent:GetFrameLevel() + 2000)
  return p
end

function DL.RefreshMapPins()
  if not mapReady then return end
  for _, p in ipairs(pins) do
    p:Hide()
    pinPool[#pinPool + 1] = p
  end
  wipe(pins)
  if not FK_On("drops") then return end
  local filter = db.mapFilter
  if not filter or not WorldMapFrame:IsShown() then
    mapStatus:SetText("")
    return
  end
  local shown = WorldMapFrame:GetMapID()
  local child = WorldMapFrame.ScrollContainer.Child
  local w, h = child:GetSize()
  if not shown or w == 0 then return end
  local canvas = WorldMapFrame.ScrollContainer.GetCanvasScale and WorldMapFrame.ScrollContainer:GetCanvasScale() or 1
  local scale = 1 / canvas
  local all = CollectPoints(filter)
  for _, pt in ipairs(all) do
    if #pins >= MAX_PINS then break end
    local px, py = ToShownMap(pt.m, pt.x, pt.y, shown)
    if px then
      local p = GetPin(child)
      p.info = pt
      p.tex:SetTexture(pt.own and PIN_OWN or PIN_PEER)
      p:SetScale(scale)
      p:ClearAllPoints()
      p:SetPoint("CENTER", child, "TOPLEFT", px / 100 * w / scale, -py / 100 * h / scale)
      p:Show()
      pins[#pins + 1] = p
    end
  end
  mapStatus:SetText(string.format(FKL"DropLog: \"%s\" – %d punkter här (%d totalt) · /droplog karta av",
    filter, #pins, #all))
end

function DL.InitMap()
  if mapReady or not WorldMapFrame or not WorldMapFrame.ScrollContainer then return end
  mapReady = true
  mapStatus = WorldMapFrame.ScrollContainer:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  mapStatus:SetPoint("TOP", 0, -8)
  local function refresh() C_Timer.After(0, DL.RefreshMapPins) end
  WorldMapFrame:HookScript("OnShow", refresh)
  if WorldMapFrame.OnMapChanged then hooksecurefunc(WorldMapFrame, "OnMapChanged", refresh) end
  if WorldMapFrame.OnCanvasScaleChanged then hooksecurefunc(WorldMapFrame, "OnCanvasScaleChanged", refresh) end
end

-- Visa pinnar för en sökning och öppna kartan där flest finns
function DL.ShowOnMap(filter)
  filter = filter and strtrim(filter) or ""
  if filter == "" then
    db.mapFilter = nil
    if mapReady then DL.RefreshMapPins() end
    Print(FKL"Kartpinnar avstängda.")
    return
  end
  db.mapFilter = filter
  local counts, best, bestN = {}, nil, 0
  for _, pt in ipairs(CollectPoints(filter)) do
    counts[pt.m] = (counts[pt.m] or 0) + 1
    if counts[pt.m] > bestN then best, bestN = pt.m, counts[pt.m] end
  end
  if not best then
    Print(FKL"Inga sparade platser för \"" .. filter .. "\".")
    return
  end
  DL.InitMap()
  if not WorldMapFrame:IsShown() then ToggleWorldMap() end
  WorldMapFrame:SetMapID(best)
  DL.RefreshMapPins()
end

------------------------------------------------------------------------
-- Ruta vid target: vad mobben droppar
------------------------------------------------------------------------
local BOX_ROWS = 10
local BOX_WIDTH = 280

local function CreateTargetBox()
  local f = CreateFrame("Frame", "DropLogTargetBox", UIParent, "BackdropTemplate")
  f:SetSize(BOX_WIDTH, 60)
  f:SetFrameStrata("MEDIUM")
  f:SetClampedToScreen(true)
  f:SetBackdrop({
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true, tileSize = 16, edgeSize = 16,
    insets = { left = 4, right = 4, top = 4, bottom = 4 },
  })
  f:SetBackdropColor(0, 0, 0, 0.85)
  f:SetBackdropBorderColor(0.4, 0.8, 1, 0.9)

  -- Flytta: dra med vänster musknapp. Positionen sparas.
  f:SetMovable(true)
  f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint()
    db.boxPos = { point, relPoint, x, y }
  end)

  f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  f.title:SetPoint("TOPLEFT", 10, -9)
  f.title:SetWidth(BOX_WIDTH - 20)
  f.title:SetJustifyH("LEFT")

  f.sub = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  f.sub:SetPoint("TOPLEFT", f.title, "BOTTOMLEFT", 0, -3)
  f.sub:SetWidth(BOX_WIDTH - 20)
  f.sub:SetJustifyH("LEFT")

  f.rows = {}
  for i = 1, BOX_ROWS do
    local r = CreateFrame("Button", nil, f)
    r:SetSize(BOX_WIDTH - 20, 16)
    r:SetPoint("TOPLEFT", f.sub, "BOTTOMLEFT", 0, -4 - (i - 1) * 16)
    r.left = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.left:SetPoint("LEFT")
    r.left:SetPoint("RIGHT", -70, 0)
    r.left:SetJustifyH("LEFT")
    r.left:SetWordWrap(false)
    r.right = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.right:SetPoint("RIGHT")
    r.right:SetJustifyH("RIGHT")
    r:SetScript("OnEnter", function(self)
      if not self.itemID then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetItemByID(self.itemID)
      GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    -- drag på raderna flyttar rutan
    r:RegisterForDrag("LeftButton")
    r:SetScript("OnDragStart", function() f:StartMoving() end)
    r:SetScript("OnDragStop", function() f:GetScript("OnDragStop")(f) end)
    f.rows[i] = r
  end

  f.more = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  f.more:SetJustifyH("LEFT")

  f:ClearAllPoints()
  if db.boxPos then
    local p = db.boxPos
    f:SetPoint(p[1], UIParent, p[2], p[3], p[4])
  elseif TargetFrame then
    -- Target-ramen långt ner (t.ex. vid actionbars): lägg rutan ovanför
    local _, centerY = TargetFrame:GetCenter()
    if centerY then
      centerY = centerY * TargetFrame:GetEffectiveScale() / UIParent:GetEffectiveScale()
    end
    if centerY and centerY < UIParent:GetHeight() / 2 then
      f:SetPoint("BOTTOMLEFT", TargetFrame, "TOPLEFT", 15, 0)
    else
      f:SetPoint("TOPLEFT", TargetFrame, "BOTTOMLEFT", 15, 0)
    end
  else
    f:SetPoint("CENTER", 250, 100)
  end
  f:Hide()
  return f
end

function DL_UpdateTargetBoxSafe() if DL.UpdateTargetBox then DL.UpdateTargetBox() end end
function DL.UpdateTargetBox()
  if not db or not db.targetBox or not FK_On("drops") then
    if DL.box then DL.box:Hide() end
    return
  end
  local unit = "target"
  local key, kind = KeyFromGUID(UnitGUID(unit))
  if kind ~= "mob" or UnitIsPlayer(unit) then
    if DL.box then DL.box:Hide() end
    return
  end
  local own, all = Stats(key)
  -- Ingen data och inte en fiende (t.ex. vendor) » ingen ruta
  if all.players == 0 and not UnitCanAttack("player", unit) then
    if DL.box then DL.box:Hide() end
    return
  end

  DL.box = DL.box or CreateTargetBox()
  local f, d = DL.box, Denom(all)
  f.title:SetText(SafeV(UnitName(unit)) or all.name or "?")

  local list = all.players > 0 and SortedItems(all) or {}
  if all.players == 0 then
    f.sub:SetText(FKL"Inget loggat än – döda och loota så fylls rutan.")
  else
    local value = ValuePer(all)
    local valueText = value > 0 and (" · ≈ " .. Money(value) .. "/kill") or ""
    f.sub:SetText(KillText(own, all) .. valueText)
  end
  local xpText = XPText(own)
  if xpText then
    f.sub:SetText(f.sub:GetText() .. "\n|cff9966ff" .. xpText .. "|r")
  end

  local shown = math.min(BOX_ROWS, #list)
  for i = 1, BOX_ROWS do
    local r, e = f.rows[i], list[i]
    if e then
      r.itemID = e.id
      r.left:SetText(ItemIcon(e.id) .. ItemLabel(e.id, e.rec))
      r.right:SetText(Pct(e.rec.n, d) .. OwnCount(own, e.id))
      r:Show()
    else
      r.itemID = nil
      r:Hide()
    end
  end

  local height = 9 + f.title:GetStringHeight() + 3 + f.sub:GetStringHeight() + 4 + shown * 16 + 10
  f.more:ClearAllPoints()
  if #list > BOX_ROWS then
    f.more:SetPoint("TOPLEFT", f.sub, "BOTTOMLEFT", 0, -4 - shown * 16 - 2)
    f.more:SetText(string.format(FKL"+%d till · /droplog %s", #list - BOX_ROWS, all.name or ""))
    f.more:Show()
    height = height + 14
  else
    f.more:Hide()
  end
  f:SetHeight(height)
  f:Show()
end

------------------------------------------------------------------------
-- Farmsession: guld, XP och kills per timme
------------------------------------------------------------------------
local MAX_SESSIONS = 30

local function Sess() return db and db.session end

local function SessElapsed(s)
  s = s or Sess()
  if not s then return 0 end
  return s.acc + (s.running and (time() - s.startedAt) or 0)
end

function DL.SessionKill(key, name)
  local s = Sess()
  if not s or not s.running then return end
  local k = s.kills[key] or { n = 0, name = name }
  k.n = k.n + 1
  k.name = name or k.name
  s.kills[key] = k
  s.killCount = s.killCount + 1
  local mapID = C_Map.GetBestMapForUnit("player")
  if mapID then s.zones[mapID] = (s.zones[mapID] or 0) + 1 end
end

function DL.SessionItem(itemID, qty, link)
  local s = Sess()
  if not s or not s.running then return end
  local it = s.items[itemID] or { q = 0 }
  it.q = it.q + qty
  it.link = link or it.link
  s.items[itemID] = it
end

function DL.SessionMoney(copper)
  local s = Sess()
  if s and s.running then s.money = s.money + copper end
end

function DL.SessionXP(xp)
  local s = Sess()
  if s and s.running then s.xp = s.xp + xp end
end

-- Lootvärde: bästa pris (vendor/AH) och "säkert" vendorvärde
local function SessValue(s)
  local best, vendor = s.money, s.money
  for itemID, it in pairs(s.items) do
    best = best + it.q * BestPrice(itemID)
    vendor = vendor + it.q * VendorPrice(itemID)
  end
  return best, vendor
end

local function SessTopZone(s)
  local best, n = nil, 0
  for mapID, c in pairs(s.zones) do
    if c > n then best, n = mapID, c end
  end
  return best
end

local function Clock(sec)
  sec = math.floor(sec)
  return string.format("%d:%02d:%02d", math.floor(sec / 3600), math.floor(sec / 60) % 60, sec % 60)
end

local function PerHour(v, sec)
  if sec < 30 then return 0 end
  return v / sec * 3600
end

local function SessLines(s)
  local sec = SessElapsed(s)
  local best, vendor = SessValue(s)
  local lines = {}
  lines[#lines + 1] = string.format("%s  %s",
    s.running and FKL"|cff55ff55KÖR|r" or "|cffffaa00PAUSAD|r", Clock(sec))
  lines[#lines + 1] = string.format(FKL"Kills: |cffffffff%d|r  (%d/h)", s.killCount, PerHour(s.killCount, sec))
  lines[#lines + 1] = string.format(FKL"Loot: %s » |cffffd100%s/h|r", Money(best), Money(PerHour(best, sec)))
  lines[#lines + 1] = string.format(FKL"|cff999999  vendorvärde %s/h · varav pengar %s|r",
    Money(PerHour(vendor, sec)), Money(s.money))
  if not AtMaxLevel() then
    local xph = PerHour(s.xp, sec)
    local left = UnitXPMax("player") - UnitXP("player")
    local eta = xph > 0 and string.format(FKL" · nivå %d om %s", UnitLevel("player") + 1,
      Clock(left / xph * 3600)) or ""
    lines[#lines + 1] = string.format(FKL"|cff9966ffXP: %d » %d/h%s|r", s.xp, xph, eta)
  end
  -- mest dödade och mest värdefulla item
  local topKill, topN = nil, 0
  for _, k in pairs(s.kills) do
    if k.n > topN then topKill, topN = k.name, k.n end
  end
  local topItem, topV = nil, 0
  for itemID, it in pairs(s.items) do
    local v = it.q * BestPrice(itemID)
    if v > topV then topItem, topV = it.link or ItemLabel(itemID), v end
  end
  if topKill then lines[#lines + 1] = string.format(FKL"Mest: %s ×%d", topKill, topN) end
  if topItem then lines[#lines + 1] = string.format(FKL"Bäst: %s (%s)", topItem, Money(topV)) end
  return lines
end

local function CreateSessionWindow()
  local f = CreateFrame("Frame", "DropLogSessionFrame", UIParent, "BackdropTemplate")
  f:SetSize(260, 150)
  f:SetFrameStrata("MEDIUM")
  f:SetClampedToScreen(true)
  f:SetBackdrop({
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true, tileSize = 16, edgeSize = 16,
    insets = { left = 4, right = 4, top = 4, bottom = 4 },
  })
  f:SetBackdropColor(0, 0, 0, 0.85)
  f:SetBackdropBorderColor(1, 0.82, 0, 0.9)
  f:SetMovable(true)
  f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint()
    db.sessPos = { point, relPoint, x, y }
  end)
  if db.sessPos then
    local p = db.sessPos
    f:SetPoint(p[1], UIParent, p[2], p[3], p[4])
  else
    f:SetPoint("TOPRIGHT", -220, -200)
  end

  local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  title:SetPoint("TOPLEFT", 10, -9)
  title:SetText(FKL"Farmsession")

  local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
  close:SetSize(22, 22)
  close:SetPoint("TOPRIGHT", -2, -2)

  f.text = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.text:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -5)
  f.text:SetWidth(240)
  f.text:SetJustifyH("LEFT")
  f.text:SetSpacing(2)

  f.btnA = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  f.btnA:SetSize(110, 20)
  f.btnA:SetPoint("BOTTOMLEFT", 10, 8)
  f.btnA:SetScript("OnClick", function()
    local s = Sess()
    if not s then DL.SessionStart()
    elseif s.running then DL.SessionPause()
    else DL.SessionResume() end
  end)

  f.btnB = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  f.btnB:SetSize(110, 20)
  f.btnB:SetPoint("BOTTOMRIGHT", -10, 8)
  f.btnB:SetText(FKL"Avsluta")
  f.btnB:SetScript("OnClick", function() DL.SessionStop() end)

  f:Hide()
  return f
end

function DL.SessionRefresh()
  local f = DL.sessFrame
  if not f or not f:IsShown() then return end
  local s = Sess()
  if s then
    f.text:SetText(table.concat(SessLines(s), "\n"))
    f.btnA:SetText(s.running and FKL"Paus" or FKL"Fortsätt")
    f.btnB:Enable()
  else
    f.text:SetText(FKL"Ingen session igång.\n\nStarta när du börjar farma, så räknas\nguld, XP och kills per timme.")
    f.btnA:SetText(FKL"Starta")
    f.btnB:Disable()
  end
  f:SetHeight(f.text:GetStringHeight() + 62)
end

function DL.SessionShow()
  DL.sessFrame = DL.sessFrame or CreateSessionWindow()
  DL.sessFrame:Show()
  DL.SessionRefresh()
end

function DL.SessionStart()
  if Sess() then Print(FKL"En session är redan igång.") return end
  db.session = { started = time(), startedAt = time(), lastSeen = time(), acc = 0, running = true,
    killCount = 0, kills = {}, items = {}, money = 0, xp = 0, zones = {} }
  Print(FKL"Farmsession startad.")
  DL.SessionShow()
end

function DL.SessionPause()
  local s = Sess()
  if not s or not s.running then return end
  s.acc = SessElapsed(s)
  s.running = false
  DL.SessionRefresh()
end

function DL.SessionResume()
  local s = Sess()
  if not s or s.running then return end
  s.startedAt = time()
  s.running = true
  DL.SessionRefresh()
end

function DL.SessionStop()
  local s = Sess()
  if not s then return end
  local sec = SessElapsed(s)
  local best, vendor = SessValue(s)
  local zone = SessTopZone(s)
  local summary = {
    date = s.started, sec = sec, zone = zone, kills = s.killCount, xp = s.xp,
    money = s.money, value = best, vendor = vendor, level = UnitLevel("player"),
  }
  local topKill, topN = nil, 0
  for _, k in pairs(s.kills) do
    if k.n > topN then topKill, topN = k.name, k.n end
  end
  summary.top = topKill
  table.insert(db.sessions, 1, summary)
  while #db.sessions > MAX_SESSIONS do table.remove(db.sessions) end
  db.session = nil

  Print(string.format(FKL"Session klar: %s i %s · %d kills · loot %s (%s/h) · XP %d (%d/h)",
    Clock(sec), MapName(zone), summary.kills, Money(best), Money(PerHour(best, sec)),
    summary.xp, PerHour(summary.xp, sec)))
  DL.SessionRefresh()
end

function DL.SessionHistory()
  if #db.sessions == 0 then Print(FKL"Inga sparade sessioner än.") return end
  Print(FKL"Senaste sessioner:")
  for i = 1, math.min(8, #db.sessions) do
    local h = db.sessions[i]
    Print(string.format(FKL"%s · %s (nv %d) · %s · %s/h · %d XP/h · %s",
      date(FKL"%m-%d %H:%M", h.date), MapName(h.zone), h.level or 0, Clock(h.sec),
      Money(PerHour(h.value, h.sec)), PerHour(h.xp, h.sec), h.top or "-"))
  end
  -- Bästa zon per timme (guld) bland sparade sessioner
  local zones = {}
  for _, h in ipairs(db.sessions) do
    if h.zone and h.sec > 0 then
      local z = zones[h.zone] or { sec = 0, value = 0, xp = 0 }
      z.sec, z.value, z.xp = z.sec + h.sec, z.value + h.value, z.xp + h.xp
      zones[h.zone] = z
    end
  end
  local list = {}
  for mapID, z in pairs(zones) do list[#list + 1] = { mapID = mapID, gph = PerHour(z.value, z.sec), xph = PerHour(z.xp, z.sec) } end
  table.sort(list, function(a, b) return a.gph > b.gph end)
  if #list > 1 then
    Print(FKL"Bästa farmzoner (guld/h):")
    for i = 1, math.min(3, #list) do
      Print(string.format(FKL"  %d) %s – %s/h, %d XP/h", i, MapName(list[i].mapID), Money(list[i].gph), list[i].xph))
    end
  end
end

-- Sekundtick: uppdatera fönstret och kom ihåg senaste tid (offline-tid räknas inte)
local function SessionTick()
  local s = Sess()
  if s and s.running then s.lastSeen = time() end
  DL.SessionRefresh()
end

local function SessionOnLogin()
  local s = Sess()
  if s and s.running and s.lastSeen then
    s.acc = s.acc + math.max(0, s.lastSeen - s.startedAt)
    s.startedAt = time()
  end
  if s then DL.SessionShow() end
end

------------------------------------------------------------------------
-- Kommandon
------------------------------------------------------------------------
SLASH_DROPLOG1 = "/droplog"
SLASH_DROPLOG2 = "/dl"
SLASH_DROPLOGFARM1 = "/farm"
SlashCmdList.DROPLOGFARM = function(msg)
  SlashCmdList.DROPLOG("session " .. (msg or ""))
end
SlashCmdList.DROPLOG = function(msg)
  msg = strtrim(msg or "")
  local cmd, rest = msg:match("^(%S+)%s*(.*)$")
  cmd = cmd and cmd:lower()
  if cmd == "vag" or cmd == "väg" or cmd == "way" then
    Waypoint(rest)
  elseif cmd == "ruta" or cmd == "box" then
    if rest == "reset" then
      db.boxPos = nil
      if DL.box then DL.box:Hide() DL.box = nil end
      Print(FKL"Rutans position återställd.")
    elseif rest == "av" or rest == "off" then
      db.targetBox = false
      Print(FKL"Target-rutan avstängd.")
    else
      db.targetBox = true
      Print(FKL"Target-rutan på. Dra i den för att flytta.")
    end
    DL.UpdateTargetBox()
  elseif cmd == "vaska" or cmd == "väska" or cmd == "bag" then
    db.bagHelp = not (rest == "av" or rest == "off")
    if not db.bagHelp then
      bagHi.active = false
      ApplyBagHighlights()
    end
    Print(db.bagHelp and FKL"Väskhjälpen på: billigaste sakerna markeras när väskan är full."
      or FKL"Väskhjälpen avstängd.")
  elseif cmd == "session" or cmd == "farm" then
    rest = rest:lower()
    if rest == "start" then DL.SessionStart()
    elseif rest == "paus" or rest == "pause" then DL.SessionPause()
    elseif rest == "fortsatt" or rest == "fortsätt" or rest == "resume" then DL.SessionResume()
    elseif rest == "stopp" or rest == "stop" or rest == "avsluta" then DL.SessionStop()
    elseif rest == "historik" or rest == "history" then DL.SessionHistory()
    elseif DL.sessFrame and DL.sessFrame:IsShown() then DL.sessFrame:Hide()
    else DL.SessionShow() end
  elseif cmd == "karta" or cmd == "map" then
    DL.ShowOnMap((rest == "av" or rest == "off") and "" or rest)
  elseif cmd == "synk" or cmd == "sync" then
    if rest == "av" or rest == "off" then
      db.sync = false
      wipe(queue)
      Print(FKL"Synk avstängd.")
    elseif rest == "glom" then
      wipe(db.peers)
      itemIndexDirty = true
      Print(FKL"Andras data raderad.")
    else
      db.sync = true
      wipe(replied)
      SendHello()
      Print(FKL"Synk på. Frågar guild/grupp efter data…")
    end
  elseif cmd == "reset" then
    if rest == "ja" then
      DropLogDB = nil
      FK_Reload()
    else
      Print(FKL"Skriv |cffffffff/droplog reset ja|r för att radera ALL data.")
    end
  elseif cmd == "hjalp" or cmd == "help" then
    Print(FKL"/guide – guiden med allt som finns och alla kommandon")
    Print(FKL"/droplog – öppna/stäng fönstret")
    Print(FKL"/droplog <sök> – öppna med sökning (mob, kista/nod eller item)")
    Print(FKL"/droplog karta <sök> – visa alla platser på världskartan (grön = du, gul = andra)")
    Print(FKL"/droplog karta av – ta bort pinnarna")
    Print(FKL"/droplog ruta [av|reset] – rutan vid target: slå på/av eller flytta tillbaka")
    Print(FKL"/droplog vaska [av] – markera billigaste sakerna när väskan är full")
    Print(FKL"/farm – visa/dölj farmsessionen · /farm start|paus|fortsätt|stopp|historik")
    Print(FKL"/droplog vag <item> – kartnål där itemet droppat")
    Print(FKL"/droplog synk [av|glom] – synka med guild/grupp, stäng av, eller glöm andras data")
    Print(FKL"/droplog reset ja – radera all data")
  elseif msg ~= "" then
    DL.Toggle(msg)
  else
    DL.Toggle()
  end
end

------------------------------------------------------------------------
-- Start
------------------------------------------------------------------------
local function InitDB()
  DropLogDB = DropLogDB or {}
  db = DropLogDB
  db.src = db.src or {}
  db.recent = db.recent or {}
  db.peers = db.peers or {}
  db.dirty = db.dirty or {}
  if db.sync == nil then db.sync = true end
  if db.targetBox == nil then db.targetBox = true end
  if db.bagHelp == nil then db.bagHelp = true end
  db.locks = db.locks or {}
  db.sessions = db.sessions or {}
  -- flytta data från version 0.1 (db.mobs)
  if db.mobs then
    for npcID, mob in pairs(db.mobs) do
      mob.kind = "mob"
      mob.opened = mob.looted or 0
      mob.looted = nil
      db.src["m" .. npcID] = mob
    end
    db.mobs = nil
  end
  db.version = 2
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:SetScript("OnEvent", function(self, event, ...)
  -- Drops avstängt i menyn: logga ingenting (låsta items och väskhjälp fungerar ändå)
  if not FK_On("drops") and not (event == "ADDON_LOADED" or event == "BAG_UPDATE_DELAYED"
      or event == "MERCHANT_SHOW" or event == "MERCHANT_CLOSED" or event == "MODIFIER_STATE_CHANGED"
      or event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN") then return end
  if event == "ADDON_LOADED" then
    local name = ...
    if name == "Blizzard_WorldMap" and db then DL.InitMap() end
    if name ~= ADDON then return end
    InitDB()
    -- äldre versioner sparade bara chatthistorikens av-läge
    if DropLogDB.chatHistoryOff then FK_SetOn("chat", false) end
    DL.InitMap()   -- om kartan redan är laddad
    Prune()
    HookTooltips()
    C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
    self:RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
    self:RegisterEvent("LOOT_READY")
    self:RegisterEvent("LOOT_OPENED")
    self:RegisterEvent("LOOT_CLOSED")
    self:RegisterEvent("UNIT_SPELLCAST_SENT")
    self:RegisterEvent("CHAT_MSG_ADDON")
    self:RegisterEvent("CHAT_MSG_MONEY")
    self:RegisterEvent("PLAYER_TARGET_CHANGED")
    self:RegisterEvent("MODIFIER_STATE_CHANGED")
    self:RegisterEvent("PLAYER_XP_UPDATE")
    -- kills utan stridslogg
    self:RegisterEvent("UNIT_COMBAT")
    self:RegisterEvent("UNIT_THREAT_LIST_UPDATE")
    self:RegisterEvent("UNIT_HEALTH")
    self:RegisterEvent("UNIT_FLAGS")
    self:RegisterEvent("PLAYER_REGEN_DISABLED")
    self:RegisterEvent("BAG_UPDATE_DELAYED")
    C_Timer.NewTicker(0.5, TickBagHighlights)
    C_Timer.NewTicker(0.5, function() DL.RefreshLocks() end)   -- lås-märken när väskor öppnas
    self:RegisterEvent("MERCHANT_SHOW")
    self:RegisterEvent("ADDON_ACTION_BLOCKED")
    self:RegisterEvent("ADDON_ACTION_FORBIDDEN")
    self:RegisterEvent("MERCHANT_CLOSED")
    C_Timer.NewTicker(1, SessionTick)
    SessionOnLogin()
    self:RegisterEvent("PLAYER_ENTERING_WORLD")
    C_Timer.NewTicker(60, Prune)
    C_Timer.NewTicker(0.5, PumpQueue)
    C_Timer.NewTicker(DELTA_INTERVAL, SendDeltas)
    C_Timer.After(20, SendHello)
  elseif event == "COMBAT_LOG_EVENT_UNFILTERED" then
    OnCombatLog()
  elseif event == "LOOT_READY" or event == "LOOT_OPENED" then
    OnLoot()
    DL.CheckBags()
  elseif event == "BAG_UPDATE_DELAYED" then
    if bagHi.active or GetNumLootItems() > 0 then DL.CheckBags() end
    DL.RefreshLocks()
  elseif event == "MERCHANT_SHOW" then
    DL.SetMerchantOpen(true)
  elseif event == "MERCHANT_CLOSED" then
    DL.SetMerchantOpen(false)
  elseif event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
    -- Felsökning: vad spelet stoppade (visas i chatten och sparas)
    local addon, func = ...
    if addon == ADDON then
      db.lastBlocked = { func = tostring(func), t = date(FKL"%Y-%m-%d %H:%M"), combat = InCombatLockdown() }
      Print(FKL"|cffff5555Blockerat:|r " .. tostring(func) .. (InCombatLockdown() and FKL" (i strid)" or "") ..
        FKL" - skicka den har raden till Claude.")
    end
  elseif event == "LOOT_CLOSED" then
    lootHandled = false
  elseif event == "UNIT_SPELLCAST_SENT" then
    local unit, target = ...
    if unit == "player" and target and target ~= "" then
      lastCast = { name = target, t = GetTime() }
    end
  elseif event == "CHAT_MSG_ADDON" then
    OnAddonMessage(...)
  elseif event == "CHAT_MSG_MONEY" then
    OnMoneyLoot((...))
  elseif event == "PLAYER_TARGET_CHANGED" then
    MarkEngaged("target")
    DL.UpdateTargetBox()
  elseif event == "UNIT_COMBAT" or event == "UNIT_THREAT_LIST_UPDATE" then
    local unit = ...
    MarkEngaged(unit)
    CheckDeath(unit)
  elseif event == "UNIT_HEALTH" or event == "UNIT_FLAGS" then
    local unit = ...
    if unit ~= "player" and not (unit and unit:find("^party")) then
      MarkEngaged(unit)
      CheckDeath(unit)
    end
  elseif event == "PLAYER_REGEN_DISABLED" then
    MarkEngaged("target")
  elseif event == "PLAYER_ENTERING_WORLD" then
    SnapshotXP()
  elseif event == "PLAYER_XP_UPDATE" then
    OnXPUpdate()
    if DL.box and DL.box:IsShown() then DL.UpdateTargetBox() end
  elseif event == "MODIFIER_STATE_CHANGED" then
    -- Shift trycks/släpps medan man håller musen över en mob: rita om tooltipen
    local key = ...
    if (key == "LSHIFT" or key == "RSHIFT") and GameTooltip:IsShown() then
      local _, unit = GameTooltip:GetUnit()
      if unit and UnitExists(unit) then GameTooltip:SetUnit(unit) end
    end
  end
end)

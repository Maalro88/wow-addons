-- FightLog: loggar dina fights och hittar vad som fungerar bäst.
-- Forever låter inte addons läsa stridsloggen, så FightLog bygger på det som
-- går att se: dina casts (med rank), när mobben dör, mobbens liv, din mana/hälsa
-- och din utrustning. Huvudmåttet är hur snabbt du dödar (tid och ungefärlig DPS).
local ADDON = ...
local FL = {}
_G.FightLog = FL

local MAX_FIGHTS = 1500
local PRECAST_WINDOW = 4      -- sekunder före striden som räknas som öppning
local MIN_GROUP = 3           -- minsta antal fights för att visa en jämförelse
local MIN_TIP = 5             -- minsta antal fights per sida för ett tips

local db
local fight                   -- pågående fight
local recentCasts = {}        -- casts strax före striden { id, t, cost }
local restAcc = 0             -- sekunder du stått still och fått tillbaka mana sedan förra fighten
local lastPowerPct

local function Print(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cffff8844FightLog:|r " .. tostring(msg))
end

------------------------------------------------------------------------
-- Hjälp
------------------------------------------------------------------------
local function Safe(v)
  if issecretvalue and issecretvalue(v) then return nil end
  return v
end

local function NpcID(guid)
  guid = Safe(guid)
  if type(guid) ~= "string" then return end
  local kind, _, _, _, _, id = strsplit("-", guid)
  if kind == "Creature" or kind == "Vehicle" then return tonumber(id) end
end

-- Namn, rank och ikon per spell (cachas)
local spellCache = {}
local MELEE_ICON = "Interface\\Icons\\Ability_SteelMelee"

local function SpellInfo(id)
  local c = spellCache[id]
  if c then return c end
  local name, icon
  if C_Spell and C_Spell.GetSpellInfo then
    local info = C_Spell.GetSpellInfo(id)
    if info then name, icon = info.name, info.iconID end
  end
  if not name and GetSpellInfo then
    local n, _, ic = GetSpellInfo(id)
    name, icon = n, ic
  end
  icon = icon or (C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(id))
    or (GetSpellTexture and GetSpellTexture(id))
  name = name or (FKL"Spell " .. id)
  local sub = (C_Spell and C_Spell.GetSpellSubtext and C_Spell.GetSpellSubtext(id))
    or (GetSpellSubtext and GetSpellSubtext(id)) or ""
  local rank = sub:match("(%d+)")
  local text = rank and string.format("%s (R%s)", name, rank) or name
  local iconStr = icon and ("|T" .. icon .. ":16:16:0:0:64:64:5:59:5:59|t ") or ""
  c = { name = name, label = iconStr .. text }
  spellCache[id] = c
  return c
end

-- "[ikon] Wrath (R1)" – för listor, staplar och tips
local function SpellLabel(id)
  if not id then return "?" end
  if id == 0 then return "|T" .. MELEE_ICON .. FKL":16:16:0:0:64:64:5:59:5:59|t Närstrid" end
  return SpellInfo(id).label
end

-- "Wrath" – utan rank och ikon (för att gruppera ranker och slå upp spellen)
local function SpellBaseName(id)
  if not id or id == 0 then return FKL"Närstrid" end
  return SpellInfo(id).name
end

local function SpellCost(id)
  local costs
  if C_Spell and C_Spell.GetSpellPowerCost then
    costs = C_Spell.GetSpellPowerCost(id)
  elseif GetSpellPowerCost then
    costs = GetSpellPowerCost(id)
  end
  if type(costs) == "table" then
    for _, c in ipairs(costs) do
      if c.cost and c.cost > 0 then return c.cost, c.type end
    end
  end
  return 0
end

local function IsHarmful(id)
  if C_Spell and C_Spell.IsSpellHarmful then
    local ok, r = pcall(C_Spell.IsSpellHarmful, id)
    if ok then return r end
  end
  if IsHarmfulSpell then
    local name = SpellBaseName(id)
    local ok, r = pcall(IsHarmfulSpell, name)
    if ok and r ~= nil then return r and true or false end
  end
  return true   -- vet vi inte: räkna den
end

-- Alltid MANA (power type 0), även i Cat/Bear Form där huvudresursen är energy/rage
local MANA = 0
local function ManaMax()
  local max = Safe(UnitPowerMax("player", MANA))
  if max and max > 0 then return max end
end

local function PowerPct()
  local max = ManaMax()
  local cur = Safe(UnitPower("player", MANA))
  if not cur or not max then return nil end
  return cur / max
end

local function HealthPct(unit)
  local cur, max = Safe(UnitHealth(unit)), Safe(UnitHealthMax(unit))
  if not cur or not max or max == 0 then return nil, nil end
  return cur / max, max
end

------------------------------------------------------------------------
-- Build: utrustning + talanger
------------------------------------------------------------------------
local function CurrentBuild()
  local ids, items = {}, {}
  for slot = 1, 18 do
    local link = GetInventoryItemLink("player", slot)
    local id = link and tonumber(link:match("item:(%d+)")) or 0
    ids[#ids + 1] = id
    if link then items[slot] = link end
  end
  -- Talangpoäng per träd (summan av ranker, samma svar i alla klientversioner)
  local tal = {}
  if GetNumTalentTabs and GetNumTalents and GetTalentInfo then
    for tab = 1, GetNumTalentTabs() do
      local pts = 0
      for i = 1, GetNumTalents(tab) do
        local rank = select(5, GetTalentInfo(tab, i))
        if type(rank) == "number" then pts = pts + rank end
      end
      tal[#tal + 1] = pts
    end
  end
  local talents = table.concat(tal, "/")
  local hash = table.concat(ids, ",") .. "|" .. talents
  if not db.builds[hash] then
    db.buildCount = db.buildCount + 1
    db.builds[hash] = { n = db.buildCount, first = time(), items = items, talents = talents,
      lvl = UnitLevel("player") }
  end
  return hash
end

------------------------------------------------------------------------
-- Fight-loggning
------------------------------------------------------------------------
local function SetPrimary(unit)
  if not fight or fight.primary then return end
  if not UnitExists(unit) or UnitIsPlayer(unit) or not UnitCanAttack("player", unit) then return end
  local guid = Safe(UnitGUID(unit))
  if not NpcID(guid) then return end
  fight.primary = guid
  fight.npc = NpcID(guid)
  fight.mob = Safe(UnitName(unit))
  fight.mlvl = Safe(UnitLevel(unit))
  local cls = Safe(UnitClassification(unit))
  fight.elite = (cls == "elite" or cls == "rareelite" or cls == "worldboss") or nil
  local pct, max = HealthPct(unit)
  -- max 100 = spelet visar bara procent, inte riktigt liv: ingen DPS då
  if max == 100 then max = nil end
  fight.hp0, fight.hp = pct, max
end

local function NoteEnemy(unit)
  if not fight or not unit or not UnitExists(unit) or UnitIsPlayer(unit) then return end
  if not UnitCanAttack("player", unit) or not UnitAffectingCombat(unit) then return end
  -- bara mobs som slåss mot dig (din hotlista) eller din target – inte andras mobs runt dig
  local threat = UnitThreatSituation and Safe(UnitThreatSituation("player", unit))
  if not threat and not UnitIsUnit(unit, "target") then return end
  local guid = Safe(UnitGUID(unit))
  if guid and NpcID(guid) then fight.enemies[guid] = true end
end

-- Form just nu: caster / bear / cat / moonkin / other
local FORM_IDS = { [1] = "cat", [5] = "bear", [8] = "bear", [31] = "moonkin" }
local function CurrentForm()
  local isDruid = select(2, UnitClass("player")) == "DRUID"
  -- Andra klasser: stance/form med sitt eget namn (Battle Stance, Stealth, Ghost Wolf ...)
  if not isDruid and GetShapeshiftForm and GetShapeshiftFormInfo then
    local idx = GetShapeshiftForm()
    if idx and idx > 0 then
      local spellID = select(4, GetShapeshiftFormInfo(idx))
      if spellID then return "s" .. spellID end
    end
    return "caster"
  end
  local id = GetShapeshiftFormID and GetShapeshiftFormID()
  if id then return FORM_IDS[id] or "other" end
  local pt = UnitPowerType("player")
  if pt == 1 and select(2, UnitClass("player")) == "DRUID" then return "bear" end
  if pt == 3 and select(2, UnitClass("player")) == "DRUID" then return "cat" end
  return "caster"
end
FL.CurrentForm = CurrentForm

local lastFightEnd   -- time() när förra fighten slutade

local function StartFight()
  local now = GetTime()
  -- Vila och "restid" efter förra fighten hör till den fighten (vad den kostade i tid)
  local prev = db.fights[#db.fights]
  if prev and lastFightEnd and prev.t == lastFightEnd then
    local gap = time() - lastFightEnd
    if gap <= 120 then
      prev.gapAfter = gap
      prev.restAfter = math.min(restAcc, gap)
    end
  end
  fight = {
    start = now, casts = {}, open = {}, enemies = {}, cost = 0,
    pw0 = PowerPct(), hpMin = HealthPct("player") or 1,
    lvl = UnitLevel("player"), pwType = UnitPowerType("player"),
    rest = restAcc, form = CurrentForm(),
  }
  restAcc = 0
  -- casts precis före striden hör till öppningen (t.ex. Frostbolt som drar mobben)
  for _, c in ipairs(recentCasts) do
    if now - c.t <= PRECAST_WINDOW then
      fight.first = fight.first and math.min(fight.first, c.t) or c.t
      fight.casts[c.id] = (fight.casts[c.id] or 0) + 1
      fight.cost = fight.cost + c.cost
      if c.harmful and #fight.open < 3 then table.insert(fight.open, c.id) end
    end
  end
  if fight.pw0 then
    local max = ManaMax()
    if max then fight.pw0 = math.min(1, fight.pw0 + fight.cost / max) end
  end
  wipe(recentCasts)
  SetPrimary("target")
  NoteEnemy("target")
end

local function OnCast(id)
  local now = GetTime()
  local cost, ptype = SpellCost(id)
  if ptype and ptype ~= 0 then cost = 0 end   -- bara mana räknas som kostnad
  local harmful = IsHarmful(id)
  if FL.NoteDot then FL.NoteDot(id) end
  if FL.NoteRoot then FL.NoteRoot(id) end
  if FL.NoteHistory then FL.NoteHistory(id) end
  if FL.NoteBuffCast then FL.NoteBuffCast(id) end
  if FL.NoteCooldown then FL.NoteCooldown(id) end
  if fight then
    fight.first = fight.first or now
    fight.casts[id] = (fight.casts[id] or 0) + 1
    fight.cost = fight.cost + cost
    if harmful and #fight.open < 3 then table.insert(fight.open, id) end
  else
    table.insert(recentCasts, { id = id, t = now, cost = cost, harmful = harmful })
    if #recentCasts > 6 then table.remove(recentCasts, 1) end
  end
end

local function CheckPrimaryDeath(unit)
  if not fight or not fight.primary or fight.killAt then return end
  if Safe(UnitGUID(unit)) ~= fight.primary then return end
  if UnitIsDead(unit) then fight.killAt = GetTime() end
end

local function Average(list, field)
  local sum, n = 0, 0
  for _, f in ipairs(list) do
    if f[field] then sum, n = sum + f[field], n + 1 end
  end
  return n > 0 and sum / n or nil, n
end

local function Comparable(f, lvl)
  return f.killed and not f.died and f.mobs <= 1 and math.abs(f.lvl - lvl) <= 1
end

local function FinishFight(f)
  if fight == f then fight = nil end   -- en ny fight kan redan ha börjat
  if not f or not f.primary then return end   -- ingen fiende vi kunde följa
  local endAt = f.killAt or GetTime()
  local startAt = math.min(f.first or f.start, f.start)
  local rec = {
    t = time(), lvl = f.lvl, cls = select(2, UnitClass("player")),
    npc = f.npc, mob = f.mob, mlvl = f.mlvl, elite = f.elite,
    killed = f.killAt and true or nil, died = f.died,
    ttk = math.max(0.5, endAt - startAt),
    mobs = 0, open = f.open, casts = f.casts,
    pwType = f.pwType, pw0 = f.pw0, pw1 = PowerPct(), cost = f.cost,
    hpLost = 1 - (f.hpMin or 1), build = CurrentBuild(),
    rest = f.rest, maxPw = ManaMax(),
    int = Safe((UnitStat("player", 4))), spi = Safe((UnitStat("player", 5))),
    form = f.form, formEnd = CurrentForm(),
  }
  if rec.formEnd == rec.form then rec.formEnd = nil end
  if rec.rest and rec.rest > 120 then rec.rest = nil end   -- längre paus = inte vila mellan fights
  for _ in pairs(f.enemies) do rec.mobs = rec.mobs + 1 end
  if rec.mobs == 0 then rec.mobs = 1 end
  -- Ungefärlig DPS: mobbens liv / tid (ensam, mobben på (nästan) fullt liv)
  if rec.killed and f.hp and f.hp0 and f.hp0 >= 0.9 and rec.mobs == 1 then
    rec.dps = f.hp * f.hp0 / rec.ttk
  end
  if not next(rec.casts) and not rec.killed then return end   -- t.ex. bara blev slagen på
  table.insert(db.fights, rec)
  lastFightEnd = rec.t
  while #db.fights > MAX_FIGHTS do table.remove(db.fights, 1) end

  -- Kort sammanfattning
  if db.chat and rec.killed and not rec.died then
    local same = {}
    for i = 1, #db.fights - 1 do
      local o = db.fights[i]
      if Comparable(o, rec.lvl) then same[#same + 1] = o end
    end
    local avgDps, nDps = Average(same, "dps")
    local avgTtk = Average(same, "ttk")
    local cmp = ""
    if rec.dps and avgDps and nDps >= MIN_GROUP then
      local d = (rec.dps / avgDps - 1) * 100
      cmp = string.format(FKL" · %s%d%% mot ditt snitt", d >= 0 and "+" or "", d)
    elseif avgTtk and #same >= MIN_GROUP then
      local d = (avgTtk / rec.ttk - 1) * 100
      cmp = d >= 0 and string.format(FKL" · %d%% snabbare än snittet", d)
        or string.format(FKL" · %d%% långsammare än snittet", -d)
    end
    Print(string.format("%s %.1f s%s%s", rec.mob or "?", rec.ttk,
      rec.dps and string.format(" · ~%d DPS", rec.dps) or "", cmp))
  end
  if FL.frame and FL.frame:IsShown() then FL.Refresh() end
  -- uppdatera rotations-macron (utanför strid) om den är påslagen
  if db.macroAuto and FL.UpdateMacro and not InCombatLockdown() then FL.UpdateMacro(true) end
end

------------------------------------------------------------------------
-- Analys
------------------------------------------------------------------------
-- Fart: DPS om den finns i de flesta fights, annars 1 / tid (högre = bättre)
local function Score(list)
  local dps, nD = Average(list, "dps")
  if dps and nD >= #list / 2 then return dps, "dps" end
  local ttk = Average(list, "ttk")
  return ttk and (1 / ttk) or 0, "ttk"
end

local function OpenerKey(f)
  if #f.open == 0 then return FKL"Närstrid / inget" end
  local parts = {}
  for i = 1, math.min(2, #f.open) do parts[i] = SpellLabel(f.open[i]) end
  return table.concat(parts, " » ")
end

local function ComparableFights()
  local lvl, list = UnitLevel("player"), {}
  for _, f in ipairs(db.fights) do
    if Comparable(f, lvl) then list[#list + 1] = f end
  end
  return list
end

local function GroupStats(list)
  local s = { n = #list }
  s.dps = Average(list, "dps")
  s.ttk = Average(list, "ttk")
  s.hpLost = Average(list, "hpLost")
  local oom, mana = 0, 0
  for _, f in ipairs(list) do
    if f.pw1 then
      mana = mana + 1
      if f.pw1 < 0.1 then oom = oom + 1 end
    end
  end
  s.oom = mana > 0 and oom / mana or nil
  s.score = Score(list)
  return s
end

local function Openers(list)
  local groups = {}
  for _, f in ipairs(list) do
    local k = OpenerKey(f)
    groups[k] = groups[k] or {}
    table.insert(groups[k], f)
  end
  local out = {}
  for k, g in pairs(groups) do
    local s = GroupStats(g)
    s.key = k
    out[#out + 1] = s
  end
  table.sort(out, function(a, b) return a.score > b.score end)
  return out
end

-- Per ability: fights med den jämfört med fights utan den
local function Abilities(list)
  local used = {}
  for _, f in ipairs(list) do
    for id, n in pairs(f.casts) do
      local u = used[id] or { casts = 0, with = {}, id = id }
      u.casts = u.casts + n
      table.insert(u.with, f)
      used[id] = u
    end
  end
  local out = {}
  for id, u in pairs(used) do
    local without = {}
    for _, f in ipairs(list) do
      if not f.casts[id] then without[#without + 1] = f end
    end
    u.label = SpellLabel(id)
    u.base = SpellBaseName(id)
    u.nWith, u.nWithout = #u.with, #without
    u.perFight = u.casts / #u.with
    u.cost = SpellCost(id)
    u.scoreWith = Score(u.with)
    u.scoreWithout = #without > 0 and Score(without) or nil
    if u.scoreWithout and u.scoreWithout > 0 then
      u.diff = (u.scoreWith / u.scoreWithout - 1) * 100
    end
    out[#out + 1] = u
  end
  table.sort(out, function(a, b) return a.casts > b.casts end)
  return out
end

local function Pct(x) return x and string.format("%d%%", x * 100) or "-" end
local function Num(x, fmt) return x and string.format(fmt or "%.1f", x) or "-" end

local function Signed(d)
  return string.format("%s%d%%", d >= 0 and "+" or "", d)
end

local function Tips(list)
  local tips = {}
  local ops = Openers(list)
  local enough = {}
  for _, o in ipairs(ops) do
    if o.n >= MIN_TIP then enough[#enough + 1] = o end
  end
  -- a) bästa mot sämsta öppning
  if #enough >= 2 and enough[#enough].score > 0 then
    local best, worst = enough[1], enough[#enough]
    local d = (best.score / worst.score - 1) * 100
    if d >= 10 then
      tips[#tips + 1] = string.format(FKL"Börja med |cffffffff%s|r i stället för |cffffffff%s|r: %d%% snabbare kills (%d mot %d fights).",
        best.key, worst.key, d, best.n, worst.n)
    end
    -- b) börja aldrig med
    local sum = 0
    for _, o in ipairs(enough) do sum = sum + o.score end
    local avg = sum / #enough
    for _, o in ipairs(enough) do
      if avg > 0 and o.score < avg * 0.8 then
        tips[#tips + 1] = string.format(FKL"|cffff5555Undvik att börja med %s|r – %d%% långsammare än dina andra öppningar.",
          o.key, (1 - o.score / avg) * 100)
      end
    end
  end
  -- c) slut på mana
  for _, o in ipairs(enough) do
    if o.oom and o.oom >= 0.3 then
      tips[#tips + 1] = string.format(FKL"Med öppningen %s har du under 10%% mana kvar i %s av fighterna.", o.key, Pct(o.oom))
    end
  end
  -- d) abilities som lönar sig / inte lönar sig
  local abil = Abilities(list)
  for _, u in ipairs(abil) do
    if u.diff and u.nWith >= MIN_TIP and u.nWithout >= MIN_TIP then
      if u.diff >= 10 then
        tips[#tips + 1] = string.format(FKL"Använd |cffffffff%s|r oftare: fights med den går %d%% snabbare.", u.label, u.diff)
      elseif u.diff <= -10 then
        tips[#tips + 1] = string.format(FKL"%s verkar inte löna sig: fights med den går %d%% långsammare.", u.label, -u.diff)
      end
    end
  end
  -- e) olika ranker av samma ability
  local byName = {}
  for _, u in ipairs(abil) do
    if u.nWith >= MIN_TIP then
      byName[u.base] = byName[u.base] or {}
      table.insert(byName[u.base], u)
    end
  end
  for name, ranks in pairs(byName) do
    if #ranks >= 2 then
      local function rankOf(u) return tonumber(u.label:match("%(R(%d+)%)$")) or 0 end
      table.sort(ranks, function(a, b) return rankOf(a) < rankOf(b) end)
      local lo, hi = ranks[1], ranks[#ranks]
      if lo.scoreWith > 0 and hi.scoreWith > 0 and lo.cost > 0 then
        local speed = (hi.scoreWith / lo.scoreWith - 1) * 100
        local mana = (hi.cost / lo.cost - 1) * 100
        tips[#tips + 1] = string.format(FKL"%s: %s ger %s fart men kostar %s mana mot %s. Lägre rank när manan är knapp.",
          name, hi.label, Signed(speed), Signed(mana), lo.label)
      end
    end
  end
  -- f) dödsfall
  local lvl, deaths, byOpen = UnitLevel("player"), 0, {}
  for _, f in ipairs(db.fights) do
    if f.died and math.abs(f.lvl - lvl) <= 1 then
      deaths = deaths + 1
      local k = OpenerKey(f)
      byOpen[k] = (byOpen[k] or 0) + 1
    end
  end
  if deaths >= 2 then
    local worstK, worstN = nil, 0
    for k, n in pairs(byOpen) do if n > worstN then worstK, worstN = k, n end end
    tips[#tips + 1] = string.format(FKL"Du har dött %d gånger på den här nivån, %d av dem efter öppningen %s.", deaths, worstN, worstK)
  end
  if #tips == 0 then
    tips[1] = string.format(FKL"För lite data än (%d jämförbara fights). Tips kommer när du har minst %d fights per öppning eller ability.",
      #list, MIN_TIP)
  end
  return tips
end

------------------------------------------------------------------------
-- Mana: Intellect eller Spirit?
------------------------------------------------------------------------
local MANA_PER_INT = 15       -- Classic: varje Intellect över 20 ger 15 mana

-- Regen per sekund från Spirit (samma källa som karaktärsfönstrets Spirit-tooltip,
-- t.ex. Spirit 25 » 31 mana per 5 s)
local function RegenPerSec()
  if GetUnitManaRegenRateFromSpirit then
    local ok, r = pcall(GetUnitManaRegenRateFromSpirit, "player")
    r = ok and Safe(r) or nil
    if r and r > 0 then return r end
  end
  if GetManaRegen then
    local ok, base = pcall(GetManaRegen)
    base = ok and Safe(base) or nil
    if base and base > 0 then return base end
  end
end

local function ManaEconomy(list)
  local m = { n = 0 }
  local maxPw = ManaMax()
  if not maxPw then return nil end
  m.max = maxPw
  m.int = Safe((UnitStat("player", 4)))
  m.spi = Safe((UnitStat("player", 5)))
  m.regen = RegenPerSec()
  local cost, nCost, oom, nPw, rest, nRest, ttk = 0, 0, 0, 0, 0, 0, 0
  for _, f in ipairs(list) do
    if f.pw1 then
      m.n = m.n + 1
      if f.cost and f.cost > 0 then cost, nCost = cost + f.cost, nCost + 1 end
      if f.pw1 then
        nPw = nPw + 1
        if f.pw1 < 0.1 then oom = oom + 1 end
      end
      if f.rest then
        rest, nRest = rest + f.rest, nRest + 1
        ttk = ttk + f.ttk
      end
    end
  end
  if m.n == 0 then return m end
  m.cost = nCost > 0 and cost / nCost or nil
  m.oom = nPw > 0 and oom / nPw or nil
  m.restPerKill = nRest > 0 and rest / nRest or nil
  m.restShare = (nRest > 0 and rest + ttk > 0) and rest / (rest + ttk) or nil
  m.killsPerBar = m.cost and m.cost > 0 and m.max / m.cost or nil
  -- +10 Intellect: större pool
  if m.cost and m.cost > 0 then
    m.killsPerBarInt = (m.max + 10 * MANA_PER_INT) / m.cost
  end
  -- +10 Spirit: regen ungefär proportionell mot Spirit
  if m.regen and m.spi and m.spi > 0 and m.cost then
    local regen10 = m.regen * (m.spi + 10) / m.spi
    m.refillNow = m.cost / m.regen               -- sekunder vila per kill nu
    m.refillSpi = m.cost / regen10               -- med +10 Spirit
    m.regen10 = regen10
  end
  return m
end

local function ManaAdvice(m)
  if not m or m.n < MIN_TIP then return nil end
  if m.oom and m.oom >= 0.2 then
    return string.format(FKL"|cffffffffIntellect först:|r du har under 10%% mana kvar i %s av fighterna. Större pool = du hinner döda klart utan att få slut.",
      Pct(m.oom))
  end
  if m.restShare and m.restShare >= 0.25 then
    local save = (m.refillNow and m.refillSpi) and string.format(FKL" +10 Spirit sparar ungefär %.0f s vila per kill.", m.refillNow - m.refillSpi) or ""
    return string.format(FKL"|cffffffffSpirit:|r du vilar %s av tiden mellan fights.%s Kom ihåg: Spirit-regen gäller först 5 s efter din senaste cast.",
      Pct(m.restShare), save)
  end
  return FKL"Manan räcker bra just nu – satsa hellre på det som ger mer skada (t.ex. spell damage, vapen) eller Stamina."
end

------------------------------------------------------------------------
-- Spellrådgivare: läs skadan ur spellens tooltip och tänd bästa knappen
------------------------------------------------------------------------
local GCD = 1.5
local parsed = {}          -- [spellID] = data eller false (ingen skadespell)
local dots = {}            -- ["guid:namn"] = tid då DoT:en går ut
local advice = { id = nil, mode = nil }

local function SpellDesc(id)
  local d
  if C_Spell and C_Spell.GetSpellDescription then d = C_Spell.GetSpellDescription(id) end
  if (not d or d == "") and GetSpellDescription then d = GetSpellDescription(id) end
  return Safe(d)
end

local function CastTime(id)
  if C_Spell and C_Spell.GetSpellInfo then
    local i = C_Spell.GetSpellInfo(id)
    if i and i.castTime then return i.castTime / 1000 end
  end
  if GetSpellInfo then
    local ct = select(4, GetSpellInfo(id))
    if ct then return ct / 1000 end
  end
  return 0
end

-- "Burns the enemy for 7 to 9 Arcane damage and then an additional 12 Arcane damage over 9 sec."
-- » direkt 8, DoT 12 över 9 s
local function ParseSpell(id)
  if parsed[id] ~= nil then return parsed[id] or nil end
  local d = SpellDesc(id)
  if not d or d == "" then   -- inte laddad än, försök igen senare
    if C_Spell and C_Spell.RequestLoadSpellData then C_Spell.RequestLoadSpellData(id) end
    return nil
  end
  d = d:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
  local low = d:lower()
  if not low:find("damage") or not IsHarmful(id) then
    parsed[id] = false
    return nil
  end
  -- Crowd control (Entangling Roots m.fl.) ska inte föreslås som skadespell
  for _, w in ipairs({ "root", "stun", "fear", "sleep", "incapacitat", "polymorph" }) do
    if low:find(w) then
      parsed[id] = false
      return nil
    end
  end
  local data = { id = id, name = SpellBaseName(id), direct = 0 }
  -- skola (för spell damage från gear och crit-chans)
  local SCHOOLS = { holy = 2, fire = 3, nature = 4, frost = 5, shadow = 6, arcane = 7 }
  for word in low:gmatch("(%a+) damage") do
    if SCHOOLS[word] then data.school = SCHOOLS[word] break end
  end

  -- Combo point-finishers (rogue, Cat): "1 point: 6-10 damage, 2 points: 12-16 damage ..."
  local finisher = {}
  for p, lo, hi in low:gmatch("(%d) points?: (%d+)%-(%d+)") do
    finisher[tonumber(p)] = (tonumber(lo) + tonumber(hi)) / 2
  end
  if next(finisher) then
    data.finisher = finisher
    data.direct = finisher[1] or 0
  else
    -- Spells: "7 to 9 Arcane damage" + DoT "12 Arcane damage over 9 sec"
    local dot, dur = low:match("(%d+)[%a ]-damage over (%d+) sec")
    data.dot, data.dur = tonumber(dot), tonumber(dur)
    local lo, hi = low:match("(%d+) to (%d+)")
    if lo then
      data.direct = (tonumber(lo) + tonumber(hi)) / 2
    else
      local one = tonumber(low:match("for (%d+)[%a ]-damage"))
      if one and one ~= data.dot then data.direct = one end
    end
    -- Fysiska attacker: vapenskada + bonus (läggs på live, se WeaponPart)
    if data.direct == 0 and not data.dot then
      local pct = tonumber(low:match("(%d+)%% weapon damage"))
      local plus = tonumber(low:match("weapon damage plus (%d+)") or low:match("(%d+) damage in addition")
        or low:match("melee damage by (%d+)") or low:match("attack damage by (%d+)")
        or low:match("next attack by (%d+)"))
      if pct or plus then
        data.weaponPct = (pct or 100) / 100
        data.direct = plus or 0
        data.physical = true
        -- "Nästa slag"-attacker (Heroic Strike, Maul, Raptor Strike) ersätter ett slag du
        -- ändå hade gjort: bara bonusen är extra skada
        if low:find("melee damage by") or low:find("next attack") or low:find("next melee") then
          data.weaponPct = 0
          data.nextSwing = true
        end
      end
    end
  end
  if (data.direct <= 0 and not data.dot and not data.physical) or (data.nextSwing and data.direct <= 0) then
    parsed[id] = false
    return nil
  end

  local cost, ptype = SpellCost(id)
  data.cost, data.ptype = cost, ptype or MANA
  data.cast = CastTime(id)
  data.time = math.max(data.cast, GCD)
  parsed[id] = data
  return data
end

-- Snittskada för en vapenträff just nu (med form, vapen och Attack Power)
local function WeaponAvg()
  local lo, hi = UnitDamage("player")
  lo, hi = Safe(lo), Safe(hi)
  if not lo or not hi then return 0 end
  return (lo + hi) / 2
end

-- Talanger som ökar skada/crit för vissa spells (fylls i längre ner)
FL.TalentMod = FL.TalentMod or function() return 1, 0 end

-- Total skada för en spell just nu – med vapen, combo points, spell damage från
-- gear, talanger och din crit-chans. sim (valfri) = tänkt läge längre fram i kön.
local function SpellTotal(data, guid, sim)
  local direct = data.direct
  if data.physical then direct = WeaponAvg() * data.weaponPct + data.direct end
  if data.finisher then
    local cp = sim and sim.cp or Safe(GetComboPoints and GetComboPoints("player", "target")) or 0
    direct = data.finisher[math.min(cp, 5)] or 0
  end
  local dot = data.dot or 0

  -- Gear: +spell damage. Classic-tumregel: direktskada får cast-tid/3,5 av bonusen
  -- (minst 1,5 s), DoT får varaktighet/15; spells med både och delar på den.
  if not data.physical and data.school and GetSpellBonusDamage then
    local sp = Safe(GetSpellBonusDamage(data.school)) or 0
    if sp > 0 then
      local hybrid = direct > 0 and dot > 0
      local share = hybrid and 0.5 or 1
      if direct > 0 then direct = direct + sp * (math.max(data.cast, GCD) / 3.5) * share end
      if dot > 0 and data.dur then dot = dot + sp * math.min(1, data.dur / 15) * share end
    end
  end

  -- Talanger: "+10% skada på Wrath", "+5% crit på Moonfire" osv.
  local mult, critAdd = FL.TalentMod(data.name)
  direct, dot = direct * mult, dot * mult

  -- Crit: förväntad extra skada (spells +50 %, vapenslag +100 % vid crit)
  local crit
  if data.physical then
    crit = GetCritChance and Safe(GetCritChance())
  elseif data.school and GetSpellCritChance then
    crit = Safe(GetSpellCritChance(data.school))
  end
  crit = ((crit or 0) + critAdd) / 100
  direct = direct * (1 + crit * (data.physical and 1 or 0.5))

  local untilT = guid and dots[guid .. ":" .. data.name]
  if dot > 0 and ((untilT and untilT > GetTime()) or (sim and sim.dots[data.name])) then
    dot = 0   -- DoT:en sitter redan (eller sätts av en attack tidigare i kön)
  end
  return direct + dot, direct
end

function FL.ClearSpellCache() wipe(parsed) end

-- Har den här DoT:en redan satts på targeten?
local function DotActive(guid, name)
  local untilT = guid and dots[guid .. ":" .. name]
  return untilT and untilT > GetTime()
end

function FL.NoteDot(id)
  local data = ParseSpell(id)
  local guid = Safe(UnitGUID("target"))
  if data and data.dot and data.dur and guid then
    dots[guid .. ":" .. data.name] = GetTime() + data.dur
  end
end

-- Knappar på actionbars (Blizzard, Bartender, Dominos)
local BUTTONS = {
  { "ActionButton", 12 }, { "MultiBarBottomLeftButton", 12 }, { "MultiBarBottomRightButton", 12 },
  { "MultiBarRightButton", 12 }, { "MultiBarLeftButton", 12 },
  { "BT4Button", 120 }, { "DominosActionButton", 120 },
}

local slotOf = {}     -- [spellID] = actionbar-plats (för att läsa knappens cooldown)
local buttonOf = {}   -- [spellID] = knappen (för att läsa nedräkningen som syns på den)

local function ButtonSpell(b)
  local slot = b.action or (b.GetAttribute and b:GetAttribute("action"))
  slot = Safe(slot)
  if type(slot) ~= "number" or not HasAction(slot) then return end
  local kind, id = GetActionInfo(slot)
  if kind == "macro" and GetMacroSpell then id = GetMacroSpell(id) elseif kind ~= "spell" then id = nil end
  if id then
    slotOf[id] = slot
    buttonOf[id] = b
  end
  return id
end

local function EachButton(fn)
  for _, p in ipairs(BUTTONS) do
    for i = 1, p[2] do
      local b = _G[p[1] .. i]
      if b and b:IsVisible() then fn(b) end
    end
  end
end

-- Alla damage-spells du kan: först de på dina bars, sedan resten av spellbooken
-- (alla ranker – en lägre rank kan vara bäst när manan är knapp).
local barCache, barCacheTime
local function BarSpells()
  -- samma bildruta: återanvänd (rådgivaren frågar flera gånger per uträkning)
  local now = GetTime()
  if barCache and barCacheTime == now then return barCache end
  local seen, out, barNames = {}, {}, {}
  local function add(data, onBar)
    data.onBar = onBar
    -- aktuella värden (vapen, gear, talanger, combo points kan ha ändrats)
    data.total = SpellTotal(data, nil)
    data.dps = data.total / data.time
    data.dpr = data.cost > 0 and data.total / data.cost or nil
    out[#out + 1] = data
  end
  -- 1) allt på dina actionbars (alla ranker du lagt dit)
  EachButton(function(b)
    local id = ButtonSpell(b)
    if id and not seen[id] then
      seen[id] = true
      local data = ParseSpell(id)
      if data then
        barNames[data.name] = true
        add(data, true)
      end
    end
  end)
  -- 2) spellbooken: högsta ranken av det du inte har på någon knapp
  if FL.SpellbookIDs then
    local best = {}
    for _, id in ipairs(FL.SpellbookIDs()) do
      if not seen[id] then
        local data = ParseSpell(id)
        if data and not barNames[data.name] then
          local r = tonumber(SpellLabel(id):match("%(R(%d+)%)$")) or 0
          local b = best[data.name]
          if not b or r > b.r then best[data.name] = { r = r, data = data } end
        end
      end
    end
    for _, e in pairs(best) do add(e.data, false) end
  end
  barCache, barCacheTime = out, now
  return out
end
FL.BarSpells = BarSpells

------------------------------------------------------------------------
-- Cooldowns. Forever döljer ibland cooldown-tiderna för addons, så vi
-- frågar på flera sätt och kommer dessutom ihåg själva när du använde något.
------------------------------------------------------------------------
local scanTip
local function TooltipCooldown(id)
  -- 1) modern tooltip-data
  if C_TooltipInfo and C_TooltipInfo.GetSpellByID then
    local ok, info = pcall(C_TooltipInfo.GetSpellByID, id)
    if ok and info and info.lines then
      for _, line in ipairs(info.lines) do
        for _, txt in ipairs({ Safe(line.leftText), Safe(line.rightText) }) do
          if type(txt) == "string" then
            local m = tonumber(txt:match("(%d+%.?%d*) min cooldown"))
            local s = tonumber(txt:match("(%d+%.?%d*) sec cooldown"))
            if m then return m * 60 elseif s then return s end
          end
        end
      end
    end
  end
  -- 2) en osynlig tooltip som vi läser raderna ur (fungerar i alla klientversioner)
  if not scanTip then
    scanTip = CreateFrame("GameTooltip", "FightLogScanTip", nil, "GameTooltipTemplate")
    scanTip:SetOwner(WorldFrame, "ANCHOR_NONE")
  end
  scanTip:ClearLines()
  if not pcall(scanTip.SetSpellByID, scanTip, id) then return 0 end
  for i = 1, scanTip:NumLines() do
    for _, side in ipairs({ FKL"Left", FKL"Right" }) do
      local fs = _G["FightLogScanTipText" .. side .. i]
      local txt = fs and Safe(fs:GetText())
      if type(txt) == "string" then
        local m = tonumber(txt:match("(%d+%.?%d*) min cooldown"))
        local s = tonumber(txt:match("(%d+%.?%d*) sec cooldown"))
        if m then return m * 60 elseif s then return s end
      end
    end
  end
  return 0
end

-- Hur lång cooldown en spell har (sekunder)
local cdLength = {}
local function BaseCooldown(id)
  if cdLength[id] then return cdLength[id] end
  local ms = GetSpellBaseCooldown and Safe(GetSpellBaseCooldown(id))
  local sec = (ms or 0) / 1000
  if sec <= 0 then sec = TooltipCooldown(id) end
  cdLength[id] = sec
  return sec
end

-- Kom ihåg själv när en spell med cooldown användes – både per ID och per namn,
-- eftersom en spell kan ha ett annat ID när den castas än på knappen.
function FL.NoteCooldown(id)
  if not db then return end
  local name = SpellBaseName(id)
  local len = BaseCooldown(id)
  -- samma namn på en knapp med känd cooldown (t.ex. racials med annat cast-ID)
  if len <= GCD then
    for barID in pairs(slotOf) do
      if barID ~= id and SpellBaseName(barID) == name then
        len = math.max(len, BaseCooldown(barID))
      end
    end
  end
  if len > GCD then
    db.cdUntil = db.cdUntil or {}
    db.cdByName = db.cdByName or {}
    db.cdUntil[id] = GetTime() + len
    db.cdByName[name] = GetTime() + len
  end
end

local function Running(start, dur, now)
  start, dur = Safe(start), Safe(dur)
  if type(start) ~= "number" or type(dur) ~= "number" then return false end
  -- vissa API:er ger millisekunder
  if dur > 1000 then start, dur = start / 1000, dur / 1000 end
  return start > 0 and dur > GCD + 0.1 and (start + dur - now) > 0.1
end

-- Svarar på om cooldownen är igång, och varför (för /fl cd)
local function CooldownSources(id)
  local now = GetTime()
  local src = {}
  local untilT = db and db.cdUntil and db.cdUntil[id]
  src.note = untilT and untilT > now + 0.1 and (untilT - now) or nil
  local byName = db and db.cdByName and db.cdByName[SpellBaseName(id)]
  src.noteName = byName and byName > now + 0.1 and (byName - now) or nil
  if C_Spell and C_Spell.GetSpellCooldown then
    local ok, cd = pcall(C_Spell.GetSpellCooldown, id)
    if ok and type(cd) == "table" and Running(cd.startTime, cd.duration, now) then src.spell = true end
  end
  if not src.spell and GetSpellCooldown then
    local ok, s, d = pcall(GetSpellCooldown, id)
    if ok and Running(s, d, now) then src.spell = true end
  end
  local slot = slotOf[id]
  if slot and GetActionCooldown then
    local ok, s, d = pcall(GetActionCooldown, slot)
    if ok and Running(s, d, now) then src.action = true end
  end
  -- nedräkningen som syns på knappen
  local b = buttonOf[id]
  local cdf = b and (b.cooldown or b.Cooldown or (b:GetName() and _G[b:GetName() .. "Cooldown"]))
  if cdf and cdf.GetCooldownTimes and cdf:IsShown() then
    local ok, s, d = pcall(cdf.GetCooldownTimes, cdf)
    if ok and Running(s, d, now) then src.swirl = true end
  end
  return src
end

local function OnCooldown(id)
  local s = CooldownSources(id)
  return (s.note or s.noteName or s.spell or s.action or s.swirl) and true or false
end
FL.OnCooldown = OnCooldown

-- /fl cd: visa vad varje källa säger för dina cooldown-spells
function FL.DebugCooldowns()
  local any = false
  for id in pairs(slotOf) do
    local len = BaseCooldown(id)
    if len > GCD then
      any = true
      local s = CooldownSources(id)
      Print(string.format(FKL"%s (ID %d, %d s): anteckning %s · per namn %s · spell %s · knapp %s · nedräkning %s => %s",
        SpellLabel(id), id, len,
        s.note and string.format("%.0f s", s.note) or "-",
        s.noteName and string.format("%.0f s", s.noteName) or "-",
        s.spell and FKL"ja" or "-", s.action and FKL"ja" or "-", s.swirl and FKL"ja" or "-",
        OnCooldown(id) and FKL"|cffff5555på cooldown|r" or "|cff55ff55redo|r"))
    end
  end
  if not any then Print(FKL"Hittade inga spells med cooldown på dina actionbars.") end
end

local function SpellReady(id)
  local usable, noMana
  if C_Spell and C_Spell.IsSpellUsable then usable, noMana = C_Spell.IsSpellUsable(id)
  elseif IsUsableSpell then usable, noMana = IsUsableSpell(id) end
  if not usable or noMana then return false end
  return not OnCooldown(id)
end

-- Välj bästa spell just nu – för alla klasser och former.
-- "fast"   = resursen räcker » mest skada per sekund
-- "mana"   = resursen är flaskhalsen » mest skada per mana/rage/energy
-- "finish" = en instant attack dödar mobben direkt
-- Spelet säger själv vad som går att använda (form, stance, avstånd), så
-- t.ex. Wrath föreslås aldrig i Bear Form och Maul aldrig som caster.

-- Är targeten långt bort (mobben har inte nått dig än)?
-- Långt bort: casta spells med cast-tid medan den springer, spara DoT/instants.
-- Nära: instants – casts med cast-tid blir fördröjda när du blir slagen (pushback).
-- Spells som flyger till målet (restid innan träff). Spelet ger inte addons
-- restiden, så listan är handskriven (samma som BattleTextForever använder).
local TRAVEL = {
  ["Wrath"] = true, ["Starfire"] = true, ["Fireball"] = true, ["Frostbolt"] = true,
  ["Frostfire Bolt"] = true, ["Pyroblast"] = true, ["Arcane Wrath"] = true,
  ["Shadow Bolt"] = true, ["Soul Fire"] = true, ["Lightning Bolt"] = true,
  ["Chain Lightning"] = true, ["Hammer of Wrath"] = true, ["Arcane Shot"] = true,
  ["Multi-Shot"] = true, ["Aimed Shot"] = true, ["Shoot"] = true, ["Throw"] = true,
}
FL.TRAVEL = TRAVEL

local function TargetFar()
  if not UnitExists("target") then return false end
  -- ~10 yards (duel-avstånd) räknas som nära
  local ok, near = pcall(CheckInteractDistance, "target", 3)
  if ok and near ~= nil then return not near end
  -- om spelet inte svarar: före striden räknas som långt bort
  return not UnitAffectingCombat("player")
end
FL.TargetFar = TargetFar

------------------------------------------------------------------------
-- Kontroll: spells som rotar mobben (Entangling Roots, Frost Nova …).
-- Används i förebyggande syfte: rota innan mobben når dig, så står den kvar
-- på avstånd medan du castar i lugn och ro (ingen pushback).
------------------------------------------------------------------------
local controlParsed = {}
local function ParseControl(id)
  if controlParsed[id] ~= nil then return controlParsed[id] or nil end
  local d = SpellDesc(id)
  if not d or d == "" then return nil end
  local low = d:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):lower()
  if not (low:find("root") or low:find("immobiliz")) or not IsHarmful(id) then
    controlParsed[id] = false
    return nil
  end
  local c = {
    id = id, name = SpellBaseName(id),
    dur = tonumber(low:match("(%d+) sec")) or 10,
    cast = CastTime(id), cost = SpellCost(id),
  }
  controlParsed[id] = c
  return c
end

-- Rotar-spells du har (actionbars först, annars spellbooken)
local function ControlSpells()
  local out, seen = {}, {}
  EachButton(function(b)
    local id = ButtonSpell(b)
    local c = id and not seen[id] and ParseControl(id)
    if id then seen[id] = true end
    if c then
      c.onBar = true
      out[#out + 1] = c
    end
  end)
  if #out == 0 and FL.SpellbookIDs then
    for _, id in ipairs(FL.SpellbookIDs()) do
      local c = ParseControl(id)
      if c then
        c.onBar = false
        out[#out + 1] = c
        break
      end
    end
  end
  return out
end

local function RootActive(guid)
  local untilT = guid and dots[guid .. ":root"]
  return untilT and untilT > GetTime()
end

function FL.NoteRoot(id)
  local c = ParseControl(id)
  local guid = Safe(UnitGUID("target"))
  if c and guid then dots[guid .. ":root"] = GetTime() + c.dur end
end

-- Ska en rot föreslås nu? (sim = tänkt läge i kön)
local function RootSuggestion(sim, guid)
  if not db or db.useControl == false then return end
  if sim and sim.rooted then return end
  if not sim or not sim.virtual then
    if RootActive(guid) then return end
  end
  local arriving
  if sim then
    -- mobben är strax framme: mindre än en cast kvar av springtiden
    arriving = sim.farLeft > 0 and sim.farLeft <= 1
  else
    -- live: mobben slåss med dig och står nära (har nått dig)
    arriving = UnitAffectingCombat("player") and not TargetFar()
  end
  if not arriving then return end
  for _, c in ipairs(ControlSpells()) do
    if SpellReady(c.id) then return c end
  end
end

------------------------------------------------------------------------
-- Avbrott: när targeten castar (särskilt om den helar sig själv) –
-- avbryt med Kick/Pummel/Counterspell/Earth Shock/Bash …
------------------------------------------------------------------------
local interruptParsed = {}
local function ParseInterrupt(id)
  if interruptParsed[id] ~= nil then return interruptParsed[id] or nil end
  local d = SpellDesc(id)
  if not d or d == "" then return nil end
  local low = d:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):lower()
  local ok = IsHarmful(id) and (low:find("interrupt") or low:find("silence") or low:find("stun")
    or low:find("counterspell") or low:find("knock"))
  if not ok then
    interruptParsed[id] = false
    return nil
  end
  local it = { id = id, name = SpellBaseName(id), cast = CastTime(id),
    real = low:find("interrupt") or low:find("silence") }   -- riktigt avbrott (inte bara stun)
  interruptParsed[id] = it
  return it
end

local HEAL_WORDS = { "heal", "renew", "mend", "regrowth", "rejuvenation", "restor", "lifebloom" }

-- Vad castar targeten just nu? → namn, är det en helning?, kan den avbrytas?
local function TargetCast()
  if not UnitExists("target") or not UnitCanAttack("player", "target") then return end
  local name, notInt, spellID
  if UnitCastingInfo then
    local n, _, _, _, _, _, _, ni, sid = UnitCastingInfo("target")
    name, notInt, spellID = Safe(n), Safe(ni), Safe(sid)
  end
  if not name and UnitChannelInfo then
    local n, _, _, _, _, _, ni, sid = UnitChannelInfo("target")
    name, notInt, spellID = Safe(n), Safe(ni), Safe(sid)
  end
  if not name then return end
  local low = name:lower()
  local heal = false
  for _, w in ipairs(HEAL_WORDS) do
    if low:find(w) then heal = true break end
  end
  return { name = name, heal = heal, interruptible = not notInt, spellID = spellID }
end
FL.TargetCast = TargetCast

-- Självlärande "databas" över fiendernas spells: varje gång en mob castar
-- (din target eller en mob med nameplate) sparas spellen per mobtyp.
function FL.NoteEnemyCast(unit, spellID)
  if not db or not unit or unit == "player" or not UnitExists(unit) then return end
  if UnitIsPlayer(unit) or not UnitCanAttack("player", unit) then return end
  local npc = NpcID(UnitGUID(unit))
  if not npc then return end
  FL.NoteEnemy(unit)   -- nivå, mana, elite …
  local name = spellID and SpellBaseName(Safe(spellID) or 0)
  if not name or name == "Närstrid" or name:find("^Spell ") then
    name = Safe(UnitCastingInfo and UnitCastingInfo(unit)) or Safe(UnitChannelInfo and UnitChannelInfo(unit))
  end
  if not name then return end
  local low = name:lower()
  local heal = false
  for _, w in ipairs(HEAL_WORDS) do
    if low:find(w) then heal = true break end
  end
  db.mobSpells = db.mobSpells or {}
  local m = db.mobSpells[npc] or { name = Safe(UnitName(unit)), spells = {} }
  local s = m.spells[name] or { n = 0, heal = heal, id = Safe(spellID) }
  s.n = s.n + 1
  m.spells[name] = s
  m.name = Safe(UnitName(unit)) or m.name
  db.mobSpells[npc] = m
end

-- Fiendelogg: varje mobtyp du ser (target, nameplates, musen) – nivå, elite,
-- om den har mana (caster) och hur många du sett. Spells fylls på av NoteEnemyCast.
local seenGUID = {}
function FL.NoteEnemy(unit)
  if not db or not unit or not UnitExists(unit) then return end
  if UnitIsPlayer(unit) or not UnitCanAttack("player", unit) then return end
  local guid = Safe(UnitGUID(unit))
  local npc = NpcID(guid)
  if not npc then return end
  db.mobSpells = db.mobSpells or {}
  local m = db.mobSpells[npc] or { spells = {} }
  m.name = Safe(UnitName(unit)) or m.name
  local lvl = Safe(UnitLevel(unit))
  if lvl and lvl > 0 then
    m.lvlMin = math.min(m.lvlMin or lvl, lvl)
    m.lvlMax = math.max(m.lvlMax or lvl, lvl)
  end
  local cls = Safe(UnitClassification(unit))
  m.elite = (cls == "elite" or cls == "rareelite" or cls == "worldboss") or nil
  m.rare = (cls == "rare" or cls == "rareelite") or nil
  local maxMana = Safe(UnitPowerMax(unit, 0))
  if UnitPowerType(unit) == 0 and maxMana and maxMana > 0 then m.mana = true end
  m.creature = Safe(UnitCreatureType(unit)) or m.creature
  if guid and not seenGUID[guid] then
    seenGUID[guid] = true
    m.seen = (m.seen or 0) + 1
  end
  m.last = time()
  db.mobSpells[npc] = m
end

-- Hur viktig är en fiende att döda först? helare > caster (mana) > övriga
local function EnemyPriority(npc)
  local m = db and db.mobSpells and db.mobSpells[npc]
  if not m then return 0, nil end
  local heals = false
  for _, s in pairs(m.spells or {}) do if s.heal then heals = true break end end
  if heals then return 3, FKL"helar sig" end
  if m.mana then return 2, FKL"caster – har mana" end
  return 0, nil
end
FL.EnemyPriority = EnemyPriority

-- Slåss du mot flera? Föreslå att byta till den viktigaste (helare/caster)
function FL.PrioritySuggestion()
  if not db or db.usePriority == false or not UnitAffectingCombat("player") then return end
  local enemies, seen = {}, {}
  local function consider(unit)
    if not UnitExists(unit) or UnitIsDead(unit) or UnitIsPlayer(unit) or not UnitCanAttack("player", unit) then return end
    local guid = Safe(UnitGUID(unit))
    if not guid or seen[guid] then return end
    -- bara de som slåss med dig
    local threat = UnitThreatSituation and Safe(UnitThreatSituation("player", unit))
    if not threat and not UnitIsUnit(unit, "target") then return end
    seen[guid] = true
    local npc = NpcID(guid)
    local score, why = EnemyPriority(npc)
    local hp, max = Safe(UnitHealth(unit)), Safe(UnitHealthMax(unit))
    enemies[#enemies + 1] = { unit = unit, name = Safe(UnitName(unit)), score = score, why = why,
      hp = (hp and max and max > 0) and hp / max or 1, isTarget = UnitIsUnit(unit, "target") }
  end
  consider("target")
  for i = 1, 40 do consider("nameplate" .. i) end
  if #enemies < 2 then return end
  table.sort(enemies, function(a, b)
    if a.score ~= b.score then return a.score > b.score end
    return a.hp < b.hp
  end)
  local best = enemies[1]
  if best.isTarget or best.score == 0 then return end
  local cur
  for _, e in ipairs(enemies) do if e.isTarget then cur = e end end
  if cur and cur.score >= best.score then return end
  return best
end

-- En rad i musens tooltip på fiender: caster? helar sig? vad castar den?
function FL.AddEnemyTooltip(tt, unit)
  if not db or not unit or UnitIsPlayer(unit) or not UnitCanAttack("player", unit) then return end
  local npc = NpcID(UnitGUID(unit))
  local m = npc and db.mobSpells and db.mobSpells[npc]
  if not m then return end
  local parts = {}
  local heals, others = {}, {}
  for name, s in pairs(m.spells or {}) do
    if s.heal then heals[#heals + 1] = name else others[#others + 1] = name end
  end
  if #heals > 0 then parts[#parts + 1] = FKL"|cffff6666helar sig: " .. table.concat(heals, ", ") .. "|r" end
  if m.mana then parts[#parts + 1] = FKL"|cff66b3ffcaster (mana)|r" end
  if #others > 0 then
    local o = {}
    for i = 1, math.min(3, #others) do o[i] = others[i] end
    parts[#parts + 1] = "castar: " .. table.concat(o, ", ")
  end
  if #parts == 0 then return end
  tt:AddLine("|cffff8844FightLog:|r " .. table.concat(parts, " · "), 1, 1, 1, true)
  tt:Show()
end

-- Kända spells för din target (mest castade först)
function FL.KnownEnemySpells()
  if not db or not db.mobSpells or not UnitExists("target") then return end
  local npc = NpcID(UnitGUID("target"))
  local m = npc and db.mobSpells[npc]
  if not m then return end
  local list = {}
  for name, s in pairs(m.spells) do list[#list + 1] = { name = name, n = s.n, heal = s.heal, id = s.id } end
  table.sort(list, function(a, b)
    if a.heal ~= b.heal then return a.heal end   -- helningar först
    return a.n > b.n
  end)
  return list
end

-- Förslag: { id = avbrott att trycka nu } eller { tip = text } när inget är redo
function FL.InterruptSuggestion()
  if not db or db.useInterrupt == false then return end
  local cast = TargetCast()
  if not cast or not cast.interruptible then return end
  local known, ready = {}, nil
  local function consider(id, onBar)
    local it = ParseInterrupt(id)
    if not it then return end
    known[#known + 1] = { it = it, onBar = onBar }
    -- bara instants hinner avbryta; riktigt avbrott före stun
    if it.cast == 0 and SpellReady(id) then
      if not ready or (it.real and not ready.it.real) then ready = { it = it, onBar = onBar } end
    end
  end
  local seen = {}
  EachButton(function(b)
    local id = ButtonSpell(b)
    if id and not seen[id] then
      seen[id] = true
      consider(id, true)
    end
  end)
  if not ready and FL.SpellbookIDs then
    for _, id in ipairs(FL.SpellbookIDs()) do
      if not seen[id] then consider(id, false) end
    end
  end
  if ready then
    return { id = ready.it.id, cast = cast, onBar = ready.onBar }
  end
  -- inget redo: tips
  if #known > 0 then
    local k = known[1].it
    local usable = (C_Spell and C_Spell.IsSpellUsable and C_Spell.IsSpellUsable(k.id))
      or (IsUsableSpell and IsUsableSpell(k.id))
    if not usable and not OnCooldown(k.id) then
      return { cast = cast, tip = FKL"byt form och använd " .. k.name .. FKL" (t.ex. Bear Form » Bash)", tipId = k.id }
    end
    return { cast = cast, tip = k.name .. FKL" är inte redo – slå hårt med instants så dör den innan helningen gör skillnad", tipId = k.id }
  end
  if cast.heal then
    return { cast = cast, tip = FKL"du har inget avbrott – slå hårt med instants, eller rota/stunna om du kan" }
  end
end

-- sim.virtual = räkna ut en ordning utan target (för Spells-fliken): full resurs,
-- mobben börjar långt bort, inget känt liv.
local function Recommend(sim)
  local virtual = sim and sim.virtual
  if not db or (not db.advisor and not virtual) then return end
  local guid, hp, hpMax
  if not virtual then
    if not UnitExists("target") or UnitIsDead("target") or not UnitCanAttack("player", "target") then return end
    guid = Safe(UnitGUID("target"))
    hp, hpMax = Safe(UnitHealth("target")), Safe(UnitHealthMax("target"))
    if hpMax == 100 then hp = nil end   -- bara procent: riktigt liv okänt
    if hp and sim then hp = hp - sim.dmg end
    if hp and hp <= 0 then return end   -- mobben är (troligen) död innan dess
  end
  local cp = sim and sim.cp or Safe(GetComboPoints and GetComboPoints("player", "target")) or 0

  local cands = {}
  for _, s in ipairs(BarSpells()) do
    local onCd = sim and sim.used[s.id] and BaseCooldown(s.id) > GCD   -- använd tidigare i kön
    if not onCd and SpellReady(s.id) then
      local total, direct = SpellTotal(s, guid, sim)
      local ok = total > 0
      -- finishers först med 4+ combo points, eller om de dödar direkt
      if s.finisher and cp < 4 and not (hp and direct >= hp) then ok = false end
      if ok then
        cands[#cands + 1] = {
          id = s.id, data = s, cost = s.cost, ptype = s.ptype, cast = s.cast, direct = direct, total = total,
          dps = total / s.time, dpr = s.cost > 0 and total / s.cost or 1e9,
        }
      end
    end
  end
  if #cands == 0 then return end

  -- Avslutare: billigaste instant som dödar direkt
  if hp then
    local kill
    for _, c in ipairs(cands) do
      if c.cast == 0 and c.direct >= hp and (not kill or c.cost < kill.cost) then kill = c end
    end
    if kill then return kill.id, "finish", kill end
  end

  -- Kontroll: rota mobben precis innan den når dig (eller när den står vid dig)
  local root = RootSuggestion(sim, guid)
  if root then
    return root.id, "control", {
      id = root.id, direct = 0, cost = root.cost,
      data = { name = root.name, cost = root.cost, cast = root.cast, onBar = root.onBar, root = true, dur = root.dur },
    }
  end

  -- Avstånd: långt bort = gratis tid för cast-spells; nära = instants undviker pushback.
  -- Bara när det finns både spells med cast-tid och instants att välja mellan.
  local far
  if sim then far = sim.farLeft > 0 else far = TargetFar() end
  local hasCast, hasInstant = false, false
  for _, c in ipairs(cands) do
    if c.cast > 0 then hasCast = true else hasInstant = true end
  end
  if hasCast and hasInstant then
    for _, c in ipairs(cands) do
      local f = 1
      if far then
        -- långt bort: cast-tid (och helst restid) först, DoT/instants sparas tills mobben är nära
        if c.cast > 0 then f = TRAVEL[c.data.name] and 1.6 or 1.4
        elseif c.data.dot then f = 0.5 else f = 0.8 end
      elseif UnitAffectingCombat("player") then
        if c.cast > 0 then f = 0.75 else f = 1.25 end   -- pushback gör casts långsammare
      end
      c.dps, c.dpr = c.dps * f, c.dpr * f
    end
  end

  -- Dina actionbars först: en spell som bara finns i spellbooken väljs bara
  -- om den är minst 15 % bättre än det bästa du har på knapparna.
  local function pick(field)
    local best, barBest
    for _, c in ipairs(cands) do
      if not best or c[field] > best[field] then best = c end
      if c.data.onBar and (not barBest or c[field] > barBest[field]) then barBest = c end
    end
    if best and not best.data.onBar and barBest and barBest[field] >= best[field] * 0.85 then
      return barBest
    end
    return best
  end
  local fast, cheap = pick("dps"), pick("dpr")

  local ptype = UnitPowerType("player")
  local cur, max = Safe(UnitPower("player", ptype)) or 0, Safe(UnitPowerMax("player", ptype)) or 0
  if virtual then cur = max end   -- uträknad ordning: börja med full resurs
  if sim then cur = math.max(0, cur - sim.spent) end
  -- Räcker resursen inte till något i kön längre: föreslå ändå den billigaste,
  -- markerad som "vänta" (manan/energyn fylls på), i stället för att sluta
  if sim and fast.cost > cur and cheap.cost > cur then
    return cheap.id, "mana", cheap, true
  end
  local enough
  if ptype == MANA then
    -- Mana: räcker den för att döda mobben med snabbaste spellen?
    if hp then
      enough = math.ceil(hp / math.max(1, fast.total)) * fast.cost <= cur
    else
      enough = max > 0 and cur / max >= 0.5
    end
  else
    -- Rage/energy fylls på av sig själv: snabbast när du är nära fullt, annars mest per poäng
    enough = max > 0 and cur / max >= 0.8
  end
  if enough then return fast.id, "fast", fast end
  return cheap.id, "mana", cheap
end

-- Kön: nu + de nästa, genom att "låtsas" använda attackerna i tur och ordning.
-- virtual = uträknad ordning utan target (full resurs, mobben börjar långt bort).
local function RecommendQueue(n, virtual)
  local queue = {}
  local sim = {
    virtual = virtual,
    cp = virtual and 0 or Safe(GetComboPoints and GetComboPoints("player", "target")) or 0,
    spent = 0, dmg = 0, dots = {}, used = {},
    -- mobben springer mot dig: räkna med ungefär två casts innan den är framme
    farLeft = (virtual or TargetFar()) and 2 or 0,
  }
  local id, mode, c, wait
  if virtual then id, mode, c, wait = Recommend(sim) else id, mode, c, wait = Recommend(nil) end
  if not id then return queue end
  local usesCP = UnitPowerType("player") == 3   -- energy-klasser (rogue, Cat) bygger combo points
  local waiting = false
  while id and #queue < n do
    waiting = waiting or wait or false   -- när resursen tagit slut får resten av kön "vänta"
    queue[#queue + 1] = { id = id, mode = mode, wait = waiting, far = sim.farLeft > 0,
      onBar = c.data.onBar }
    local d = c.data
    -- räknar vi med att vänta in resurs: börja om från noll i stället för att gå minus
    if wait then sim.spent = 0 end
    sim.spent = sim.spent + (d.cost or 0)
    sim.dmg = sim.dmg + (c.direct or 0)
    sim.used[id] = true
    if d.dot then sim.dots[d.name] = true end
    if d.finisher then sim.cp = 0 elseif usesCP then sim.cp = math.min(5, sim.cp + 1) end
    -- Hur mycket av mobbens "springtid" går åt?
    --  cast-tid + restid: träffen landar sent, du hinner börja nästa cast medan den flyger
    --  cast-tid utan restid: en hel cast
    --  instant: träffar direkt – mobben börjar springa, men du hinner oftast en cast till
    if d.root then
      -- rotad: mobben står kvar på avstånd – ungefär en cast per 2 s av rotens tid
      sim.rooted = true
      sim.farLeft = math.max(1, math.floor((d.dur or 10) / 2))
    elseif (d.cast or 0) > 0 then
      sim.farLeft = sim.farLeft - (TRAVEL[d.name] and 0.75 or 1)
    else
      sim.farLeft = sim.farLeft - 0.5
    end
    id, mode, c, wait = Recommend(sim)
  end
  return queue
end
FL.RecommendQueue = RecommendQueue

local GLOW_COLOR = { fast = { 0.3, 1, 0.4 }, mana = { 0.4, 0.7, 1 }, finish = { 1, 0.82, 0.2 }, control = { 0.8, 0.5, 1 },
  interrupt = { 1, 0.25, 0.2 } }

local function Glow(b)
  if not b.flGlow then
    local w = b:GetWidth()
    local t = b:CreateTexture(nil, "OVERLAY", nil, 7)
    t:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
    t:SetBlendMode("ADD")
    t:SetSize(w * 1.9, w * 1.9)
    t:SetPoint("CENTER")
    local ag = t:CreateAnimationGroup()
    ag:SetLooping("BOUNCE")
    local a = ag:CreateAnimation(FKL"Alpha")
    a:SetFromAlpha(1)
    a:SetToAlpha(0.35)
    a:SetDuration(0.6)
    t.ag = ag
    t:Hide()
    b.flGlow = t
  end
  return b.flGlow
end

local function UpdateAdvisor()
  local queue = RecommendQueue(8)   -- längre kö så att upprepningar kan visas som "×4"
  local id, mode = queue[1] and queue[1].id, queue[1] and queue[1].mode
  -- Castar targeten? Då går avbrottet före allt annat (knappen lyser rött)
  local intr = db and db.advisor and FL.InterruptSuggestion()
  advice.interrupt = intr
  if intr and intr.id then id, mode = intr.id, "interrupt" end
  advice.id, advice.mode, advice.queue = id, mode, queue
  if FL.UpdateQueueFrame then FL.UpdateQueueFrame(queue) end
  EachButton(function(b)
    local on = id and ButtonSpell(b) == id
    if on then
      local t = Glow(b)
      local c = GLOW_COLOR[mode]
      t:SetVertexColor(c[1], c[2], c[3])
      if not t:IsShown() then
        t:Show()
        t.ag:Play()
      end
    elseif b.flGlow and b.flGlow:IsShown() then
      b.flGlow.ag:Stop()
      b.flGlow:Hide()
    end
  end)
end
FL.UpdateAdvisor = UpdateAdvisor
FL.Advice = advice

------------------------------------------------------------------------
-- Kö-rutan nära karaktären (enkel text med ikon):
--   buffar att fixa (helst före fight), cooldowns att använda,
--   nästa attacker ("Wrath ×4") och dina senaste attacker
------------------------------------------------------------------------
local QF
local history = {}             -- { id, t, advised }, senaste först
local HISTORY_SECONDS = 20     -- så länge "Gjort" syns efter senaste attacken
local BUFF_WARN = 120          -- påminn när en buff har mindre än så här kvar (sekunder)
local MODE_SHORT = { fast = "snabbast", mana = FKL"spara resurs", finish = "avsluta!", control = FKL"håll den borta" }
local MODE_COLOR = { fast = "|cff4dff66", mana = "|cff66b3ff", finish = "|cffffd133", control = "|cffcc88ff" }

local function SpellIcon(id)
  if id == 0 then return MELEE_ICON end
  local icon = C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(id)
  if not icon and GetSpellTexture then icon = GetSpellTexture(id) end
  if not icon and GetSpellInfo then icon = select(3, GetSpellInfo(id)) end
  return icon or "Interface\\Icons\\INV_Misc_QuestionMark"
end

local function IconText(id, size)
  return "|T" .. SpellIcon(id) .. ":" .. (size or 18) .. ":" .. (size or 18) .. ":0:0:64:64:5:59:5:59|t "
end

function FL.NoteHistory(id)
  if not (UnitAffectingCombat("player") or (UnitExists("target") and UnitCanAttack("player", "target"))) then return end
  -- vad rådgivaren föreslog precis innan (för ✓/✗)
  table.insert(history, 1, { id = id, t = GetTime(), advised = advice.id })
  if #history > 8 then table.remove(history) end
end

-- Kortkommandot för en spell, läst från knappen på din actionbar
local function Keybind(id)
  local key
  EachButton(function(b)
    if key or ButtonSpell(b) ~= id then return end
    local hk = b.HotKey or (b:GetName() and _G[b:GetName() .. "HotKey"])
    local t = hk and hk:GetText()
    if t and t ~= "" and t ~= RANGE_INDICATOR then key = t end
  end)
  return key
end

-- Alla spells på dina actionbars (även buffar och cooldowns)
local function AllBarSpellIDs()
  local seen, out = {}, {}
  EachButton(function(b)
    local id = ButtonSpell(b)
    if id and not seen[id] then
      seen[id] = true
      out[#out + 1] = id
    end
  end)
  return out
end

-- Buff: hjälpande spell som varar minuter ("... for 30 min.") – t.ex. Mark of the Wild, Thorns
-- Burst-cooldown: hjälpande spell med lång cooldown som ökar skada/crit en kort stund – t.ex. Elune's Light
local kinds = {}
local function SpellKind(id)
  if kinds[id] ~= nil then return kinds[id] or nil end
  local d = SpellDesc(id)
  if not d or d == "" then return nil end
  d = d:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):lower()
  local k = false
  if IsHarmful(id) and d:find("seal") and (d:find("unleash") or d:find("judge")) then
    -- Judgement (Paladin): slår ut din aktiva Seal på fienden
    k = { kind = "judge", name = SpellBaseName(id) }
  elseif not IsHarmful(id) and d:find("only one seal") then
    -- Seal (Paladin): kort stridsbuff som alltid ska vara på när du slåss
    k = { kind = "seal", name = SpellBaseName(id), dur = tonumber(d:match("for (%d+) sec")) or 30 }
  elseif not IsHarmful(id) and d:find("only one aura") then
    -- Aura (Paladin): ligger på tills du byter, en åt gången
    k = { kind = "aura", name = SpellBaseName(id) }
  elseif not IsHarmful(id) then
    local mins = tonumber(d:match("for (%d+) min") or d:match("lasts (%d+) min"))
    local secs = tonumber(d:match("for (%d+) sec"))
    -- Buff att påminna om: varar minst 5 min och stärker något
    -- (inte Battle Shout på 2 min, inte Unending Breath/Water Walking)
    local strengthens = d:find("increas") or d:find("armor") or d:find("damage") or d:find("resist")
    if mins and mins >= 5 and strengthens then
      k = { kind = "buff", name = SpellBaseName(id), dur = mins * 60 }
    elseif secs and BaseCooldown(id) >= 60 and d:find("increases")
        and (d:find("critical") or d:find("damage") or d:find("attack") or d:find("haste") or d:find("spell")) then
      k = { kind = "burst", name = SpellBaseName(id), dur = secs }
    end
  end
  kinds[id] = k
  return k or nil
end

-- Buffarnas tid kvar. Utanför strid läses de på riktigt; i strid gömmer
-- Forever dina buffar, så då gäller det vi såg senast + dina egna casts.
local buffEnd = {}             -- [namn] = GetTime() när buffen går ut

local function ReadPlayerBuff(name)
  if AuraUtil and AuraUtil.FindAuraByName then
    local ok, aName, _, _, _, dur, expires = pcall(AuraUtil.FindAuraByName, name, "player", "HELPFUL")
    if ok then
      expires = Safe(expires)
      if not aName then return false end
      if expires and expires > 0 then return expires end
      return GetTime() + 3600   -- ingen tidsgräns
    end
  end
  for i = 1, 40 do
    local aName, _, _, _, dur, expires = UnitBuff("player", i)
    if not aName then return false end
    if Safe(aName) == name then
      expires = Safe(expires)
      return (expires and expires > 0) and expires or (GetTime() + 3600)
    end
  end
  return false
end

local lastBuffScan = 0
local function ScanBuffs(buffs)
  if UnitAffectingCombat("player") or GetTime() - lastBuffScan < 1 then return end
  lastBuffScan = GetTime()
  for _, b in ipairs(buffs) do
    local r = ReadPlayerBuff(b.name)
    if r == false then buffEnd[b.name] = nil elseif r then buffEnd[b.name] = r end
  end
end

local sealEnd = 0              -- när din Seal går ut (egna casts; buffar göms i strid)
function FL.NoteBuffCast(id)
  local k = SpellKind(id)
  if FL.BarCast then FL.BarCast(id, k) end
  if k and k.kind == "seal" then sealEnd = GetTime() + k.dur return end
  -- I Forever ligger Sealen kvar efter Judgement. Bara om FightLog sett att den
  -- försvinner (db.judgeConsumes, lärs in utanför strid) räknas den som slut.
  if k and k.kind == "judge" then
    if db.judgeConsumes then sealEnd = 0 end
    return
  end
  if k and k.kind == "buff" and (not UnitExists("target") or UnitIsUnit("target", "player") or not UnitIsFriend("player", "target")) then
    buffEnd[k.name] = GetTime() + k.dur
  end
end

-- Alla aktiva (inte passiva) spells du har lärt dig, från spellbooken.
-- Byggs om när spellbooken ändras (ny spell/rank, ny nivå).
local bookIDs
local function SpellbookIDs()
  if bookIDs then return bookIDs end
  bookIDs = {}
  local function add(id, passive)
    if id and not passive then bookIDs[#bookIDs + 1] = id end
  end
  if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines and C_SpellBook.GetSpellBookItemInfo then
    -- nyare klienter
    for line = 1, C_SpellBook.GetNumSpellBookSkillLines() do
      local info = C_SpellBook.GetSpellBookSkillLineInfo(line)
      if info and not info.shouldHide then
        for i = info.itemIndexOffset + 1, info.itemIndexOffset + info.numSpellBookItems do
          local item = C_SpellBook.GetSpellBookItemInfo(i, Enum.SpellBookSpellBank.Player)
          if item and item.itemType == Enum.SpellBookItemType.Spell then add(item.spellID, item.isPassive) end
        end
      end
    end
  elseif GetNumSpellTabs and GetSpellTabInfo and GetSpellBookItemInfo then
    -- Classic-klienter
    for tab = 1, GetNumSpellTabs() do
      local _, _, offset, num = GetSpellTabInfo(tab)
      for i = offset + 1, offset + num do
        local kind, id = GetSpellBookItemInfo(i, BOOKTYPE_SPELL or "spell")
        if kind == "SPELL" then add(id, IsPassiveSpell and IsPassiveSpell(i, BOOKTYPE_SPELL or "spell")) end
      end
    end
  end
  return bookIDs
end

FL.SpellbookIDs = SpellbookIDs

function FL.ClearKindCache()
  wipe(kinds)
  bookIDs = nil
end

------------------------------------------------------------------------
-- Buff-timrar: en bar per buff du själv kan sätta (Seal, Blessing, Mark of
-- the Wild …). Baren fylls från vänster till höger medan tiden går – full
-- bar = slut, då blinkar den rött "SÄTT IGEN" tills du kastar om den.
-- Utanför strid läses buffarna på riktigt; i strid gömmer Forever dem, så då
-- räknar vi från dina egna casts.
------------------------------------------------------------------------
local timers = {}              -- [namn] = { id, icon, dur, expires }
local BAR_W, BAR_H, BAR_MAX = 190, 16, 8
local EXPIRED_KEEP = 120       -- så länge en slut-bar ligger kvar (sek)
local bookNames, bookNamesFor = {}, nil
local BF

local function KnownByName(name)
  local ids = SpellbookIDs()
  if bookNamesFor ~= ids then
    wipe(bookNames)
    for _, id in ipairs(ids) do bookNames[SpellBaseName(id)] = id end
    bookNamesFor = ids
  end
  return bookNames[name]
end

-- Hur länge en hjälpande spell varar ("for 30 sec", "for 5 min"), nil om ingen tid
local function BuffDuration(id)
  if IsHarmful(id) then return nil end
  local d = SpellDesc(id)
  if not d or d == "" then return nil end
  d = d:lower()
  local m = tonumber(d:match("for (%d+) min") or d:match("lasts (%d+) min"))
  if m then return m * 60 end
  local s = tonumber(d:match("for (%d+) sec") or d:match("lasts (%d+) sec"))
  if s and s >= 5 then return s end
end

function FL.BarCast(id, k)
  if k and k.kind == "judge" then
    -- Förbrukar Judgement Sealen? Lärs in (se ScanOwnBuffs). Forever: nej.
    for _, t in pairs(timers) do
      if t.seal then
        t.judgedAt = GetTime()
        if db.judgeConsumes then t.expires = GetTime() end
      end
    end
    return
  end
  local onOther = UnitExists("target") and not UnitIsUnit("target", "player") and UnitIsFriend("player", "target")
  if onOther then return end   -- buff på en kompis: inte din timer
  local dur = (k and k.dur) or BuffDuration(id)
  if not dur then return end
  local name = SpellBaseName(id)
  timers[name] = { id = id, icon = SpellIcon(id), dur = dur, expires = GetTime() + dur,
    seal = k and k.kind == "seal" }
end

local lastBarScan = 0

-- Gå igenom dina buffar. Nyare API först (C_UnitAuras), annars UnitBuff.
-- Värden som Forever gömmer ("secret") hoppas över i stället för att stoppa loopen.
-- Svarar hur många buffar som gick att läsa.
local function EachPlayerBuff(fn)
  local readable = 0
  for i = 1, 40 do
    local name, icon, dur, expires, source, spellId
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
      local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
      if not ok or not a then break end
      name, icon, dur, expires, source, spellId = a.name, a.icon, a.duration, a.expirationTime, a.sourceUnit, a.spellId
    elseif UnitBuff then
      local ok, n, ic, _, _, du, ex, so, _, _, sid = pcall(UnitBuff, "player", i)
      if not ok or n == nil then break end
      name, icon, dur, expires, source, spellId = n, ic, du, ex, so, sid
    else
      break
    end
    name = Safe(name)
    if name then
      readable = readable + 1
      fn(name, Safe(icon), Safe(dur), Safe(expires), Safe(source), Safe(spellId))
    end
  end
  return readable
end

local function ScanOwnBuffs()
  if UnitAffectingCombat("player") or GetTime() - lastBarScan < 0.5 then return end
  lastBarScan = GetTime()
  local now, seen = GetTime(), {}
  local readable = EachPlayerBuff(function(name, icon, dur, expires, source, spellId)
    local bookId = KnownByName(name)
    if not bookId and spellId and IsPlayerSpell and IsPlayerSpell(spellId) then bookId = spellId end
    seen[name] = true   -- alla buffar vi kan läsa (även elixir/mat som har en timer)
    local t0 = timers[name]
    -- Sealen satt kvar efter en Judgement som borde ha gått ut ännu? Då förbrukas den inte
    if t0 and t0.seal and t0.judgedAt then db.judgeConsumes = false end
    if not bookId and t0 then bookId = t0.id end   -- elixir m.m. som du själv startade
    if bookId and dur and dur > 0 and expires and expires > now and (not source or source == "player") then
      local t = timers[name]
      local k = SpellKind(bookId)
      timers[name] = { id = spellId or bookId, icon = icon or SpellIcon(bookId), dur = dur, expires = expires,
        seal = (t and t.seal) or (k and k.kind == "seal") }
    end
  end)
  -- Borta fast tiden inte gått ut (avbruten, dispel, dog): räkna som slut nu.
  -- Bara om vi faktiskt kunde läsa buffarna – annars litar vi på dina casts.
  if readable == 0 then return end
  for name, t in pairs(timers) do
    if not seen[name] and t.expires > now then
      -- Sealen försvann direkt efter Judgement: då förbrukar Judgement den
      if t.seal and t.judgedAt then db.judgeConsumes = true end
      t.expires = now
    end
    t.judgedAt = nil
  end
end

function FL.BuffTimerEnd(name)
  local t = timers[name]
  return t and t.expires
end

------------------------------------------------------------------------
-- Rutnät medan du flyttar något (Shift+dra) + snäpp mot mitten av skärmen
------------------------------------------------------------------------
do
  local GRID_STEP, SNAP = 32, 16
  local grid

  local function Line(parent, horiz, pos, center)
    local t = parent:CreateTexture(nil, "BACKGROUND")
    if center then t:SetColorTexture(1, 0.55, 0.2, 0.9) else t:SetColorTexture(1, 1, 1, 0.12) end
    if horiz then
      t:SetHeight(center and 2 or 1)
      t:SetPoint("LEFT", parent, "BOTTOMLEFT", 0, pos)
      t:SetPoint("RIGHT", parent, "BOTTOMRIGHT", 0, pos)
    else
      t:SetWidth(center and 2 or 1)
      t:SetPoint("TOP", parent, "TOPLEFT", pos, 0)
      t:SetPoint("BOTTOM", parent, "BOTTOMLEFT", pos, 0)
    end
    return t
  end

  local function CreateGrid()
    local g = CreateFrame("Frame", "FightLogGrid", UIParent)
    g:SetAllPoints(UIParent)
    g:SetFrameStrata("BACKGROUND")
    g:EnableMouse(false)
    local w, h = UIParent:GetWidth(), UIParent:GetHeight()
    local cx, cy = w / 2, h / 2
    -- linjer ut från mitten åt båda håll, så mittlinjerna alltid ligger på rutnätet
    for x = cx % GRID_STEP, w, GRID_STEP do
      if math.abs(x - cx) > 1 then Line(g, false, x) end
    end
    for y = cy % GRID_STEP, h, GRID_STEP do
      if math.abs(y - cy) > 1 then Line(g, true, y) end
    end
    Line(g, false, cx, true)
    Line(g, true, cy, true)
    g:Hide()
    return g
  end

  -- Visas automatiskt medan något av FightLogs fönster dras
  function FL.ShowGrid(on)
    if on then
      grid = grid or CreateGrid()
      grid:Show()
    elseif grid then
      grid:Hide()
    end
  end

  -- Ligger ramens mitt nära skärmens mittlinje (lodrät eller vågrät) fastnar den där
  function FL.SnapToCenter(f)
    local s = f:GetScale()
    local left, bottom, w, h = f:GetLeft(), f:GetBottom(), f:GetWidth(), f:GetHeight()
    if not left or not bottom then return end
    local pw, ph = UIParent:GetWidth() / s, UIParent:GetHeight() / s
    local dx = pw / 2 - (left + w / 2)
    local dy = ph / 2 - (bottom + h / 2)
    local snapped = false
    if math.abs(dx) <= SNAP / s then left = left + dx snapped = true end
    if math.abs(dy) <= SNAP / s then bottom = bottom + dy snapped = true end
    if snapped then
      f:ClearAllPoints()
      f:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", left, bottom)
    end
    return snapped
  end
end

local function CreateBuffBars()
  local f = CreateFrame("Frame", "FightLogBuffBars", UIParent)
  f:SetSize(BAR_W + BAR_H + 4, BAR_H)
  f:SetFrameStrata("MEDIUM")
  f:SetClampedToScreen(true)
  f:SetMovable(true)
  f:RegisterForDrag("LeftButton")
  -- Shift + vänsterklick och dra flyttar barerna (vanligt klick går rakt igenom)
  f:SetScript("OnDragStart", function(self)
    if IsShiftKeyDown() or self.unlocked then
      self.dragging = true
      FL.ShowGrid(true)
      self:StartMoving()
    end
  end)
  f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    self.dragging = false
    FL.ShowGrid(false)
    FL.SnapToCenter(self)
    -- sparas från nederkanten: Sealen (kortast tid) ligger längst ner och står still
    db.barPos2 = { x = self:GetLeft(), y = self:GetBottom() }
    self:ClearAllPoints()
    self:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", db.barPos2.x, db.barPos2.y)
  end)
  f:ClearAllPoints()
  if db.barPos2 then
    f:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", db.barPos2.x, db.barPos2.y)
  else
    f:SetPoint("BOTTOMRIGHT", UIParent, "CENTER", -60, -120)   -- till vänster om kö-rutan
  end
  FL.HookSettingsClick(f, FKL"Buff-barer")
  f.unlockBg = f:CreateTexture(nil, "BACKGROUND")
  f.unlockBg:SetAllPoints()
  f.unlockBg:SetColorTexture(1, 0.55, 0.2, 0.35)
  f.unlockBg:Hide()
  f.bars = {}
  return f
end

local function BarRow(i)
  local b = BF.bars[i]
  if b then return b end
  b = CreateFrame("StatusBar", nil, BF)
  b:SetSize(BAR_W, BAR_H)
  b:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
  b:SetMinMaxValues(0, 1)
  b.bg = b:CreateTexture(nil, "BACKGROUND")
  b.bg:SetAllPoints()
  b.bg:SetColorTexture(0, 0, 0, 0.55)
  b.icon = b:CreateTexture(nil, "ARTWORK")
  b.icon:SetSize(BAR_H, BAR_H)
  b.icon:SetPoint("RIGHT", b, "LEFT", -3, 0)
  b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  b.name = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  b.name:SetPoint("LEFT", b, "LEFT", 4, 0)
  b.name:SetShadowOffset(1, -1)
  b.time = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  b.time:SetPoint("RIGHT", b, "RIGHT", -4, 0)
  b.time:SetShadowOffset(1, -1)
  BF.bars[i] = b
  return b
end

local function TimeText(s)
  if s >= 60 then return string.format("%d:%02d", math.floor(s / 60), math.floor(s % 60)) end
  return string.format("%d s", math.ceil(s))
end

function FL.UpdateBuffBars()
  if not db then return end
  if db.buffBars == false then
    if BF then BF:Hide() end
    return
  end
  ScanOwnBuffs()
  BF = BF or CreateBuffBars()
  local now, list = GetTime(), {}
  for name, t in pairs(timers) do
    if now - t.expires > EXPIRED_KEEP then
      timers[name] = nil
    else
      -- alla bars är lika långa: 30 s och 1 h fylls lika långt, 1 h tar bara längre tid
      list[#list + 1] = { name = name, t = t, left = t.expires - now }
    end
  end
  -- kortast tid längst ner (närmast karaktären), längre buffar ovanför
  table.sort(list, function(a, b) return a.left < b.left end)
  local n = math.min(#list, BAR_MAX)
  for i = 1, n do
    local e, b = list[i], BarRow(i)
    local t = e.t
    b:ClearAllPoints()
    b:SetPoint("BOTTOMRIGHT", BF, "BOTTOMRIGHT", 0, (i - 1) * (BAR_H + 3))
    b.icon:SetTexture(t.icon)
    if e.left <= 0 then
      -- slut: full röd bar som blinkar
      b:SetValue(1)
      b:SetStatusBarColor(0.9, 0.15, 0.15)
      b:SetAlpha(0.55 + 0.45 * math.abs(math.sin(now * 4)))
      b.name:SetText("|cffffffff" .. e.name .. "|r")
      b.time:SetText(FKL"|cffffd133SÄTT IGEN|r")
    else
      local frac = 1 - e.left / t.dur          -- fylls vänster » höger
      b:SetValue(math.max(0, math.min(1, frac)))
      b:SetAlpha(1)
      if e.left <= math.min(10, t.dur * 0.25) then b:SetStatusBarColor(1, 0.55, 0.15)   -- snart slut: orange
      else b:SetStatusBarColor(0.25, 0.75, 0.4) end
      b.name:SetText(e.name)
      b.time:SetText(TimeText(e.left))
    end
    b:Show()
  end
  for i = n + 1, #BF.bars do BF.bars[i]:Hide() end
  BF:SetHeight(math.max(BAR_H, n * (BAR_H + 3)))
  BF:SetShown(n > 0 or BF.unlocked)
  -- musen fångas bara när Shift hålls nere (eller i flytt-läget), annars klickar du igenom
  local wantMouse = BF.unlocked or BF.dragging or IsShiftKeyDown()
  if BF.mouseOn ~= wantMouse then
    BF.mouseOn = wantMouse
    BF:EnableMouse(wantMouse)
  end
end

function FL.SetBarsUnlocked(on)
  if not BF then BF = CreateBuffBars() end
  BF.unlocked = on
  BF.unlockBg:SetShown(on)
  FL.UpdateBuffBars()
end

function FL.ResetBarPos()
  db.barPos2 = nil
  if BF then
    BF:ClearAllPoints()
    BF:SetPoint("BOTTOMRIGHT", UIParent, "CENTER", -60, -120)
  end
end

-- Rader att visa: { text, font }
local function BuildRows(queue)
  local rows = {}
  local inCombat = UnitAffectingCombat("player")
  local hasEnemy = UnitExists("target") and not UnitIsDead("target") and UnitCanAttack("player", "target")
  local buffs, bursts = {}, {}
  -- Cooldowns: från dina bars. Buffar: från bars OCH hela spellbooken.
  local onBar, buffSeen = {}, {}
  for _, id in ipairs(AllBarSpellIDs()) do
    onBar[id] = true
    local k = SpellKind(id)
    if k and k.kind == "buff" then
      buffs[#buffs + 1] = { id = id, name = k.name, onBar = true }
      buffSeen[k.name] = true
    elseif k and k.kind == "burst" then bursts[#bursts + 1] = { id = id, name = k.name } end
  end
  -- Paladin: Seal / Judgement / Aura – helst den du har på en knapp, annars från spellbooken
  local seal, judge, auras = nil, nil, {}
  local function noteKind(id, bar)
    local k = SpellKind(id)
    if not k then return end
    if k.kind == "seal" and (not seal or (bar and not seal.onBar)) then seal = { id = id, name = k.name, onBar = bar }
    elseif k.kind == "judge" and (not judge or (bar and not judge.onBar)) then judge = { id = id, name = k.name, onBar = bar }
    elseif k.kind == "aura" then auras[#auras + 1] = { id = id, name = k.name, onBar = bar } end
  end
  for _, id in ipairs(AllBarSpellIDs()) do noteKind(id, true) end
  for _, id in ipairs(SpellbookIDs()) do noteKind(id, false) end
  for _, id in ipairs(SpellbookIDs()) do
    local k = SpellKind(id)
    if k and k.kind == "buff" and not buffSeen[k.name] then
      buffs[#buffs + 1] = { id = id, name = k.name, onBar = false }
      buffSeen[k.name] = true
    end
  end
  ScanBuffs(buffs)

  -- 0) AVBRYT! – targeten castar (helar sig själv = viktigast)
  local intr = advice.interrupt
  if intr then
    local what = intr.cast.heal and (FKL"|cffff6666helar sig: " .. intr.cast.name .. "|r") or ("castar " .. intr.cast.name)
    if intr.id then
      local key = Keybind(intr.id)
      rows[#rows + 1] = { IconText(intr.id, 24) .. "|cffff4433AVBRYT! " .. SpellBaseName(intr.id) .. "|r" ..
        (key and ("  |cffbbbbbb[" .. key .. "]|r") or "") ..
        (intr.onBar == false and "  |cffffaa55(spellbook)|r" or "") .. "  |cffcccccc– mobben " .. what .. "|r",
        GameFontNormalLarge }
    elseif intr.tip then
      rows[#rows + 1] = { (intr.tipId and IconText(intr.tipId, 20) or "") .. FKL"|cffff8866Mobben " .. what .. "|r  |cffcccccc– " ..
        intr.tip .. "|r", GameFontNormal }
    end
  end

  -- 0a) Flera fiender: döda helaren/castern först
  local prio = FL.PrioritySuggestion()
  if prio then
    rows[#rows + 1] = { FKL"|cffff9933Prioritera: " .. (prio.name or "?") .. "|r  |cffcccccc(" .. (prio.why or "") ..
      FKL") – byt target till den|r", GameFontNormal }
  end

  -- 0b) Kända attacker för den här sortens mob (självlärt), när den inte castar just nu
  if not intr and UnitExists("target") and UnitCanAttack("player", "target") and not UnitIsDead("target") then
    local known = FL.KnownEnemySpells()
    if known and #known > 0 then
      local parts, heals = {}, false
      for i = 1, math.min(3, #known) do
        local k = known[i]
        parts[i] = (k.id and IconText(k.id, 14) or "") .. (k.heal and ("|cffff6666" .. k.name .. FKL" (helar sig!)|r") or k.name)
        if k.heal then heals = true end
      end
      local advice2 = ""
      if heals then
        -- finns ett avbrott?
        local intrName
        EachButton(function(b)
          local id = ButtonSpell(b)
          if not intrName and id and ParseInterrupt(id) then intrName = SpellBaseName(id) end
        end)
        advice2 = intrName and ("  |cffcccccc– ha " .. intrName .. " redo|r") or FKL"  |cffcccccc– döda den snabbt|r"
      end
      rows[#rows + 1] = { FKL"|cff888888Kända attacker:|r " .. table.concat(parts, ", ") .. advice2, GameFontHighlightSmall }
    end
  end

  -- 0) PROC! – spelet säger att en attack/spell har proccat och kan användas nu
  for id in pairs(FL.procs or {}) do
    local key = Keybind(id)
    rows[#rows + 1] = { IconText(id, 22) .. "|cffffd133PROC! " .. SpellBaseName(id) .. FKL" – använd nu|r" ..
      (key and ("  |cffbbbbbb[" .. key .. "]|r") or ""), GameFontNormalLarge }
  end

  -- 1) Buffar att fixa – före fight (inte mitt i, då kostar det en GCD)
  if not inCombat then
    local seenName = {}
    for _, b in ipairs(buffs) do
      if not seenName[b.name] then
        seenName[b.name] = true
        local e = buffEnd[b.name]
        local left = e and (e - GetTime())
        if not left or left <= 0 then
          rows[#rows + 1] = { IconText(b.id) .. "|cffffd133" .. b.name .. FKL"|r  |cffff6666saknas – sätt den nu|r" ..
            (b.onBar and "" or "  |cff888888(spellbook)|r"), GameFontNormal }
        elseif left < (db.buffWarn or BUFF_WARN) then
          rows[#rows + 1] = { IconText(b.id) .. "|cffffd133" .. b.name .. string.format(FKL"|r  |cffffaa55går ut om %d:%02d|r",
            math.floor(left / 60), math.floor(left % 60)), GameFontNormal }
        end
      end
    end
  end

  -- 1b) Paladin: ingen aura på (läses utanför strid; i strid ligger den kvar ändå)
  if not inCombat and #auras > 0 then
    local any = false
    for _, a in ipairs(auras) do
      if ReadPlayerBuff(a.name) then any = true break end
    end
    if not any then
      local a = auras[1]
      for _, x in ipairs(auras) do if x.onBar then a = x break end end
      rows[#rows + 1] = { IconText(a.id) .. FKL"|cffffd133Ingen aura på|r  |cffcccccc– sätt " .. a.name .. "|r" ..
        (a.onBar and "" or "  |cff888888(spellbook)|r"), GameFontNormal }
    end
  end

  -- 1c) Paladin: Seal på före/under fight, Judgement när Sealen sitter, sedan ny Seal
  if seal and hasEnemy then
    if not inCombat then
      -- utanför strid kan vi läsa buffen på riktigt
      local e = ReadPlayerBuff(seal.name)
      if e then sealEnd = e end            -- gick den inte att läsa: lita på ditt cast
    end
    -- buff-timern vet också när Sealen går ut (läst eller från ditt cast)
    local te = FL.BuffTimerEnd and FL.BuffTimerEnd(seal.name)
    if te and te > sealEnd then sealEnd = te end
    local key = Keybind(seal.id)
    if sealEnd <= GetTime() then
      rows[#rows + 1] = { IconText(seal.id, 22) .. FKL"|cffffd133Sätt " .. seal.name .. "|r" ..
        (key and ("  |cffbbbbbb[" .. key .. "]|r") or "") ..
        (seal.onBar and "" or FKL"  |cffffaa55(spellbook – lägg den på en knapp)|r") ..
        FKL"  |cffcccccc– ingen Seal aktiv|r", GameFontNormal }
    elseif judge and SpellReady(judge.id) and inCombat then
      local jkey = Keybind(judge.id)
      rows[#rows + 1] = { IconText(judge.id, 22) .. "|cffffd133" .. judge.name .. "|r" ..
        (jkey and ("  |cffbbbbbb[" .. jkey .. "]|r") or "") ..
        (db.judgeConsumes and (FKL"  |cffcccccc– sedan " .. seal.name .. " igen|r") or FKL"  |cffcccccc– Sealen sitter kvar|r"),
        GameFontNormal }
    end
  end

  -- 2) Cooldowns att använda när du slåss
  if hasEnemy then
    for _, b in ipairs(bursts) do
      if SpellReady(b.id) then
        local key = Keybind(b.id)
        rows[#rows + 1] = { IconText(b.id) .. FKL"|cffff9933Använd " .. b.name .. "|r" ..
          (key and ("  |cff999999[" .. key .. "]|r") or ""), GameFontNormal }
      end
    end
  end

  local function Name(id) return (SpellLabel(id):gsub("^|T.-|t ", "")) end   -- ikonen läggs på separat
  local NUM = { "1.", "2.", "3." }
  local OK = "|TInterface\\RaidFrame\\ReadyCheck-Ready:14:14|t"
  local NOT = "|TInterface\\RaidFrame\\ReadyCheck-NotReady:14:14|t"

  -- 2b) Räckvidd till din target (fiende: attacker, vän: heals/buffar) – prickar + vad som når
  local rangeRow = FL.RangeRow and FL.RangeRow()
  if rangeRow then rows[#rows + 1] = { rangeRow, GameFontHighlightSmall, arrow = true } end

  -- 3) NÄSTA: de tre nästa knapptrycken var för sig (1, 2, 3) – även om det är
  --    samma attack – och resten av kön sammanfattad på en rad ("sedan: Wrath ×4")
  if #queue > 0 then
    rows[#rows + 1] = { FKL"|cffff8844NÄSTA|r", GameFontNormalSmall }
    for i = 1, math.min(3, #queue) do
      local q = queue[i]
      local key = Keybind(q.id)
      local keyText = key and ("  |cffbbbbbb[" .. key .. "]|r") or ""
      local resWord = ({ [0] = "manan", [1] = "ragen", [3] = "energyn" })[UnitPowerType("player")] or "resursen"
      local waitText = q.wait and (FKL"  |cff888888(när " .. resWord .. FKL" räcker)|r") or ""
      if q.onBar == false then waitText = waitText .. FKL"  |cffffaa55(spellbook – lägg den på en knapp)|r" end
      if q.mode == "control" then
        -- står mobben redan vid dig (första steget, live) måste du backa efter roten
        local hint = (i == 1 and not q.far and UnitAffectingCombat("player"))
          and FKL"håll den borta – backa några steg efter" or FKL"håll den på avstånd"
        waitText = waitText .. "  |cffcc88ff(" .. hint .. ")|r"
      end
      if i == 1 then
        rows[#rows + 1] = { NUM[1] .. " " .. IconText(q.id, 24) .. (MODE_COLOR[q.mode] or "") .. Name(q.id) .. "|r" ..
          keyText .. waitText, GameFontNormalLarge }
      else
        rows[#rows + 1] = { "|cff888888" .. NUM[i] .. "|r " .. IconText(q.id) .. "|cffdddddd" .. Name(q.id) .. "|r" ..
          keyText .. waitText, GameFontHighlight }
      end
    end
    -- resten av kön, likadana i rad ihopslagna
    if #queue > 3 then
      local groups = {}
      for i = 4, #queue do
        local g = groups[#groups]
        if g and g.id == queue[i].id then g.n = g.n + 1 else groups[#groups + 1] = { id = queue[i].id, n = 1 } end
      end
      local parts = {}
      for _, g in ipairs(groups) do
        parts[#parts + 1] = IconText(g.id, 14) .. Name(g.id) .. (g.n > 1 and (" ×" .. g.n) or "")
      end
      rows[#rows + 1] = { FKL"|cff888888sedan:|r " .. table.concat(parts, "  "), GameFontHighlightSmall }
    elseif #queue < 3 and UnitExists("target") then
      rows[#rows + 1] = { FKL"|cff888888(mobben bör vara död efter det)|r", GameFontHighlightSmall }
    end
  end

  -- 4) GJORT: dina tre senaste attacker, med tid och ✓ om du följde rådet
  local now, done = GetTime(), {}
  if history[1] and now - history[1].t < HISTORY_SECONDS then
    for i = 1, math.min(3, #history) do done[i] = history[i] end
  end
  if #done > 0 then
    rows[#rows + 1] = { "|cff888888GJORT|r", GameFontNormalSmall }
    for i, h in ipairs(done) do
      local mark
      if not h.advised then
        mark = "|cff888888-|r"
      elseif h.advised == h.id then
        mark = OK
      else
        mark = NOT
      end
      local hint = (h.advised and h.advised ~= h.id) and (FKL"  |cff777777(rådet var " .. Name(h.advised) .. ")|r") or ""
      local ago = now - h.t
      rows[#rows + 1] = { mark .. " " .. IconText(h.id, 16) .. "|cffcccccc" .. Name(h.id) .. "|r" ..
        string.format("  |cff777777%s|r", ago < 1 and "nyss" or string.format(FKL"%.0f s sedan", ago)) .. hint,
        GameFontHighlightSmall }
    end
  end
  return rows
end

local function CreateQueueFrame()
  local f = CreateFrame("Frame", "FightLogQueue", UIParent)
  f:SetSize(320, 40)
  f:SetFrameStrata("MEDIUM")
  f:SetClampedToScreen(true)
  f:SetMovable(true)
  f:EnableMouse(false)   -- klick går igenom; /fl flytta låser upp
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", function(self) FL.ShowGrid(true) self:StartMoving() end)
  f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    FL.ShowGrid(false)
    FL.SnapToCenter(self)
    local point, _, relPoint, x, y = self:GetPoint()
    db.qPos = { point, relPoint, x, y }
  end)
  if db.qPos then
    local p = db.qPos
    f:SetPoint(p[1], UIParent, p[2], p[3], p[4])
  else
    f:SetPoint("TOPLEFT", UIParent, "CENTER", 60, -40)   -- strax höger om och under karaktären
  end
  FL.HookSettingsClick(f, FKL"Kö-rutan")
  f:HookScript("OnUpdate", function(self)
    local want = self.unlocked or IsShiftKeyDown() or false
    if want ~= self.mouseOn then self:EnableMouse(want) self.mouseOn = want end
  end)
  f.unlockBg = f:CreateTexture(nil, "BACKGROUND")
  f.unlockBg:SetAllPoints()
  f.unlockBg:SetColorTexture(1, 0.53, 0.27, 0.25)
  f.unlockBg:Hide()
  f.unlockText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.unlockText:SetPoint("BOTTOMLEFT", f, "TOPLEFT", 0, 2)
  f.unlockText:SetText(FKL"Dra rutan dit du vill – skriv /fl flytta för att låsa")
  f.unlockText:Hide()
  f.lines = {}
  return f
end

function FL.UpdateQueueFrame(queue)
  if not db then return end
  if not db.queue then
    if QF then QF:Hide() end
    return
  end
  QF = QF or CreateQueueFrame()
  local rows = BuildRows(queue or {})
  local y, arrowRow = 0, nil
  for i, r in ipairs(rows) do
    local fs = QF.lines[i]
    if not fs then
      fs = QF:CreateFontString(nil, "OVERLAY")
      fs:SetJustifyH("LEFT")
      fs:SetShadowOffset(1, -1)
      fs:SetShadowColor(0, 0, 0, 1)
      QF.lines[i] = fs
    end
    fs:SetFontObject(r[2])
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", QF, "TOPLEFT", 0, -y)
    fs:SetText(r[1])
    fs:Show()
    if r.arrow then arrowRow = { fs = fs, y = y } end
    y = y + fs:GetStringHeight() + 4
  end
  for i = #rows + 1, #QF.lines do QF.lines[i]:Hide() end
  -- liten pil efter räckviddsraden: åt vilket håll targeten är (upp = rakt fram)
  if not QF.arrow then
    QF.arrow = QF:CreateTexture(nil, "OVERLAY")
    QF.arrow:SetTexture("Interface\\Minimap\\MinimapArrow")
    QF.arrow:SetSize(18, 18)
  end
  local rel, est
  if arrowRow and FL.TargetAngle then rel, est = FL.TargetAngle() end
  if rel then
    QF.arrow:ClearAllPoints()
    QF.arrow:SetPoint("LEFT", QF, "TOPLEFT", arrowRow.fs:GetStringWidth() + 6, -arrowRow.y - arrowRow.fs:GetStringHeight() / 2)
    QF.arrow:SetRotation(rel)                 -- + = åt vänster (moturs)
    QF.arrow:SetAlpha(est and 0.5 or 1)
    QF.arrow:Show()
  else
    QF.arrow:Hide()
  end
  QF:SetHeight(math.max(20, y))
  QF:SetShown(#rows > 0 or QF.unlocked)
end

function FL.ResetQueuePos()
  db.qPos = nil
  if QF then
    QF:ClearAllPoints()
    QF:SetPoint("TOPLEFT", UIParent, "CENTER", 60, -40)
  end
end

function FL.QueueUnlocked() return QF and QF.unlocked end

function FL.ToggleQueueMove()
  db.queue = true
  QF = QF or CreateQueueFrame()
  QF.unlocked = not QF.unlocked
  QF:EnableMouse(QF.unlocked)
  QF.unlockBg:SetShown(QF.unlocked)
  QF.unlockText:SetShown(QF.unlocked)
  FL.SetBarsUnlocked(QF.unlocked)            -- buff-barerna flyttas samtidigt
  FL.UpdateQueueFrame(advice.queue or {})
  return QF.unlocked
end

------------------------------------------------------------------------
-- Räckviddsprickar i kö-rutan: 1 prick = nära/melee, 2 = mellan, 3 = max
-- räckvidd. Grönt normalt, orange vid yttersta kanten (går fortfarande att
-- attackera), rött utom räckvidd. Attackerna som når just nu lyser upp.
------------------------------------------------------------------------
local GROUND_TILE = 5

-- Din längsta anfallande räckvidd på actionbars (t.ex. Wrath 30 yd) och spellen
local function MainRangeSpell()
  local best, bestId = 0, nil
  for slot = 1, 120 do
    if HasAction(slot) then
      local kind, id = GetActionInfo(slot)
      if kind == "spell" and id and IsHarmful(id) then
        local maxR
        if C_Spell and C_Spell.GetSpellInfo then
          local info = C_Spell.GetSpellInfo(id)
          maxR = info and info.maxRange
        elseif GetSpellInfo then
          maxR = select(6, GetSpellInfo(id))
        end
        maxR = Safe(maxR)
        if maxR and maxR > best and maxR <= 45 then best, bestId = maxR, id end
      end
    end
  end
  return best > 0 and best or 30, bestId
end

-- Ungefär var står targeten? → min, max i yards (spelets egna avståndskoller)
local function TargetBand(range, spellId)
  local function check(n)
    local ok, r = pcall(CheckInteractDistance, "target", n)
    if ok then return r end
  end
  local inSpell
  if spellId then
    local r
    if C_Spell and C_Spell.IsSpellInRange then r = C_Spell.IsSpellInRange(spellId, "target")
    elseif IsSpellInRange then r = IsSpellInRange(SpellBaseName(spellId), "target") end
    r = Safe(r)
    if r == true or r == 1 then inSpell = true elseif r == false or r == 0 then inSpell = false end
  end
  if check(3) then return 0, 10 end                     -- inom ~10 yd
  if inSpell == false then return range, range + GROUND_TILE * 2 end
  if check(4) then return 10, 28 end                    -- inom ~28 yd
  if inSpell then return 28, range end
  return nil
end

-- Når spellen targeten just nu? true / false / nil (vet inte, t.ex. ingen räckvidd)
local function InRange(id)
  local r
  if C_Spell and C_Spell.IsSpellInRange then
    r = C_Spell.IsSpellInRange(id, "target")
  elseif IsSpellInRange then
    r = IsSpellInRange(SpellBaseName(id), "target")
  end
  r = Safe(r)
  if r == true or r == 1 then return true elseif r == false or r == 0 then return false end
end

local function SpellMaxRange(id)
  local maxR
  if C_Spell and C_Spell.GetSpellInfo then
    local info = C_Spell.GetSpellInfo(id)
    maxR = info and info.maxRange
  elseif GetSpellInfo then
    maxR = select(6, GetSpellInfo(id))
  end
  return Safe(maxR) or 0
end

-- Ungefärligt avstånd till targeten: Forever ger inte fiendernas position,
-- så avståndet ringas in med spelets egna räckviddskoller – alla knappar på
-- dina actionbars (når / når inte) plus interact-avstånden 10 och 28 yd.
-- Returnerar lo, hi i yards (hi = nil: längre bort än allt du kan mäta med).
function FL.TargetDistance()
  if not UnitExists("target") or UnitIsUnit("target", "player") then return end
  local lo, hi = 0, nil
  local function near(y) if not hi or y < hi then hi = y end end
  local function far(y) if y > lo then lo = y end end
  local function check(n)
    local ok, r = pcall(CheckInteractDistance, "target", n)
    if ok then return Safe(r) end
  end
  local c3 = check(3)
  if c3 == true or c3 == 1 then near(10) elseif c3 == false or c3 == 0 then far(10) end
  local c4 = check(4)
  if c4 == true or c4 == 1 then near(28) elseif c4 == false or c4 == 0 then far(28) end
  for slot = 1, 120 do
    if HasAction(slot) then
      local kind, id = GetActionInfo(slot)
      if kind == "spell" and id then
        local mr = SpellMaxRange(id)
        if mr > 0 and mr <= 100 then
          local ok, r = pcall(IsActionInRange, slot)
          r = ok and Safe(r)
          if r == true or r == 1 then near(math.max(mr, 5))
          elseif r == false or r == 0 then far(math.max(mr, 5)) end
        end
      end
    end
  end
  if hi and lo >= hi then lo = 0 end
  return lo, hi
end

-- Avstånd som text i meter (som spelets egen kartnål) eller yards
function FL.FormatDist(yd)
  if db and db.distYards then return string.format("%d yd", yd + 0.5) end
  return string.format("%d m", yd * 0.9144 + 0.5)
end

function FL.FormatBand(lo, hi)
  local f = db and db.distYards and 1 or 0.9144
  local u = db and db.distYards and " yd" or " m"
  if not lo then return "" end
  if not hi then return string.format("> %d", lo * f + 0.5) .. u end
  if lo <= 0 then return string.format("< %d", hi * f + 0.5) .. u end
  return string.format("%d–%d", lo * f + 0.5, hi * f + 0.5) .. u
end

local DOT = {
  green = "|TInterface\\COMMON\\Indicator-Green:12:12|t",
  orange = "|TInterface\\COMMON\\Indicator-Yellow:12:12|t",
  red = "|TInterface\\COMMON\\Indicator-Red:12:12|t",
  gray = "|TInterface\\COMMON\\Indicator-Gray:12:12|t",
}

-- Hjälpande spells på dina actionbars (heals och buffar som kan läggas på andra)
local function HelpfulBarSpells()
  local out, seen = {}, {}
  for slot = 1, 120 do
    if HasAction(slot) then
      local kind, id = GetActionInfo(slot)
      if kind == "spell" and id and not IsHarmful(id) then
        local name = SpellBaseName(id)
        local mr = SpellMaxRange(id)
        -- räckvidd > 0 = kan läggas på någon annan (inte bara dig själv)
        if mr > 0 and mr <= 45 and not seen[name] then
          seen[name] = true
          out[#out + 1] = { id = id, maxR = mr }
        end
      end
    end
  end
  return out
end

-- Rad för kö-rutan: prickar + kort text + dina spells (de som når lyser).
-- Fiende som target: dina attacker. Vän som target (party eller inte): heals/buffar.
-- Kort version för targeten (namnplattan och target-ramen): bara prickar + text.
-- Räknas om högst 10 gånger i sekunden.
local rangeCache, rangeAt = nil, 0
function FL.RangeOnTarget()
  if not db or db.rangeDots == false or db.rangeOnTarget == false then return nil end
  local now = GetTime()
  if now - rangeAt > 0.1 then
    rangeAt = now
    rangeCache = FL.RangeRow(true)
  end
  return rangeCache
end

function FL.RangeRow(compact)
  if not db or db.rangeDots == false then return end
  if not UnitExists("target") or UnitIsDead("target") or UnitIsUnit("target", "player") then return end
  local hostile = UnitCanAttack("player", "target")
  local friendly = not hostile and UnitIsFriend("player", "target")
  if not hostile and not friendly then return end

  local attacks, seen, meleeIn = {}, {}, nil
  local range, spellId
  if hostile then
    range, spellId = MainRangeSpell()
    -- dina attacker på actionbars: når de? (melee-attacker = räckvidd 5 yd eller mindre)
    for _, s in ipairs(FL.BarSpells()) do
      if s.onBar and not seen[s.name] then
        seen[s.name] = true
        local inR = InRange(s.id)
        local mr = SpellMaxRange(s.id)
        -- melee-attacker har räckvidd 0–5 yd (spelet anger ofta 0 för "Melee Range")
        if mr <= 5 and inR ~= nil then meleeIn = meleeIn or inR end
        attacks[#attacks + 1] = { id = s.id, inR = inR }
      end
    end
  else
    -- vän: dina heals och buffar
    range = 0
    for _, h in ipairs(HelpfulBarSpells()) do
      attacks[#attacks + 1] = { id = h.id, inR = InRange(h.id) }
      if h.maxR > range then range, spellId = h.maxR, h.id end
    end
    if #attacks == 0 then return end
  end
  local lo, hi = TargetBand(range, spellId)

  local count, color, text
  if meleeIn or lo == 0 then
    count, color, text = 1, "green", meleeIn and FKL"melee" or FKL"nära"
  elseif lo == 10 then
    count, color, text = 2, "green", FKL"mellan"
  elseif lo == 28 then
    -- max räckvidd; orange bara när det är yttersta kanten (räckvidden tar slut inom några yards)
    count = 3
    color = (range - 28 <= GROUND_TILE) and "orange" or "green"
    text = color == "orange" and FKL"max räckvidd – kanten" or FKL"max räckvidd"
  elseif lo and lo >= range then
    count, color, text = 3, "red", FKL"utom räckvidd – gå närmare"
  else
    return
  end
  local dots = {}
  for i = 1, 3 do dots[i] = (i <= count) and DOT[color] or DOT.gray end

  -- attackerna: når = full färg, når inte = grå
  local icons = {}
  for i = 1, math.min(7, #attacks) do
    local a = attacks[i]
    local tint = (a.inR == false) and ":90:90:90" or ""
    icons[#icons + 1] = "|T" .. SpellIcon(a.id) .. ":16:16:0:0:64:64:5:59:5:59" .. tint .. "|t"
  end
  local colorCode = color == "red" and "|cffff5555" or color == "orange" and "|cffffaa33" or "|cff66ff77"
  if compact then
    local short = color == "red" and FKL"för långt" or (count == 3 and FKL"max" or text)
    return table.concat(dots, "") .. " " .. colorCode .. short .. "|r"
  end
  -- prickarna visas på targeten: kö-rutan visar bara vad som når
  if db.rangeOnTarget ~= false then
    if #icons == 0 then return end
    return table.concat(icons, " ")
  end
  local who = friendly and ("|cff88ccff" .. (Safe(UnitName("target")) or "") .. ":|r ") or ""
  return who .. table.concat(dots, "") .. "  " .. colorCode .. text .. "|r   " .. table.concat(icons, " ")
end


------------------------------------------------------------------------
-- Passiva förmågor och procs: vad triggar dem och hur kombinerar man dem?
-- Läses från spellbooken (passiva) och talanger du har satt poäng i.
------------------------------------------------------------------------
FL.procs = {}                      -- [spellID] = true medan spelet visar en proc-glöd
local passiveCache

local passTip
local function TalentText(tab, index)
  passTip = passTip or CreateFrame("GameTooltip", "FightLogPassiveTip", nil, "GameTooltipTemplate")
  passTip:SetOwner(WorldFrame, "ANCHOR_NONE")
  passTip:ClearLines()
  if not pcall(passTip.SetTalent, passTip, tab, index) then return nil end
  local parts = {}
  for i = 2, passTip:NumLines() do
    local fs = _G["FightLogPassiveTipTextLeft" .. i]
    local t = fs and Safe(fs:GetText())
    if type(t) == "string" and not t:find("^Rank") and not t:find("^Next rank") then parts[#parts + 1] = t end
  end
  return table.concat(parts, " ")
end

-- Tolka en beskrivning: vad triggar den, vad gör den, och ett tips
local function ReadPassive(name, icon, text)
  if not text or text == "" then return nil end
  local d = text:lower()
  local trig, eff
  if d:find("critical") and (d:find("chance") or d:find("when") or d:find("after")) then trig = "crit"
  elseif d:find("dodge") or d:find("parr") or d:find("block") or d:find("when struck") or d:find("when hit") then trig = "defense"
  elseif d:find("melee") or d:find("auto attack") or d:find("weapon") then
    if d:find("chance") or d:find("when") then trig = FKL"melee" end
  elseif (d:find("chance") or d:find("when") or d:find("after")) and (d:find("spell") or d:find("cast")) then trig = "spell"
  end
  if d:find("clearcasting") or d:find("no mana") or d:find("free") or d:find("cost of your next") or d:find("reduce the mana cost") then
    eff = "free"
  elseif d:find("cast time") or d:find("faster") then eff = "fast"
  elseif d:find("your next") then eff = "next"
  end
  if not trig and not eff then return nil end   -- vanlig passiv bonus utan proc

  local TRIG = {
    crit = FKL"Procar när du gör en kritisk träff.",
    defense = FKL"Procar när fiender slår på dig (dodge/parry/block).",
    melee = FKL"Procar på dina vapenslag (närstrid).",
    spell = FKL"Procar på dina spells.",
  }
  local EFF = {
    free = FKL"När den procar: använd din dyraste spell direkt – den blir billig eller gratis.",
    fast = FKL"När den procar: använd spellen med längst cast-tid – den går snabbare.",
    next = FKL"När den procar: din nästa attack/spell blir starkare – spara den bästa till då.",
  }
  local tips = {}
  if trig then tips[#tips + 1] = TRIG[trig] end
  if trig == "crit" then
    tips[#tips + 1] = FKL"Kombinera med det som ökar crit (t.ex. Elune's Light, Agility/Intellect) – fler crits ger fler procs."
  elseif trig == "melee" then
    tips[#tips + 1] = FKL"Slå med vapnet (eller använd närstridsattacker) mellan dina casts för fler chanser."
  elseif trig == "defense" then
    tips[#tips + 1] = FKL"Bäst när du tankar (t.ex. Bear Form) – låt mobben slå på dig."
  elseif trig == "spell" then
    tips[#tips + 1] = FKL"Billiga, snabba spells ger flest chanser per minut."
  end
  if eff then tips[#tips + 1] = EFF[eff] end
  return { name = name, icon = icon, text = text, trig = trig, eff = eff, tips = tips }
end

local function Passives()
  if passiveCache then return passiveCache end
  local out, seen = {}, {}
  -- passiva i spellbooken (racials, klassförmågor)
  local function addBook(id)
    local name = SpellBaseName(id)
    if seen[name] then return end
    local p = ReadPassive(name, SpellIcon(id), SpellDesc(id))
    if p then
      seen[name] = true
      out[#out + 1] = p
    end
  end
  if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines and C_SpellBook.GetSpellBookItemInfo then
    for line = 1, C_SpellBook.GetNumSpellBookSkillLines() do
      local info = C_SpellBook.GetSpellBookSkillLineInfo(line)
      if info then
        for i = info.itemIndexOffset + 1, info.itemIndexOffset + info.numSpellBookItems do
          local item = C_SpellBook.GetSpellBookItemInfo(i, Enum.SpellBookSpellBank.Player)
          if item and item.isPassive and item.spellID then addBook(item.spellID) end
        end
      end
    end
  elseif GetNumSpellTabs and GetSpellBookItemInfo and IsPassiveSpell then
    for tab = 1, GetNumSpellTabs() do
      local _, _, offset, num = GetSpellTabInfo(tab)
      for i = offset + 1, offset + num do
        local kind, id = GetSpellBookItemInfo(i, BOOKTYPE_SPELL or "spell")
        if kind == "SPELL" and IsPassiveSpell(i, BOOKTYPE_SPELL or "spell") then addBook(id) end
      end
    end
  end
  -- talanger med minst 1 poäng
  if GetNumTalentTabs and GetNumTalents and GetTalentInfo then
    for tab = 1, GetNumTalentTabs() do
      for i = 1, GetNumTalents(tab) do
        local name, icon, _, _, rank = GetTalentInfo(tab, i)
        if name and type(rank) == "number" and rank > 0 and not seen[name] then
          local p = ReadPassive(name, icon, TalentText(tab, i))
          if p then
            seen[name] = true
            p.talent = true
            out[#out + 1] = p
          end
        end
      end
    end
  end
  passiveCache = out
  return out
end
FL.Passives = Passives

-- Talanger som ändrar skada/crit för vissa spells, t.ex.
-- "Increases the damage done by your Starfire, Moonfire and Wrath spells by 2%"
-- "Increases the critical strike chance of your Moonfire spell by 10%"
local talentMods
local function SplitNames(s)
  local out = {}
  s = s:gsub("%s+spells?$", ""):gsub("%s+abilities$", ""):gsub("%s+attacks?$", "")
  if s == "" or s:find("^all") or s == "spells" then out["*"] = true return out end
  s = s:gsub(" and ", ", ")
  for part in s:gmatch("[^,]+") do
    part = strtrim(part)
    if part ~= "" then out[part] = true end
  end
  return out
end

local function BuildTalentMods()
  talentMods = { mult = {}, crit = {} }
  if not (GetNumTalentTabs and GetNumTalents and GetTalentInfo) then return end
  for tab = 1, GetNumTalentTabs() do
    for i = 1, GetNumTalents(tab) do
      local _, _, _, _, rank = GetTalentInfo(tab, i)
      if type(rank) == "number" and rank > 0 then
        local d = (TalentText(tab, i) or ""):lower()
        for list, pct in d:gmatch("critical strike chance of your ([%a ,']+) by (%d+)%%") do
          for n in pairs(SplitNames(list)) do talentMods.crit[n] = (talentMods.crit[n] or 0) + tonumber(pct) end
        end
        if not d:find("cost") and not d:find("cast time") then
          for list, pct in d:gmatch("damage[%a ]- by your ([%a ,']+) by (%d+)%%") do
            for n in pairs(SplitNames(list)) do talentMods.mult[n] = (talentMods.mult[n] or 0) + tonumber(pct) end
          end
          for list, pct in d:gmatch("damage of your ([%a ,']+) by (%d+)%%") do
            for n in pairs(SplitNames(list)) do talentMods.mult[n] = (talentMods.mult[n] or 0) + tonumber(pct) end
          end
        end
      end
    end
  end
end

function FL.TalentMod(name)
  if not talentMods then BuildTalentMods() end
  local n = (name or ""):lower()
  local m = 1 + ((talentMods.mult[n] or 0) + (talentMods.mult["*"] or 0)) / 100
  local c = (talentMods.crit[n] or 0) + (talentMods.crit["*"] or 0)
  return m, c
end

function FL.ClearPassiveCache()
  passiveCache = nil
  talentMods = nil
end

------------------------------------------------------------------------
-- Former: vilken form/spec dödar snabbast (med vila och springtid)
------------------------------------------------------------------------
local FORM_INFO = {
  caster  = { name = FKL"Caster",     icon = "Interface\\Icons\\Spell_Nature_StarFall",       color = { 0.55, 0.72, 1 } },
  bear    = { name = FKL"Bear",       icon = "Interface\\Icons\\Ability_Racial_BearForm",     color = { 0.85, 0.55, 0.3 } },
  cat     = { name = FKL"Cat",        icon = "Interface\\Icons\\Ability_Druid_CatForm",       color = { 1, 0.85, 0.3 } },
  moonkin = { name = FKL"Moonkin",    icon = "Interface\\Icons\\Spell_Nature_ForceOfNature",  color = { 0.72, 0.5, 1 } },
  other   = { name = FKL"Annan form", icon = "Interface\\Icons\\INV_Misc_QuestionMark",       color = { 0.6, 0.6, 0.6 } },
}

local function FormOf(f)
  if f.form then return f.form end
  if f.pwType == 1 then return "bear" elseif f.pwType == 3 then return "cat" end
  return "caster"
end

local function FormKey(f)
  local a = FormOf(f)
  if f.formEnd and f.formEnd ~= a then return a .. ">" .. f.formEnd end
  return a
end

local function FormLabel(key)
  local function one(k)
    local spellID = tonumber(k:match("^s(%d+)$"))
    if spellID then return SpellLabel(spellID) end          -- stance/form med eget namn
    if k == "caster" and select(2, UnitClass("player")) ~= "DRUID" then
      return "|T" .. FORM_INFO.caster.icon .. FKL":16:16:0:0|t Normal"
    end
    local i = FORM_INFO[k] or FORM_INFO.other
    return "|T" .. i.icon .. ":16:16:0:0|t " .. i.name
  end
  local a, b = key:match("^(%w+)>(%w+)$")
  if a then return one(a) .. " » " .. one(b) end
  return one(key)
end

local function FormColor(key)
  local last = key:match(">(%w+)$") or key
  return (FORM_INFO[last] or FORM_INFO.other).color
end

local function FormStats(list)
  local groups = {}
  for _, f in ipairs(list) do
    local k = FormKey(f)
    groups[k] = groups[k] or {}
    table.insert(groups[k], f)
  end
  local out = {}
  for k, g in pairs(groups) do
    local s = GroupStats(g)
    s.key = k
    s.rest = Average(g, "restAfter")
    s.gap = Average(g, "gapAfter")
    s.kph = 3600 / ((s.ttk or 1) + (s.gap or 0))
    out[#out + 1] = s
  end
  table.sort(out, function(a, b) return a.kph > b.kph end)
  return out
end

------------------------------------------------------------------------
-- Litet UI-bibliotek: rubriker, kort, rader och staplar
------------------------------------------------------------------------
local W = 660   -- innehållets bredd (fönstret är lite bredare) – rymmer alla flikar
local ACCENT = { 1, 0.53, 0.27 }
local GREEN = { 0.35, 0.85, 0.45 }
local RED = { 0.95, 0.35, 0.35 }
local BLUE = { 0.45, 0.65, 1 }

local UI = { y = 0, fs = {}, tex = {}, nfs = 0, ntex = 0 }

UI.widgets = {}   -- kryssrutor/knappar (skapas en gång, visas bara på sin flik)

function UI.Begin(child)
  UI.child, UI.y = child, 0
  for i = 1, UI.nfs do UI.fs[i]:Hide() end
  for i = 1, UI.ntex do UI.tex[i]:Hide() end
  for _, w in pairs(UI.widgets) do w:Hide() end
  UI.nfs, UI.ntex = 0, 0
end

local function FS(font)
  UI.nfs = UI.nfs + 1
  local fs = UI.fs[UI.nfs]
  if not fs then
    fs = UI.child:CreateFontString(nil, "OVERLAY")
    UI.fs[UI.nfs] = fs
  end
  fs:SetFontObject(font or GameFontHighlightSmall)
  fs:ClearAllPoints()
  fs:SetWidth(0)
  fs:SetJustifyH("LEFT")
  fs:SetWordWrap(true)
  fs:SetTextColor(1, 1, 1)
  fs:Show()
  return fs
end

local function TEX(layer)
  UI.ntex = UI.ntex + 1
  local t = UI.tex[UI.ntex]
  if not t then
    t = UI.child:CreateTexture(nil, "ARTWORK")
    UI.tex[UI.ntex] = t
  end
  t:SetDrawLayer(layer or "ARTWORK")
  t:ClearAllPoints()
  t:Show()
  return t
end

function UI.Heading(title, sub)
  local fs = FS(GameFontNormalLarge)
  fs:SetPoint("TOPLEFT", 2, -UI.y)
  fs:SetText(title)
  UI.y = UI.y + 24
  if sub then
    local s = FS(GameFontHighlightSmall)
    s:SetPoint("TOPLEFT", 2, -UI.y)
    s:SetWidth(W)
    s:SetTextColor(0.62, 0.62, 0.68)
    s:SetText(sub)
    UI.y = UI.y + s:GetStringHeight() + 12
  end
end

function UI.CardStart(title, accent)
  title = FKL(title)
  UI.cardTop = UI.y
  if title then UI.cardY = UI.cardY or {} UI.cardY[title] = UI.y end
  UI.cardAccent = accent or ACCENT
  UI.y = UI.y + 10
  if title then
    local fs = FS(GameFontNormal)
    fs:SetPoint("TOPLEFT", 14, -UI.y)
    fs:SetText(title)
    local a = UI.cardAccent
    fs:SetTextColor(a[1], a[2], a[3])
    UI.y = UI.y + 20
  end
end

function UI.CardEnd()
  UI.y = UI.y + 6
  local h = UI.y - UI.cardTop
  local bg = TEX("BACKGROUND")
  bg:SetColorTexture(1, 1, 1, 0.045)
  bg:SetPoint("TOPLEFT", 0, -UI.cardTop)
  bg:SetSize(W, h)
  local a = UI.cardAccent
  local stripe = TEX("BORDER")
  stripe:SetColorTexture(a[1], a[2], a[3], 0.9)
  stripe:SetPoint("TOPLEFT", 0, -UI.cardTop)
  stripe:SetSize(3, h)
  UI.y = UI.y + 12
end

function UI.Line(text, color, font)
  local fs = FS(font or GameFontHighlight)
  fs:SetPoint("TOPLEFT", 14, -UI.y)
  fs:SetWidth(W - 28)
  if color then fs:SetTextColor(color[1], color[2], color[3]) end
  fs:SetText(text)
  UI.y = UI.y + fs:GetStringHeight() + 6
end

function UI.Small(text)
  text = FKL(text)
  UI.Line(text, { 0.6, 0.6, 0.66 }, GameFontHighlightSmall)
end

-- Rad med etikett, stapel (0–1) och värde till höger
function UI.Bar(label, frac, right, color, dim)
  frac = math.max(0, math.min(1, frac or 0))
  local c = color or ACCENT
  local lf = FS(GameFontHighlight)
  lf:SetPoint("TOPLEFT", 14, -UI.y)
  lf:SetWidth(240)
  lf:SetWordWrap(false)
  lf:SetText(label)
  local bx, bw = 262, 190
  local bg = TEX("ARTWORK")
  bg:SetColorTexture(1, 1, 1, 0.08)
  bg:SetPoint("TOPLEFT", bx, -UI.y - 3)
  bg:SetSize(bw, 10)
  local fill = TEX("OVERLAY")
  fill:SetColorTexture(c[1], c[2], c[3], dim and 0.35 or 0.9)
  fill:SetPoint("TOPLEFT", bx, -UI.y - 3)
  fill:SetSize(math.max(2, bw * frac), 10)
  local rf = FS(GameFontHighlightSmall)
  rf:SetPoint("TOPRIGHT", UI.child, "TOPLEFT", W - 12, -UI.y - 1)
  rf:SetJustifyH("RIGHT")
  rf:SetText(right or "")
  if dim then
    lf:SetTextColor(0.5, 0.5, 0.5)
    rf:SetTextColor(0.5, 0.5, 0.5)
  end
  UI.y = UI.y + 18
end

function UI.Finish()
  UI.child:SetHeight(UI.y + 10)
end

-- Kryssruta med rubrik och förklaring. get() ger nuvarande värde, set(v) sparar.
function UI.Toggle(key, label, desc, get, set)
  label, desc = FKL(label), FKL(desc)
  local cb = UI.widgets[key]
  if not cb then
    cb = CreateFrame("CheckButton", nil, UI.child, "UICheckButtonTemplate")
    cb:SetSize(26, 26)
    UI.widgets[key] = cb
  end
  cb:ClearAllPoints()
  cb:SetPoint("TOPLEFT", 10, -UI.y + 4)
  cb:SetChecked(get() and true or false)
  cb:SetScript("OnClick", function(self)
    set(self:GetChecked() and true or false)
    FL.Refresh()
  end)
  cb:Show()
  local fs = FS(GameFontHighlight)
  fs:SetPoint("TOPLEFT", 42, -UI.y - 2)
  fs:SetWordWrap(false)
  fs:SetText(desc and (label .. "  |cff666670(?)|r") or label)
  -- raden (även texten) är klickbar, och förklaringen visas när musen är över
  cb:SetHitRectInsets(0, -(fs:GetStringWidth() + 20), 0, 0)
  cb:SetScript("OnEnter", desc and function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(label, 1, 0.82, 0.5)
    GameTooltip:AddLine(desc, 0.9, 0.9, 0.9, true)
    GameTooltip:Show()
  end or nil)
  cb:SetScript("OnLeave", function() GameTooltip:Hide() end)
  UI.y = UI.y + 26
end

-- Knapp. Flera på samma rad: ange x och sameRow = true för knapparna efter den första.
function UI.Button(key, label, onClick, width, x, sameRow)
  label = FKL(label)
  local b = UI.widgets[key]
  if not b then
    b = CreateFrame("Button", nil, UI.child, "UIPanelButtonTemplate")
    UI.widgets[key] = b
  end
  if sameRow then UI.y = UI.lastButtonY end
  b:SetSize(width or 180, 24)
  b:ClearAllPoints()
  b:SetPoint("TOPLEFT", x or 14, -UI.y)
  b:SetText(label)
  b:SetScript("OnClick", onClick)
  b:Show()
  UI.lastButtonY = UI.y
  UI.y = UI.y + 32
end

local function Empty(title, text)
  UI.CardStart(title)
  UI.Line(text, { 0.7, 0.7, 0.75 })
  UI.CardEnd()
end

------------------------------------------------------------------------
-- Flikarna
------------------------------------------------------------------------
local function LevelRange()
  local lvl = UnitLevel("player")
  return string.format(FKL"nivå %d–%d", lvl - 1, lvl + 1)
end

local function RenderTips(list)
  UI.Heading(FKL"Tips", string.format(FKL"Från dina egna fights på %s · %d jämförbara fights", LevelRange(), #list))
  UI.CardStart(FKL"Det här fungerar för dig")
  local manaTip = ManaAdvice(ManaEconomy(list))
  if manaTip then UI.Line("•  " .. manaTip) end
  for _, t in ipairs(Tips(list)) do UI.Line("•  " .. t) end
  UI.CardEnd()
  local forms = FormStats(list)
  if #forms >= 2 and forms[1].n >= MIN_GROUP and forms[2].n >= MIN_GROUP then
    UI.CardStart(FKL"Snabbast just nu", GREEN)
    UI.Line(string.format(FKL"%s ger |cffffffff%d%%|r fler kills per timme än %s.",
      FormLabel(forms[1].key), (forms[1].kph / forms[2].kph - 1) * 100, FormLabel(forms[2].key)))
    UI.CardEnd()
  end
  -- de passiva som procar, kort (allt finns i fliken Passiva)
  local passives = FL.Passives()
  if #passives > 0 then
    UI.CardStart(FKL"Dina procs", { 1, 0.82, 0.2 })
    for i, p in ipairs(passives) do
      if i > 3 then
        UI.Small(string.format(FKL"… +%d till i fliken Passiva", #passives - 3))
        break
      end
      UI.Line("|T" .. (p.icon or "Interface\\Icons\\INV_Misc_QuestionMark") .. ":16:16:0:0:64:64:5:59:5:59|t |cffffffff" ..
        p.name .. ":|r " .. table.concat(p.tips, " "))
    end
    UI.CardEnd()
  end
  UI.Small(FKL"Jämför bara fights mot en mob, där mobben dog och du överlevde.")
end

local function RenderForms(list)
  UI.Heading(FKL"Former", FKL"Vilken form eller stance dödar snabbast – räknat med vilan och springtiden mellan fights, inte bara själva fighten.")
  local forms = FormStats(list)
  if #forms == 0 then
    Empty(FKL"Kills per timme", FKL"Inga jämförbara fights än. Spela några fights i varje form.")
    return
  end
  local maxKph = forms[1].kph
  UI.CardStart(FKL"Kills per timme")
  for _, g in ipairs(forms) do
    UI.Bar(FormLabel(g.key), g.kph / maxKph, string.format("|cffffffff%d|r kills/h", g.kph),
      FormColor(g.key), g.n < MIN_GROUP)
    UI.Small(string.format(FKL"      %d fights · %s s per kill · vila %s s · springtid %s s · tappat liv %s · ~%s DPS",
      g.n, Num(g.ttk), Num(g.rest, "%.0f"), Num(g.gap, "%.0f"), Pct(g.hpLost), Num(g.dps, "%d")))
  end
  UI.CardEnd()
  if #forms >= 2 and forms[1].n >= MIN_GROUP and forms[2].n >= MIN_GROUP then
    UI.CardStart(FKL"Slutsats", GREEN)
    UI.Line(string.format(FKL"%s ger |cffffffff%d%%|r fler kills per timme än %s på din nivå.",
      FormLabel(forms[1].key), (forms[1].kph / forms[2].kph - 1) * 100, FormLabel(forms[2].key)))
    UI.CardEnd()
  else
    UI.Small(string.format(FKL"Spela minst %d fights i varje form för en säker jämförelse (gråa rader har för få).", MIN_GROUP))
  end
  UI.Small(FKL"Pil (Caster » Bear) = du började i en form och bytte under fighten. Vila = du stod still och fick tillbaka mana/liv.")
end

local function RenderOpeners(list)
  UI.Heading(FKL"Öppningar", FKL"Dina två första abilities i varje fight. Längst stapel = snabbast kills.")
  local ops = Openers(list)
  if #ops == 0 or ops[1].score <= 0 then
    Empty(FKL"Öppning", FKL"Inga jämförbara fights än.")
    return
  end
  UI.CardStart(FKL"Öppning")
  for _, o in ipairs(ops) do
    UI.Bar(o.key, o.score / ops[1].score, string.format(FKL"|cffffffff%s s|r · %d fights", Num(o.ttk), o.n),
      ACCENT, o.n < MIN_GROUP)
    UI.Small(string.format(FKL"      DPS ~%s · mana slut %s · tappat liv %s", Num(o.dps, "%d"), Pct(o.oom), Pct(o.hpLost)))
  end
  UI.CardEnd()
end

local function RenderAbilities(list)
  UI.Heading(FKL"Abilities", FKL"Per rank. Grönt = fights med abilityn går snabbare än utan, rött = långsammare.")
  local abil = Abilities(list)
  if #abil == 0 then
    Empty(FKL"Abilities", FKL"Inga casts loggade än.")
    return
  end
  local maxCasts = abil[1].casts
  UI.CardStart(FKL"Ability (rank)")
  for _, u in ipairs(abil) do
    local color = ACCENT
    if u.diff and u.nWith >= MIN_TIP and u.nWithout >= MIN_TIP then
      if u.diff >= 10 then color = GREEN elseif u.diff <= -10 then color = RED end
    end
    UI.Bar(u.label, u.casts / maxCasts, string.format("|cffffffff%d|r casts", u.casts), color)
    local diff = u.diff and string.format("%s%s|r", u.diff >= 0 and "|cff55ff55" or "|cffff5555", Signed(u.diff)) or "-"
    UI.Small(string.format(FKL"      %.1f per fight · %s mana/cast · med/utan: %s (%d/%d fights)",
      u.perFight, u.cost > 0 and u.cost or "-", diff, u.nWith, u.nWithout))
  end
  UI.CardEnd()
end

local RES_NAME = { [0] = "mana", [1] = "rage", [2] = "focus", [3] = "energy" }
local function ResName(ptype) return RES_NAME[ptype or 0] or "resurs" end

local MODE_TEXT = {
  fast = FKL"|cff4dff66grönt|r – resursen räcker: döda så snabbt som möjligt",
  mana = FKL"|cff66b3ffblått|r – mana/rage/energy är flaskhalsen: mest skada per poäng",
  finish = FKL"|cffffd133guld|r – en instant attack dödar mobben direkt",
}

local function SpellDetail(s)
  local parts = {}
  if s.finisher then
    local cp = {}
    for p = 1, 5 do if s.finisher[p] then cp[#cp + 1] = string.format("%d:%.0f", p, s.finisher[p]) end end
    parts[#parts + 1] = FKL"finisher (combo points " .. table.concat(cp, " ") .. ")"
  elseif s.physical then
    if s.nextSwing then
      parts[#parts + 1] = string.format(FKL"nästa slag +%.0f", s.direct)
    else
      parts[#parts + 1] = string.format("vapen%s + %.0f ≈ %.0f",
        s.weaponPct ~= 1 and string.format(" ×%d%%", s.weaponPct * 100) or "", s.direct, s.total)
    end
  else
    parts[#parts + 1] = string.format("skada %.0f", s.direct)
    if s.dot then parts[#parts + 1] = string.format(FKL"+ %d över %d s", s.dot, s.dur or 0) end
  end
  parts[#parts + 1] = s.cost > 0 and string.format("%d %s", s.cost, ResName(s.ptype)) or "gratis"
  -- tre sorter: instant / cast-tid som träffar direkt efter casten / cast-tid + restid
  if s.cast <= 0 then
    parts[#parts + 1] = FKL"instant (träffar direkt)"
  elseif TRAVEL[s.name] then
    parts[#parts + 1] = string.format(FKL"cast %.1f s + restid", s.cast)
  else
    parts[#parts + 1] = string.format(FKL"cast %.1f s, träffar när casten är klar", s.cast)
  end
  return "      " .. table.concat(parts, " · ")
end

local function RenderSpells()
  UI.Heading(FKL"Spells", FKL"Räknat i förväg från dina actionbars och spellbook – med spell damage från gear, crit och talanger. Du behöver inte slåss först; dina fights justerar sedan rådet.")
  local all = FL.BarSpells()
  if #all == 0 then
    Empty(FKL"Dina attacker", FKL"Hittade inga attacker med skada (eller så har spelet inte laddat tooltiparna än – öppna fliken igen om en stund).")
    return
  end
  -- Visa allt på dina bars, plus högsta ranken av det som bara finns i spellbooken
  local spells, bestRank = {}, {}
  local function rankOf(s) return tonumber(SpellLabel(s.id):match("%(R(%d+)%)$")) or 0 end
  for _, s in ipairs(all) do
    if s.onBar then
      spells[#spells + 1] = s
    else
      local b = bestRank[s.name]
      if not b or rankOf(s) > rankOf(b) then bestRank[s.name] = s end
    end
  end
  local barNames = {}
  for _, s in ipairs(spells) do barNames[s.name] = true end
  for name, s in pairs(bestRank) do
    if not barNames[name] then spells[#spells + 1] = s end
  end

  -- Rekommenderad ordning, uträknad utan att du behöver slåss
  local q = FL.RecommendQueue(8, true)
  if #q > 0 then
    UI.CardStart(FKL"Rekommenderad ordning (full mana, mobben börjar långt bort)", GREEN)
    local function phaseText(far)
      local groups = {}
      for _, e in ipairs(q) do
        if e.far == far then
          local g = groups[#groups]
          if g and g.id == e.id then g.n = g.n + 1 else groups[#groups + 1] = { id = e.id, n = 1, onBar = e.onBar } end
        end
      end
      local parts = {}
      for _, g in ipairs(groups) do
        parts[#parts + 1] = SpellLabel(g.id) .. (g.n > 1 and (" ×" .. g.n) or "") ..
          (g.onBar == false and " |cffffaa55(spellbook)|r" or "")
      end
      return table.concat(parts, "  »  ")
    end
    local pull, near = phaseText(true), phaseText(false)
    if pull ~= "" then UI.Line(FKL"|cff88ccffMedan mobben springer mot dig:|r  " .. pull) end
    if near ~= "" then UI.Line(FKL"|cffffcc66När den är framme:|r  " .. near) end
    -- Justering från dina fights: snabbaste öppningen enligt data
    local ops = Openers(ComparableFights())
    if ops[1] and ops[1].n >= MIN_TIP then
      UI.Line(string.format(FKL"|cff55ff55Dina fights:|r snabbaste öppningen hittills är |cffffffff%s|r (%d fights, %s s per kill).",
        ops[1].key, ops[1].n, Num(ops[1].ttk)))
    else
      UI.Small(FKL"Ordningen justeras efter hand: när du har minst " .. MIN_TIP .. FKL" fights per öppning visar FightLog vad som faktiskt dödar snabbast för dig.")
    end
    UI.CardEnd()
  end

  -- Skada per resurspoäng, en stapel-grupp per resurs (mana, rage, energy)
  local byRes = {}
  for _, s in ipairs(spells) do
    if s.dpr then
      local k = ResName(s.ptype)
      byRes[k] = byRes[k] or {}
      table.insert(byRes[k], s)
    end
  end
  for res, list in pairs(byRes) do
    table.sort(list, function(a, b) return a.dpr > b.dpr end)
    UI.CardStart(FKL"Skada per " .. res .. FKL" – mest för pengarna", BLUE)
    for _, s in ipairs(list) do
      UI.Bar(SpellLabel(s.id), s.dpr / list[1].dpr, string.format("|cffffffff%.2f|r skada/%s", s.dpr, res), BLUE)
    end
    UI.CardEnd()
  end

  local maxDps = 0
  for _, s in ipairs(spells) do if s.dps > maxDps then maxDps = s.dps end end
  table.sort(spells, function(a, b) return a.dps > b.dps end)
  UI.CardStart(FKL"Skada per sekund – dödar snabbast", GREEN)
  for _, s in ipairs(spells) do
    UI.Bar(SpellLabel(s.id), maxDps > 0 and s.dps / maxDps or 0, string.format("|cffffffff%.1f|r skada/s", s.dps), GREEN)
    UI.Small(SpellDetail(s))
  end
  UI.CardEnd()

  UI.CardStart(FKL"Så tänds knapparna", ACCENT)
  UI.Line(string.format(FKL"Rådgivaren är %s. Den lyser:", db.advisor and FKL"|cff55ff55på|r" or FKL"|cffff5555av|r (/fl rad)"))
  for _, k in ipairs({ "fast", "mana", "finish" }) do UI.Line("•  " .. MODE_TEXT[k]) end
  UI.Small(FKL"Avstånd: är mobben långt bort föreslås spells med cast-tid först (helst de med restid), så hinner du casta medan den springer – DoT och instants sparas tills den är nära. När den står vid dig föreslås instants, eftersom casts med cast-tid fördröjs när du blir slagen.")
  UI.Small(FKL"Bara det som går att använda just nu föreslås (form, stance, cooldown, resurs). En DoT som redan sitter räknas bara med sin direkta skada. Finishers föreslås från 4 combo points. \"Nästa slag\"-attacker (Heroic Strike, Maul) räknas bara med bonusen.")
  UI.CardEnd()
  UI.Small(FKL"Siffrorna är tooltipens värden. Crit, resist, rustning och missar kan ändra den verkliga skadan – FightLogs andra flikar mäter vad som faktiskt fungerar.")
end

local function RenderMana(list)
  local m = ManaEconomy(list)
  UI.Heading(FKL"Mana", FKL"Intellect eller Spirit? Räknat på hur du faktiskt spelar.")
  if not m then
    Empty(FKL"Mana", FKL"Din karaktär använder inte mana.")
    return
  end
  UI.CardStart(FKL"Din mana", BLUE)
  UI.Line(string.format(FKL"Max mana |cffffffff%d|r  ·  Intellect |cffffffff%s|r  ·  Spirit |cffffffff%s|r  ·  regen |cffffffff%s|r mana/5 s",
    m.max, m.int or "-", m.spi or "-", m.regen and string.format("%.0f", m.regen * 5) or "?"))
  if m.n > 0 then
    UI.Line(string.format(FKL"Mana per kill |cffffffff%s|r (%s av max)  ·  ~|cffffffff%s|r kills per full mana",
      Num(m.cost, "%d"), m.cost and Pct(m.cost / m.max) or "-", Num(m.killsPerBar)))
    UI.Line(string.format(FKL"Slut på mana mitt i fight |cffffffff%s|r  ·  vila mellan fights |cffffffff%s|r av tiden (%s s per kill)",
      Pct(m.oom), Pct(m.restShare), Num(m.restPerKill, "%.0f")))
  else
    UI.Line(FKL"Inga jämförbara fights än.", { 0.7, 0.7, 0.75 })
  end
  UI.CardEnd()

  if m.killsPerBar and m.killsPerBarInt then
    local intGain = m.killsPerBarInt / m.killsPerBar - 1
    local spiGain = (m.refillNow and m.refillSpi and m.refillSpi > 0) and (m.refillNow / m.refillSpi - 1) or nil
    local top = math.max(intGain, spiGain or 0, 0.01)
    UI.CardStart(FKL"+10 Intellect mot +10 Spirit")
    UI.Bar(FKL"|TInterface\\Icons\\Spell_Holy_MagicalSentry:16:16:0:0|t +10 Intellect", intGain / top,
      string.format(FKL"%s » |cffffffff%s|r kills/full mana", Num(m.killsPerBar), Num(m.killsPerBarInt)), BLUE)
    if spiGain then
      UI.Bar(FKL"|TInterface\\Icons\\Spell_Holy_DivineSpirit:16:16:0:0|t +10 Spirit", spiGain / top,
        string.format(FKL"vila %.0f » |cffffffff%.0f|r s/kill", m.refillNow, m.refillSpi), GREEN)
    else
      UI.Small(FKL"      +10 Spirit: spelet ger ingen regen-siffra, kan inte räknas ut.")
    end
    UI.CardEnd()
  end

  local advice = ManaAdvice(m)
  UI.CardStart(FKL"Rekommendation", GREEN)
  UI.Line(advice or string.format(FKL"Behöver minst %d fights (har %d).", MIN_TIP, m.n))
  UI.CardEnd()
  UI.Small(FKL"Intellect ger 15 mana per poäng (och spell crit). Spirit-regen gäller först 5 s efter att du senast använt mana. +10-siffrorna är uppskattningar.")
end

local function RenderBuilds()
  local lvl = UnitLevel("player")
  UI.Heading(FKL"Byggen", FKL"Utrustning och talanger, nyast först. Jämförs bara på samma nivå.")
  local builds = {}
  for hash, b in pairs(db.builds) do builds[#builds + 1] = { hash = hash, b = b } end
  table.sort(builds, function(a, c) return a.b.n > c.b.n end)
  if #builds == 0 then
    Empty(FKL"Byggen", FKL"Inga fights loggade än.")
    return
  end
  for i, e in ipairs(builds) do
    local fights = {}
    for _, f in ipairs(db.fights) do
      if f.build == e.hash and Comparable(f, lvl) then fights[#fights + 1] = f end
    end
    local s = GroupStats(fights)
    UI.CardStart(string.format(FKL"Build #%d", e.b.n), i == 1 and GREEN or ACCENT)
    UI.Line(string.format(FKL"Talanger |cffffffff%s|r  ·  från nivå %d  ·  %d fights på din nivå  ·  %s s per kill  ·  ~%s DPS",
      e.b.talents ~= "" and e.b.talents or "-", e.b.lvl or 0, s.n, Num(s.ttk), Num(s.dps, "%d")))
    local older = builds[i + 1]
    if older then
      local changed = {}
      for slot = 1, 18 do
        local a, b = e.b.items[slot], older.b.items[slot]
        if a ~= b and a then changed[#changed + 1] = a end
      end
      if #changed > 0 then UI.Line(FKL"Nytt: " .. table.concat(changed, "  ")) end
      if e.b.talents ~= older.b.talents then
        UI.Line(string.format(FKL"Talanger %s » %s", older.b.talents, e.b.talents))
      end
      local olderFights = {}
      for _, f in ipairs(db.fights) do
        if f.build == older.hash and Comparable(f, lvl) then olderFights[#olderFights + 1] = f end
      end
      if s.n >= MIN_GROUP and #olderFights >= MIN_GROUP then
        local d = (s.score / Score(olderFights) - 1) * 100
        UI.Line(string.format(FKL"%s%s|r fart mot build #%d", d >= 0 and "|cff55ff55" or "|cffff5555", Signed(d), older.b.n))
      end
    end
    UI.CardEnd()
    if i >= 8 then break end
  end
end

------------------------------------------------------------------------
-- Rotations-macro: en knapp, du trycker – nästa spell i turordningen castas
-- (/castsequence är Blizzards egen funktion; addonet castar aldrig något själv)
------------------------------------------------------------------------
local MACRO_NAME = "FightLog"

-- Bygg turordningen: din snabbaste öppning (om det finns data) + bästa fyllnadsspell
local function BuildRotation()
  local usable = {}
  for _, s in ipairs(FL.BarSpells()) do
    local ok = (C_Spell and C_Spell.IsSpellUsable and C_Spell.IsSpellUsable(s.id))
      or (IsUsableSpell and IsUsableSpell(s.id))
    -- spells med cooldown eller combo points skulle få sekvensen att fastna
    if ok and not s.finisher and not s.nextSwing and BaseCooldown(s.id) <= GCD then
      usable[#usable + 1] = s
    end
  end
  if #usable == 0 then return nil, FKL"Hittade inga lämpliga attacker på dina actionbars för formen du är i nu." end

  -- Fyllnad: snabbast, eller mest skada per mana om manan brukar ta slut
  local m = ManaEconomy(ComparableFights())
  local saveMana = m and m.n >= MIN_TIP and ((m.oom and m.oom >= 0.2) or (m.restShare and m.restShare >= 0.25))
  local filler, dot
  for _, s in ipairs(usable) do
    if s.dot then
      if not dot or s.dot > dot.dot then dot = s end
    end
    if s.direct > 0 or s.physical then
      local better
      if saveMana then better = not filler or (s.dpr or 0) > (filler.dpr or 0)
      else better = not filler or s.dps > filler.dps end
      if better then filler = s end
    end
  end
  filler = filler or dot

  -- Öppning: den snabbaste från dina egna fights (minst MIN_GROUP st)
  local open, source = {}, "standard"
  local list = ComparableFights()
  local ops = Openers(list)
  if ops[1] and ops[1].n >= MIN_GROUP then
    for _, f in ipairs(list) do
      if OpenerKey(f) == ops[1].key then
        for i = 1, math.min(2, #f.open) do open[#open + 1] = SpellBaseName(f.open[i]) end
        source = string.format(FKL"din snabbaste öppning (%d fights)", ops[1].n)
        break
      end
    end
  end
  if #open == 0 then
    open[1] = SpellBaseName(filler.id)
    if dot and dot ~= filler then open[2] = SpellBaseName(dot.id) end
  end

  local seq = {}
  for _, n in ipairs(open) do seq[#seq + 1] = n end
  local fillName = SpellBaseName(filler.id)
  for _ = 1, 3 do seq[#seq + 1] = fillName end
  local body = FKL"#showtooltip\n/castsequence reset=target/combat " .. table.concat(seq, ", ")
  local why = string.format(FKL"Öppning: %s. Fyllnad: %s (%s).", source, fillName,
    saveMana and FKL"mest skada per mana – din mana brukar ta slut" or "snabbast")
  return body, why
end
FL.BuildRotation = BuildRotation

-- Skapa eller uppdatera macron (bara utanför strid). silent = ingen chattrad om inget ändrats.
function FL.UpdateMacro(silent, pickup)
  if InCombatLockdown() then
    if not silent then Print(FKL"Macron kan inte ändras i strid – försök igen efteråt.") end
    return
  end
  local body, why = BuildRotation()
  if not body then
    if not silent then Print(why) end
    return
  end
  local index = GetMacroIndexByName(MACRO_NAME)
  if index and index > 0 then
    local _, _, oldBody = GetMacroInfo(index)
    if oldBody ~= body then
      EditMacro(index, MACRO_NAME, nil, body)
      Print(FKL"Rotations-macron uppdaterad: " .. body:gsub("#showtooltip\n", ""))
    elseif not silent then
      Print(FKL"Rotations-macron är redan uppdaterad.")
    end
  else
    local _, perChar = GetNumMacros()
    if perChar >= (MAX_CHARACTER_MACROS or 18) then
      Print(FKL"Du har inga lediga karaktärs-macron kvar. Ta bort en i /macro och försök igen.")
      return
    end
    index = CreateMacro(MACRO_NAME, "INV_MISC_QUESTIONMARK", body, true)
    Print(FKL"Rotations-macron skapad: " .. body:gsub("#showtooltip\n", ""))
  end
  if pickup and index and index > 0 then
    PickupMacro(index)
    Print(FKL"Macron sitter på muspekaren – släpp den på en knapp på din actionbar.")
  end
  if FL.frame and FL.frame:IsShown() then FL.Refresh() end
end

------------------------------------------------------------------------
-- Critter-macro: Tab hoppar över små djur (Rabbit, Squirrel …), och ett
-- addon får inte ändra Tab. I stället en macro-knapp som tar ett litet djur
-- nära dig. FightLog lär sig namnen på critters du ser (namnplatta, muspekare,
-- target) och håller macron uppdaterad med de senast sedda.
------------------------------------------------------------------------
do -- egen del (håller nere antalet variabler på toppnivå, Lua tillåter max 200)
local CRITTER_MACRO = FKL"Critter"
local CRITTER_DEFAULT = { FKL"Rabbit", FKL"Squirrel", FKL"Rat", FKL"Hare", FKL"Deer", FKL"Prairie Dog", FKL"Toad", FKL"Chicken", FKL"Sheep", FKL"Cow" }

local function IsCritter(unit)
  if not UnitExists(unit) or UnitIsPlayer(unit) then return false end
  local t = Safe(UnitCreatureType(unit))
  if t == "Critter" or t == "Kritter" then return true end
  local c = Safe(UnitClassification and UnitClassification(unit))
  local lvl = Safe(UnitLevel(unit))
  if c == "minus" and lvl == 1 then return true end
  -- t.ex. Cow/Sheep kan räknas som "Beast" i Forever: nivå 1, neutral och inte någons husdjur
  if lvl == 1 and Safe(UnitReaction(unit, "player")) == 4 and not UnitPlayerControlled(unit) then return true end
  return false
end

function FL.NoteCritter(unit)
  if not db or not IsCritter(unit) then return end
  local name = Safe(UnitName(unit))
  if not name or name == "" then return end
  db.critters = db.critters or {}
  db.critters[name] = time()
  -- macron provar de senast sedda först (den rymmer bara ~12 namn),
  -- så den uppdateras när ett annat djur blir det senast sedda
  if FL.lastCritter ~= name then
    FL.lastCritter = name
    FL.critterDirty = true
  end
end

-- Macrotext: "/tar [noexists] Namn" per rad – första som finns nära dig blir target.
-- Senast sedda först, max 255 tecken.
local function CritterMacroBody()
  local names, seen = {}, {}
  local learned = {}
  for name, t in pairs(db.critters or {}) do learned[#learned + 1] = { name = name, t = t } end
  table.sort(learned, function(a, b) return a.t > b.t end)
  for _, e in ipairs(learned) do
    if not seen[e.name] then seen[e.name] = true names[#names + 1] = e.name end
  end
  for _, n in ipairs(CRITTER_DEFAULT) do
    if not seen[n] then seen[n] = true names[#names + 1] = n end
  end
  local body = "/cleartarget\n"
  for _, n in ipairs(names) do
    local line = FKL"/tar [noexists] " .. n .. "\n"
    if #body + #line > 255 then break end
    body = body .. line
  end
  return body
end

function FL.UpdateCritterMacro(silent, pickup)
  if not db then return end
  if InCombatLockdown() then
    if not silent then Print(FKL"Macron kan inte ändras i strid – försök igen efteråt.") end
    return
  end
  local body = CritterMacroBody()
  local index = GetMacroIndexByName(CRITTER_MACRO)
  if index and index > 0 then
    local _, _, oldBody = GetMacroInfo(index)
    if oldBody ~= body then EditMacro(index, CRITTER_MACRO, nil, body) end
    if not silent then Print(FKL"Critter-macron är uppdaterad.") end
  else
    if silent then return end   -- skapas bara när du ber om det
    local _, perChar = GetNumMacros()
    if perChar >= (MAX_CHARACTER_MACROS or 18) then
      Print(FKL"Du har inga lediga karaktärs-macron kvar. Ta bort en i /macro och försök igen.")
      return
    end
    index = CreateMacro(CRITTER_MACRO, "INV_MISC_QUESTIONMARK", body, true)
    Print(FKL"Critter-macron skapad.")
  end
  FL.critterDirty = false
  if pickup and index and index > 0 then
    PickupMacro(index)
    Print(FKL"Macron sitter på muspekaren – släpp den på en knapp och ge den en tangent.")
  end
end

do
  local cev = CreateFrame("Frame")
  cev:RegisterEvent("NAME_PLATE_UNIT_ADDED")
  cev:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
  cev:RegisterEvent("PLAYER_TARGET_CHANGED")
  cev:RegisterEvent("PLAYER_REGEN_ENABLED")
  cev:SetScript("OnEvent", function(_, event, unit)
    if event == "NAME_PLATE_UNIT_ADDED" then FL.NoteCritter(unit)
    elseif event == "UPDATE_MOUSEOVER_UNIT" then FL.NoteCritter("mouseover")
    elseif event == "PLAYER_TARGET_CHANGED" then FL.NoteCritter("target") end
    -- nytt namn lärt: uppdatera macron (bara om den finns, aldrig i strid)
    if FL.critterDirty and not InCombatLockdown() then FL.UpdateCritterMacro(true) end
  end)
end
end

------------------------------------------------------------------------
-- Fönster /fl
------------------------------------------------------------------------
StaticPopupDialogs["FIGHTLOG_RESET"] = {
  text = FKL"Radera ALLA sparade fights i FightLog? Det går inte att ångra.",
  button1 = YES, button2 = NO,
  OnAccept = function() FightLogDB = nil FK_Reload() end,
  timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}

local BUFF_WARN_CHOICES = { 60, 120, 300, 600 }

local function RenderPassives()
  UI.Heading(FKL"Passiva & procs", FKL"Dina passiva förmågor (spellbook och talanger) som procar – vad triggar dem och hur du kombinerar dem med dina attacker.")
  local list = FL.Passives()
  if #list == 0 then
    Empty(FKL"Passiva", FKL"Hittade inga passiva förmågor som procar. Fler dyker upp när du lär dig talanger (från nivå 10).")
    return
  end
  for _, p in ipairs(list) do
    local color = p.trig == "crit" and { 1, 0.82, 0.2 } or p.trig == "melee" and { 0.85, 0.55, 0.3 }
      or p.trig == "defense" and BLUE or GREEN
    UI.CardStart(nil, color)
    UI.Line("|T" .. (p.icon or "Interface\\Icons\\INV_Misc_QuestionMark") .. ":20:20:0:0:64:64:5:59:5:59|t  |cffffffff" ..
      p.name .. "|r" .. (p.talent and "  |cff888888(talang)|r" or ""), nil, GameFontNormal)
    for _, t in ipairs(p.tips) do UI.Line("•  " .. t) end
    UI.Small(p.text)
    UI.CardEnd()
  end
  UI.Small(FKL"När en proc händer i strid och spelet visar det, står det \"PROC!\" överst i kö-rutan. Tolkningen bygger på tooltip-texten och kan missa specialfall.")
end

local function RenderEnemies()
  UI.Heading(FKL"Fiender", FKL"Alla mobs du har sett (target, nameplates, musen) och vad de gör. Casters och helare först – döda dem först när du slåss mot flera.")
  local list = {}
  for npc, m in pairs(db.mobSpells or {}) do
    local score = EnemyPriority(npc)
    list[#list + 1] = { npc = npc, m = m, score = score }
  end
  if #list == 0 then
    Empty(FKL"Fiender", FKL"Inga fiender loggade än. Targeta eller håll musen över mobs, eller slå på fiendernas nameplates.")
    return
  end
  table.sort(list, function(a, b)
    if a.score ~= b.score then return a.score > b.score end
    return (a.m.seen or 0) > (b.m.seen or 0)
  end)
  local casters, others = 0, 0
  for _, e in ipairs(list) do if e.score > 0 then casters = casters + 1 else others = others + 1 end end
  UI.Small(string.format(FKL"%d fiender loggade · %d casters/helare · %d övriga", #list, casters, others))
  local shown = 0
  for _, e in ipairs(list) do
    shown = shown + 1
    if shown > 60 then
      UI.Small(string.format(FKL"… och %d till", #list - 60))
      break
    end
    local m = e.m
    local color = e.score >= 3 and RED or e.score >= 2 and BLUE or { 0.5, 0.5, 0.55 }
    UI.CardStart(nil, color)
    local lvl = m.lvlMin and (m.lvlMin == m.lvlMax and tostring(m.lvlMin) or (m.lvlMin .. "–" .. m.lvlMax)) or "?"
    local tags = {}
    if e.score >= 3 then tags[#tags + 1] = FKL"|cffff6666HELAR SIG|r" end
    if m.mana then tags[#tags + 1] = FKL"|cff66b3ffcaster (mana)|r" end
    if m.elite then tags[#tags + 1] = "|cffffd133elite|r" end
    if m.rare then tags[#tags + 1] = "|cffccccccrare|r" end
    if m.creature then tags[#tags + 1] = "|cff999999" .. m.creature .. "|r" end
    UI.Line(string.format(FKL"|cffffffff%s|r  |cff999999nivå %s · sedd %d gånger|r  %s",
      m.name or ("NPC " .. e.npc), lvl, m.seen or 0, table.concat(tags, "  ")), nil, GameFontNormal)
    local sp = {}
    for name, s in pairs(m.spells or {}) do sp[#sp + 1] = { name = name, s = s } end
    table.sort(sp, function(a, b)
      if (a.s.heal and true or false) ~= (b.s.heal and true or false) then return a.s.heal and true or false end
      return a.s.n > b.s.n
    end)
    if #sp > 0 then
      local parts = {}
      for i = 1, math.min(6, #sp) do
        local x = sp[i]
        parts[i] = (x.s.id and IconText(x.s.id, 14) or "") ..
          (x.s.heal and ("|cffff6666" .. x.name .. "|r") or x.name) .. string.format(" |cff777777×%d|r", x.s.n)
      end
      UI.Line(FKL"Castar: " .. table.concat(parts, "   "))
    elseif m.mana then
      UI.Small(FKL"Har mana men har inte setts casta än.")
    end
    UI.CardEnd()
  end
end

local RenderSettings = (function() -- egen funktion (håller nere antalet variabler på toppnivå)
-- Inställningar: kategorier överst, en kategori i taget. Varje rad är kort –
-- håll musen över raden för hela förklaringen.
local SET_CATS = {
  { key = "delar",   label = FKL"Delar" },
  { key = "strid",   label = FKL"Strid" },
  { key = "ko",      label = FKL"Kö-ruta & barer" },
  { key = "fiender", label = FKL"Över fienderna" },
  { key = "halsa",   label = FKL"Hälsa & party" },
  { key = "kompass", label = FKL"Kompassbar" },
  { key = "target",  label = FKL"Target & macron" },
  { key = "data",    label = FKL"Data" },
}
-- vilken kategori en ruta ligger i (för Shift+högerklick på en del)
FL.CARD_CAT = {
  [FKL"Rådgivare"] = "strid", [FKL"Spell-kö"] = "strid",
  [FKL"Kö-rutan"] = "ko", [FKL"Buff-barer"] = "ko", [FKL"Under striden"] = "ko",
  [FKL"Över fienderna"] = "fiender",
  [FKL"Hälsa & party"] = "halsa", [FKL"Bågar runt karaktären"] = "halsa", [FKL"Spelarram"] = "halsa",
  [FKL"Kompassbar (uppe i mitten)"] = "kompass", [FKL"Kompassbar"] = "kompass",
  [FKL"Tab-target"] = "target", [FKL"Rotations-macro (en knapp)"] = "target",
  [FKL"Data"] = "data",
}
FL.SET_CATS = SET_CATS

local function SettingsStrid()
  UI.CardStart(FKL"Rådgivare", GREEN)
  UI.Toggle("advisor", FKL"Spellrådgivare (bästa knappen lyser)",
    FKL"Bästa knappen lyser på dina actionbars: grön = snabbast, blå = spara resurs, guld = avsluta.",
    function() return db.advisor end,
    function(v) db.advisor = v UpdateAdvisor() end)
  UI.Toggle("interrupt", FKL"Föreslå avbrott när mobben castar",
    FKL"AVBRYT! visas överst i kö-rutan och knappen lyser rött när din target castar – helningar är viktigast. FightLog lär sig också vad varje sorts mob castar och visar det innan du drar den.",
    function() return db.useInterrupt ~= false end,
    function(v) db.useInterrupt = v end)
  UI.Toggle("priority", FKL"Prioritera casters och helare",
    FKL"Slåss du mot flera samtidigt och en av dem har mana eller helar sig, står det \"Prioritera: …\" i kö-rutan – byt target till den.",
    function() return db.usePriority ~= false end,
    function(v) db.usePriority = v end)
  UI.Toggle("control", FKL"Föreslå rot (Entangling Roots, Frost Nova …)",
    FKL"Rotar mobben precis innan den når dig, så står den kvar på avstånd medan du castar (lila i kö-rutan). Står den redan vid dig: rota och backa några steg.",
    function() return db.useControl ~= false end,
    function(v) db.useControl = v end)
  UI.Toggle("chat", FKL"Rad i chatten efter varje fight",
    FKL"T.ex. \"Timberling 8.2 s · ~41 DPS · +5% mot ditt snitt\".",
    function() return db.chat end,
    function(v) db.chat = v end)
  UI.CardEnd()

  UI.CardStart(FKL"Spell-kö", BLUE)
  local getCVar = (C_CVar and C_CVar.GetCVar) or GetCVar
  local setCVar = (C_CVar and C_CVar.SetCVar) or SetCVar
  local sqw = tonumber(getCVar and getCVar("SpellQueueWindow") or nil)
  if sqw then
    UI.Button("sqw", string.format(FKL"Spell-kö: %d ms", sqw), function()
      local choices = { 100, 200, 300, 400 }
      local nextV = choices[1]
      for i, v in ipairs(choices) do
        if sqw >= v then nextV = choices[i % #choices + 1] end
      end
      setCVar("SpellQueueWindow", tostring(nextV))
      Print(string.format(FKL"Spell-kö: %d ms. Du kan trycka nästa spell så här länge innan den förra är klar.", nextV))
      FL.Refresh()
    end, 180)
    UI.Small(FKL"Tryck nästa spell strax innan den du castar är klar, så startar den direkt efteråt. Klicka för att byta 100 / 200 / 300 / 400 ms.")
  else
    UI.Small(FKL"Din klient har ingen inställning för spell-kö.")
  end
  UI.CardEnd()
end

local function SettingsKo()
  UI.CardStart(FKL"Kö-rutan", BLUE)
  UI.Toggle("queue", FKL"Visa kö-rutan nära karaktären",
    FKL"Visar NÄSTA (tre kommande attacker), GJORT (dina senaste), buffar att fixa och cooldowns att använda.",
    function() return db.queue end,
    function(v) db.queue = v FL.UpdateQueueFrame(advice.queue or {}) end)
  UI.Toggle("rangeOnTarget", FKL"Prickarna på targeten",
    FKL"Räckviddsprickarna (melee/mellan/max/för långt) visas på targetens namnplatta och i target-ramen i stället för i kö-rutan, så du bara behöver titta på ett ställe. Kö-rutan visar då bara vilka attacker som når.",
    function() return db.rangeOnTarget ~= false end,
    function(v) db.rangeOnTarget = v end)
  UI.Toggle("rangeDots", FKL"Räckviddsprickar och pil",
    FKL"1 prick = nära/melee, 2 = mellan, 3 = max räckvidd. Grönt normalt, orange vid yttersta kanten, rött utom räckvidd. Pilen pekar åt targeten. Bredvid: dina spells – de som når just nu lyser.",
    function() return db.rangeDots ~= false end,
    function(v) db.rangeDots = v end)
  UI.Button("move", FL.QueueUnlocked() and FKL"Lås kö-rutan" or FKL"Flytta kö-rutan", function()
    FL.ToggleQueueMove()
    FL.Refresh()
  end, 160)
  UI.Button("resetpos", FKL"Återställ plats", function()
    FL.ResetQueuePos()
    FL.ResetBarPos()
    Print(FKL"Kö-rutan och buff-barerna är tillbaka på sina vanliga platser.")
  end, 140, 186, true)
  UI.CardEnd()

  UI.CardStart(FKL"Buff-barer", GREEN)
  UI.Toggle("buffBars", FKL"Buff-timrar som barer",
    FKL"En bar per buff du själv kan sätta (Seal, Blessing, Mark of the Wild …). Alla barer är lika långa och fylls från vänster till höger – en 1-timmes buff fylls bara långsammare. Orange när det är lite kvar, röd blinkande = sätt den igen. Kortast tid längst ner.",
    function() return db.buffBars ~= false end,
    function(v) db.buffBars = v end)
  local warn = db.buffWarn or BUFF_WARN
  UI.Button("buffwarn", string.format(FKL"Buff-påminnelse: %d min kvar", warn / 60), function()
    local nextV = BUFF_WARN_CHOICES[1]
    for i, v in ipairs(BUFF_WARN_CHOICES) do
      if v == warn then nextV = BUFF_WARN_CHOICES[i % #BUFF_WARN_CHOICES + 1] end
    end
    db.buffWarn = nextV
    FL.Refresh()
  end, 230)
  UI.Small(FKL"Påminnelsen visas före fight när en buff har mindre tid kvar än så här (1, 2, 5 eller 10 min).")
  UI.CardEnd()
end

local function SettingsFiender()
  UI.CardStart(FKL"Över fienderna", RED)
  UI.Toggle("plateStyle", FKL"Namnplattor i samma stil som target-ramen",
    FKL"Över fiendernas huvuden: runt porträtt med ring (röd = fiende, gul = neutral), namn, nivå (+ = elite) och en tunn hälsobar i stället för spelets egna plattor. Din target är lite större, övriga lite svagare. Kräver att namnplattorna är på (tangenten V).",
    function() return db.plateStyle ~= false end,
    function(v) db.plateStyle = v end)
  UI.Toggle("friendPlates", FKL"Ramar över vänliga spelare",
    FKL"Alliance-spelare och deras pets får samma ram över huvudet som din egen (porträtt till vänster, klassfärgad ring, hälsobar). Slår på spelets namnplattor för vänliga (det spelet annars bara visar som namn). Vänliga NPC:er påverkas inte.",
    function() return db.friendPlates ~= false end,
    function(v) db.friendPlates = v FL.ApplyFriendPlates(true) end)
  UI.Toggle("plates", FKL"Kombopoäng och dina debuffs över fienderna",
    FKL"Över fiendens namnplatta: dina kombopoäng (Rogue, Druid i Cat Form) som 5 prickar, och ikoner för dina egna debuffs – gift, DoTs, Sunder, roots – med sekunder kvar (röda sista 3 s) och stackar. Kräver att namnplattorna är på (tangenten V).",
    function() return db.plates ~= false end,
    function(v) db.plates = v end)
  UI.CardEnd()
end

local function SettingsHalsa()
  UI.CardStart(FKL"Bågar runt karaktären", RED)
  UI.Toggle("arcs", FKL"Visa bågarna",
    FKL"Vänster = hälsa (orange), höger = mana (blå) / energy (gul) / rage (röd). Fulla när du är full, sjunker när du tar skada eller använder resurs. Pulserar under 30 % hälsa.",
    function() return db.arcs ~= false end,
    function(v) db.arcs = v end)
  UI.Toggle("arcPredict", FKL"Inkommande heal och väntande skada",
    FKL"Ljus del med + + + ovanför hälsan = heal som är på väg till dig. Mörkröd del med − − − = skada som dina debuffs (gift, DoTs) kommer att göra innan de går ut. Skadan räknas ut från debuffens text, så den är en uppskattning.",
    function() return db.arcPredict ~= false end,
    function(v) db.arcPredict = v end)
  UI.Toggle("arcBag", FKL"Ryggsäck vid resursbågen",
    FKL"En ryggsäck till höger om mana-/energibågen med antal lediga platser i alla väskor (grönt, orange vid 5 kvar, rött när fullt). Klicka för att öppna väskorna.",
    function() return db.arcBag ~= false end,
    function(v) db.arcBag = v end)
  UI.Toggle("bagsAtArc", FKL"Väskorna (B) öppnas vid ryggsäcken",
    FKL"Trycker du B öppnas alla väskor i ett fönster precis bredvid ryggsäcken vid resursbågen, i stället för nere i hörnet.",
    function() return db.bagsAtArc ~= false end,
    function(v) db.bagsAtArc = v if not v and UpdateContainerFrameAnchors then pcall(UpdateContainerFrameAnchors) end end)
  UI.Toggle("arcsAlways", FKL"Visa bågarna hela tiden", FKL"Av = bara i strid eller när hälsa/resurs inte är full.",
    function() return db.arcsAlways ~= false end,
    function(v) db.arcsAlways = v end)
  UI.Button("arcUp", FKL"Upp", function() FL.SetArcHeight((db.arcY or -40) + 10) end, 100)
  UI.Button("arcDown", FKL"Ner", function() FL.SetArcHeight((db.arcY or -40) - 10) end, 100, 120, true)
  UI.Button("arcWide", FKL"Bredare", function() FL.SetArcShape((db.arcW or 12) + 3, db.arcR or 150) end, 100, 230, true)
  UI.Button("arcThin", FKL"Smalare", function() FL.SetArcShape((db.arcW or 12) - 3, db.arcR or 150) end, 100, 336, true)
  UI.Button("arcOut", FKL"Längre ut", function() FL.SetArcShape(db.arcW or 12, (db.arcR or 150) + 15) end, 100, 442, true)
  UI.Button("arcIn", FKL"Närmare", function() FL.SetArcShape(db.arcW or 12, (db.arcR or 150) - 15) end, 100, 548, true)
  UI.Small(string.format(FKL"Nu: %d px breda, %d px från karaktären.", db.arcW or 12, db.arcR or 150))
  UI.CardEnd()

  UI.CardStart(FKL"Spelarram", BLUE)
  UI.Toggle("unitPanel", FKL"Spelarram med partyt ovanför",
    FKL"Nere till vänster: du med namn, hälsa och resurs. I party staplas de andra precis ovanför, lite mindre. Klicka på en rad (även din egen) för att markera personen, t.ex. för att heala. Shift+dra flyttar (utanför strid).",
    function() return db.unitPanel ~= false end,
    function(v) db.unitPanel = v end)
  UI.Toggle("targetFrame", FKL"Target-ram i samma stil",
    FKL"Din target (motståndare, NPC eller vän) med porträtt, nivå, Elite/Sällsynt, hälsa och resurs. Ringen: röd = fiende, gul = neutral, grön = vän, klassfärg för spelare. Shift+dra flyttar den.",
    function() return db.targetFrame ~= false end,
    function(v) db.targetFrame = v end)
  UI.Toggle("hideBlizz", FKL"Göm spelets egna spelar-, target- och partyramar",
    FKL"FightLogs ramar ersätter spelets. Slå av för att få tillbaka spelets ramar. Byts bara utanför strid.",
    function() return db.hideBlizz ~= false end,
    function(v) db.hideBlizz = v end)
  UI.Button("unitReset", FKL"Återställ placering", function() FL.ResetUnitPanel() end, 160)
  UI.Small(FKL"Spelarramen, partyt och target-ramen flyttas var för sig: håll Shift och dra (utanför strid). Återställ lägger tillbaka alla tre.")
  UI.CardEnd()
end

local function SettingsKompass()
  UI.CardStart(FKL"Kompassbar", ACCENT)
  UI.Toggle("compass", FKL"Visa kompassbaren",
    FKL"En bar uppe i mitten: mitten = rakt fram, ut mot kanterna = åt sidan, längst ut = bakom dig. Visas när du har en target, slåss eller har en kartnål.",
    function() return db.compass ~= false end,
    function(v) db.compass = v end)
  UI.Toggle("compassWithHud", FKL"Följer kart-HUD:en (Shift+N)", FKL"Kompassbaren kommer upp tillsammans med kartan mitt på skärmen och försvinner när du stänger den.",
    function() return db.compassWithHud ~= false end,
    function(v) db.compassWithHud = v end)
  UI.Toggle("compassAlways", FKL"Visa hela tiden (även utan target)", nil,
    function() return db.compassAlways == true end,
    function(v) db.compassAlways = v end)
  UI.CardEnd()

  UI.CardStart(FKL"Vad baren visar", ACCENT)
  local function ShowToggle(key, label, desc)
    UI.Toggle("compass_" .. key, label, desc,
      function() return FL.CompassWant(key) end,
      function(v)
        db.compassShow = db.compassShow or {}
        db.compassShow[key] = (not v) and false or nil
      end)
  end
  ShowToggle("target", FKL"Din target", FKL"Röd = fiende, gul = neutral, grön = vän. Raid-ikonen om den har en. Svagare när den är utanför bild och riktningen räknas fram.")
  ShowToggle("names", FKL"Targetens namn")
  ShowToggle("arrow", FKL"Pil och avstånd till targeten", FKL"En pil under baren som pekar åt targeten (upp = rakt fram) och ungefärligt avstånd, t.ex. \"10–28 m\".")
  ShowToggle("enemies", FKL"Fiender som slåss mot dig", FKL"Små röda prickar – så du ser om någon kommer bakifrån.")
  ShowToggle("quests", FKL"Quests", FKL"? = lämna in, ! = ny quest, gul prick = pågående mål. Den du tittar mot får namn och avstånd. Bara inom ~550 m.")
  ShowToggle("pin", FKL"Din kartnål", FKL"Nålen du satt på kartan (eller med /dl vag), med avstånd.")
  ShowToggle("dirs", FKL"Väderstreck (N, Ö, S, V)")
  ShowToggle("degrees", FKL"Grader och NO/SO/SV/NV", FKL"Grader var 15:e (medurs från norr, 90 = öster) och mellanväderstrecken mellan N, Ö, S och V.")
  UI.Toggle("distYards", FKL"Avstånd i yards (annars meter)", nil,
    function() return db.distYards == true end,
    function(v) db.distYards = v end)
  UI.CardEnd()

  UI.CardStart(FKL"Utseende", ACCENT)
  local STYLES = {
    { "rak", FKL"Rak · orange" }, { "vit", FKL"Rak · vit" },
    { "bojd", FKL"Böjd · orange" }, { "bojdvit", FKL"Böjd · vit" },
  }
  local curS = db.compassStyle or "rak"
  local label = STYLES[1][2]
  for _, st in ipairs(STYLES) do if st[1] == curS then label = st[2] end end
  UI.Button("compassStyle", FKL"Stil: " .. label, function()
    local nextS = STYLES[1][1]
    for i, st in ipairs(STYLES) do if st[1] == curS then nextS = STYLES[i % #STYLES + 1][1] end end
    db.compassStyle = nextS
    FL.Refresh()
  end, 200)
  local A = db.compassAlpha or 1
  UI.Button("compassAlpha", string.format(FKL"Linjen: %d %% synlig", A * 100 + 0.5), function()
    local choices = { 1, 0.75, 0.5, 0.3 }
    local nextA = choices[1]
    for i, v in ipairs(choices) do if math.abs(v - A) < 0.01 then nextA = choices[i % #choices + 1] end end
    db.compassAlpha = nextA
    FL.Refresh()
  end, 180, 224, true)
  local sc = db.compassScale or 1
  UI.Button("compassSmaller", FKL"Mindre", function() FL.SetCompassScale(sc - 0.1) end, 100)
  UI.Button("compassBigger", FKL"Större", function() FL.SetCompassScale(sc + 0.1) end, 100, 120, true)
  UI.Line(string.format(FKL"Storlek: %d %%", sc * 100 + 0.5), { 0.8, 0.8, 0.85 })
  UI.Small(FKL"Stil: klicka för att växla rak/böjd och orange/vit. Genomskinlighet gäller linjen, strecken och graderna – ikonerna (target, quests, kartnål) behåller sina färger.")
  UI.CardEnd()

  UI.CardStart(FKL"Placering", ACCENT)
  UI.Button("compassFov", string.format(FKL"Synfält: %d°", db.compassFov or 90), function()
    local choices = { 70, 80, 90, 100, 110 }
    local cur, nextV = db.compassFov or 90, 70
    for i, v in ipairs(choices) do if v == cur then nextV = choices[i % #choices + 1] end end
    db.compassFov = nextV
    FL.Refresh()
  end, 140)
  UI.Button("compassReset", FKL"Återställ placering", function() FL.ResetCompass() end, 160, 164, true)
  UI.Small(FKL"Synfält: justera om markören inte står där mobben syns på skärmen. Flytta baren: Shift+dra (rutnät visas, fastnar i mitten).")
  UI.CardEnd()
end

local function SettingsTarget()
  local getCVar = (C_CVar and C_CVar.GetCVar) or GetCVar
  local setCVar = (C_CVar and C_CVar.SetCVar) or SetCVar
  UI.CardStart(FKL"Tab-target", BLUE)
  -- Tab hoppar över små djur (critters). Spelets inställningar: gammal Tab
  -- (närmast framför dig, allt du kan attackera) + namnplattor på "minor"-mobs.
  local TAB_CVARS = { TargetNearestUseNew = "0", nameplateShowEnemyMinus = "1" }
  UI.Toggle("tabCritters", FKL"Tab tar även små djur (kaniner, råttor …)",
    FKL"Byter till spelets gamla Tab-target och visar namnplattor på små mobs, så att Tab inte hoppar över dem. Slå av för att få tillbaka spelets vanliga inställningar.",
    function() return db.tabCritters == true end,
    function(v)
      if InCombatLockdown() then Print(FKL"Ändra efter striden.") return end
      db.tabOld = db.tabOld or {}
      for cvar, on in pairs(TAB_CVARS) do
        local cur = getCVar and getCVar(cvar)
        if cur ~= nil then
          if v then
            if db.tabOld[cvar] == nil then db.tabOld[cvar] = cur end
            setCVar(cvar, on)
          elseif db.tabOld[cvar] ~= nil then
            setCVar(cvar, db.tabOld[cvar])
            db.tabOld[cvar] = nil
          end
        end
      end
      db.tabCritters = v
      Print(v and FKL"Tab tar nu även små djur." or FKL"Tab är tillbaka som vanligt.")
    end)
  local known = 0
  for _ in pairs(db.critters or {}) do known = known + 1 end
  UI.Button("critterMacro", FKL"Skapa critter-macro", function() FL.UpdateCritterMacro(false, true) end, 200)
  UI.Small(string.format(FKL"Macron \"Critter\" tar ett litet djur nära dig – släpp den på en knapp med en tangent. Den lär sig namnen själv (%d inlärda). Tar den inte djuret? Håll musen över det en gång.", known))
  UI.CardEnd()

  UI.CardStart(FKL"Rotations-macro (en knapp)", ACCENT)
  local body, why = FL.BuildRotation()
  if body then
    UI.Line("|cffffffff" .. body:gsub("#showtooltip\n", "") .. "|r")
    UI.Small(why .. FKL" Byggs för formen du är i nu.")
  else
    UI.Small(why)
  end
  UI.Button("macro", FKL"Skapa / uppdatera macro", function() FL.UpdateMacro(false, true) end, 200)
  UI.Toggle("macroAuto", FKL"Uppdatera macron automatiskt efter varje fight",
    FKL"Om dina fights visar en snabbare öppning eller att manan brukar ta slut byts macron ut – alltid utanför strid. Varje tryck castar nästa spell i listan; du trycker själv varje gång.",
    function() return db.macroAuto end,
    function(v) db.macroAuto = v end)
  UI.CardEnd()
end

local function SettingsData()
  UI.CardStart(FKL"Data", RED)
  UI.Line(string.format(FKL"%d fights sparade · %d byggen", #db.fights, db.buildCount or 0), { 0.8, 0.8, 0.85 })
  UI.Button("reset", FKL"Radera alla fights", function() StaticPopup_Show("FIGHTLOG_RESET") end, 160)
  UI.CardEnd()
  UI.Small(FKL"Kommandon om du vill: /fl rad · /fl ko · /fl flytta · /fl tyst")
end

-- Översikt: varje del av ForeverKit kan slås av och på. Avstängd del ritas inte
-- och räknar ingenting. Klicka på kategorierna ovanför för detaljerna.
local function SettingsDelar()
  local function DL(key) return function() return FK_On(key) end end
  local function SetDL(key, after) return function(v) FK_SetOn(key, v) if after then after(v) end end end
  UI.CardStart(nil, GREEN)
  UI.Button("setup", FKL"Gå igenom steg för steg", function()
    if FL.frame then FL.frame:Hide() end
    if FK_ShowSetup then FK_ShowSetup() end
  end, 240)
  UI.Small(FKL"Varje del och varje kryssruta förklaras: varför du kan vilja ha den och vad som händer.")
  UI.CardEnd()
  UI.CardStart(FKL"Strid", ACCENT)
  UI.Toggle("advisor", FKL"Rådgivare", FKL"Föreslår bästa attacken just nu (knappen lyser) och tips efter varje fight.",
    function() return db.advisor ~= false end, function(v) db.advisor = v end)
  UI.Toggle("queue", FKL"Kö-rutan", FKL"Rutan nära karaktären med nästa attacker, räckvidd och vad som når.",
    function() return db.queue ~= false end, function(v) db.queue = v end)
  UI.Toggle("buffBars", FKL"Buff-barer", FKL"Dina buffar som barer, med påminnelse när de tar slut.",
    function() return db.buffBars ~= false end, function(v) db.buffBars = v end)
  UI.Toggle("plateStyle", FKL"Namnplattor", FKL"Ramar över huvudena på fiender och vänliga spelare, med kombopoäng och räckvidd på din target.",
    function() return db.plateStyle ~= false end, function(v) db.plateStyle = v end)
  UI.CardEnd()
  UI.CardStart(FKL"Skärmen", ACCENT)
  UI.Toggle("unitPanel", FKL"Spelar-, party- och target-ram", FKL"Egna ramar i stället för spelets. Stängs de av kommer spelets egna ramar tillbaka.",
    function() return db.unitPanel ~= false end, function(v) db.unitPanel = v db.targetFrame = v end)
  UI.Toggle("compass", FKL"Kompassbar", FKL"Uppe i mitten: riktning till target, quests och kartnål.",
    function() return db.compass ~= false end, function(v) db.compass = v end)
  UI.Toggle("arcs", FKL"Bågar och ryggsäck", FKL"Hälsa och mana/energi som bågar runt karaktären, och ryggsäcken med lediga platser.",
    function() return db.arcs ~= false end, function(v) db.arcs = v end)
  UI.CardEnd()
  UI.CardStart(FKL"Loot och karta", ACCENT)
  UI.Toggle("modDrops", FKL"Drops", FKL"Loggar vad som droppar och var: droprate, värde och XP i tooltips, target-rutan och kartpinnar. Avstängd = ingenting loggas.",
    DL("drops"), SetDL("drops", function() if DL_UpdateTargetBoxSafe then DL_UpdateTargetBoxSafe() end end))
  UI.Toggle("modBox", FKL"Target-rutan", FKL"Rutan med drops och droprate för den du har som target.",
    function() return not (DropLogDB and DropLogDB.targetBox == false) end,
    function(v) if DropLogDB then DropLogDB.targetBox = v end if DL_UpdateTargetBoxSafe then DL_UpdateTargetBoxSafe() end end)
  UI.Toggle("modHud", FKL"KartHUD (Shift+N)", FKL"Den stora genomskinliga kartan mitt på skärmen och knappen vid minikartan.",
    DL("hud"), SetDL("hud", function(v) if KartHUD and KartHUD.SetEnabled then KartHUD.SetEnabled(v) end end))
  UI.Toggle("modLocks", FKL"Låsta items", FKL"Alt + högerklick låser en sak i väskan så att den inte kan säljas av misstag.",
    DL("locks"), SetDL("locks", function() if DL_RefreshLocksSafe then DL_RefreshLocksSafe() end end))
  UI.Toggle("modChat", FKL"Chatthistorik", FKL"Det du skrivit i chatten sparas, även efter /reload. Pil upp/ner bläddrar. Gäller efter /reload.",
    DL("chat"), SetDL("chat", function(v) if DropLogDB then DropLogDB.chatHistoryOff = (not v) or nil end end))
  UI.CardEnd()
end

local SET_RENDER = {
  delar = SettingsDelar,
  strid = SettingsStrid, ko = SettingsKo, fiender = SettingsFiender, halsa = SettingsHalsa,
  kompass = SettingsKompass, target = SettingsTarget, data = SettingsData,
}

-- Alla kryssrutor som data (för steg-för-steg-guiden): sidorna körs med
-- UI-funktioner som bara samlar i stället för att rita.
local function CollectToggles()
  local out, order, saved = {}, {}, {}
  local function Noop() end
  for _, k in ipairs({ "Heading", "CardStart", "CardEnd", "Line", "Small", "Bar", "Button", "Toggle" }) do
    saved[k] = UI[k]
    UI[k] = Noop
  end
  UI.Toggle = function(key, label, desc, get, set)
    if out[key] then return end
    out[key] = { label = FKL(label), desc = FKL(desc), get = get, set = set }
    order[#order + 1] = key
  end
  -- detaljsidorna först: Delar har kortare texter för samma rutor
  for _, k in ipairs({ "strid", "ko", "fiender", "halsa", "kompass", "target", "delar" }) do pcall(SET_RENDER[k]) end
  for k, fn in pairs(saved) do UI[k] = fn end
  return out, order
end
ForeverKitSetupAPI = {
  toggles = CollectToggles,
  refresh = function() if FL.frame and FL.frame:IsShown() then FL.Refresh() end end,
  arcs = function() return FL.ArcsFrame and FL.ArcsFrame() end,
}

local function Render()
  local label = FKL"Inställningar"
  for _, c in ipairs(SET_CATS) do if c.key == (db.setCat or "delar") then label = c.label end end
  UI.Heading(label, FKL"Håll musen över en rad för hela förklaringen. Allt sparas direkt. Shift+högerklick på en del i spelet öppnar dess inställningar.")
  local r = SET_RENDER[db.setCat or "delar"] or SettingsDelar
  r()
end
return Render
end)()

-- sista fliken (Inställningar) visas som ett kugghjul så att alla får plats
local TABS = { FKL"Tips", FKL"Former", FKL"Öppningar", FKL"Abilities", FKL"Spells", FKL"Passiva", FKL"Fiender", FKL"Mana", FKL"Byggen",
  "|TInterface\\Icons\\INV_Misc_Gear_01:16:16:0:0:64:64:5:59:5:59|t" }
local RENDER = { RenderTips, RenderForms, RenderOpeners, RenderAbilities, RenderSpells, RenderPassives, RenderEnemies,
  RenderMana, RenderBuilds, RenderSettings }

local function UpdateThumb(f)
  local sc = f.scroll
  sc:UpdateScrollChildRect()
  local range = sc:GetVerticalScrollRange()
  if range <= 1 then f.thumb:Hide() return end
  local h = sc:GetHeight()
  local th = math.max(24, h * h / (h + range))
  local pos = (h - th) * (sc:GetVerticalScroll() / range)
  f.thumb:ClearAllPoints()
  f.thumb:SetPoint("TOPRIGHT", sc, "TOPRIGHT", 12, -pos)
  f.thumb:SetHeight(th)
  f.thumb:Show()
end

local SETTINGS_TAB = #TABS
local function SetTab(f, i)
  local inSettings = i == SETTINGS_TAB
  -- huvudflikar: FightLog (statistik & tips) / Inställningar
  for j, b in ipairs(f.main) do
    local on = (j == 2) == inSettings
    b.text:SetTextColor(on and 1 or 0.55, on and 0.82 or 0.55, on and 0.5 or 0.6)
    b.line:SetShown(on)
    b.bg:SetColorTexture(1, 1, 1, on and 0.06 or 0)
  end
  -- underflikar: sidorna i FightLog eller områdena i Inställningar
  for j, b in ipairs(f.tabs) do
    b:SetShown(not inSettings)
    local on = (j == i)
    b.text:SetTextColor(on and 1 or 0.6, on and 1 or 0.6, on and 1 or 0.65)
    b.line:SetShown(on)
  end
  local cur = db.setCat or "delar"
  for _, b in ipairs(f.catTabs) do
    b:SetShown(inSettings)
    local on = b.key == cur
    b.text:SetTextColor(on and 1 or 0.6, on and 1 or 0.6, on and 1 or 0.65)
    b.line:SetShown(on)
  end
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
  local f = CreateFrame("Frame", "FightLogFrame", UIParent, "BackdropTemplate")
  f:SetSize(W + 48, 572)
  f:SetPoint("CENTER")
  f:SetFrameStrata("HIGH")
  f:SetClampedToScreen(true)
  f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  f:SetBackdropColor(0.05, 0.05, 0.07, 0.96)
  f:SetBackdropBorderColor(0.22, 0.22, 0.27, 1)
  f:SetMovable(true)
  f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", f.StopMovingOrSizing)
  EscCloses(f)

  -- titelrad
  local bar = f:CreateTexture(nil, "BACKGROUND", nil, 1)
  bar:SetColorTexture(0.09, 0.09, 0.12, 1)
  bar:SetPoint("TOPLEFT", 1, -1)
  bar:SetPoint("TOPRIGHT", -1, -1)
  bar:SetHeight(36)
  local icon = f:CreateTexture(nil, "ARTWORK")
  icon:SetTexture("Interface\\Icons\\INV_Misc_Map_01")
  icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  icon:SetSize(22, 22)
  icon:SetPoint("TOPLEFT", 12, -8)
  local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("LEFT", icon, "RIGHT", 8, 0)
  title:SetText("ForeverKit")
  title:SetTextColor(ACCENT[1], ACCENT[2], ACCENT[3])
  f.info = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.info:SetPoint("LEFT", title, "RIGHT", 12, -1)
  f.info:SetTextColor(0.6, 0.6, 0.66)
  local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", 2, 2)

  -- språkval uppe till höger (engelska är standard; byte laddar om gränssnittet)
  do
    local LANGS = { { "en", "English" }, { "sv", "Svenska" } }
    local function Name(code) for _, l in ipairs(LANGS) do if l[1] == code then return l[2] end end return "English" end
    local lb = CreateFrame("Button", nil, f)
    lb:SetSize(150, 22)
    lb:SetPoint("TOPRIGHT", -34, -9)
    lb.bg = lb:CreateTexture(nil, "BACKGROUND")
    lb.bg:SetAllPoints()
    lb.bg:SetColorTexture(0.1, 0.1, 0.13, 1)
    local hl = lb:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.06)
    lb.text = lb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    lb.text:SetPoint("RIGHT", -8, 0)
    lb.text:SetText((FK_LANG == "sv" and "Språk: " or "Language: ") .. Name(FK_LANG) .. " |TInterface\\Buttons\\Arrow-Down-Up:12:12|t")
    local menu = CreateFrame("Frame", nil, lb)
    menu:SetPoint("TOPRIGHT", lb, "BOTTOMRIGHT", 0, -2)
    menu:SetSize(150, #LANGS * 22 + 4)
    menu:SetFrameStrata("DIALOG")
    local mbg = menu:CreateTexture(nil, "BACKGROUND")
    mbg:SetAllPoints()
    mbg:SetColorTexture(0.08, 0.08, 0.1, 0.98)
    for i, l in ipairs(LANGS) do
      local o = CreateFrame("Button", nil, menu)
      o:SetSize(146, 22)
      o:SetPoint("TOP", 0, -2 - (i - 1) * 22)
      local ohl = o:CreateTexture(nil, "HIGHLIGHT")
      ohl:SetAllPoints()
      ohl:SetColorTexture(1, 1, 1, 0.08)
      o.text = o:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      o.text:SetPoint("LEFT", 10, 0)
      o.text:SetText((l[1] == FK_LANG and "|cffff8844» |r" or "   ") .. l[2])
      o:SetScript("OnClick", function()
        menu:Hide()
        if l[1] ~= FK_LANG and FK_SetLanguage then FK_SetLanguage(l[1]) end
      end)
    end
    menu:Hide()
    lb:SetScript("OnClick", function() menu:SetShown(not menu:IsShown()) end)
    lb:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
      GameTooltip:SetText(FK_LANG == "sv" and "Språk" or "Language")
      GameTooltip:AddLine(FK_LANG == "sv" and "Gränssnittet laddas om när du byter." or "The interface reloads when you switch.", 1, 1, 1)
      GameTooltip:Show()
    end)
    lb:SetScript("OnLeave", function() GameTooltip:Hide() end)
  end

  local function TabButton(text, font, x, y, h, onClick)
    local b = CreateFrame("Button", nil, f)
    b.bg = b:CreateTexture(nil, "BACKGROUND", nil, 2)
    b.bg:SetAllPoints()
    b.bg:SetColorTexture(1, 1, 1, 0)
    b.text = b:CreateFontString(nil, "OVERLAY", font)
    b.text:SetPoint("CENTER", 0, 1)
    b.text:SetText(text)
    local w = b.text:GetStringWidth() + 24
    b:SetSize(w, h)
    b:SetPoint("TOPLEFT", x, y)
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetColorTexture(1, 1, 1, 0.06)
    hl:SetAllPoints()
    b.line = b:CreateTexture(nil, "ARTWORK")
    b.line:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 1)
    b.line:SetPoint("BOTTOMLEFT", 6, 0)
    b.line:SetPoint("BOTTOMRIGHT", -6, 0)
    b.line:SetHeight(2)
    b:SetScript("OnClick", onClick)
    return b, w
  end

  -- huvudflikar: FightLog (alla sidor med statistik och tips) och Inställningar
  f.main = {}
  local mx = 14
  local mainDefs = {
    { "|TInterface\\Icons\\Ability_Warrior_OffensiveStance:16:16:0:0:64:64:5:59:5:59|t  FightLog", function()
        if db.tab == SETTINGS_TAB then db.tab = db.lastPage or 1 end
        f.scroll:SetVerticalScroll(0) FL.Refresh() end },
    { FKL"|TInterface\\Icons\\INV_Misc_Gear_01:16:16:0:0:64:64:5:59:5:59|t  Inställningar", function()
        if db.tab ~= SETTINGS_TAB then db.lastPage = db.tab end
        db.tab = SETTINGS_TAB
        f.scroll:SetVerticalScroll(0) FL.Refresh() end },
  }
  for j, d in ipairs(mainDefs) do
    local b, w = TabButton(d[1], "GameFontNormalLarge", mx, -42, 30, d[2])
    f.main[j] = b
    mx = mx + w + 6
  end
  -- Guide (DropLog): öppnas bara härifrån, högerklick på KartHUD-knappen eller /guide
  if true then
    local gb = TabButton(FKL"|TInterface\\Icons\\INV_Misc_Book_09:16:16:0:0:64:64:5:59:5:59|t  Guide", "GameFontNormalLarge", mx, -42, 30,
      function() if _G.DropLog_ShowGuide then _G.DropLog_ShowGuide() end end)
    gb.text:SetTextColor(0.55, 0.55, 0.6)
    gb.line:Hide()
    f.guideBtn = gb
  end
  local sep1 = f:CreateTexture(nil, "ARTWORK")
  sep1:SetColorTexture(0.22, 0.22, 0.27, 1)
  sep1:SetPoint("TOPLEFT", 1, -73)
  sep1:SetPoint("TOPRIGHT", -1, -73)
  sep1:SetHeight(1)
  local subBg = f:CreateTexture(nil, "BACKGROUND", nil, 1)
  subBg:SetColorTexture(0.07, 0.07, 0.095, 1)
  subBg:SetPoint("TOPLEFT", 1, -74)
  subBg:SetPoint("TOPRIGHT", -1, -74)
  subBg:SetHeight(28)

  -- underflikar för FightLog-sidorna
  f.tabs = {}
  local x = 14
  for i = 1, SETTINGS_TAB - 1 do
    local b, w = TabButton(TABS[i], "GameFontNormal", x, -75, 26, function()
      db.tab = i
      f.scroll:SetVerticalScroll(0)
      FL.Refresh()
    end)
    f.tabs[i] = b
    x = x + w + 2
  end
  -- underflikar för Inställningar (områdena)
  f.catTabs = {}
  x = 14
  for _, c in ipairs(FL.SET_CATS or {}) do
    local b, w = TabButton(c.label, "GameFontNormal", x, -75, 26, function()
      db.setCat = c.key
      f.scroll:SetVerticalScroll(0)
      FL.Refresh()
    end)
    b.key = c.key
    f.catTabs[#f.catTabs + 1] = b
    x = x + w + 2
  end
  -- flikraderna måste få plats i fönstret (engelska ord är ofta längre):
  -- minska luften runt texten, och räcker inte det, mindre text
  local function Fit(list)
    if #list == 0 then return end
    local avail = f:GetWidth() - 28
    local function Sum()
      local t = 0
      for _, tb in ipairs(list) do t = t + tb.text:GetStringWidth() end
      return t
    end
    local gap = 2
    local pad = math.floor((avail - Sum() - gap * (#list - 1)) / #list)
    if pad < 8 then
      for _, tb in ipairs(list) do tb.text:SetFontObject("GameFontNormalSmall") end
      pad = math.floor((avail - Sum() - gap * (#list - 1)) / #list)
    end
    pad = math.max(4, math.min(24, pad))
    local px = 14
    for _, tb in ipairs(list) do
      local tw = tb.text:GetStringWidth() + pad
      tb:SetWidth(tw)
      local _, _, _, _, py = tb:GetPoint(1)
      tb:ClearAllPoints()
      tb:SetPoint("TOPLEFT", px, py or -75)
      px = px + tw + gap
    end
  end
  Fit(f.catTabs)
  Fit(f.tabs)
  local sep = f:CreateTexture(nil, "ARTWORK")
  sep:SetColorTexture(0.22, 0.22, 0.27, 1)
  sep:SetPoint("TOPLEFT", 1, -102)
  sep:SetPoint("TOPRIGHT", -1, -102)
  sep:SetHeight(1)

  -- innehåll (scrolla med mushjulet)
  local scroll = CreateFrame("ScrollFrame", nil, f)
  scroll:SetPoint("TOPLEFT", 20, -114)
  scroll:SetPoint("BOTTOMRIGHT", -28, 14)
  local child = CreateFrame("Frame", nil, scroll)
  child:SetSize(W, 10)
  scroll:SetScrollChild(child)
  scroll:EnableMouseWheel(true)
  scroll:SetScript("OnMouseWheel", function(self, delta)
    local range = self:GetVerticalScrollRange()
    local v = math.max(0, math.min(range, self:GetVerticalScroll() - delta * 50))
    self:SetVerticalScroll(v)
    UpdateThumb(f)
  end)
  f.scroll, f.child = scroll, child
  f.thumb = f:CreateTexture(nil, "OVERLAY")
  f.thumb:SetColorTexture(1, 1, 1, 0.18)
  f.thumb:SetWidth(4)

  f:Hide()
  return f
end

function FL.Refresh()
  local f = FL.frame
  if not f or not f:IsShown() then return end
  local tab = db.tab or 1
  if tab > #TABS then tab = 1 end
  SetTab(f, tab)
  local list = ComparableFights()
  f.info:SetText(string.format(FKL"Nivå %d ±1  ·  %d jämförbara av %d fights", UnitLevel("player"), #list, #db.fights))
  UI.Begin(f.child)
  RENDER[tab](list)
  UI.Finish()
  local sc = f.scroll
  sc:UpdateScrollChildRect()
  if sc:GetVerticalScroll() > sc:GetVerticalScrollRange() then sc:SetVerticalScroll(sc:GetVerticalScrollRange()) end
  UpdateThumb(f)
end

-- Shift+högerklick på en del (kompassbar, kö-ruta, buff-barer) öppnar
-- Inställningar och scrollar till just den delens ruta.
function FL.OpenSettingsAt(cardTitle)
  FL.frame = FL.frame or CreateWindow()
  db.tab = #TABS
  if FL.CARD_CAT and FL.CARD_CAT[cardTitle] then db.setCat = FL.CARD_CAT[cardTitle] end
  FL.frame:Show()
  FL.frame.scroll:SetVerticalScroll(0)
  FL.Refresh()
  local y = UI.cardY and UI.cardY[cardTitle]
  if y then
    local sc = FL.frame.scroll
    sc:UpdateScrollChildRect()
    sc:SetVerticalScroll(math.min(sc:GetVerticalScrollRange(), math.max(0, y - 6)))
    UpdateThumb(FL.frame)
  end
end

function FL.HookSettingsClick(f, cardTitle)
  cardTitle = FKL(cardTitle)
  f:HookScript("OnMouseUp", function(_, button)
    if button == "RightButton" and IsShiftKeyDown() then FL.OpenSettingsAt(cardTitle) end
  end)
end

function FL.Toggle()
  -- ny spelare som skriver /fk för första gången: börja med steg-för-steg-guiden
  if not db.setupSeen then
    db.setupSeen = true
    if #(db.fights or {}) == 0 and FK_ShowSetup then FK_ShowSetup() return end
  end
  FL.frame = FL.frame or CreateWindow()
  if FL.frame:IsShown() then FL.frame:Hide() return end
  FL.frame:Show()
  FL.Refresh()
end

------------------------------------------------------------------------
-- Kommandon
------------------------------------------------------------------------
SLASH_FIGHTLOG1 = "/fl"
SLASH_FIGHTLOG2 = "/fightlog"
SLASH_FIGHTLOG3 = "/fk"
SLASH_FIGHTLOG4 = "/fkit"
SLASH_FIGHTLOG5 = "/foreverkit"
SlashCmdList.FIGHTLOG = function(msg)
  msg = strtrim(msg or ""):lower()
  if msg == "cd" then
    FL.DebugCooldowns()
  elseif msg == "ko" or msg == "kö" or msg == "queue" then
    db.queue = not db.queue
    FL.UpdateQueueFrame(advice.queue or {})
    Print(db.queue and FKL"Kö-rutan på: nästa attack visas nära karaktären." or FKL"Kö-rutan av.")
  elseif msg == "flytta" or msg == "move" then
    local unlocked = FL.ToggleQueueMove()
    Print(unlocked and FKL"Kö-rutan är upplåst – dra den dit du vill och skriv /fl flytta igen för att låsa."
      or FKL"Kö-rutan är låst.")
  elseif msg == "rad" or msg == "advisor" then
    db.advisor = not db.advisor
    if not db.advisor then UpdateAdvisor() end
    Print(db.advisor and FKL"Spellrådgivaren på: bästa knappen lyser när du har en fiende som target."
      or FKL"Spellrådgivaren av.")
    if FL.frame and FL.frame:IsShown() then FL.Refresh() end
  elseif msg == "tyst" or msg == "chat" then
    db.chat = not db.chat
    Print(db.chat and FKL"Sammanfattning efter varje fight: på." or FKL"Sammanfattning efter varje fight: av.")
  elseif msg == "reset ja" then
    FightLogDB = nil
    FK_Reload()
  elseif msg == "reset" then
    Print(FKL"Skriv |cffffffff/fl reset ja|r för att radera alla fights.")
  elseif msg == "hjalp" or msg == "help" then
    Print(FKL"/guide – guiden med allt som finns och alla kommandon")
    Print(FKL"/fl – öppna/stäng analysen (Tips, Öppningar, Abilities, Byggen)")
    Print(FKL"/fl tyst – slå av/på raden i chatten efter varje fight")
    Print(FKL"/fl rad – slå av/på spellrådgivaren (bästa knappen lyser)")
    Print(FKL"/fl ko – slå av/på kö-rutan (nästa attack nära karaktären) · /fl flytta – flytta den")
    Print(FKL"/fl reset ja – radera alla fights")
  else
    FL.Toggle()
  end
end

------------------------------------------------------------------------
-- Över fiendernas huvud (nameplates): dina kombopoäng på din target och
-- dina egna debuffs (gift, DoTs, Sunder, roots …) med tid kvar på varje
-- fiende. Kräver att fiendernas namnplattor är på (tangenten V).
------------------------------------------------------------------------
do -- egen del (håller nere antalet variabler på toppnivå, Lua tillåter max 200)
local PLATE_ICON, PLATE_MAX_ICONS, COMBO_MAX = 18, 6, 5
local plateFrames = {}   -- [nameplate] = vår ram

local function UsesCombo()
  local _, class = UnitClass("player")
  if class == "ROGUE" then return true end
  -- druid i Cat Form (energy)
  return class == "DRUID" and UnitPowerType("player") == 3
end

local function ComboPoints()
  local n
  if GetComboPoints then
    local ok, v = pcall(GetComboPoints, "player", "target")
    if ok then n = Safe(v) end
  end
  if not n and UnitPower and Enum and Enum.PowerType and Enum.PowerType.ComboPoints then
    local ok, v = pcall(UnitPower, "player", Enum.PowerType.ComboPoints)
    if ok then n = Safe(v) end
  end
  return n or 0
end

-- Dina debuffs på en enhet: { icon, dur, exp, count }
local function MyDebuffs(unit)
  local out = {}
  for i = 1, 40 do
    local icon, dur, exp, count
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
      local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, "HARMFUL|PLAYER")
      if not ok or not a then break end
      icon, dur, exp, count = Safe(a.icon), Safe(a.duration), Safe(a.expirationTime), Safe(a.applications)
    elseif UnitDebuff then
      local ok, name, ic, cnt, _, du, ex = pcall(UnitDebuff, unit, i, "PLAYER")
      if not ok or name == nil then break end
      icon, dur, exp, count = Safe(ic), Safe(du), Safe(ex), Safe(cnt)
    else
      break
    end
    if icon then out[#out + 1] = { icon = icon, dur = dur, exp = exp, count = count } end
    if #out >= PLATE_MAX_ICONS then break end
  end
  return out
end

local function PlateFrame(plate)
  local f = plateFrames[plate]
  if f then return f end
  f = CreateFrame("Frame", nil, plate)
  f:SetSize(PLATE_MAX_ICONS * (PLATE_ICON + 2), PLATE_ICON + 16)
  f:SetPoint("BOTTOM", plate, "TOP", 0, -2)
  f:SetFrameStrata("HIGH")
  f.combo, f.icons = {}, {}
  for i = 1, COMBO_MAX do
    local t = f:CreateTexture(nil, "OVERLAY")
    t:SetSize(11, 11)
    t:SetPoint("BOTTOM", f, "BOTTOM", (i - (COMBO_MAX + 1) / 2) * 13, 0)
    f.combo[i] = t
  end
  for i = 1, PLATE_MAX_ICONS do
    local b = CreateFrame("Frame", nil, f)
    b:SetSize(PLATE_ICON, PLATE_ICON)
    b.tex = b:CreateTexture(nil, "ARTWORK")
    b.tex:SetAllPoints()
    b.tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    b.border = b:CreateTexture(nil, "BACKGROUND")
    b.border:SetPoint("TOPLEFT", -1, 1)
    b.border:SetPoint("BOTTOMRIGHT", 1, -1)
    b.border:SetColorTexture(0, 0, 0, 0.9)
    b.time = b:CreateFontString(nil, "OVERLAY")
    FK_SetFont(b.time, 10, "OUTLINE")
    b.time:SetPoint("CENTER", b, "BOTTOM", 0, 1)
    b.count = b:CreateFontString(nil, "OVERLAY")
    FK_SetFont(b.count, 10, "OUTLINE")
    b.count:SetPoint("TOPRIGHT", b, "TOPRIGHT", 2, 2)
    b.count:SetTextColor(1, 0.85, 0.2)
    f.icons[i] = b
  end
  plateFrames[plate] = f
  return f
end

local function UpdatePlate(unit, plate, combo)
  local f = PlateFrame(plate)
  local isTarget = UnitIsUnit(unit, "target")
  local showCombo = combo and isTarget
  -- kombopoäng: 5 prickar, röda = du har dem
  for i = 1, COMBO_MAX do
    local t = f.combo[i]
    if showCombo then
      t:SetTexture(i <= combo and "Interface\\COMMON\\Indicator-Red" or "Interface\\COMMON\\Indicator-Gray")
      t:SetAlpha(i <= combo and 1 or 0.45)
      t:Show()
    else
      t:Hide()
    end
  end
  -- dina debuffs, ovanför prickarna
  local list = MyDebuffs(unit)
  local y = showCombo and 13 or 0
  local w = #list * (PLATE_ICON + 2) - 2
  local now = GetTime()
  for i = 1, PLATE_MAX_ICONS do
    local b, d = f.icons[i], list[i]
    if d then
      b:ClearAllPoints()
      b:SetPoint("BOTTOMLEFT", f, "BOTTOM", -w / 2 + (i - 1) * (PLATE_ICON + 2), y)
      b.tex:SetTexture(d.icon)
      local left = d.exp and d.exp > 0 and (d.exp - now) or nil
      if left and left > 0 then
        b.time:SetText(left >= 60 and string.format("%dm", math.ceil(left / 60)) or string.format("%d", math.ceil(left)))
        if left <= 3 then b.time:SetTextColor(1, 0.3, 0.3) else b.time:SetTextColor(1, 1, 1) end
      else
        b.time:SetText("")
      end
      b.count:SetText(d.count and d.count > 1 and d.count or "")
      b:Show()
    else
      b:Hide()
    end
  end
  f:SetShown(showCombo or #list > 0)
end

-- Spelet visar vänliga spelare bara som namn tills dess namnplattor slås på.
-- Görs utanför strid (inställningen är skyddad i strid).
function FL.ApplyFriendPlates(changed)
  if not db or InCombatLockdown() then return end
  local get = (C_CVar and C_CVar.GetCVar) or GetCVar
  local set = (C_CVar and C_CVar.SetCVar) or SetCVar
  if not get or not set then return end
  local want = db.friendPlates ~= false and "1" or "0"
  -- av: rör bara om du stängde av den här (inte om du själv har dem på sedan tidigare)
  if want == "0" and not changed then return end
  -- olika spelversioner har olika namn; sätt alla som finns. "Bara namn"-lägen stängs av.
  local diag = {}
  for _, name in ipairs({ "nameplateShowFriends", "nameplateShowFriendlyPlayers", "nameplateShowFriendlyPets",
      "nameplateShowFriendlyMinions" }) do
    local okG, before = pcall(get, name)
    if okG and before ~= nil then
      local okS, err = true, nil
      if before ~= want then okS, err = pcall(set, name, want) end
      local _, after = pcall(get, name)
      diag[name] = tostring(before) .. ">" .. tostring(after) .. (okS and "" or (" fel:" .. tostring(err)))
    end
  end
  if want == "1" then
    for _, name in ipairs({ "nameplateShowOnlyNames", "nameplateShowOnlyNameForFriendlyPlayerUnits" }) do
      local okG, before = pcall(get, name)
      if okG and before ~= nil then
        if before ~= "0" then pcall(set, name, "0") end
        local _, after = pcall(get, name)
        diag[name] = tostring(before) .. ">" .. tostring(after)
      end
    end
  end
  db.friendPlatesDiag = diag   -- sparas så vi kan se vad spelet gick med på
end
do
  local cf = CreateFrame("Frame")
  cf:RegisterEvent("PLAYER_ENTERING_WORLD")
  cf:RegisterEvent("PLAYER_REGEN_ENABLED")
  cf:SetScript("OnEvent", function() FL.ApplyFriendPlates() end)
end

function FL.UpdatePlates()
  if not db then return end
  local seen = {}
  local styled = db.plateStyle ~= false and FL.StylePlate
  if (db.plates ~= false or styled) and C_NamePlate and C_NamePlate.GetNamePlateForUnit then
    local combo = UsesCombo() and ComboPoints() or nil
    for i = 1, 40 do
      local unit = "nameplate" .. i
      local foe = UnitExists(unit) and UnitCanAttack("player", unit)
      -- vänliga spelare och deras pets (inte vanliga NPC:er)
      local friendP = UnitExists(unit) and not foe and (UnitIsPlayer(unit) or UnitPlayerControlled(unit))
      if foe or (friendP and styled) then
        local ok, plate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
        if ok and plate and not (plate.IsForbidden and plate:IsForbidden()) then
          -- med vår stil ritas kombopoängen i stilramen (samma rad som räckvidden)
          if foe and db.plates ~= false then UpdatePlate(unit, plate, not styled and combo or nil) end
          if styled then FL.StylePlate(unit, plate, combo) end
          seen[plate] = true
        end
      end
    end
  end
  for plate, f in pairs(plateFrames) do
    if not seen[plate] or db.plates == false then f:Hide() end
  end
  -- plattor som inte längre är en fiende (eller stilen avslagen): spelets utseende tillbaka
  if FL.UnstylePlates then FL.UnstylePlates(seen, styled) end
end
end

------------------------------------------------------------------------
-- Namnplattor i samma stil som target-ramen: runt porträtt med ring
-- (röd = fiende, gul = neutral), namn, nivå och en tunn hälsobar.
-- Spelets egen platta tonas bort (alfa 0) så länge vår syns.
------------------------------------------------------------------------
;(function() -- egen funktion (Lua tillåter max 200 variabler per funktion)
local styles = {}   -- [plate] = vår ram
local PMASK = "Interface\\CharacterFrame\\TempPortraitAlphaMask"

local function Round(f, tex, size)
  tex:SetSize(size, size)
  if f.CreateMaskTexture then
    local m = f:CreateMaskTexture()
    m:SetTexture(PMASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    m:SetAllPoints(tex)
    tex:AddMaskTexture(m)
  end
end

local function StyleFrame(plate)
  local f = styles[plate]
  if f then return f end
  f = CreateFrame("Frame", nil, plate)
  f:SetSize(170, 34)
  f:SetPoint("CENTER", plate, "CENTER", 0, 0)
  f:SetFrameStrata("MEDIUM")
  f.bg = f:CreateTexture(nil, "BACKGROUND")
  f.bg:SetColorTexture(1, 1, 1, 1)
  f.ring = f:CreateTexture(nil, "ARTWORK", nil, 1)
  Round(f, f.ring, 30)
  f.ring:SetColorTexture(1, 1, 1, 1)
  f.portrait = f:CreateTexture(nil, "ARTWORK", nil, 2)
  Round(f, f.portrait, 26)
  f.portrait:SetPoint("CENTER", f.ring, "CENTER")
  f.name = f:CreateFontString(nil, "OVERLAY")
  FK_SetFont(f.name, 11, "OUTLINE")
  f.level = f:CreateFontString(nil, "OVERLAY")
  FK_SetFont(f.level, 9, "OUTLINE")
  f.hp = CreateFrame("StatusBar", nil, f)
  f.hp:SetSize(128, 6)
  f.hp:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
  local hbg = f.hp:CreateTexture(nil, "BACKGROUND")
  hbg:SetAllPoints()
  hbg:SetColorTexture(0, 0, 0, 0.6)
  -- mana/energi/rage ovanför hälsan, som i target-ramen
  f.pw = CreateFrame("StatusBar", nil, f)
  f.pw:SetSize(128, 3)
  f.pw:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
  local pbg = f.pw:CreateTexture(nil, "BACKGROUND")
  pbg:SetAllPoints()
  pbg:SetColorTexture(0, 0, 0, 0.6)
  styles[plate] = f
  return f
end

-- Fiender: porträtt till höger och rött underlägg (gult för neutrala).
-- Vänliga spelare: porträtt till vänster och mörkt underlägg, som din egen ram.
local PTINT = { red = { 0.55, 0.06, 0.05, 0.6 }, dark = { 0.05, 0.06, 0.1, 0.7 }, amber = { 0.5, 0.38, 0.05, 0.55 } }
local function PlateLayout(f, mirror, tint)
  if f.mirror == mirror and f.tint == tint then return end
  f.mirror, f.tint = mirror, tint
  local side, opp = mirror and "RIGHT" or "LEFT", mirror and "LEFT" or "RIGHT"
  local sx = mirror and -1 or 1
  local c = PTINT[tint] or PTINT.red
  f.bg:ClearAllPoints()
  f.bg:SetPoint("TOP" .. side, 14 * sx, -4)
  f.bg:SetPoint("BOTTOM" .. opp, 0, 4)
  if f.bg.SetGradient and CreateColor then
    local a, b = CreateColor(c[1], c[2], c[3], c[4]), CreateColor(c[1], c[2], c[3], 0)
    if mirror then f.bg:SetGradient("HORIZONTAL", b, a) else f.bg:SetGradient("HORIZONTAL", a, b) end
  else
    f.bg:SetVertexColor(c[1], c[2], c[3], c[4] * 0.6)
  end
  f.ring:ClearAllPoints()
  f.ring:SetPoint(side, 0, 0)
  f.name:ClearAllPoints()
  f.name:SetPoint("BOTTOM" .. side, f.ring, opp, 6 * sx, 1)
  f.level:ClearAllPoints()
  f.level:SetPoint(side == "LEFT" and "LEFT" or "RIGHT", f.name, opp, 5 * sx, 0)
  f.pw:ClearAllPoints()
  f.pw:SetPoint("TOP" .. side, f.ring, opp, 6 * sx, -1)
  f.hp:ClearAllPoints()
  f.hp:SetPoint("TOP" .. side, f.pw, "BOTTOM" .. side, 0, -1)
  if f.hp.SetReverseFill then f.hp:SetReverseFill(mirror) f.pw:SetReverseFill(mirror) end
end

function FL.StylePlate(unit, plate, combo)
  local f = StyleFrame(plate)
  if plate.UnitFrame and plate.UnitFrame.SetAlpha then plate.UnitFrame:SetAlpha(0) end
  plate.flStyled = true
  local re = Safe(UnitReaction(unit, "player")) or 2
  local opp = FL.IsOpponentPlayer and FL.IsOpponentPlayer(unit)
  local foe = UnitCanAttack("player", unit) or opp
  local r, g, b = 1, 0.25, 0.2
  if not foe then r, g, b = 1, 1, 1
  elseif re == 4 and not opp then r, g, b = 1, 0.85, 0.2 end
  PlateLayout(f, foe and true or false, not foe and "dark" or ((re == 4 and not opp) and "amber" or "red"))
  -- spelare: ringen i klassfärg
  local ringR, ringG, ringB = r, g, b
  if UnitIsPlayer(unit) then
    local _, class = UnitClass(unit)
    local cc = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if cc then ringR, ringG, ringB = cc.r, cc.g, cc.b end
  end
  f.ring:SetVertexColor(ringR, ringG, ringB)
  -- hela namnet (Forever har namn med mellanslag, t.ex. "Sir Rathma")
  local nm = Safe(UnitPVPName and UnitPVPName(unit))
  if not nm or nm == "" then nm = Safe(GetUnitName and GetUnitName(unit, true)) end
  if not nm or nm == "" then nm = Safe(UnitName(unit)) or "" end
  f.name:SetText(nm)
  f.name:SetTextColor(r, g, b)
  local lvl = Safe(UnitLevel(unit))
  local cl = Safe(UnitClassification and UnitClassification(unit))
  local tag = (cl == "elite" or cl == "worldboss" or cl == "rareelite") and " |cffffd100+|r" or ""
  f.level:SetText(lvl and lvl > 0 and ("|cffaaaaaa" .. lvl .. "|r" .. tag) or "|cffff4444??|r")
  if foe then f.hp:SetStatusBarColor(1, (re == 4 and not opp) and 0.75 or 0.38, (re == 4 and not opp) and 0.2 or 0.15)
  else f.hp:SetStatusBarColor(1, 0.38, 0.15) end
  f.hp:SetMinMaxValues(0, UnitHealthMax(unit))
  f.hp:SetValue(UnitHealth(unit))
  local pType = Safe(UnitPowerType(unit)) or 0
  local pc = (pType == 1 and { 0.9, 0.2, 0.2 }) or (pType == 3 and { 1, 0.85, 0.2 }) or { 0.25, 0.5, 1 }
  f.pw:SetStatusBarColor(pc[1], pc[2], pc[3])
  f.pw:SetMinMaxValues(0, UnitPowerMax(unit, pType))
  f.pw:SetValue(UnitPower(unit, pType))
  local guid = Safe(UnitGUID(unit))
  if f.guid ~= guid then
    f.guid = guid
    SetPortraitTexture(f.portrait, unit)
  end
  -- din target: fullt synlig och lite större, övriga lite svagare
  local isT = UnitIsUnit(unit, "target")
  if not f.range then
    f.range = f:CreateFontString(nil, "OVERLAY")
    FK_SetFont(f.range, 10, "OUTLINE")
  end
  -- samma rad som i target-ramen: kombopoäng längst ut, sedan räckvidden
  local opp = f.mirror and "LEFT" or "RIGHT"
  local sx = f.mirror and -1 or 1
  local cp = isT and db.plates ~= false and UnitCanAttack("player", unit) and combo or nil
  if not f.combo then
    f.combo = {}
    for i = 1, 5 do
      local t = f:CreateTexture(nil, "OVERLAY")
      t:SetSize(11, 11)
      f.combo[i] = t
    end
  end
  for i, t in ipairs(f.combo) do
    if cp then
      t:ClearAllPoints()
      -- alltid ifyllt från vänster, som man läser (1 poäng = prick längst till vänster)
      t:SetPoint("TOP" .. opp, f.hp, "BOTTOM" .. opp, f.mirror and (i - 1) * 13 or -(5 - i) * 13, -2)
      t:SetTexture(i <= cp and "Interface\\COMMON\\Indicator-Red" or "Interface\\COMMON\\Indicator-Gray")
      t:SetAlpha(i <= cp and 1 or 0.4)
      t:Show()
    else
      t:Hide()
    end
  end
  local rt = isT and FL.RangeOnTarget and FL.RangeOnTarget()
  if rt then
    f.range:ClearAllPoints()
    f.range:SetPoint("TOP" .. opp, f.hp, "BOTTOM" .. opp, -sx * (cp and 74 or 0), -2)
    f.range:SetText(rt)
    f.range:Show()
  else
    f.range:Hide()
  end
  f:SetScale(isT and 1.1 or 0.9)
  f:SetAlpha(isT and 1 or (UnitExists("target") and 0.7 or 0.95))
  f:Show()
end

function FL.UnstylePlates(seen, styled)
  for plate, f in pairs(styles) do
    if not styled or not seen[plate] then
      f:Hide()
      if plate.flStyled then
        plate.flStyled = nil
        if plate.UnitFrame and plate.UnitFrame.SetAlpha then plate.UnitFrame:SetAlpha(1) end
      end
    end
  end
end
end)()

------------------------------------------------------------------------
-- Kompassbar uppe i mitten (som i Assassin's Creed): var din target är i
-- förhållande till dit du tittar. Mitten = rakt fram, ut mot kanterna =
-- åt sidan, längst ut = bakom dig.
-- Forever ger inte addons fiendernas position, så riktningen läses från var
-- targetens namnplatta syns på skärmen. När den är utanför bild (bakom dig)
-- räknas den fram från hur mycket du har vridit dig sedan den syntes.
------------------------------------------------------------------------
;(function() -- egen funktion (Lua tillåter max 200 variabler per funktion) (håller nere antalet variabler på toppnivå, Lua tillåter max 200)
local COMPASS_W = 520
local compass
local memory = {}          -- [guid] = { rel, facing, t } senast sedd riktning

local function NormAngle(a)
  a = a % (2 * math.pi)
  if a > math.pi then a = a - 2 * math.pi end
  return a
end

local function HalfFov()
  -- spelets horisontella synfält (ungefär)
  return math.rad((db and db.compassFov) or 90) / 2
end

local function Facing()
  return GetPlayerFacing and Safe(GetPlayerFacing())
end

-- Vinkel till en enhet från var dess namnplatta syns (0 = mitt i bild, + = åt vänster), eller nil
local function PlateAngle(unit)
  if not C_NamePlate or not C_NamePlate.GetNamePlateForUnit then return end
  local ok, plate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
  if not ok or not plate or not plate:IsVisible() then return end
  if plate.IsForbidden and plate:IsForbidden() then return end
  -- vissa namnplattor (t.ex. vänliga i instanser) får inte mätas: hoppa över dem
  if plate.IsAnchoringRestricted and plate:IsAnchoringRestricted() then return end
  local okC, x = pcall(plate.GetCenter, plate)
  if not okC or not x or (issecretvalue and issecretvalue(x)) then return end
  local sx = x * plate:GetEffectiveScale()
  local half = WorldFrame:GetWidth() * WorldFrame:GetEffectiveScale() / 2
  local nx = (sx - half) / half                 -- -1 vänster kant … +1 höger kant
  if nx < -1.2 or nx > 1.2 then return end
  return -math.atan(nx * math.tan(HalfFov()))
end

-- Riktning till en enhet: syns den – läs av; annars räkna från senast sedd + hur du vridit dig
local function UnitAngle(unit)
  local guid = Safe(UnitGUID(unit))
  local facing = Facing()
  local rel = PlateAngle(unit)
  if rel then
    if guid then memory[guid] = { rel = rel, facing = facing, t = GetTime() } end
    return rel, false
  end
  local m = guid and memory[guid]
  if m and facing and m.facing and GetTime() - m.t < 120 then
    return NormAngle(m.rel + (m.facing - facing)), true
  end
end

-- Riktning till en punkt på kartan (kartnål)
local function MapPointAngle(mapID, x, y)
  if not (C_Map and C_Map.GetPlayerMapPosition and C_Map.GetWorldPosFromMapPos and CreateVector2D) then return end
  local me = C_Map.GetPlayerMapPosition(mapID, "player")
  if not me then return end
  local _, a = C_Map.GetWorldPosFromMapPos(mapID, me)
  local _, b = C_Map.GetWorldPosFromMapPos(mapID, CreateVector2D(x, y))
  local facing = Facing()
  if not a or not b or not facing then return end
  -- världskoordinater: x = norr, y = väster; GetPlayerFacing: 0 = norr, moturs
  local bearing = math.atan2(b.y - a.y, b.x - a.x)
  local dist = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
  return NormAngle(bearing - facing), dist
end

function FL.TargetAngle()
  if not UnitExists("target") or UnitIsUnit("target", "player") then return end
  return UnitAngle("target")
end

local function XFor(rel) return COMPASS_W / 2 - (rel / math.pi) * (COMPASS_W / 2) end
-- Böjd stil: kanterna (= bakom dig) ligger lägre än mitten, som en båge
local function Curved() return db.compassStyle == "bojd" or db.compassStyle == "bojdvit" end
local function YAt(x)
  if not Curved() then return 0 end
  local n = (x - COMPASS_W / 2) / (COMPASS_W / 2)
  return -26 * n * n
end
local function YFor(rel) return YAt(XFor(rel)) end
local function LineColor()
  if db.compassStyle == "vit" or db.compassStyle == "bojdvit" then return 0.92, 0.94, 0.97 end
  return 1, 0.45, 0.15
end

-- Quests på kartan du står på: dina (pågående / klara att lämna in) och nya att ta.
-- Läses om varje sekund. kind: "turnin" (?), "active" (prick), "new" (!)
local questCache, questT = {}, 0
local QUEST_MAX_YD = 600
local function QuestPoints()
  if GetTime() - questT < 1 then return questCache end
  questT = GetTime()
  local out = {}
  local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
  if not map then questCache = out return out end
  local seen = {}
  if C_QuestLog and C_QuestLog.GetQuestsOnMap then
    local ok, list = pcall(C_QuestLog.GetQuestsOnMap, map)
    if ok and list then
      for _, q in ipairs(list) do
        if q.questID and q.x and q.y and not seen[q.questID] then
          seen[q.questID] = true
          local done = C_QuestLog.IsComplete and C_QuestLog.IsComplete(q.questID)
          local title = C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(q.questID)
          out[#out + 1] = { map = map, x = q.x, y = q.y, kind = done and "turnin" or "active", title = title }
        end
      end
    end
  end
  if C_QuestLine and C_QuestLine.GetAvailableQuestLines then
    if C_QuestLine.RequestQuestLinesForMap then pcall(C_QuestLine.RequestQuestLinesForMap, map) end
    local ok, lines = pcall(C_QuestLine.GetAvailableQuestLines, map)
    if ok and lines then
      for _, l in ipairs(lines) do
        if l.questID and l.x and l.y and not seen[l.questID] then
          seen[l.questID] = true
          out[#out + 1] = { map = map, x = l.x, y = l.y, kind = "new", title = l.questName }
        end
      end
    end
  end
  questCache = out
  return out
end

local QUEST_TEX = {
  turnin = "Interface\\GossipFrame\\ActiveQuestIcon",
  new    = "Interface\\GossipFrame\\AvailableQuestIcon",
  active = "Interface\\COMMON\\Indicator-Yellow",
}

-- Plats sparas i skärmens mått (oberoende av storleken), så baren står
-- kvar på samma ställe när du gör den större eller mindre.
local function PlaceCompass(f)
  local sc = db.compassScale or 1
  f:SetScale(sc)
  f:ClearAllPoints()
  f:SetPoint("TOP", UIParent, "TOP", (db.compassX or 0) / sc, -(db.compassY or 70) / sc)
end

local function CreateCompass()
  local f = CreateFrame("Frame", "FightLogCompass", UIParent)
  f:SetSize(COMPASS_W, 30)
  PlaceCompass(f)
  f:SetFrameStrata("MEDIUM")
  f:EnableMouse(false)
  -- Shift+dra för att flytta (musen fångas bara medan Shift hålls, annars går klick igenom)
  f:SetMovable(true)
  f:SetClampedToScreen(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", function(self) self.dragging = true FL.ShowGrid(true) self:StartMoving() end)
  f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    self.dragging = false
    FL.ShowGrid(false)
    FL.SnapToCenter(self)
    local sc = self:GetScale()
    local top = (self:GetTop() or 0) * sc
    local x = ((self:GetLeft() or 0) + COMPASS_W / 2) * sc - UIParent:GetWidth() / 2
    db.compassY = math.floor(UIParent:GetTop() - top + 0.5)
    db.compassX = math.floor(x + 0.5)
    PlaceCompass(self)
  end)
  f:HookScript("OnUpdate", function(self)
    local want = IsShiftKeyDown() or self.dragging
    if want ~= self.mouseOn and not InCombatLockdown() then
      self:EnableMouse(want and true or false)
      self.mouseOn = want
    end
  end)
  FL.HookSettingsClick(f, FKL"Kompassbar")
  -- linjen: många korta bitar, så den kan vara rak eller böjd. Starkast i
  -- mitten, tonar ut mot kanterna (= bakom dig). Utseendet sätts i ApplyLook.
  f.line = {}
  for i = 1, 64 do
    local t = f:CreateTexture(nil, "ARTWORK")
    t:SetColorTexture(1, 1, 1, 1)
    f.line[i] = t
  end
  -- streck: rakt fram (stort), 90° åt sidorna (små)
  f.ticks = {}
  for _, p in ipairs({ { 0.5, 12 }, { 0.25, 7 }, { 0.75, 7 } }) do
    local t = f:CreateTexture(nil, "OVERLAY")
    t:SetColorTexture(1, 1, 1, 1)
    t:SetSize(2, p[2])
    f.ticks[#f.ticks + 1] = { t = t, x = COMPASS_W * p[1], a = p[2] > 10 and 0.9 or 0.5 }
  end
  -- liten pil överst i mitten (böjd stil): "här tittar du"
  f.top = f:CreateTexture(nil, "OVERLAY")
  f.top:SetTexture("Interface\\Minimap\\MinimapArrow")
  f.top:SetDesaturated(true)
  f.top:SetSize(16, 16)
  f.top:SetRotation(math.pi)
  f.top:SetPoint("BOTTOM", f, "LEFT", COMPASS_W / 2, 6)
  -- väderstreck
  f.dirs = {}
  for i, d in ipairs({ "N", FKL"V", "S", FKL"Ö" }) do
    local fs = f:CreateFontString(nil, "OVERLAY")
    FK_SetFont(fs, 11, "OUTLINE")
    fs:SetText(d)
    fs:SetTextColor(d == "N" and 1 or 0.85, d == "N" and 0.3 or 0.85, d == "N" and 0.3 or 0.85)
    f.dirs[i] = { fs = fs, angle = (i - 1) * math.pi / 2 }   -- N = 0, V = 90°, S = 180°, Ö = 270° (moturs)
  end
  -- grader var 15:e (medurs från norr, som en riktig kompass) + NO/SO/SV/NV
  f.degs = {}
  for deg = 15, 345, 15 do
    if deg % 90 ~= 0 then
      local fs = f:CreateFontString(nil, "OVERLAY")
      local inter = ({ [45] = FKL"NO", [135] = FKL"SO", [225] = FKL"SV", [315] = FKL"NV" })[deg]
      FK_SetFont(fs, inter and 10 or 8, "OUTLINE")
      fs:SetText(inter or tostring(deg))
      f.degs[#f.degs + 1] = { fs = fs, angle = math.rad(360 - deg), inter = inter }
    end
  end
  -- fiender som slåss mot dig: små röda prickar
  f.enemies = {}
  -- quests
  f.quests = {}
  f.questText = f:CreateFontString(nil, "OVERLAY")
  FK_SetFont(f.questText, 10, "OUTLINE")
  f.questText:SetTextColor(1, 0.82, 0.2)
  -- kartnål
  f.pin = f:CreateTexture(nil, "OVERLAY", nil, 5)
  f.pin:SetTexture("Interface\\Minimap\\Tracking\\None")
  f.pin:SetSize(16, 16)
  f.pinText = f:CreateFontString(nil, "OVERLAY")
  FK_SetFont(f.pinText, 9, "OUTLINE")
  f.pinText:SetPoint("TOP", f.pin, "BOTTOM", 0, 0)
  f.pinText:SetTextColor(1, 0.85, 0.3)
  -- target
  f.marker = f:CreateTexture(nil, "OVERLAY", nil, 7)
  f.marker:SetSize(16, 16)
  f.glow = f:CreateTexture(nil, "OVERLAY", nil, 6)
  f.glow:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
  f.glow:SetBlendMode("ADD")
  f.glow:SetSize(40, 40)
  f.name = f:CreateFontString(nil, "OVERLAY")
  FK_SetFont(f.name, 10, "OUTLINE")
  f.hint = f:CreateFontString(nil, "OVERLAY")
  FK_SetFont(f.hint, 10, "OUTLINE")
  f.hint:SetPoint("TOP", f, "BOTTOM", 0, -8)
  -- pil till targeten (upp = rakt fram) med avstånd under
  f.arrow = f:CreateTexture(nil, "OVERLAY")
  f.arrow:SetTexture("Interface\\Minimap\\MinimapArrow")
  f.arrow:SetDesaturated(true)
  f.arrow:SetSize(34, 34)
  f.arrow:SetPoint("TOP", f, "BOTTOM", 0, -22)
  f.dist = f:CreateFontString(nil, "OVERLAY")
  FK_SetFont(f.dist, 12, "OUTLINE")
  f.dist:SetPoint("TOP", f, "BOTTOM", 0, -58)
  f:Hide()
  return f
end

local function EnemyDot(i)
  local t = compass.enemies[i]
  if not t then
    t = compass:CreateTexture(nil, "OVERLAY", nil, 4)
    t:SetTexture("Interface\\COMMON\\Indicator-Red")
    t:SetSize(10, 10)
    compass.enemies[i] = t
  end
  return t
end

-- Vad baren visar (Inställningar i /fl): db.compassShow[...] ~= false
local function Want(key) return not (db.compassShow and db.compassShow[key] == false) end
FL.CompassWant = Want

function FL.UpdateCompass()
  if not db then return end
  if db.compass == false then
    if compass then compass:Hide() end
    return
  end
  local hasTarget = UnitExists("target") and not UnitIsUnit("target", "player")
  -- Kart-HUD:en (Shift+N i DropLog) på = kompassbaren kommer upp med den
  local hudOn = db.compassWithHud ~= false and KartHUD and KartHUD.IsActive and KartHUD.IsActive()
  local alwaysShow = db.compassAlways or hudOn
  local showAny = (hasTarget and Want("target")) or UnitAffectingCombat("player") or alwaysShow
    or (Want("pin") and C_Map and C_Map.HasUserWaypoint and C_Map.HasUserWaypoint())
  if not showAny then
    if compass then compass:Hide() end
    return
  end
  compass = compass or CreateCompass()
  local facing = Facing()
  -- utseende (rak/böjd, orange/vit, genomskinlighet) – byggs om när något ändras
  local look = (db.compassStyle or "rak") .. (db.compassAlpha or 1)
  if compass.look ~= look then
    compass.look = look
    local cr, cg, cb = LineColor()
    local A = db.compassAlpha or 1
    local N = #compass.line
    for i, t in ipairs(compass.line) do
      local x1, x2 = (i - 1) * COMPASS_W / N, i * COMPASS_W / N
      local y1, y2 = YAt(x1), YAt(x2)
      local len = math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)
      t:ClearAllPoints()
      t:SetSize(len + 0.6, 3)
      t:SetPoint("CENTER", compass, "LEFT", (x1 + x2) / 2, (y1 + y2) / 2)
      t:SetRotation(math.atan2(y2 - y1, x2 - x1))
      local mid = 1 - math.abs(((x1 + x2) / 2 - COMPASS_W / 2) / (COMPASS_W / 2))
      t:SetVertexColor(cr, cg, cb, (0.15 + 0.75 * mid) * A)
    end
    for _, k in ipairs(compass.ticks) do
      k.t:ClearAllPoints()
      k.t:SetPoint("CENTER", compass, "LEFT", k.x, YAt(k.x))
      k.t:SetVertexColor(1, 1, 1, k.a * A)
    end
    compass.top:SetShown(Curved())
    compass.top:SetVertexColor(cr, cg, cb, 0.95)
  end
  -- grader och mellanväderstreck
  for _, d in ipairs(compass.degs) do
    if Want("degrees") and facing then
      local rel = NormAngle(d.angle - facing)
      d.fs:ClearAllPoints()
      d.fs:SetPoint("BOTTOM", compass, "LEFT", XFor(rel), YFor(rel) + 4)
      d.fs:SetTextColor(0.85, 0.87, 0.9, (1 - math.abs(rel) / math.pi * 0.8) * (d.inter and 1 or 0.75) * (db.compassAlpha or 1))
      d.fs:Show()
    else
      d.fs:Hide()
    end
  end

  -- väderstreck
  for _, d in ipairs(compass.dirs) do
    if Want("dirs") and facing then
      local rel = NormAngle(d.angle - facing)
      d.fs:ClearAllPoints()
      d.fs:SetPoint("BOTTOM", compass, "LEFT", XFor(rel), YFor(rel) + 4)
      d.fs:SetAlpha(1 - math.abs(rel) / math.pi * 0.7)
      d.fs:Show()
    else
      d.fs:Hide()
    end
  end

  -- fiender som slåss mot dig (inte targeten – den har egen markör)
  local n = 0
  if Want("enemies") then
    for i = 1, 40 do
      local unit = "nameplate" .. i
      if UnitExists(unit) and not UnitIsUnit(unit, "target") and UnitCanAttack("player", unit)
          and not UnitIsDead(unit) and UnitThreatSituation and UnitThreatSituation("player", unit) ~= nil then
        local rel, est = UnitAngle(unit)
        if rel then
          n = n + 1
          local t = EnemyDot(n)
          t:ClearAllPoints()
          t:SetPoint("CENTER", compass, "LEFT", XFor(rel), YFor(rel))
          t:SetAlpha(est and 0.45 or 0.9)
          t:Show()
        end
      end
    end
  end
  for i = n + 1, #compass.enemies do compass.enemies[i]:Hide() end

  -- kartnål (din egen nål på kartan, t.ex. från /dl vag)
  local pinShown = false
  if Want("pin") and C_Map and C_Map.HasUserWaypoint and C_Map.HasUserWaypoint() then
    local wp = C_Map.GetUserWaypoint()
    if wp and wp.position then
      local rel, dist = MapPointAngle(wp.uiMapID, wp.position.x, wp.position.y)
      if rel then
        compass.pin:ClearAllPoints()
        compass.pin:SetPoint("CENTER", compass, "LEFT", XFor(rel), YFor(rel))
        compass.pinText:SetText(dist and FL.FormatDist(dist) or "")
        compass.pin:Show()
        compass.pinText:Show()
        pinShown = true
      end
    end
  end
  if not pinShown then
    compass.pin:Hide()
    compass.pinText:Hide()
  end

  -- quests: ? = lämna in, ! = ny quest, gul prick = pågående mål.
  -- Den som ligger närmast rakt fram får namn och avstånd.
  local nq, best, bestRel = 0, nil, 0.2
  if Want("quests") then
    for _, q in ipairs(QuestPoints()) do
      local rel, dist = MapPointAngle(q.map, q.x, q.y)
      if rel and dist and dist <= QUEST_MAX_YD then
        nq = nq + 1
        local t = compass.quests[nq]
        if not t then
          t = compass:CreateTexture(nil, "OVERLAY", nil, 5)
          compass.quests[nq] = t
        end
        t:SetTexture(QUEST_TEX[q.kind])
        local size = q.kind == "active" and 10 or 16
        t:SetSize(size, size)
        t:ClearAllPoints()
        t:SetPoint("CENTER", compass, "LEFT", XFor(rel), YFor(rel))
        -- närmare = tydligare
        t:SetAlpha(1 - math.min(dist / QUEST_MAX_YD, 1) * 0.6)
        t:Show()
        if math.abs(rel) < bestRel then best, bestRel = { q = q, t = t, dist = dist }, math.abs(rel) end
      end
    end
  end
  for i = nq + 1, #compass.quests do compass.quests[i]:Hide() end
  if best then
    compass.questText:ClearAllPoints()
    compass.questText:SetPoint("BOTTOM", best.t, "TOP", 0, 18)   -- ovanför grader och väderstreck
    compass.questText:SetText((best.q.title or FKL"Quest") .. "  |cffaaaaaa" .. FL.FormatDist(best.dist) .. "|r")
    compass.questText:Show()
  else
    compass.questText:Hide()
  end

  -- target
  compass.hint:SetText("")
  if hasTarget and Want("target") then
    local rel, estimated = UnitAngle("target")
    -- färg: röd = fiende, gul = neutral, grön = vän
    local r, g, b = 0.3, 1, 0.4
    if UnitCanAttack("player", "target") then
      local reaction = Safe(UnitReaction("target", "player")) or 2
      if reaction >= 4 then r, g, b = 1, 0.85, 0.2 else r, g, b = 1, 0.25, 0.2 end
    end
    local icon = GetRaidTargetIndex and GetRaidTargetIndex("target")
    if icon then
      compass.marker:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_" .. icon)
      compass.marker:SetVertexColor(1, 1, 1)
    else
      compass.marker:SetTexture("Interface\\COMMON\\Indicator-Gray")
      compass.marker:SetVertexColor(r, g, b)
    end
    compass.glow:SetVertexColor(r, g, b)
    if rel then
      compass.marker:ClearAllPoints()
      compass.marker:SetPoint("CENTER", compass, "LEFT", XFor(rel), YFor(rel))
      compass.glow:ClearAllPoints()
      compass.glow:SetPoint("CENTER", compass.marker, "CENTER")
      compass.marker:SetAlpha(estimated and 0.6 or 1)
      compass.glow:SetAlpha(estimated and 0 or 0.6)
      compass.name:ClearAllPoints()
      compass.name:SetPoint("TOP", compass.marker, "BOTTOM", 0, -1)
      compass.name:SetText(Want("names") and (Safe(UnitName("target")) or "") or "")
      compass.name:SetTextColor(r, g, b)
      compass.marker:Show()
      compass.name:Show()
      if math.abs(math.deg(rel)) > 135 then compass.hint:SetText(FKL"|cffff6666bakom dig|r") end
    else
      compass.marker:Hide()
      compass.glow:SetAlpha(0)
      compass.name:Hide()
      compass.hint:SetText("|cffaaaaaa" .. (Safe(UnitName("target")) or "") .. FKL" – riktning okänd (ingen namnplatta syns)|r")
    end
    -- pilen + avståndet
    if Want("arrow") then
      if rel then
        compass.arrow:SetRotation(rel)
        compass.arrow:SetVertexColor(r, g, b)
        compass.arrow:SetAlpha(estimated and 0.5 or 1)
        compass.arrow:Show()
      else
        compass.arrow:Hide()
      end
      local lo, hi = FL.TargetDistance()
      compass.dist:SetText(lo and FL.FormatBand(lo, hi) or "")
      compass.dist:SetTextColor(r, g, b)
      compass.dist:ClearAllPoints()
      compass.dist:SetPoint("TOP", compass, "BOTTOM", 0, rel and -58 or -24)
      compass.dist:Show()
    else
      compass.arrow:Hide()
      compass.dist:Hide()
    end
  else
    compass.marker:Hide()
    compass.glow:SetAlpha(0)
    compass.name:Hide()
    compass.arrow:Hide()
    compass.dist:Hide()
  end
  compass:Show()
end

function FL.ResetCompass()
  db.compassX, db.compassY = nil, nil
  if compass then PlaceCompass(compass) end
end

function FL.SetCompassScale(sc)
  db.compassScale = math.max(0.6, math.min(1.8, sc))
  if compass then PlaceCompass(compass) end
  if FL.Refresh then FL.Refresh() end
end
end)()

------------------------------------------------------------------------
-- Hälsa & party: bågar runt karaktären (hälsa vänster, mana/rage/energy
-- höger) och en spelarram nere till vänster med partyt staplat ovanför,
-- lite mindre. Shift+dra flyttar, Shift+högerklick öppnar inställningarna.
------------------------------------------------------------------------
;(function() -- egen funktion (Lua tillåter max 200 variabler per funktion)
local HALF = math.rad(35)   -- bågen går ±35° från vågrätt
local ARC_W = { 6, 9, 12, 16, 20 }   -- tjocklekar som finns som texturer (media\\arcL12.tga …)
local function Radius() return db.arcR or 150 end
local function Thick()
  local want, best = db.arcW or 12, 12
  for _, w in ipairs(ARC_W) do
    if math.abs(w - want) < math.abs(best - want) then best = w end
  end
  return best
end
local arcs, panel
local POWER_COLOR = {
  [0] = { 0.25, 0.5, 1 },     -- mana
  [1] = { 1, 0.25, 0.2 },     -- rage
  [2] = { 1, 0.6, 0.25 },     -- focus
  [3] = { 1, 0.9, 0.3 },      -- energy
}
local HP_COLOR = { 1, 0.38, 0.15 }

local function Frac(cur, max)
  cur, max = Safe(cur), Safe(max)
  if not cur or not max or max <= 0 then return end
  return math.max(0, math.min(1, cur / max))
end

-- En båge = en lodrät StatusBar med en bågformad textur. Den fylls nerifrån
-- och upp och tar emot hälsan direkt från spelet (fungerar även när Forever
-- döljer siffrorna i strid). side = -1 vänster, 1 höger.
local function MakeArc(parent, side, noBg)
  local W, k = Thick(), Radius() / 150
  local path = "Interface\\AddOns\\ForeverKit\\media\\arc" .. (side < 0 and "L" or "R") .. W
  local xmin = -(150 + W / 2)
  local xmax = -(150 * math.cos(HALF) - W / 2)
  local ymax = (150 + W / 2) * math.sin(HALF)
  local bar = CreateFrame("StatusBar", nil, parent)
  bar:SetOrientation("VERTICAL")
  bar:SetStatusBarTexture(path)
  bar:SetSize((xmax - xmin) * k, 2 * ymax * k)
  if side < 0 then
    bar:SetPoint("BOTTOMLEFT", parent, "CENTER", xmin * k, -ymax * k)
  else
    bar:SetPoint("BOTTOMRIGHT", parent, "CENTER", -xmin * k, -ymax * k)
  end
  bar:SetMinMaxValues(0, 1)
  bar:SetValue(0)
  if not noBg then
    local bg = bar:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture(path)
    bg:SetAllPoints()
    bg:SetVertexColor(0.08, 0.08, 0.1, 0.6)
  end
  return bar
end

-- Punkt på bågen vid andel t (0 = nedersta änden, 1 = översta), i förhållande
-- till bågarnas mitt. Används för + och − tecknen.
local function ArcPoint(side, t)
  local W, k = Thick(), Radius() / 150
  local ymax = (150 + W / 2) * math.sin(HALF)
  local y = (-ymax + t * 2 * ymax)
  local x = math.sqrt(math.max(0, 150 * 150 - y * y))
  return side * x * k, y * k
end

-- Väntande skada från dina debuffs (gift, DoTs): läses ur tooltipens text,
-- t.ex. "7 Nature damage every 3 sec" → skada × tick som återstår.
-- Spelet ger inget färdigt värde, så det här är en uppskattning.
local dotCache, dotT = 0, 0
local function PendingDotDamage()
  if GetTime() - dotT < 0.3 then return dotCache end
  dotT = GetTime()
  local total, now = 0, GetTime()
  if not (C_TooltipInfo and C_TooltipInfo.GetUnitDebuff and C_UnitAuras and C_UnitAuras.GetAuraDataByIndex) then
    dotCache = 0 return 0
  end
  for i = 1, 40 do
    local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HARMFUL")
    if not ok or not a then break end
    local exp, dur = Safe(a.expirationTime), Safe(a.duration)
    local okT, tip = pcall(C_TooltipInfo.GetUnitDebuff, "player", i)
    if okT and tip and tip.lines and exp and exp > now then
      local left = exp - now
      for _, line in ipairs(tip.lines) do
        local text = Safe(line.leftText)
        if type(text) == "string" then
          local dmg, per = text:match("(%d+)[^%d]-damage every (%d+%.?%d*)")
          if dmg and tonumber(per) and tonumber(per) > 0 then
            total = total + tonumber(dmg) * math.floor(left / tonumber(per) + 0.0001)
            break
          end
          local sum, over = text:match("(%d+)[^%d]-damage over (%d+%.?%d*)")
          if sum and tonumber(over) and tonumber(over) > 0 then
            total = total + tonumber(sum) * math.min(1, left / tonumber(over))
            break
          end
        end
      end
    end
  end
  dotCache = total
  return total
end

local function Marks(f, key, n)
  f[key] = f[key] or {}
  for i = 1, n do
    if not f[key][i] then
      local fs = f:CreateFontString(nil, "OVERLAY")
      FK_SetFont(fs, 12, "OUTLINE")
      f[key][i] = fs
    end
  end
  return f[key]
end

-- Ritar tecken (+ eller −) jämnt utspridda längs bågen mellan andel a och b
local function PlaceMarks(f, key, a, b, sign, r, g, bl)
  local list = Marks(f, key, 4)
  local span = b - a
  local n = span > 0.01 and math.max(1, math.min(4, math.floor(span * 16 + 0.5))) or 0
  for i, fs in ipairs(list) do
    if i <= n then
      local t = a + span * (i - 0.5) / n
      local x, y = ArcPoint(-1, t)
      fs:ClearAllPoints()
      fs:SetPoint("CENTER", f, "CENTER", x - 14, y)
      fs:SetText(sign)
      fs:SetTextColor(r, g, bl, 0.6 + 0.4 * math.abs(math.sin(GetTime() * 3 + i)))
      fs:Show()
    else
      fs:Hide()
    end
  end
end

function FL.ArcsFrame() return arcs end
local function CreateArcs()
  local f = CreateFrame("Frame", nil, UIParent)
  f:SetSize(Radius() * 2 + 40, Radius() * 2)
  f:SetPoint("CENTER", UIParent, "CENTER", db.arcX or 0, db.arcY or -40)
  f:SetFrameStrata("BACKGROUND")
  f:EnableMouse(false)
  -- lager för hälsan: ljus = inkommande heal (under), mörkröd = skada som
  -- är på väg från debuffs, orange = hälsan efter den skadan (överst)
  f.heal = MakeArc(f, -1)
  f.loss = MakeArc(f, -1, true)
  f.hp = MakeArc(f, -1, true)
  local base = f:GetFrameLevel()
  f.heal:SetFrameLevel(base + 1)
  f.loss:SetFrameLevel(base + 2)
  f.hp:SetFrameLevel(base + 3)
  f.heal:SetStatusBarColor(0.6, 1, 0.65, 0.55)
  f.loss:SetStatusBarColor(0.55, 0.05, 0.08, 0.95)
  f.pw = MakeArc(f, 1)
  -- ryggsäck till höger om resursbågen: lediga platser i alla väskor, klick öppnar väskorna
  local bag = CreateFrame("Button", nil, f)
  bag:SetSize(30, 30)
  local bx = ArcPoint(1, 0.5)
  bag:SetPoint("CENTER", f, "CENTER", bx + Thick() + 26, 0)
  bag.icon = bag:CreateTexture(nil, "ARTWORK")
  bag.icon:SetAllPoints()
  bag.icon:SetTexture("Interface\\Buttons\\Button-Backpack-Up")
  bag.count = bag:CreateFontString(nil, "OVERLAY")
  FK_SetFont(bag.count, 13, "OUTLINE")
  bag.count:SetPoint("TOP", bag, "BOTTOM", 0, -1)
  bag:RegisterForClicks("LeftButtonUp")
  bag:SetScript("OnClick", function() if ToggleAllBags then ToggleAllBags() end end)
  bag:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(FKL"Väskorna", 1, 0.82, 0.5)
    GameTooltip:AddLine(string.format(FKL"%d lediga av %d platser", self.free or 0, self.total or 0), 1, 1, 1)
    GameTooltip:AddLine(FKL"Klicka för att öppna", 0.7, 0.7, 0.7)
    GameTooltip:Show()
  end)
  bag:SetScript("OnLeave", function() GameTooltip:Hide() end)
  f.bag = bag
  f:Hide()
  return f
end

-- Väskfönstret (B) öppnas precis bredvid ryggsäcken vid resursbågen.
-- Alla väskor i ett fönster (spelets "Combined Bags"). Spelet lägger om
-- väskornas plats varje gång de öppnas, så platsen sätts efter det.
function FL.PlaceBags()
  if not db or db.bagsAtArc == false or not arcs or not arcs:IsShown() or not arcs.bag:IsShown() then return end
  local combined = _G.ContainerFrameCombinedBags
  if combined and combined:IsShown() then
    combined:ClearAllPoints()
    combined:SetPoint("LEFT", arcs.bag, "RIGHT", 10, 0)
    return
  end
  -- separata väskor: staplade uppåt bredvid ryggsäcken
  local prev
  for i = 1, 13 do
    local cf = _G["ContainerFrame" .. i]
    if cf and cf:IsShown() then
      cf:ClearAllPoints()
      if prev then cf:SetPoint("BOTTOMLEFT", prev, "TOPLEFT", 0, 4)
      else cf:SetPoint("BOTTOMLEFT", arcs.bag, "RIGHT", 10, -60) end
      prev = cf
    end
  end
end

do
  local hooked
  local hf = CreateFrame("Frame")
  hf:RegisterEvent("PLAYER_LOGIN")
  hf:SetScript("OnEvent", function()
    if hooked then return end
    hooked = true
    if UpdateContainerFrameAnchors then hooksecurefunc("UpdateContainerFrameAnchors", function() FL.PlaceBags() end) end
    if _G.ContainerFrameCombinedBags then
      _G.ContainerFrameCombinedBags:HookScript("OnShow", function() C_Timer.After(0, FL.PlaceBags) end)
    end
    for i = 1, 13 do
      local cf = _G["ContainerFrame" .. i]
      if cf then cf:HookScript("OnShow", function() C_Timer.After(0, FL.PlaceBags) end) end
    end
    -- alla väskor i ett fönster
    if db and db.bagsAtArc ~= false and C_CVar and C_CVar.GetCVar and C_CVar.GetCVar("combinedBags") == "0" then
      pcall(C_CVar.SetCVar, "combinedBags", "1")
    end
  end)
end

local function UpdateArcs()
  if db.arcs == false then
    if arcs then arcs:Hide() end
    return
  end
  arcs = arcs or CreateArcs()
  local hp = Frac(UnitHealth("player"), UnitHealthMax("player"))
  local pType = Safe(UnitPowerType("player")) or 0
  local pw = Frac(UnitPower("player", pType), UnitPowerMax("player", pType))
  -- som i spelet på bilden: syns i strid eller när något inte är fullt
  local fullHp = not hp or hp >= 0.999
  local fullPw = not pw or (pType == 1 and pw <= 0.001) or (pType ~= 1 and pw >= 0.999)
  local show = db.arcsAlways ~= false or UnitAffectingCombat("player") or not fullHp or not fullPw
  if not show or UnitIsDeadOrGhost("player") then arcs:Hide() return end
  -- värdena går rakt in i barerna (även om spelet döljer siffrorna)
  local hMax = UnitHealthMax("player")
  arcs.hp:SetMinMaxValues(0, hMax)
  arcs.loss:SetMinMaxValues(0, hMax)
  arcs.heal:SetMinMaxValues(0, hMax)
  local cur, max = Safe(UnitHealth("player")), Safe(hMax)
  local heal = UnitGetIncomingHeals and Safe(UnitGetIncomingHeals("player")) or 0
  local dot = db.arcPredict ~= false and PendingDotDamage() or 0
  if cur and max and max > 0 and db.arcPredict ~= false then
    heal = math.max(0, math.min(heal or 0, max - cur))
    dot = math.max(0, math.min(dot, cur))
    arcs.heal:SetValue(cur + heal)
    arcs.loss:SetValue(cur)
    arcs.hp:SetValue(cur - dot)
    PlaceMarks(arcs, "plus", cur / max, (cur + heal) / max, "+", 0.7, 1, 0.7)
    PlaceMarks(arcs, "minus", (cur - dot) / max, cur / max, "–", 1, 0.35, 0.35)
  else
    -- siffrorna dolda: bara hälsan, utan förutsägelser
    arcs.heal:SetValue(0)
    arcs.loss:SetValue(0)
    arcs.hp:SetValue(UnitHealth("player"))
    PlaceMarks(arcs, "plus", 0, 0, "+", 1, 1, 1)
    PlaceMarks(arcs, "minus", 0, 0, "-", 1, 1, 1)
  end
  arcs.pw:SetMinMaxValues(0, UnitPowerMax("player", pType))
  arcs.pw:SetValue(UnitPower("player", pType))
  local pulse = 0.95
  if hp and hp < 0.3 then pulse = 0.55 + 0.4 * math.abs(math.sin(GetTime() * 4)) end
  arcs.hp:SetStatusBarColor(HP_COLOR[1], HP_COLOR[2], HP_COLOR[3], pulse)
  local col = POWER_COLOR[pType] or POWER_COLOR[0]
  arcs.pw:SetStatusBarColor(col[1], col[2], col[3], 0.95)
  -- ryggsäcken: lediga platser (grönt, orange under 5, rött när fullt)
  if db.arcBag ~= false then
    local free, total = 0, 0
    local num = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local freeFn = (C_Container and C_Container.GetContainerNumFreeSlots) or GetContainerNumFreeSlots
    for b = 0, (NUM_BAG_SLOTS or 4) do
      local n = num and num(b) or 0
      total = total + (n or 0)
      if n and n > 0 and freeFn then free = free + (freeFn(b) or 0) end
    end
    arcs.bag.free, arcs.bag.total = free, total
    arcs.bag.count:SetText(free)
    if free == 0 then arcs.bag.count:SetTextColor(1, 0.25, 0.2)
    elseif free <= 5 then arcs.bag.count:SetTextColor(1, 0.6, 0.2)
    else arcs.bag.count:SetTextColor(0.6, 1, 0.6) end
    arcs.bag:Show()
  else
    arcs.bag:Hide()
  end
  arcs:Show()
end

------------------------------------------------------------------------
-- Spelarram + party
------------------------------------------------------------------------
local function Bar(parent, w, h, col)
  local b = CreateFrame("StatusBar", nil, parent)
  b:SetSize(w, h)
  b:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
  b:SetStatusBarColor(col[1], col[2], col[3])
  local bg = b:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.55)
  return b
end

-- En rad i stil med bilden: runt porträtt med ring i klassfärg, en liten
-- diamant med klassikonen, namnet, tunn resursbar (blå/gul/röd) ovanpå en
-- tjockare hälsobar (orange) och "90 / 100" under. Mörk ton bakom som
-- bleknar åt höger. small = party (lite mindre).
local MASK = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local function Circle(r, tex, size)
  tex:SetSize(size, size)
  if r.CreateMaskTexture then
    local m = r:CreateMaskTexture()
    m:SetTexture(MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    m:SetAllPoints(tex)
    tex:AddMaskTexture(m)
  end
end

-- Spelare från andra fraktionen (Horde när du är Alliance) = motståndare,
-- även om de inte är PvP-flaggade och inte går att attackera just nu
function FL.IsOpponentPlayer(u)
  if not UnitIsPlayer(u) then return false end
  local mine, theirs = UnitFactionGroup("player"), UnitFactionGroup(u)
  return mine and theirs and mine ~= theirs and true or false
end

-- Underlägg: mörkt (du/party), rött (fiende), blått (vänlig spelare), gult (neutral)
local TINT = {
  dark  = { 0.05, 0.06, 0.1, 0.75 },
  red   = { 0.55, 0.06, 0.05, 0.6 },
  blue  = { 0.08, 0.22, 0.6, 0.6 },
  amber = { 0.5, 0.38, 0.05, 0.55 },
}
-- mirror = porträttet till höger (motståndare), annars till vänster (du, vänner)
local function RowLayout(r, mirror, tint)
  if r.mirror == mirror and r.tint == tint then return end
  r.mirror, r.tint = mirror, tint
  local P, small = r.P, r.small
  local side, opp = mirror and "RIGHT" or "LEFT", mirror and "LEFT" or "RIGHT"
  local sx = mirror and -1 or 1
  local c = TINT[tint] or TINT.dark
  if r.bg.SetGradient and CreateColor then
    local a, b = CreateColor(c[1], c[2], c[3], c[4]), CreateColor(c[1], c[2], c[3], 0)
    if mirror then r.bg:SetGradient("HORIZONTAL", b, a) else r.bg:SetGradient("HORIZONTAL", a, b) end
  else
    r.bg:SetVertexColor(c[1], c[2], c[3], c[4] * 0.6)
  end
  r.ring:ClearAllPoints()
  r.ring:SetPoint(side, 6 * sx, 0)
  r.gem:ClearAllPoints()
  r.gem:SetPoint("CENTER", r.ring, "BOTTOM" .. side, 4 * sx, 6)
  local x = 6 + P + 10
  r.name:ClearAllPoints()
  r.name:SetPoint("TOP" .. side, x * sx, -3)
  r.level:ClearAllPoints()
  r.level:SetPoint(opp == "RIGHT" and "LEFT" or "RIGHT", r.name, opp, 6 * sx, 0)
  r.pw:ClearAllPoints()
  r.pw:SetPoint("TOP" .. side, x * sx, -(small and 16 or 21))
  r.hp:ClearAllPoints()
  r.hp:SetPoint("TOP" .. side, r.pw, "BOTTOM" .. side, 0, -1)
  -- spegelvänd: barerna töms mot porträttet (från vänster)
  if r.hp.SetReverseFill then r.hp:SetReverseFill(mirror) r.pw:SetReverseFill(mirror) end
  r.text:ClearAllPoints()
  r.text:SetPoint("TOP" .. side, r.hp, "BOTTOM" .. side, 2 * sx, -1)
  if r.combo then
    -- prickarna under hälsobaren, i bortre änden (siffrorna står vid porträttet)
    for i, t in ipairs(r.combo) do
      t:ClearAllPoints()
      -- alltid ifyllt från vänster, som man läser
      t:SetPoint("TOP" .. opp, r.hp, "BOTTOM" .. opp, mirror and (i - 1) * 14 or -(5 - i) * 14, -2)
    end
  end
end

local function TargetCombo()
  local _, class = UnitClass("player")
  local uses = class == "ROGUE" or (class == "DRUID" and Safe(UnitPowerType("player")) == 3)
  if not uses then return end
  local n
  if GetComboPoints then
    local ok, v = pcall(GetComboPoints, "player", "target")
    if ok then n = Safe(v) end
  end
  if not n and Enum and Enum.PowerType and Enum.PowerType.ComboPoints then
    local ok, v = pcall(UnitPower, "player", Enum.PowerType.ComboPoints)
    if ok then n = Safe(v) end
  end
  return n or 0
end

local function UnitRow(parent, unit, small)
  local k = small and 0.72 or 1
  local P, BW = math.floor(44 * k), math.floor(170 * k)
  local w, h = 6 + P + 10 + BW + 8, P + 8
  local r = CreateFrame("Button", nil, parent, "SecureUnitButtonTemplate")
  r:SetSize(w, h)
  r.unit = unit
  -- klick = ta personen (eller dig själv) som target, t.ex. för att heala
  r:SetAttribute("unit", unit)
  r:SetAttribute("type1", "target")
  r:RegisterForClicks("AnyUp")
  if unit ~= "player" then RegisterUnitWatch(r) end   -- party-rader syns bara när personen finns
  -- raden fångar musen (klick = target), så Shift+dra och Shift+högerklick
  -- skickas vidare till ramen den sitter i
  r:RegisterForDrag("LeftButton")
  r:SetScript("OnDragStart", function(self)
    local p = self:GetParent()
    local fn = p and p:GetScript("OnDragStart")
    if fn and IsShiftKeyDown() then fn(p) end
  end)
  r:SetScript("OnDragStop", function(self)
    local p = self:GetParent()
    local fn = p and p:GetScript("OnDragStop")
    if fn then fn(p) end
  end)
  r:HookScript("OnMouseUp", function(_, button)
    if button == "RightButton" and IsShiftKeyDown() then FL.OpenSettingsAt(FKL"Spelarram") end
  end)

  -- bakgrund som bleknar bort från porträttet (färgen sätts i RowLayout)
  r.bg = r:CreateTexture(nil, "BACKGROUND", nil, -2)
  r.bg:SetAllPoints()
  r.bg:SetColorTexture(1, 1, 1, 1)
  r.sel = r:CreateTexture(nil, "BACKGROUND", nil, -1)
  r.sel:SetAllPoints()
  r.sel:SetColorTexture(1, 0.82, 0.2, 0.16)     -- markerad = din target
  r.sel:Hide()
  local hl = r:CreateTexture(nil, "HIGHLIGHT")
  hl:SetColorTexture(1, 1, 1, 0.06)
  hl:SetAllPoints()

  -- porträtt med ring
  r.ring = r:CreateTexture(nil, "ARTWORK", nil, 1)
  Circle(r, r.ring, P + 4)
  r.ring:SetColorTexture(1, 1, 1, 1)
  r.portrait = r:CreateTexture(nil, "ARTWORK", nil, 2)
  Circle(r, r.portrait, P)
  r.portrait:SetPoint("CENTER", r.ring, "CENTER")

  -- klassdiamant till vänster om porträttet
  local D = math.floor(16 * k)
  r.gem = r:CreateTexture(nil, "OVERLAY", nil, 1)
  r.gem:SetColorTexture(0.08, 0.09, 0.14, 1)
  r.gem:SetSize(D, D)
  r.gem:SetRotation(math.rad(45))
  r.gemEdge = r:CreateTexture(nil, "OVERLAY", nil, 0)
  r.gemEdge:SetColorTexture(1, 1, 1, 1)
  r.gemEdge:SetSize(D + 3, D + 3)
  r.gemEdge:SetPoint("CENTER", r.gem, "CENTER")
  r.gemEdge:SetRotation(math.rad(45))
  r.classIcon = r:CreateTexture(nil, "OVERLAY", nil, 2)
  r.classIcon:SetSize(D * 0.8, D * 0.8)
  r.classIcon:SetPoint("CENTER", r.gem, "CENTER")

  -- namn, barer, siffror
  r.name = r:CreateFontString(nil, "OVERLAY")
  FK_SetFont(r.name, small and 10 or 13, "OUTLINE")
  r.level = r:CreateFontString(nil, "OVERLAY")
  FK_SetFont(r.level, small and 8 or 10, "OUTLINE")
  r.pw = Bar(r, BW, small and 3 or 4, POWER_COLOR[0])
  r.hp = Bar(r, BW, small and 7 or 10, HP_COLOR)
  r.text = r:CreateFontString(nil, "OVERLAY")
  FK_SetFont(r.text, small and 8 or 9, "OUTLINE")
  r.text:SetTextColor(0.8, 0.8, 0.85)
  r.P, r.small = P, small
  -- kombopoäng (Rogue, Druid i Cat Form) – bara i target-ramen
  if unit == "target" then
    r.range = r:CreateFontString(nil, "OVERLAY")
    FK_SetFont(r.range, 11, "OUTLINE")
    r.combo = {}
    for i = 1, 5 do
      local t = r:CreateTexture(nil, "OVERLAY")
      t:SetSize(12, 12)
      r.combo[i] = t
    end
  end
  RowLayout(r, false, "dark")
  return r
end

local function PaintRow(r)
  local u = r.unit
  if not UnitExists(u) then return end
  -- hela namnet som spelets egen ram visar det (t.ex. med titel/efternamn)
  local name
  if u == "player" and PlayerName and PlayerName.GetText then
    local ok, t = pcall(PlayerName.GetText, PlayerName)
    name = ok and Safe(t)
  end
  if not name or name == "" then name = Safe(UnitPVPName and UnitPVPName(u)) end
  if not name or name == "" then name = Safe(GetUnitName and GetUnitName(u, true)) end
  if not name or name == "" then name = Safe(UnitName(u)) or "" end
  local _, class = UnitClass(u)
  local cc = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
  r.name:SetText(name)
  -- target-ramen: vänliga spelare som du (vänster, blått), annars motståndarsida
  -- (höger) med rött för fiender och gult för neutrala
  if u == "target" then
    if UnitIsUnit(u, "player") then RowLayout(r, false, "dark")
    elseif FL.IsOpponentPlayer(u) then RowLayout(r, true, "red")
    elseif UnitIsPlayer(u) or UnitIsFriend("player", u) then RowLayout(r, false, "dark")   -- egen fraktion, pets, vänner: som din spelarram
    elseif UnitCanAttack("player", u) then
      RowLayout(r, true, (Safe(UnitReaction(u, "player")) or 2) == 4 and "amber" or "red")
    else RowLayout(r, true, "dark") end
  end
  -- spelare: ring i klassfärg. NPC/mobs: röd = fiende, gul = neutral, grön = vän
  local isPlayer = UnitIsPlayer(u)
  local rr, rg, rb = 0.6, 0.6, 0.65
  if isPlayer and cc then
    rr, rg, rb = cc.r, cc.g, cc.b
    r.name:SetTextColor(1, 1, 1)
  else
    local re = Safe(UnitReaction(u, "player")) or 4
    if re <= 3 then rr, rg, rb = 1, 0.25, 0.2 elseif re == 4 then rr, rg, rb = 1, 0.85, 0.2 else rr, rg, rb = 0.3, 0.9, 0.4 end
    r.name:SetTextColor(u == "player" and 1 or rr, u == "player" and 1 or rg, u == "player" and 1 or rb)
  end
  r.ring:SetVertexColor(rr, rg, rb)
  r.gemEdge:SetVertexColor(rr, rg, rb)
  local lvl = Safe(UnitLevel(u))
  local cl = Safe(UnitClassification and UnitClassification(u))
  local tag = (cl == "elite" or cl == "worldboss") and FKL" |cffffd100Elite|r" or (cl == "rare" or cl == "rareelite") and FKL" |cffc0c0ffSällsynt|r" or ""
  r.level:SetText(lvl and lvl > 0 and ("|cffaaaaaa" .. lvl .. "|r" .. tag) or (lvl == -1 and "|cffff4444??|r" or ""))
  if not isPlayer then cc = nil end
  -- klassikon
  local tc = isPlayer and class and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[class]
  if tc then
    r.classIcon:SetTexture("Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES")
    r.classIcon:SetTexCoord(tc[1], tc[2], tc[3], tc[4])
    r.classIcon:Show()
  else
    r.classIcon:Hide()
  end
  -- porträttet (byts när personen byts, annars var 3:e sekund)
  local guid = Safe(UnitGUID(u))
  -- vänliga NPC:er (inte spelare, inte pets, inte fiender): ingen bild på hur de ser ut,
  -- bara en pratbubbla – de är ingen man slåss med eller grupperar sig med
  local npc = not UnitIsPlayer(u) and not UnitPlayerControlled(u) and not UnitCanAttack("player", u)
  if npc then
    if not r.npcIcon then
      r.npcIcon = r:CreateTexture(nil, "ARTWORK", nil, 3)
      r.npcIcon:SetTexture("Interface\\GossipFrame\\GossipGossipIcon")
      r.npcIcon:SetPoint("CENTER", r.ring, "CENTER")
    end
    local sz = math.floor((r.P or 44) * 0.45)
    r.npcIcon:SetSize(sz, sz)
    r.portrait:SetColorTexture(0.08, 0.09, 0.12, 1)
    r.npcIcon:Show()
    r.portGuid = nil
  else
    if r.npcIcon then r.npcIcon:Hide() end
    if r.portGuid ~= guid or GetTime() - (r.portT or 0) > 3 then
      r.portGuid, r.portT = guid, GetTime()
      SetPortraitTexture(r.portrait, u)
    end
  end
  -- StatusBar tar emot värdena direkt (fungerar även om spelet döljer siffrorna)
  r.hp:SetMinMaxValues(0, UnitHealthMax(u))
  r.hp:SetValue(UnitHealth(u))
  local pType = Safe(UnitPowerType(u)) or 0
  local col = POWER_COLOR[pType] or POWER_COLOR[0]
  r.pw:SetStatusBarColor(col[1], col[2], col[3])
  r.pw:SetMinMaxValues(0, UnitPowerMax(u, pType))
  r.pw:SetValue(UnitPower(u, pType))
  local cur, max = Safe(UnitHealth(u)), Safe(UnitHealthMax(u))
  if UnitIsDeadOrGhost(u) then
    r.text:SetText(FKL"|cffff5555Död|r")
  elseif cur and max then
    r.text:SetText(cur .. " / " .. max)
  else
    r.text:SetText("")
  end
  r.sel:SetShown(u ~= "target" and UnitIsUnit(u, "target") and true or false)
  local cp = r.combo and UnitCanAttack("player", u) and TargetCombo()
  if r.range then
    -- räckvidden på samma rad som kombopoängen, under hälsobaren:
    -- efter kombopricken längst in, eller i bortre änden om du inte har kombopoäng
    local rt = FL.RangeOnTarget and FL.RangeOnTarget()
    if rt then
      local mirror = r.mirror and true or false
      local opp = mirror and "LEFT" or "RIGHT"
      local sx = mirror and -1 or 1
      local x = cp and 80 or 0
      r.range:ClearAllPoints()
      r.range:SetPoint("TOP" .. opp, r.hp, "BOTTOM" .. opp, -sx * x, -2)
    end
    r.range:SetText(rt or "")
    r.range:SetShown(rt and true or false)
  end
  if r.combo then
    for i, t in ipairs(r.combo) do
      if cp then
        t:SetTexture(i <= cp and "Interface\\COMMON\\Indicator-Red" or "Interface\\COMMON\\Indicator-Gray")
        t:SetAlpha(i <= cp and 1 or 0.4)
        t:Show()
      else
        t:Hide()
      end
    end
  end
  if u ~= "player" then r:SetAlpha(UnitInRange and Safe(UnitInRange(u)) == false and 0.5 or 1) end
end

-- Shift+dra flyttar (rutnät + fäste i mitten), Shift+högerklick = inställningar.
-- Raderna är klickbara (secure), så ramen flyttas bara utanför strid.
local function Movable(f, posKey, defPoint, defX, defY)
  f:SetFrameStrata("LOW")
  f:SetClampedToScreen(true)
  f:SetMovable(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", function(self)
    if InCombatLockdown() then return end
    self.dragging = true FL.ShowGrid(true) self:StartMoving()
  end)
  f:SetScript("OnDragStop", function(self)
    if not self.dragging then return end
    self:StopMovingOrSizing()
    self.dragging = false
    FL.ShowGrid(false)
    FL.SnapToCenter(self)
    db[posKey] = { x = self:GetLeft(), y = self:GetBottom() }
    self:ClearAllPoints()
    self:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", db[posKey].x, db[posKey].y)
  end)
  FL.HookSettingsClick(f, FKL"Spelarram")
  f:HookScript("OnUpdate", function(self)
    local want = IsShiftKeyDown() or self.dragging or false
    if want ~= self.mouseOn and not InCombatLockdown() then self:EnableMouse(want) self.mouseOn = want end
  end)
  f.resetPos = function()
    db[posKey] = nil
    f:ClearAllPoints()
    f:SetPoint(defPoint, UIParent, defPoint, defX, defY)
  end
  if db[posKey] then
    f:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", db[posKey].x, db[posKey].y)
  else
    f:SetPoint(defPoint, UIParent, defPoint, defX, defY)
  end
end

local targetPanel

local function CreatePanel()
  local f = CreateFrame("Frame", "FightLogUnits", UIParent)
  f:SetSize(238, 52)
  Movable(f, "unitPos", "BOTTOMLEFT", 40, 160)
  f.rows = {}
  f.rows[1] = UnitRow(f, "player", false)
  f.rows[1]:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 0, 0)
  -- partyt i en egen ram (flyttas för sig), staplat nerifrån och upp.
  -- Standardplats: precis ovanför spelarramen.
  local pb = CreateFrame("Frame", "FightLogParty", UIParent)
  pb:SetSize(180, 4 * 46)
  Movable(pb, "partyPos", "BOTTOMLEFT", 40, 218)
  f.party = pb
  local prev
  for i = 1, 4 do
    local r = UnitRow(pb, "party" .. i, true)
    if prev then r:SetPoint("BOTTOMLEFT", prev, "TOPLEFT", 0, 6)
    else r:SetPoint("BOTTOMLEFT", pb, "BOTTOMLEFT", 0, 0) end
    f.rows[#f.rows + 1] = r
    prev = r
  end
  return f
end

-- Target-ram i samma stil (motståndare, NPC:er och vänner du markerat)
local function CreateTargetPanel()
  local f = CreateFrame("Frame", "FightLogTarget", UIParent)
  f:SetSize(238, 52)
  Movable(f, "targetPos", "BOTTOMLEFT", 300, 160)
  f.rows = { UnitRow(f, "target", false) }
  f.rows[1]:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 0, 0)   -- syns bara när du har en target
  return f
end

-- Spelets egna spelar-, target- och partyramar göms (flyttas till en dold
-- förälder utanför strid) och kommer tillbaka när du slår av valet.
local hiddenParent
local BLIZZ_FRAMES = { "PlayerFrame", "TargetFrame", "PartyFrame",
  "PartyMemberFrame1", "PartyMemberFrame2", "PartyMemberFrame3", "PartyMemberFrame4" }
local function HideBlizzard(hide)
  if InCombatLockdown() then return end
  hiddenParent = hiddenParent or CreateFrame("Frame")
  hiddenParent:Hide()
  for _, n in ipairs(BLIZZ_FRAMES) do
    local fr = _G[n]
    -- spelets target-ram göms bara om FightLogs target-ram är på
    local want = hide and (n ~= "TargetFrame" or db.targetFrame ~= false) or false
    if fr and fr.SetParent and (fr.flHidden or false) ~= want then
      if want then
        fr.flOldParent = fr.flOldParent or fr:GetParent()
        pcall(fr.SetParent, fr, hiddenParent)
      elseif fr.flOldParent then
        pcall(fr.SetParent, fr, fr.flOldParent)
      end
      fr.flHidden = want
    end
  end
end

local function UpdatePanel()
  local on = db.unitPanel ~= false
  HideBlizzard(on and db.hideBlizz ~= false)
  if not on then
    if not InCombatLockdown() then
      if panel then panel:Hide() panel.party:Hide() end
      if targetPanel then targetPanel:Hide() end
    end
    return
  end
  if not panel then
    if InCombatLockdown() then return end   -- klickbara rader skapas utanför strid
    panel = CreatePanel()
    targetPanel = CreateTargetPanel()
  end
  if not InCombatLockdown() then
    if not panel:IsShown() then panel:Show() panel.party:Show() end
    local wantT = db.targetFrame ~= false
    if targetPanel:IsShown() ~= wantT then targetPanel:SetShown(wantT) end
  end
  for _, r in ipairs(panel.rows) do PaintRow(r) end
  if targetPanel:IsShown() then PaintRow(targetPanel.rows[1]) end
end

function FL.ResetUnitPanel()
  db.arcX, db.arcY = nil, nil
  if panel and not InCombatLockdown() then panel.resetPos() panel.party.resetPos() targetPanel.resetPos() end
  if arcs then
    arcs:ClearAllPoints()
    arcs:SetPoint("CENTER", UIParent, "CENTER", 0, -40)
  end
end

-- Ändrad tjocklek eller avstånd: bygg om bågarna
function FL.SetArcShape(w, r)
  db.arcW = math.max(3, math.min(24, w))
  db.arcR = math.max(80, math.min(320, r))
  if arcs then arcs:Hide() arcs = nil end
  if FL.Refresh then FL.Refresh() end
end

function FL.SetArcHeight(y)
  db.arcY = y
  if arcs then
    arcs:ClearAllPoints()
    arcs:SetPoint("CENTER", UIParent, "CENTER", db.arcX or 0, y)
  end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function()
  C_Timer.After(1, function()
    C_Timer.NewTicker(0.05, function() if db then UpdateArcs() end end)
    C_Timer.NewTicker(0.2, function() if db then UpdatePanel() end end)
  end)
end)
end)()

------------------------------------------------------------------------
-- Händelser
------------------------------------------------------------------------
local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:SetScript("OnEvent", function(self, event, ...)
  if event == "ADDON_LOADED" then
    if ... ~= ADDON then return end
    FightLogDB = FightLogDB or {}
    db = FightLogDB
    db.fights = db.fights or {}
    db.builds = db.builds or {}
    db.buildCount = db.buildCount or 0
    if db.chat == nil then db.chat = true end
    if db.advisor == nil then db.advisor = true end
    if db.queue == nil then db.queue = true end
    -- Spellrådgivaren: räkna om 4 gånger/s, läs om tooltips när spells/gear/nivå ändras
    C_Timer.NewTicker(0.25, UpdateAdvisor)
    C_Timer.NewTicker(0.1, function() FL.UpdateBuffBars() end)   -- buff-timrar
    C_Timer.NewTicker(0.15, function() FL.UpdatePlates() end)    -- kombopoäng + debuffs över fienderna
    C_Timer.NewTicker(0.05, function() FL.UpdateCompass() end)   -- kompassbaren uppe i mitten
    self:RegisterEvent("SPELLS_CHANGED")
    self:RegisterEvent("CHARACTER_POINTS_CHANGED")   -- ny talangpoäng
    -- fiendernas casts (target + nameplates) – lär oss vad varje mobtyp gör
    self:RegisterEvent("UNIT_SPELLCAST_START")
    self:RegisterEvent("UNIT_SPELLCAST_CHANNEL_START")
    -- fiendelogg: mobs du ser
    self:RegisterEvent("NAME_PLATE_UNIT_ADDED")
    self:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
    -- rad i tooltipen på fiender (caster/helar sig/castar)
    if TooltipDataProcessor and Enum and Enum.TooltipDataType then
      TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, function(tt)
        if tt ~= GameTooltip or not tt.GetUnit then return end
        local _, unit = tt:GetUnit()
        FL.AddEnemyTooltip(tt, unit)
      end)
    elseif GameTooltip:HasScript("OnTooltipSetUnit") then
      GameTooltip:HookScript("OnTooltipSetUnit", function(tt)
        local _, unit = tt:GetUnit()
        FL.AddEnemyTooltip(tt, unit)
      end)
    end
    -- proc-glöd på knappar (finns inte i alla klientversioner)
    pcall(self.RegisterEvent, self, "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW")
    pcall(self.RegisterEvent, self, "SPELL_ACTIVATION_OVERLAY_GLOW_HIDE")
    self:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
    self:RegisterEvent("PLAYER_LEVEL_UP")
    self:UnregisterEvent("ADDON_LOADED")
    self:RegisterEvent("PLAYER_REGEN_DISABLED")
    self:RegisterEvent("PLAYER_REGEN_ENABLED")
    self:RegisterEvent("PLAYER_DEAD")
    self:RegisterEvent("PLAYER_TARGET_CHANGED")
    self:RegisterEvent("UNIT_HEALTH")
    self:RegisterEvent("UNIT_FLAGS")
    self:RegisterEvent("UNIT_COMBAT")
    self:RegisterEvent("UNIT_THREAT_LIST_UPDATE")
    self:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
    -- Extra säkerhet: knapptryck på actionbaren. Om spelet döljer cast-händelsen
    -- för en spell med cooldown antecknar vi ändå cooldownen.
    if UseAction then
      hooksecurefunc("UseAction", function(slot)
        local kind, id = GetActionInfo(slot)
        if kind ~= "spell" or not id or not db then return end
        if OnCooldown(id) or BaseCooldown(id) <= GCD then return end
        local usable = (C_Spell and C_Spell.IsSpellUsable and C_Spell.IsSpellUsable(id))
          or (IsUsableSpell and IsUsableSpell(id))
        if usable then C_Timer.After(0.3, function() FL.NoteCooldown(id) end) end
      end)
    end
    -- Vila: varje sekund utanför strid där du står still och manan stiger
    -- (mana eller liv stiger medan du står still = vila, även för Bear/Cat som vilar för liv)
    local lastHp
    C_Timer.NewTicker(1, function()
      if fight or UnitAffectingCombat("player") then
        lastPowerPct, lastHp = nil, nil
        return
      end
      local pct, hp = PowerPct(), HealthPct("player")
      local still = GetUnitSpeed("player") == 0
      local manaUp = pct and lastPowerPct and pct > lastPowerPct
      local hpUp = hp and lastHp and hp > lastHp
      if still and (manaUp or hpUp) then restAcc = restAcc + 1 end
      lastPowerPct, lastHp = pct, hp
    end)
  elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
    local _, _, spellID = ...
    spellID = Safe(spellID)
    if spellID then OnCast(spellID) end
  elseif event == "SPELLS_CHANGED" or event == "PLAYER_EQUIPMENT_CHANGED" or event == "PLAYER_LEVEL_UP"
      or event == "CHARACTER_POINTS_CHANGED" then
    FL.ClearSpellCache()
    FL.ClearKindCache()
    FL.ClearPassiveCache()
  elseif event == "NAME_PLATE_UNIT_ADDED" then
    FL.NoteEnemy((...))
  elseif event == "UPDATE_MOUSEOVER_UNIT" then
    FL.NoteEnemy("mouseover")
  elseif event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_CHANNEL_START" then
    local unit, _, spellID = ...
    if unit and unit ~= "player" then FL.NoteEnemyCast(unit, spellID) end
  elseif event == "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW" then
    local id = Safe((...))
    if id then FL.procs[id] = true end
  elseif event == "SPELL_ACTIVATION_OVERLAY_GLOW_HIDE" then
    local id = Safe((...))
    if id then FL.procs[id] = nil end
  elseif event == "PLAYER_REGEN_DISABLED" then
    StartFight()
  elseif event == "PLAYER_REGEN_ENABLED" then
    wipe(FL.procs)   -- procs gäller bara i striden
    -- vänta en stund så att mobbens död hinner registreras
    local ending = fight
    if ending then C_Timer.After(0.3, function() FinishFight(ending) end) end
  elseif event == "PLAYER_DEAD" then
    if fight then fight.died = true end
  elseif event == "PLAYER_TARGET_CHANGED" then
    FL.NoteEnemy("target")   -- fiendeloggen
    if fight then
      SetPrimary("target")
      NoteEnemy("target")
    end
  elseif event == "UNIT_HEALTH" or event == "UNIT_FLAGS" then
    local unit = ...
    if not fight or not unit then return end
    if unit == "player" then
      local pct = HealthPct("player")
      if pct and pct < fight.hpMin then fight.hpMin = pct end
    else
      CheckPrimaryDeath(unit)
    end
  elseif event == "UNIT_COMBAT" or event == "UNIT_THREAT_LIST_UPDATE" then
    local unit = ...
    if fight and unit and unit ~= "player" then
      NoteEnemy(unit)
      CheckPrimaryDeath(unit)
    end
  end
end)

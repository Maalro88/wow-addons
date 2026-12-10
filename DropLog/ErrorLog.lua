-- Fellogg (del av DropLog): fångar Lua-fel från ALLA addons, sparar dem i
-- DropLogDB.errors (med var felet hände) och säger till i chatten en gång per
-- fel. Spelets egen felhantering körs som vanligt efteråt.
-- /fel        – visa senaste felen
-- /fel rensa  – töm listan
local MAX = 40
local shown = {}

-- Första addon i texten som inte är felloggen själv
local function Addon(text)
  if not text then return "okänt" end
  for path, name in text:gmatch("(AddOns[\\/]([^\\/]+)[\\/][^%]:]*)") do
    if not path:find("ErrorLog") then return name end
  end
  -- "Lua Taint: FightLog" i spelets eget felmeddelande
  return text:match("Lua Taint: ([%w_]+)") or "okänt"
end

local function Store(msg)
  DropLogDB = DropLogDB or {}
  DropLogDB.errors = DropLogDB.errors or {}
  local list = DropLogDB.errors
  msg = tostring(msg or "?")
  for _, e in ipairs(list) do
    if e.msg == msg then
      e.count = (e.count or 1) + 1
      e.last = date and date("%Y-%m-%d %H:%M:%S") or e.last
      return e, false
    end
  end
  local stack = debugstack and debugstack(3, 12, 0) or ""
  local e = {
    msg = msg, stack = stack, count = 1,
    addon = Addon(stack) ~= "okänt" and Addon(stack) or Addon(msg),
    first = date and date("%Y-%m-%d %H:%M:%S") or "",
  }
  e.last = e.first
  table.insert(list, 1, e)
  while #list > MAX do table.remove(list) end
  return e, true
end

local original = geterrorhandler and geterrorhandler()
if seterrorhandler then
  seterrorhandler(function(msg, ...)
    local ok, e, isNew = pcall(Store, msg)
    if ok and e and isNew and not shown[e.msg] and DEFAULT_CHAT_FRAME then
      shown[e.msg] = true
      DEFAULT_CHAT_FRAME:AddMessage(string.format("|cffff6666Fel i %s:|r %s |cff888888(sparat – /fel visar alla)|r",
        e.addon or "?", tostring(msg):gsub("^Interface[\\/]AddOns[\\/]", ""):sub(1, 160)))
    end
    if original then return original(msg, ...) end
  end)
end

SLASH_DROPLOGERRORS1 = "/fel"
SlashCmdList.DROPLOGERRORS = function(arg)
  arg = (arg or ""):lower()
  local list = DropLogDB and DropLogDB.errors or {}
  if arg == "rensa" then
    if DropLogDB then DropLogDB.errors = {} end
    wipe(shown)
    DEFAULT_CHAT_FRAME:AddMessage("|cff66ccffDropLog|r: fellistan är tömd.")
    return
  end
  if #list == 0 then
    DEFAULT_CHAT_FRAME:AddMessage("|cff66ccffDropLog|r: inga fel sparade.")
    return
  end
  DEFAULT_CHAT_FRAME:AddMessage(string.format("|cff66ccffDropLog|r: %d olika fel (senaste först). /fel rensa tömmer.", #list))
  for i = 1, math.min(8, #list) do
    local e = list[i]
    DEFAULT_CHAT_FRAME:AddMessage(string.format("|cffff6666%s|r ×%d: %s", e.addon or "?", e.count or 1,
      tostring(e.msg):gsub("^Interface[\\/]AddOns[\\/]", ""):sub(1, 200)))
  end
end

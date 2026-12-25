------------------------------------------------------------------------
-- Chatthistorik: allt du skriver i chatten sparas (även efter /reload och
-- utloggning). Pil upp/ner i chattrutan bläddrar bland det du skrivit –
-- utan att behöva hålla Alt. Sparas bara på din dator (WTF-mappen).
------------------------------------------------------------------------
local MAX_LINES = 300
local restoring = false

local function DB()
  DropLogDB = DropLogDB or {}
  DropLogDB.chatHistory = DropLogDB.chatHistory or {}
  return DropLogDB.chatHistory
end

local function EditBoxes()
  local out = {}
  for i = 1, (NUM_CHAT_WINDOWS or 10) do
    local eb = _G["ChatFrame" .. i .. "EditBox"]
    if eb then out[#out + 1] = eb end
  end
  return out
end

local function Remember(text)
  if restoring or type(text) ~= "string" then return end
  text = strtrim(text)
  if text == "" then return end
  local h = DB()
  if h[#h] == text then return end          -- samma som förra: spara inte två gånger
  h[#h + 1] = text
  while #h > MAX_LINES do table.remove(h, 1) end
end

local function Setup()
  if (DropLogDB and DropLogDB.chatHistoryOff) or not FK_On("chat") then return end
  local h = DB()
  for _, eb in ipairs(EditBoxes()) do
    if not eb.dlHistory then
      eb.dlHistory = true
      if eb.SetHistoryLines then eb:SetHistoryLines(MAX_LINES) end   -- spelet sparar annars bara 32
      -- lägg tillbaka det du skrivit förra gången. Görs första gången du öppnar
      -- chattrutan (spelet tömmer/fyller själv historiken en stund efter /reload,
      -- så görs det direkt vid start skrivs det över).
      local function Restore(self)
        if self.dlRestored then return end
        self.dlRestored = true
        if self.SetHistoryLines then self:SetHistoryLines(MAX_LINES) end
        restoring = true
        for _, line in ipairs(h) do pcall(self.AddHistoryLine, self, line) end
        restoring = false
      end
      eb:HookScript("OnEditFocusGained", Restore)
      eb:HookScript("OnShow", Restore)
      -- spara allt nytt du skickar
      hooksecurefunc(eb, "AddHistoryLine", function(_, text) Remember(text) end)
      -- pil upp/ner bläddrar direkt (utan Alt)
      -- (spelet kan slå på Alt-läget igen, så det stängs av varje gång chattrutan öppnas)
      if eb.SetAltArrowKeyMode then
        eb:SetAltArrowKeyMode(false)
        eb:HookScript("OnShow", function(self) self:SetAltArrowKeyMode(false) end)
        eb:HookScript("OnEditFocusGained", function(self) self:SetAltArrowKeyMode(false) end)
      end
    end
  end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function() C_Timer.After(1, Setup) end)

SLASH_DROPLOGCHAT1 = "/chatthistorik"
SlashCmdList.DROPLOGCHAT = function(msg)
  msg = strtrim(msg or ""):lower()
  if msg == "rensa" then
    wipe(DB())
    DEFAULT_CHAT_FRAME:AddMessage(FKL"|cffff8844ForeverKit|r: chatthistoriken är rensad (gäller efter /reload).")
  elseif msg == "av" then
    DropLogDB.chatHistoryOff = true
    DEFAULT_CHAT_FRAME:AddMessage(FKL"|cffff8844ForeverKit|r: chatthistoriken sparas inte längre (efter /reload).")
  elseif msg == "på" or msg == "pa" then
    DropLogDB.chatHistoryOff = nil
    DEFAULT_CHAT_FRAME:AddMessage(FKL"|cffff8844ForeverKit|r: chatthistoriken sparas igen (efter /reload).")
  else
    DEFAULT_CHAT_FRAME:AddMessage(string.format(FKL"|cffff8844ForeverKit|r: %d rader sparade. Pil upp/ner i chattrutan bläddrar. " ..
      FKL"|cffffffff/chatthistorik rensa|r · |cffffffffav|r · |cffffffffpå|r", #DB()))
  end
end

-- /rl = /reload (/r är spelets "svara på whisper", så den rörs inte)
SLASH_DROPLOGRELOAD1 = "/rl"
SlashCmdList.DROPLOGRELOAD = function() FK_Reload() end

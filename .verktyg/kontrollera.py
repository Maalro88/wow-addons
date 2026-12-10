# Kompilerar addonen med riktig Lua 5.1 (samma som WoW) och laddar dem i en
# låtsas-WoW-miljö. Fångar syntaxfel, "more than 200 local variables",
# "more than 60 upvalues" och fel som händer direkt vid start.
# Kör: python -I .verktyg/kontrollera.py   (kräver lupa i .verktyg/lupa_pkg)
import sys, io, os
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, 'lupa_pkg'))
from lupa import lua51
root = os.path.dirname(here)
L = lua51.LuaRuntime()
L.execute(r'''
local stubmt = {}
local function stub() return setmetatable({}, stubmt) end
stubmt.__index = function() return stub() end
stubmt.__call = function() return stub() end
stubmt.__concat = function() return "x" end
setmetatable(_G, { __index = function() return stub() end })
_G.hooksecurefunc = function() end
_G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
_G.tinsert = table.insert
_G.strsplit = function(_, s) return s end
_G.strtrim = function(s) return s end
_G.SlashCmdList, _G.StaticPopupDialogs, _G.UISpecialFrames = {}, {}, {}
_G.issecretvalue = nil
''')
run = L.eval('function(src, name, addon) local f, err = loadstring(src, name) if not f then return "KOMPILERING: " .. err end local ok, e = pcall(f, addon, {}) return ok and "OK" or ("VID START: " .. tostring(e)) end')
bad = 0
for addon in ("DropLog", "FightLog"):
    toc = io.open(os.path.join(root, addon, addon + ".toc"), encoding="utf-8").read().splitlines()
    for line in toc:
        line = line.strip()
        if line.endswith(".lua"):
            src = io.open(os.path.join(root, addon, line), "rb").read().decode("utf-8")
            r = run(src, "@" + line, addon)
            print(("OK   " if r == "OK" else "FEL  ") + addon + "/" + line + ("" if r == "OK" else "  " + r))
            bad += r != "OK"
sys.exit(1 if bad else 0)

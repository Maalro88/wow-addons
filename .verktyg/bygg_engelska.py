# Bygger ForeverKit/Locale_en.lua av översättningarna (.verktyg/engelska.json)
import io, os, sys, json
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, 'lupa_pkg'))
from lupa import lua51
L = lua51.LuaRuntime()
ev = L.eval('function(q, raw) local f = loadstring("return " .. q .. raw .. q) if not f then return nil end return f() end')
qf = L.eval('function(s) return string.format("%q", s) end')
d = json.load(io.open(os.path.join(here, 'engelska.json'), encoding='utf-8'))
lines = ['-- Engelska texter (byggs av .verktyg/bygg_engelska.py från .verktyg/engelska.json)', 'FK_EN = FK_EN or {}', 'local E = FK_EN']
bad = 0
for k, v in sorted(d.items()):
    ks = ev('"', k) or ev("'", k)
    vs = ev('"', v)
    if ks is None or vs is None:
        bad += 1; print('HOPPAR ÖVER', k[:60]); continue
    lines.append('E[' + qf(ks).replace('\\\n', '\\n') + '] = ' + qf(vs).replace('\\\n', '\\n'))
io.open(os.path.join(os.path.dirname(here), 'ForeverKit', 'Locale_en.lua'), 'w', encoding='utf-8').write('\n'.join(lines) + '\n')
print('rader:', len(lines) - 3, 'fel:', bad)

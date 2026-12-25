# Märker upp text som visas i spelet med FKL"..." så att den kan översättas,
# och samlar alla uppmärkta strängar i .verktyg/strangar.json.
# Kan köras flera gånger (redan uppmärkta strängar lämnas).
# Kör: python -I .verktyg/lokalisera.py [--dry]
import io, os, re, sys, json
here = os.path.dirname(os.path.abspath(__file__))
root = os.path.join(os.path.dirname(here), 'ForeverKit')
FILES = ['ErrorLog.lua', 'DropLog.lua', 'KartHUD.lua', 'Guide.lua', 'ChatHistory.lua', 'FightLog.lua']
dry = '--dry' in sys.argv
SV = re.compile('[åäöÅÄÖ]')
# små svenska ord som visas ensamma
LOWER_OK = {'mellan', 'nära', 'melee', 'max', 'av', 'på', 'kvar', 'sedan', 'nu', 'ja', 'nej', 'stäng', 'okänt'}

def visible(txt):
    # ta bort färgkoder, texturer, escapes
    t = re.sub(r'\|T.*?\|t', ' ', txt)
    t = re.sub(r'\|c[0-9a-fA-F]{8}', ' ', t)
    t = re.sub(r'\|[rn]', ' ', t)
    t = re.sub(r'\\.', ' ', t)
    t = re.sub(r'%[-\d.]*[sdfx%]', ' ', t)
    return t

def candidate(txt):
    if '\\' in txt and ' ' not in txt and not SV.search(txt):
        return False                                     # sökväg
    v = visible(txt).strip()
    if not re.search('[A-Za-zåäöÅÄÖ]', v):
        return False
    if SV.search(v):
        return True
    words = re.findall('[A-Za-zåäöÅÄÖ]+', v)
    if len(words) >= 2 and (' ' in v.strip() or '-' in v):
        return True
    w = words[0] if words else ''
    if w in LOWER_OK and len(words) == 1:
        return True
    if len(words) == 1 and re.match('^[A-ZÅÄÖ][a-zåäö]{2,}$', w):
        return True                                       # "Upp", "Bredare", "Guide"
    return False

def scan(src):
    """ger (start, slut, quote, innehåll) för varje sträng utanför kommentarer"""
    i, n = 0, len(src)
    out = []
    while i < n:
        c = src[i]
        if src.startswith('--', i):
            m = re.match(r'--\[(=*)\[', src[i:])
            if m:
                end = src.find(']' + m.group(1) + ']', i)
                i = n if end < 0 else end + len(m.group(1)) + 2
            else:
                end = src.find('\n', i)
                i = n if end < 0 else end
            continue
        m = re.match(r'\[(=*)\[', src[i:])
        if m:
            end = src.find(']' + m.group(1) + ']', i)
            i = n if end < 0 else end + len(m.group(1)) + 2
            continue
        if c in '"\'':
            j = i + 1
            while j < n and src[j] != c:
                if src[j] == '\\': j += 1
                elif src[j] == '\n': break
                j += 1
            out.append((i, j + 1, c, src[i + 1:j]))
            i = j + 1
            continue
        i += 1
    return out

def skip_context(src, a, b):
    before = src[max(0, a - 40):a]
    after = src[b:b + 12]
    if before.endswith('FKL'): return True                  # redan uppmärkt
    if a > 0 and re.match(r'[\w)\]]', src[a - 1]): return True   # f"x"-anrop
    if re.search(r'\[\s*$', before): return True             # tabellnyckel ["x"]
    if re.search(r'(==|~=)\s*$', before): return True        # jämförelse
    if re.match(r'\s*(==|~=)', after): return True
    if re.search(r':(find|match|gsub|gmatch)\(\s*$', before): return True
    if re.search(r'string\.(find|match|gsub|gmatch)\([^,()]*,\s*$', before): return True
    if re.search(r'(RegisterEvent|GetCVar|SetCVar|CreateFrame|SetFont|SetPoint|RegisterForClicks)\([^()]*$', before): return True
    if re.match(r'\s*\]', after): return True
    return False

allstr = {}
for f in FILES:
    p = os.path.join(root, f)
    src = io.open(p, encoding='utf-8').read()
    parts, last, count = [], 0, 0
    for a, b, q, txt in scan(src):
        if src[max(0, a - 3):a] == 'FKL':
            allstr.setdefault(txt, f)
            continue
        if not candidate(txt) or skip_context(src, a, b):
            continue
        parts.append(src[last:a]); parts.append('FKL'); last = a
        allstr.setdefault(txt, f)
        count += 1
    parts.append(src[last:])
    if not dry:
        io.open(p, 'w', encoding='utf-8').write(''.join(parts))
    print(f, 'nya:', count)
json.dump(allstr, io.open(os.path.join(here, 'strangar.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=0)
print('unika strängar:', len(allstr))

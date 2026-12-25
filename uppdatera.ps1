# Uppdaterar ForeverKit i World of Warcraft: Forever (f.d. DropLog + FightLog).
# Körs av "Uppdatera addons.bat" – hämtas på nytt varje gång, så den här filen
# kan förbättras utan att du behöver en ny .bat.
#
# Dina egna data (loggade drops, fights, låsta saker) ligger i WTF-mappen och rörs inte.

$ErrorActionPreference = 'Stop'
$Repo   = 'Maalro88/wow-addons'
$Branch = 'main'
$Addons = @('ForeverKit')
$Old    = @('DropLog', 'FightLog')   # ersatta av ForeverKit
$Saved  = Join-Path $env:APPDATA 'wow-addons-sokvag.txt'

function Write-Rad($text, $color = 'Gray') { Write-Host $text -ForegroundColor $color }

function Get-Version($toc) {
  if (-not (Test-Path $toc)) { return $null }
  $line = Select-String -Path $toc -Pattern '^## Version:\s*(.+)$' | Select-Object -First 1
  if ($line) { return $line.Matches[0].Groups[1].Value.Trim() }
}

function Test-AddOnsFolder($p) {
  return $p -and (Test-Path $p) -and ((Split-Path $p -Leaf) -eq 'AddOns')
}

# --- Hitta AddOns-mappen -----------------------------------------------------
$addOnsDir = $null
if (Test-Path $Saved) {
  $p = (Get-Content $Saved -Raw).Trim()
  if (Test-AddOnsFolder $p) { $addOnsDir = $p }
}
if (-not $addOnsDir) {
  $roots = @(${env:ProgramFiles(x86)}, $env:ProgramFiles, 'C:\Games', 'D:\Games', 'C:\', 'D:\', 'E:\')
  foreach ($r in $roots) {
    if (-not $r) { continue }
    $p = Join-Path $r 'World of Warcraft\_forever_\Interface\AddOns'
    if (Test-AddOnsFolder $p) { $addOnsDir = $p; break }
  }
}
while (-not $addOnsDir) {
  Write-Rad 'Hittade inte World of Warcraft: Forever.' Yellow
  $p = Read-Host 'Klistra in sökvägen till mappen _forever_ (t.ex. D:\World of Warcraft\_forever_)'
  $p = $p.Trim('"', ' ')
  if (Test-Path (Join-Path $p 'Interface')) {
    $p = Join-Path $p 'Interface\AddOns'
    New-Item -ItemType Directory -Force $p | Out-Null
  }
  if (Test-AddOnsFolder $p) { $addOnsDir = $p } else { Write-Rad 'Det verkar inte vara rätt mapp, försök igen.' Red }
}
Set-Content -Path $Saved -Value $addOnsDir -Encoding UTF8

# --- Behövs administratör? (Program Files kan vara skrivskyddat) ------------
try {
  $test = Join-Path $addOnsDir '.skrivtest'
  Set-Content -Path $test -Value 'x'
  Remove-Item $test -Force
} catch {
  Write-Rad 'Behöver administratörsbehörighet för att skriva i spelmappen – frågar Windows ...' Yellow
  Start-Process powershell -Verb RunAs -Wait -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
  exit
}

# --- Spelet måste vara stängt (annars skriver det över den flyttade datan) -
while (Get-Process -Name 'Wow*' -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -notlike 'WowVoice*' }) {
  Write-Rad 'World of Warcraft är igång. Stäng spelet och tryck Enter (Ctrl+C avbryter).' Yellow
  Read-Host | Out-Null
}

# --- Hämta senaste versionen -------------------------------------------------
Write-Rad "Hämtar senaste versionen från github.com/$Repo ..." Cyan
$tmp = Join-Path $env:TEMP ('wow-addons-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force $tmp | Out-Null
$zip = Join-Path $tmp 'addons.zip'
try {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  Invoke-WebRequest -UseBasicParsing "https://github.com/$Repo/archive/refs/heads/$Branch.zip" -OutFile $zip
  Expand-Archive -Path $zip -DestinationPath $tmp -Force
  $top = Get-ChildItem $tmp -Directory | Select-Object -First 1

  foreach ($a in $Addons) {
    $from = Join-Path $top.FullName $a
    $to   = Join-Path $addOnsDir $a
    if (-not (Test-Path $from)) { Write-Rad "  $a saknas i nedladdningen – hoppar över" Yellow; continue }
    $old = Get-Version (Join-Path $to "$a.toc")
    $new = Get-Version (Join-Path $from "$a.toc")
    if (Test-Path $to) { Remove-Item -Recurse -Force $to }
    Copy-Item -Recurse -Force $from $to
    if (-not $old)          { Write-Rad ("  {0,-9} installerad  {1}" -f $a, $new) Green }
    elseif ($old -ne $new)  { Write-Rad ("  {0,-9} {1}  ->  {2}" -f $a, $old, $new) Green }
    else                    { Write-Rad ("  {0,-9} redan senaste ({1})" -f $a, $new) }
  }

  # gamla mappar bort (annars laddas allt två gånger)
  foreach ($o in $Old) {
    $p = Join-Path $addOnsDir $o
    if (Test-Path $p) { Remove-Item -Recurse -Force $p; Write-Rad ("  {0,-9} borttagen (ingår nu i ForeverKit)" -f $o) }
  }

  # sparad data: DropLog.lua + FightLog.lua -> ForeverKit.lua (en gång per konto)
  $wtf = Join-Path (Split-Path (Split-Path $addOnsDir -Parent) -Parent) 'WTF\Account'
  if (Test-Path $wtf) {
    Get-ChildItem $wtf -Directory | ForEach-Object {
      $sv = Join-Path $_.FullName 'SavedVariables'
      $new = Join-Path $sv 'ForeverKit.lua'
      if ((Test-Path $sv) -and -not (Test-Path $new)) {
        $parts = @()
        foreach ($o in $Old) {
          $f = Join-Path $sv "$o.lua"
          if (Test-Path $f) { $parts += [IO.File]::ReadAllText($f) }
        }
        if ($parts.Count -gt 0) {
          [IO.File]::WriteAllText($new, ($parts -join "`n"), (New-Object Text.UTF8Encoding($false)))
          Write-Rad ("  Sparad data flyttad till ForeverKit ({0})" -f $_.Name) Green
        }
      }
    }
  }
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

Write-Rad ''
Write-Rad "Klart! Addonen ligger i: $addOnsDir" Green
if (Get-Process -Name 'Wow*' -ErrorAction SilentlyContinue) {
  Write-Rad 'Spelet är igång: skriv /reload i chatten (eller starta om spelet) så laddas den nya versionen.' Yellow
}

# För Robin: kopierar DropLog + FightLog från spelmappen hit och laddar upp dem.
# Kör:  .\publicera.ps1            (meddelandet blir versionerna)
#       .\publicera.ps1 "Buff-barer"
param([string]$Meddelande)

$ErrorActionPreference = 'Stop'
$Src    = 'C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns'
$Addons = @('DropLog', 'FightLog')
Set-Location $PSScriptRoot

$vers = @()
foreach ($a in $Addons) {
  if (Test-Path $a) { Remove-Item -Recurse -Force $a }
  Copy-Item -Recurse -Force (Join-Path $Src $a) $a
  $v = (Select-String -Path "$a\$a.toc" -Pattern '^## Version:\s*(.+)$').Matches[0].Groups[1].Value.Trim()
  $vers += "$a $v"
}

# Kontroll med riktig Lua 5.1 innan något laddas upp
if (Test-Path "$PSScriptRoot\.verktyg\lupa_pkg") {
  python -I "$PSScriptRoot\.verktyg\kontrollera.py"
  if ($LASTEXITCODE -ne 0) { Write-Host 'Fel i koden – inget publicerat.' -ForegroundColor Red; exit 1 }
}

git add -A
if (-not (git status --porcelain)) { Write-Host 'Inget nytt att publicera.'; exit }
$msg = ($vers -join ', ')
if ($Meddelande) { $msg = "$msg – $Meddelande" }
git commit -m $msg
git push
Write-Host "Publicerat: $msg" -ForegroundColor Green

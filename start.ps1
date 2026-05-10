# AlarmView V9 — Park-PC Bootstrap-Wrapper (Phase 6.20n)
#
# Eine-Zeilen-Bootstrap aus alarmview-v9 (public). Auf dem Park-PC:
#
#   iex (iwr 'https://raw.githubusercontent.com/rduetsch/alarmview-v9/main/monitoring/park-windows/start.ps1' -UseBasicParsing).Content
#
# Was passiert:
#  1. Screen leeren + Banner
#  2. Park-LAN-CIDR auto-detect (primäres Interface)
#  3. Hostname und Auth-Key interaktiv abfragen
#  4. setup-park-pc.ps1 (aus demselben Repo) holen + mit den Werten aufrufen
#
# Aufruf NUR von einer PowerShell-Session **als Administrator**.
# Wenn nicht-Admin: Skript schreit + bricht ab.

$ErrorActionPreference = "Stop"

if (-not ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")) {
    Write-Host "ERROR: Bitte als Administrator ausführen (rechte Maus auf PowerShell → Run as Administrator)" -ForegroundColor Red
    return
}

Clear-Host
Write-Host ""
Write-Host "===================================================================" -ForegroundColor Cyan
Write-Host "  AlarmView V9 — Park-PC Bootstrap" -ForegroundColor Cyan
Write-Host "===================================================================" -ForegroundColor Cyan
Write-Host ""

# --- Park-LAN-CIDR auto-detect ---
$primary = Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object {
        $_.IPAddress -notlike '127.*' -and
        $_.IPAddress -notlike '169.*' -and
        $_.PrefixOrigin -ne 'WellKnown'
    } |
    Sort-Object -Property InterfaceMetric |
    Select-Object -First 1

if (-not $primary) {
    Write-Host "ERROR: Kein primäres IPv4-Interface gefunden." -ForegroundColor Red
    return
}

$ipParts = $primary.IPAddress -split '\.'
$cidrBase = "$($ipParts[0]).$($ipParts[1]).$($ipParts[2]).0"
$defaultCidr = "$cidrBase/$($primary.PrefixLength)"

Write-Host "Erkanntes Interface:" -ForegroundColor Yellow
Write-Host "   PC-IP:        $($primary.IPAddress)"
Write-Host "   Subnet-Mask:  /$($primary.PrefixLength)"
Write-Host "   Park-LAN:     $defaultCidr"
Write-Host "   Adapter:      $($primary.InterfaceAlias)"
Write-Host ""

# --- Werte interaktiv abfragen ---
$ParkLanCidr = Read-Host "Park-LAN-CIDR (ENTER für Auto-Detect '$defaultCidr')"
if ([string]::IsNullOrWhiteSpace($ParkLanCidr)) { $ParkLanCidr = $defaultCidr }

$Hostname = Read-Host "Hostname für diesen Park-PC (z.B. park01-pc)"
if ([string]::IsNullOrWhiteSpace($Hostname)) {
    Write-Host "ERROR: Hostname ist Pflicht." -ForegroundColor Red
    return
}

# Auth-Key als SecureString — wird beim Tippen NICHT angezeigt
$AuthKeySecure = Read-Host "Tailscale-Auth-Key (tskey-auth-…)" -AsSecureString
$AuthKey = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
    [Runtime.InteropServices.Marshal]::SecureStringToBSTR($AuthKeySecure))

if ([string]::IsNullOrWhiteSpace($AuthKey)) {
    Write-Host "ERROR: Auth-Key ist Pflicht." -ForegroundColor Red
    return
}

Write-Host ""
Write-Host "Werte:" -ForegroundColor Yellow
Write-Host "   Hostname:    $Hostname"
Write-Host "   Park-LAN:    $ParkLanCidr"
Write-Host "   Auth-Key:    $($AuthKey.Substring(0, [Math]::Min(20, $AuthKey.Length)))…(redacted)"
Write-Host ""
$confirm = Read-Host "Korrekt? (j/n)"
if ($confirm -notlike "j*") {
    Write-Host "Abgebrochen." -ForegroundColor Yellow
    return
}

# --- Setup-Skript holen ---
Write-Host ""
Write-Host "[Download] setup-park-pc.ps1 …" -ForegroundColor Cyan

# Hole das Script direkt als Text — KEIN OutFile/Invoke per File, weil
# strict Execution-Policy blockt sonst File-basierte Scripts. Wir laden
# in eine Variable und führen via [scriptblock]::Create + & aus, das
# umgeht die Restricted-Policy ohne Set-ExecutionPolicy zu brauchen.
$setupContent = (Invoke-WebRequest `
    -Uri "https://raw.githubusercontent.com/rduetsch/alarmview-park-bootstrap/main/setup-park-pc.ps1" `
    -UseBasicParsing).Content

# --- Setup ausführen ---
$setupBlock = [scriptblock]::Create($setupContent)
& $setupBlock `
    -Hostname $Hostname `
    -ParkLanCidr $ParkLanCidr `
    -TailscaleAuthKey $AuthKey

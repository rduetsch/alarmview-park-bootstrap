# AlarmView V9 — Park-PC Combined-Setup-Skript (Phase 6.20n)
#
# Macht in einem Aufruf den Park-PC fertig für AlarmView-Monitoring:
#   1. Tailscale installieren (oder updaten)
#   2. IP-Forwarding enablen (Windows-Registry + reboot-required-Flag)
#   3. Tailscale up als Subnet-Router (advertise-routes = Park-LAN)
#   4. windows_exporter MSI installieren
#   5. Windows-Firewall öffnen für Tailscale (port 9182 für windows_exporter,
#      ICMP für Subnet-Routing-Reach-Tests)
#
# Damit ist der Park-PC sowohl die Tailscale-Brücke ins Park-LAN als auch
# selbst ein überwachtes Target. Kein zusätzlicher Mini-Server nötig.
#
# Usage (als Administrator):
#
#   .\setup-park-pc.ps1 `
#       -Hostname "park42-pc" `
#       -ParkLanCidr "10.42.1.0/24" `
#       -TailscaleAuthKey "tskey-auth-kXXXXXXXXX"
#
# Voraussetzungen:
#   - Windows 10/11 oder Server 2019+ (PowerShell 5.1+)
#   - Lokaler Admin-Account
#   - Internet-Zugang
#   - Park-PC ist schon im Park-LAN — diese Box hat die LAN-IP
#   - Auth-Key vorab generiert: https://login.tailscale.com/admin/settings/keys
#     (Reusable=NO, Pre-approved=YES, Tags=tag:park,tag:subnet-router, 90 Tage TTL)

[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [string]$Hostname,

    [Parameter(Mandatory=$true)]
    [string]$ParkLanCidr,

    [Parameter(Mandatory=$true)]
    [string]$TailscaleAuthKey,

    [string]$WindowsExporterVersion = "0.30.6",

    [string]$WindowsExporterCollectors = "cpu,cs,logical_disk,net,os,service,system,memory,diskdrive,tcp,terminal_services",

    [string]$LanCidr = "192.168.1.0/24",
    [string]$TailscaleCidr = "100.64.0.0/10",

    [switch]$DryRun
)

$ErrorActionPreference = "Stop"

function Write-Step { param([string]$msg) Write-Host "==> $msg" -ForegroundColor Cyan }
function Write-Ok   { param([string]$msg) Write-Host "    OK: $msg" -ForegroundColor Green }
function Write-Warn { param([string]$msg) Write-Host "    !! $msg" -ForegroundColor Yellow }

if (-not ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")) {
    throw "Bitte als Administrator ausführen."
}

Write-Host ""
Write-Host "======================================================="
Write-Host "  AlarmView Park-PC Setup"
Write-Host "  Host:        $Hostname"
Write-Host "  Park-LAN:    $ParkLanCidr"
Write-Host "  ws_exporter: v$WindowsExporterVersion"
Write-Host "======================================================="
Write-Host ""

# ============================================================================
# 1. Tailscale installieren
# ============================================================================
Write-Step "[1/5] Tailscale-Client installieren …"

$tailscaleExe = "C:\Program Files\Tailscale\tailscale.exe"
if (Test-Path $tailscaleExe) {
    $existing = & $tailscaleExe version 2>$null | Select-Object -First 1
    Write-Ok "Tailscale schon vorhanden ($existing) — überspringe MSI-Install"
} else {
    if ($DryRun) {
        Write-Ok "DRY-RUN: würde Tailscale via winget installieren"
    } else {
        Write-Host "    winget install --id Tailscale.Tailscale -e --accept-source-agreements --accept-package-agreements"
        winget install --id Tailscale.Tailscale -e --accept-source-agreements --accept-package-agreements --silent
        Start-Sleep -Seconds 5
        if (-not (Test-Path $tailscaleExe)) {
            throw "Tailscale-Install fehlgeschlagen — winget hat $tailscaleExe nicht angelegt"
        }
        Write-Ok "Tailscale installiert"
    }
}

# ============================================================================
# 2. IP-Forwarding enablen (Subnet-Router-Voraussetzung)
# ============================================================================
Write-Step "[2/5] IP-Forwarding für Subnet-Routing aktivieren …"

$regKey = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters"
$current = (Get-ItemProperty -Path $regKey -Name IPEnableRouter -ErrorAction SilentlyContinue).IPEnableRouter

if ($current -eq 1) {
    Write-Ok "IPEnableRouter=1 schon gesetzt — kein Reboot nötig"
} else {
    if ($DryRun) {
        Write-Ok "DRY-RUN: würde IPEnableRouter auf 1 setzen (Reboot-Required)"
    } else {
        Set-ItemProperty -Path $regKey -Name IPEnableRouter -Value 1
        Write-Warn "IPEnableRouter=1 gesetzt — REBOOT NOTWENDIG bevor Subnet-Routing wirklich funktioniert"
        Write-Warn "Skript läuft trotzdem weiter — beim ersten Reboot wird das aktiv"
    }
}

# RemoteAccess-Service starten (zusätzlich zum Reg-Key, wirkt sofort)
$svc = Get-Service -Name RemoteAccess -ErrorAction SilentlyContinue
if ($svc) {
    if ($svc.Status -ne "Running") {
        if (-not $DryRun) {
            Set-Service -Name RemoteAccess -StartupType Automatic
            Start-Service -Name RemoteAccess -ErrorAction SilentlyContinue
        }
        Write-Ok "RemoteAccess-Service auf Auto + gestartet (sofortige Wirkung)"
    } else {
        Write-Ok "RemoteAccess läuft schon"
    }
} else {
    Write-Warn "RemoteAccess-Service nicht vorhanden — auf alten Win-Versionen ggf. Routing-Feature manuell installieren"
}

# ============================================================================
# 3. Tailscale up + Subnet-Routes
# ============================================================================
Write-Step "[3/5] Tailscale up als Subnet-Router …"

if ($DryRun) {
    Write-Ok "DRY-RUN: würde 'tailscale up' mit advertise-routes=$ParkLanCidr aufrufen"
} else {
    # Erstversuch MIT Tags. Wenn ACL die Tags nicht kennt, schlägt das
    # fehl mit Exit-Code != 0 → silent retry ohne Tags damit Park-PC
    # trotzdem im Tailnet landet (Tags sind nice-to-have, Routing ist Pflicht).
    $baseTsArgs = @(
        "up",
        "--auth-key=$TailscaleAuthKey",
        "--hostname=$Hostname",
        "--advertise-routes=$ParkLanCidr",
        "--accept-routes",
        "--unattended",
        "--reset"
    )
    $withTags = $baseTsArgs + "--advertise-tags=tag:park,tag:subnet-router"

    Write-Host "    Try 1: mit Tags …"
    & $tailscaleExe @withTags 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "    Tags nicht in ACL — Retry ohne Tags …" -ForegroundColor Yellow
        & $tailscaleExe @baseTsArgs
        if ($LASTEXITCODE -ne 0) {
            throw "tailscale up fehlgeschlagen (exit=$LASTEXITCODE) — auch ohne Tags"
        }
        Write-Warn "Tags nicht gesetzt — später ACL anpassen + 'tailscale set --advertise-tags=…'"
    }
    Start-Sleep -Seconds 3
    $tsIp = & $tailscaleExe ip --4 2>$null | Select-Object -First 1
    Write-Ok "Tailscale online → Tailscale-IP: $tsIp"
    Write-Warn "WICHTIG: in https://login.tailscale.com/admin/machines"
    Write-Warn "         das neue Gerät '$Hostname' suchen → Edit route settings → "
    Write-Warn "         Subnet $ParkLanCidr GENEHMIGEN (sonst kein Routing!)"
}

# ============================================================================
# 4. windows_exporter MSI
# ============================================================================
Write-Step "[4/5] windows_exporter $WindowsExporterVersion installieren …"

$msiUrl  = "https://github.com/prometheus-community/windows_exporter/releases/download/v$WindowsExporterVersion/windows_exporter-$WindowsExporterVersion-amd64.msi"
$msiDest = "$env:TEMP\windows_exporter-$WindowsExporterVersion-amd64.msi"

# Schon installiert?
$existingSvc = Get-Service -Name windows_exporter -ErrorAction SilentlyContinue
if ($existingSvc) {
    Write-Ok "windows_exporter-Service existiert schon — überspringe MSI-Install"
} else {
    if ($DryRun) {
        Write-Ok "DRY-RUN: würde MSI von $msiUrl ziehen + installieren"
    } else {
        Write-Host "    Downloading $msiUrl …"
        Invoke-WebRequest -Uri $msiUrl -OutFile $msiDest -UseBasicParsing
        Write-Host "    Installing MSI mit Collectors=$WindowsExporterCollectors …"
        $msiArgs = "/i `"$msiDest`" /quiet /norestart LISTEN_PORT=9182 ENABLED_COLLECTORS=$WindowsExporterCollectors"
        $proc = Start-Process msiexec.exe -ArgumentList $msiArgs -Wait -PassThru
        if ($proc.ExitCode -ne 0) {
            throw "msiexec fehlgeschlagen (exit=$($proc.ExitCode))"
        }
        Start-Sleep -Seconds 3
        $svc2 = Get-Service -Name windows_exporter -ErrorAction SilentlyContinue
        if (-not $svc2) {
            throw "windows_exporter-Service nicht angelegt"
        }
        Write-Ok "windows_exporter installiert + Service läuft"
    }
}

# ============================================================================
# 5. Firewall-Regeln
# ============================================================================
Write-Step "[5/5] Windows-Firewall öffnen für AlarmView (LAN+Tailscale-only) …"

$ruleName = "AlarmView windows_exporter (9182)"
$existingRule = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
if ($existingRule) {
    Write-Ok "Firewall-Regel '$ruleName' existiert schon"
} else {
    if ($DryRun) {
        Write-Ok "DRY-RUN: würde Firewall-Regel anlegen für TCP 9182 ← $LanCidr,$TailscaleCidr"
    } else {
        New-NetFirewallRule `
            -DisplayName $ruleName `
            -Description "AlarmView V9 Monitoring — windows_exporter scrape" `
            -Direction Inbound `
            -Action Allow `
            -Protocol TCP `
            -LocalPort 9182 `
            -RemoteAddress "$LanCidr","$TailscaleCidr" `
            -Profile Any `
            | Out-Null
        Write-Ok "Inbound-Regel TCP 9182 angelegt (Source: $LanCidr + $TailscaleCidr)"
    }
}

# ICMP-Regel für ping-Tests vom AlarmView-Host
$icmpRule = "AlarmView ICMP (LAN+Tailscale)"
if (-not (Get-NetFirewallRule -DisplayName $icmpRule -ErrorAction SilentlyContinue)) {
    if (-not $DryRun) {
        New-NetFirewallRule `
            -DisplayName $icmpRule `
            -Direction Inbound `
            -Action Allow `
            -Protocol ICMPv4 `
            -RemoteAddress "$LanCidr","$TailscaleCidr" `
            -Profile Any `
            | Out-Null
        Write-Ok "Inbound ICMPv4 erlaubt (für ping-Tests vom AlarmView-Host)"
    }
}

# ============================================================================
# Health-Report
# ============================================================================
Write-Host ""
Write-Host "======================================================="
Write-Host "  Setup abgeschlossen."
Write-Host "======================================================="
Write-Host ""

if (-not $DryRun) {
    $tsStatus = & $tailscaleExe status 2>$null | Select-Object -First 5
    Write-Host "Tailscale-Status:"
    $tsStatus | ForEach-Object { Write-Host "  $_" }
    Write-Host ""
    Write-Host "windows_exporter-Test (lokaler Self-Check):"
    try {
        $r = Invoke-WebRequest -Uri "http://127.0.0.1:9182/metrics" -UseBasicParsing -TimeoutSec 5
        $line = ($r.Content -split "`n" | Where-Object { $_ -like 'windows_exporter_build_info*' } | Select-Object -First 1)
        Write-Ok "Metrics-Endpoint antwortet — $line"
    } catch {
        Write-Warn "Metrics-Endpoint NICHT erreichbar lokal — Service-Start prüfen"
    }
}

Write-Host ""
Write-Host "Nächste Schritte:"
Write-Host "  1. Tailscale-Admin (https://login.tailscale.com/admin/machines):"
Write-Host "     → '$Hostname' suchen → Edit route settings → '$ParkLanCidr' approven"
Write-Host ""
Write-Host "  2. Vom AlarmView-Host (192.168.1.199) testen:"
Write-Host "     tailscale status | grep $Hostname"
Write-Host "     curl http://`$(tailscale-ip-vom-pc):9182/-/healthy"
Write-Host "     ping `$(eine-IP-aus-$ParkLanCidr)"
Write-Host ""
Write-Host "  3. Wenn IPEnableRouter neu gesetzt wurde: REBOOT des Park-PCs"
Write-Host "     (Subnet-Routing nach LAN braucht das, ohne Reboot funktioniert"
Write-Host "      nur das Scrapen des PCs selbst)"
Write-Host ""
Write-Host "  4. In V9 → Park-Komponente:"
Write-Host "     - tailscale_ip = `$(tailscale ip --4)"
Write-Host "     - tailscale_hostname = $Hostname"
Write-Host "     - network_range = $ParkLanCidr"
Write-Host ""
Write-Host "  5. CSV-Import der Targets:"
Write-Host "     python -m scripts.import_monitoring_targets_csv --csv welle1.csv"

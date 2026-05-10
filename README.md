# alarmview-park-bootstrap

**Public** repo — nur Park-PC-Bootstrap-Skripte für AlarmView V9. Anwendungs-
Code + sensitive Park-Inventar liegen in privaten Repos
(`alarmview-v9` + `alarmview-parks`).

## Auf einem Park-PC

PowerShell **als Administrator**, EINE Zeile, fertig:

```powershell
iex (iwr 'https://raw.githubusercontent.com/rduetsch/alarmview-park-bootstrap/main/start.ps1' -UseBasicParsing).Content
```

Was dann passiert:

1. Banner + Admin-Check
2. Park-LAN-CIDR auto-erkannt vom primären Interface
3. Interaktive Eingabe: Hostname + Tailscale-Auth-Key (SecureString, kein Echo)
4. setup-park-pc.ps1 wird geholt + mit den Werten ausgeführt:
   - Tailscale installieren (winget)
   - IP-Forwarding-Reg-Key + RemoteAccess-Service
   - `tailscale up --advertise-routes=$ParkLanCidr`
   - windows_exporter MSI installieren
   - Windows-Firewall-Regeln (TCP 9182 + ICMP, nur LAN+Tailscale)

## Voraussetzungen am Park-PC

- Windows 10 / 11 / Server 2019+
- Lokaler Admin-Zugang
- Internet-Verbindung
- PowerShell 5.1+
- Tailscale-Auth-Key vom Operator (Format `tskey-auth-…`)
- Park-LAN-CIDR bekannt (oder Skript erkennt automatisch)

## Sicherheit

Die Skripte enthalten **keine Secrets**. Auth-Key wird interaktiv abgefragt
(SecureString, kein Echo) oder als Parameter beim manuellen Aufruf übergeben.

Public-Repo erlaubt anonymen Download via HTTPS — Park-PCs müssen sich
nicht bei GitHub authentifizieren.

## Nicht-PowerShell-Workflow

Falls `iex (iwr …)` blockiert wird (Execution-Policy etc.):

1. Browser → https://raw.githubusercontent.com/rduetsch/alarmview-park-bootstrap/main/start.ps1
2. Strg+S → speichern als `C:\Temp\start.ps1`
3. PowerShell als Admin:
   ```powershell
   cd C:\Temp
   Set-ExecutionPolicy -Scope Process Bypass -Force
   .\start.ps1
   ```

## Repo-Struktur

```
alarmview-park-bootstrap/
├── start.ps1           # Wrapper: holt setup-park-pc.ps1, fragt Werte ab
├── setup-park-pc.ps1   # 5-Phasen-Setup: Tailscale + IP-Forward + windows_exporter + Firewall
└── README.md
```

## Updates

Wenn die Skripte aktualisiert werden, einfach `iex (iwr …)`-Befehl auf dem
Park-PC erneut ausführen — holt die aktuelle Version. Idempotent: existierende
Tailscale-/windows_exporter-Installs werden erkannt und übersprungen.

## Zugehörige Repos

- [`alarmview-v9`](https://github.com/rduetsch/alarmview-v9) — V9-App-Code (private)
- [`alarmview-parks`](https://github.com/rduetsch/alarmview-parks) — Park-Inventar + CSVs (private)

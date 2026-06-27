# pfsense_npm_certbot_run

Automatische Let's-Encrypt-Zertifikatserneuerung über Nginx Proxy Manager (NPM) hinter einer pfSense-Firewall mit aktivem pfBlockerNG.

## Problem

pfBlockerNG blockt eingehenden Traffic auf Port 80, wodurch der certbot im NPM-Container die HTTP-01-Challenge von Let's Encrypt nicht abschliessen kann.

**Verworfene Alternativen:**
- DNS-01-Challenge: kein Zugriff auf alle DNS-Zonen
- IP-Whitelist von Let's Encrypt: IPs wechseln ständig
- pfBlockerNG komplett pausieren: zu invasiv, schaltet gesamten Schutz ab

## Lösung

Zwei Firewall-Pass-Regeln (`LE-CERT-WINDOW-80` und `LE-CERT-WINDOW-443`) sind im Normalbetrieb **disabled** und werden nur dann temporär aktiviert, wenn ein Zertifikat fällig ist. Ein Cron-Job auf der pfSense steuert den Ablauf.

## Ablauf

```
Cron (täglich 03:17)
  └─ cert_renew_window.sh
       ├─ prüft Restlaufzeit der Domains via openssl s_client
       ├─ falls <= THRESHOLD_DAYS (Standard: 30):
       │    ├─ toggle_le_window.php on   → Regeln aktivieren + filter_configure()
       │    ├─ SSH → Docker-Host → certbot renew (im NPM-Container)
       │    ├─ Warteschleife: prüft via openssl, ob Zertifikat erneuert wurde
       │    └─ toggle_le_window.php off  → Regeln deaktivieren (GARANTIERT via trap)
       └─ sonst: sofort beenden, keine Änderung
```

## Beteiligte Systeme

Die folgende Tabelle zeigt Beispielwerte — an die eigene Umgebung anpassen:

| System            | Beispielwert                                      | Anpassen           |
|-------------------|---------------------------------------------------|--------------------|
| Firewall          | pfSense `MY-PFSENSE`, 2.8.0-RELEASE               | Hostname           |
| Docker-Host (LXC) | `MY-DOCKER-HOST`, Ubuntu 24.04, `192.168.1.10`   | Hostname + IP      |
| NPM-Container     | `npm-app-1` (Docker, certbot intern)              | falls abweichend   |
| Firewall-Interface| `YOUR_INTERFACE`                                  | Interface-Name     |
| Geprüfte Domains  | `www.example.com`, `www.example.org`, `cloud.example.org` | eigene Domains |

## Dateien

### `toggle_le_window.php`
Schaltet alle pfSense-Filterregeln mit `LE-CERT-WINDOW` im `descr`-Feld an oder aus.

```sh
/usr/local/bin/php -f /root/scripts/toggle_le_window.php on|off
```

Mechanik: `parse_config()` → `disabled`-Flag setzen/entfernen → `write_config()` → `filter_configure()`.

**Wichtig:** Die Regeln werden anhand des `descr`-Feldes identifiziert. Beschreibungen (`LE-CERT-WINDOW-80`, `LE-CERT-WINDOW-443`) nicht ändern.

### `cert_renew_window.sh`
Orchestrierungs-Script (FreeBSD `/bin/sh`). Konfigurierbare Variablen am Anfang des Scripts:

| Variable          | Standard | Bedeutung                                        |
|-------------------|----------|--------------------------------------------------|
| `DOMAINS`         | —        | Leerzeichen-getrennte Hostnamen zum Prüfen       |
| `THRESHOLD_DAYS`  | `30`     | Erneuerung, wenn Restlaufzeit <= X Tage          |
| `MAX_WAIT_MIN`    | `15`     | Maximale Zeit, die das Fenster offen bleibt      |
| `CHECK_INTERVAL`  | `60`     | Sekunden zwischen Prüfungen in der Warteschleife |

Sicherheitsmechanismen:
- `trap close_window EXIT INT TERM` — Regeln werden **garantiert** geschlossen, auch bei Fehler oder Abbruch
- Lock-Datei `/tmp/cert_renew_window.lock` — verhindert parallele Läufe
- Validierung via `openssl s_client` unabhängig von certbots Rückmeldung

Log: `/var/log/cert_renew_window.log`

## SSH-Zugang pfSense → Docker-Host

Der SSH-Key auf der pfSense (`/root/.ssh/id_ed25519`) ist auf dem Docker-Host eingesperrt:

```
command="docker exec npm-app-1 certbot renew",no-port-forwarding,no-x11-forwarding,no-agent-forwarding,no-pty ssh-ed25519 AAAA... admin@MY-PFSENSE
```

Jeder SSH-Aufruf mit diesem Key führt zwangsweise `certbot renew` aus — keine Shell, kein beliebiger Befehl. Das Script übergibt deshalb nur `"true"` als Kommando.

## Firewall-Regeln einrichten

Die Regeln müssen als **Floating Rules** angelegt werden — nicht als Interface-Rules.

**Warum Floating Rules?** pfBlockerNG regeneriert bei jedem CRON-Lauf (stündlich) seine Interface-Rules und setzt sie dabei an den Anfang zurück. Interface-Rules, die davor lagen, rutschen dadurch unter die pfBlockerNG-Block-Regeln und werden wirkungslos. Floating Rules mit aktiviertem "Quick" werden in pfSense *vor allen Interface-Rules* ausgewertet — pfBlockerNG kann diese Sektion nicht beeinflussen.

Pfad in der pfSense GUI: **Firewall → Rules → Floating**

Für jede Regel auf **Add ↑** klicken und folgende Felder setzen:

**Regel 1 — Port 443**

| Feld               | Wert                                              |
|--------------------|---------------------------------------------------|
| Action             | Pass                                              |
| Disabled           | ✓ (aktiviert lassen — Normalzustand ist disabled) |
| Quick              | ✓ (zwingend — sonst kein "first match wins")      |
| Interface          | YOUR_INTERFACE                                    |
| Direction          | in                                                |
| Address Family     | IPv4                                              |
| Protocol           | TCP                                               |
| Source             | any                                               |
| Destination        | Single host: `192.168.1.10`                       |
| Destination port   | `443`                                             |
| Description        | `LE-CERT-WINDOW-443`                              |

**Regel 2 — Port 80**

| Feld               | Wert                          |
|--------------------|-------------------------------|
| Action             | Pass                          |
| Disabled           | ✓                             |
| Quick              | ✓                             |
| Interface          | YOUR_INTERFACE                |
| Direction          | in                            |
| Address Family     | IPv4                          |
| Protocol           | TCP                           |
| Source             | any                           |
| Destination        | Single host: `192.168.1.10`   |
| Destination port   | `80`                          |
| Description        | `LE-CERT-WINDOW-80`           |

**Kritisch:** Das `toggle_le_window.php`-Script identifiziert die Regeln ausschliesslich über den Substring `LE-CERT-WINDOW` im Beschreibungsfeld. Die Beschreibungen exakt so übernehmen — nie umbenennen. Das Script durchsucht den gesamten `$config['filter']['rule']`-Array und findet Floating Rules dort genauso wie Interface-Rules.

## Deployment

1. Firewall-Regeln anlegen — siehe Abschnitt [Firewall-Regeln einrichten](#firewall-regeln-einrichten) weiter oben.

2. Verzeichnis auf der pfSense anlegen und Scripts kopieren:
   ```sh
   ssh root@pfsense "mkdir -p /root/scripts"
   scp toggle_le_window.php cert_renew_window.sh root@pfsense:/root/scripts/
   ssh root@pfsense "chmod +x /root/scripts/cert_renew_window.sh"
   ```

3. `DOMAINS` in `cert_renew_window.sh` auf die eigenen Hostnamen anpassen. Ebenfalls prüfen: `DOCKER_HOST` (IP des Docker-Hosts) und der Container-Name `npm-app-1` in Schritt 4 — falls der NPM-Container anders heisst, muss er dort angepasst werden.

4. SSH-Key auf der pfSense generieren (ohne Passphrase, damit Cron ihn verwenden kann):
   ```sh
   ssh-keygen -t ed25519 -f /root/.ssh/id_ed25519 -N "" -C "admin@MY-PFSENSE"
   ```
   Public Key anzeigen und kopieren:
   ```sh
   cat /root/.ssh/id_ed25519.pub
   ```
   Auf dem Docker-Host die Datei `authorized_keys` anlegen (falls noch nicht vorhanden) und den Key **mit** der `command=`-Restriction eintragen:
   ```sh
   mkdir -p /root/.ssh && chmod 700 /root/.ssh
   ```
   Dann folgenden Eintrag in `/root/.ssh/authorized_keys` hinzufügen — `ssh-ed25519 AAAA...` durch den kopierten Public Key ersetzen, `npm-app-1` durch den eigenen Container-Namen falls abweichend:
   ```
   command="docker exec npm-app-1 certbot renew",no-port-forwarding,no-x11-forwarding,no-agent-forwarding,no-pty ssh-ed25519 AAAA... admin@MY-PFSENSE
   ```
   ```sh
   chmod 600 /root/.ssh/authorized_keys
   ```
   Verbindung von der pfSense aus einmalig testen (speichert den Host-Key in `known_hosts`, sonst schlägt der Cron-Lauf beim ersten Mal fehl):
   ```sh
   ssh -i /root/.ssh/id_ed25519 root@192.168.1.10 "true"
   ```

5. Cron-Eintrag in der pfSense GUI (Services → Cron, Paket vorher unter System → Package Manager installieren falls nötig):
   ```
   17 3 * * *  root  /bin/sh /root/scripts/cert_renew_window.sh
   ```
   Alternativ direkt in `/etc/crontab` — geht aber bei pfSense-Updates verloren, daher GUI-Paket bevorzugen.

## Testen

In `cert_renew_window.sh` temporär `THRESHOLD_DAYS=120` setzen (damit das Script auch bei langer Restlaufzeit eine Erneuerung auslöst). Dann auf der pfSense manuell ausführen und das Log beobachten:

```sh
/bin/sh /root/scripts/cert_renew_window.sh
tail -f /var/log/cert_renew_window.log
```

Nach dem Test `THRESHOLD_DAYS` wieder auf `30` zurücksetzen.

**Regeln-Status prüfen** — in der pfSense GUI unter **Diagnostics → Command Prompt**, Tab "PHP execute", folgenden Code einfügen und auf "Execute" klicken:

```php
global $config;
parse_config(true);
foreach ($config['filter']['rule'] as $i => $r) {
    if (isset($r['descr']) && strpos($r['descr'], 'LE-CERT-WINDOW') !== false) {
        echo "$i: {$r['descr']} disabled=" . (isset($r['disabled']) ? 'yes' : 'no') . "\n";
    }
}
```

Die Ausgabe zeigt, ob die Regeln gerade `disabled=yes` (Normalzustand) oder `disabled=no` (Fenster offen) sind.

## Hinweise

- Das Script verwendet FreeBSD-`date` — **keine** GNU-date-Syntax verwenden:
  ```sh
  date -j -f "%b %d %T %Y %Z" "Sep 15 12:00:00 2026 GMT" +%s
  ```
- Certbot erneuert ALLE fälligen Zertifikate auf einmal — ein Renew-Lauf reicht für den gesamten NPM.
- Falls Renew-Läufe ungewöhnlich lange dauern: im NPM nach toten/nicht-erreichbaren Zertifikaten suchen und aufräumen.

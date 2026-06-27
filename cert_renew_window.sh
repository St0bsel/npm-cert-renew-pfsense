#!/bin/sh
# Oeffnet temporaer die LE-CERT-WINDOW Firewall-Regeln, stoesst Renew an,
# wartet auf neues Zertifikat, schliesst die Regeln wieder (garantiert).

DOMAINS="www.example.com cloud.example.org"   # <<< ANPASSEN: deine Hostnamen
PORT=443
THRESHOLD_DAYS=30           # Renew-Fenster: erneuern, wenn <= X Tage Restlaufzeit
MAX_WAIT_MIN=15             # max. Zeit, die die Regeln offen bleiben
CHECK_INTERVAL=60           # Sekunden zwischen Pruefungen
TOGGLE="/usr/local/bin/php -f /root/scripts/toggle_le_window.php"
SSH_KEY="/root/.ssh/id_ed25519"
DOCKER_HOST="root@192.168.1.10"
LOG="/var/log/cert_renew_window.log"
LOCK="/tmp/cert_renew_window.lock"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "$LOG"; }

# Restlaufzeit in Tagen fuer einen Host (-1 = nicht erreichbar)
days_left() {
    EXP=$(echo | openssl s_client -servername "$1" -connect "$1:$PORT" 2>/dev/null \
        | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
    [ -z "$EXP" ] && { echo "-1"; return; }
    EXP_TS=$(date -j -f "%b %d %T %Y %Z" "$EXP" +%s 2>/dev/null)
    [ -z "$EXP_TS" ] && { echo "-1"; return; }
    echo $(( (EXP_TS - $(date +%s)) / 86400 ))
}

# Regeln garantiert wieder schliessen, egal wie das Script endet
close_window() {
    log "ACTION: Schliesse Firewall-Fenster"
    $TOGGLE off >> "$LOG" 2>&1
    rm -f "$LOCK"
}

if [ -f "$LOCK" ]; then
    log "WARN: Lock vorhanden - Script laeuft bereits, Abbruch"
    exit 1
fi

# 1. Pruefen, ob ueberhaupt erneuert werden muss
NEED=0
for D in $DOMAINS; do
    DL=$(days_left "$D")
    log "INFO: $D -> $DL Tage Restlaufzeit"
    if [ "$DL" -ge 0 ] && [ "$DL" -le "$THRESHOLD_DAYS" ]; then
        NEED=1
    fi
done

if [ "$NEED" -eq 0 ]; then
    log "INFO: Keine Erneuerung noetig, Ende"
    exit 0
fi

# 2. Fenster oeffnen (mit garantiertem Schliessen)
touch "$LOCK"
trap close_window EXIT INT TERM
log "ACTION: Oeffne Firewall-Fenster"
$TOGGLE on >> "$LOG" 2>&1
sleep 5   # kurz warten, bis Filter-Reload greift

# 3. Renew im NPM anstossen (eingesperrter Key fuehrt zwangsweise certbot renew aus)
log "ACTION: Stosse certbot renew an"
ssh -i "$SSH_KEY" -o StrictHostKeyChecking=accept-new "$DOCKER_HOST" "true" >> "$LOG" 2>&1

# 4. Warten, bis erneuert ODER Timeout
ELAPSED=0
MAX_WAIT_SEC=$(( MAX_WAIT_MIN * 60 ))
while [ "$ELAPSED" -lt "$MAX_WAIT_SEC" ]; do
    sleep "$CHECK_INTERVAL"
    ELAPSED=$(( ELAPSED + CHECK_INTERVAL ))
    STILL_NEED=0
    for D in $DOMAINS; do
        DL=$(days_left "$D")
        if [ "$DL" -ge 0 ] && [ "$DL" -le "$THRESHOLD_DAYS" ]; then
            STILL_NEED=1
        fi
    done
    if [ "$STILL_NEED" -eq 0 ]; then
        log "INFO: Alle Zertifikate erneuert nach ${ELAPSED}s"
        break
    fi
    log "INFO: Warte weiter (${ELAPSED}s)"
done

[ "$ELAPSED" -ge "$MAX_WAIT_SEC" ] && log "WARN: Timeout erreicht, schliesse Fenster trotzdem"

# 5. trap close_window schliesst beim Exit garantiert
exit 0

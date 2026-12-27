#!/usr/bin/env bash
#
# fritz-ticket.sh — Kindersicherungs-Ticket per TR-064 von der FRITZ!Box
# abrufen und die 6-stellige Ticketnummer ausgeben.
#
# Benoetigt ausschließlich: bash, curl, grep (keine weiteren Abhaengigkeiten).
# Lauffaehig unter Termux:  bash fritz-ticket.sh
# (fuer ./fritz-ticket.sh Shebang auf
#  #!/data/data/com.termux/files/usr/bin/bash  anpassen)
#
# Konfiguration ausschließlich ueber Umgebungsvariablen — nichts hardcodiert:
#   FRITZ_HOST   Hostname oder IP der FRITZ!Box      (Default: fritz.box)
#   FRITZ_USER   FRITZ!Box-Benutzer mit App-Rechten  (Pflicht, ausser bei FRITZ_NETRC)
#   FRITZ_PASS   Passwort dieses Benutzers           (Pflicht, ausser bei FRITZ_NETRC)
#
# Alternative Authentifizierung ueber Netrc-Datei:
#   Existiert ~/.fritz-netrc, wird sie automatisch verwendet — ganz ohne
#   Umgebungsvariable. FRITZ_NETRC setzt einen abweichenden Pfad/Dateinamen
#   und hat Vorrang vor der Auto-Erkennung. FRITZ_USER/FRITZ_PASS gelten
#   nur, wenn keine Netrc-Datei gefunden wird.
#   Format:  machine <host>  login <user>  password <pass>
#
# SMS-Versand ist bewusst NICHT Teil dieses Skripts — dafuer gibt es
# das separate Skript fritz-sms.sh, z. B.:
#   bash fritz-ticket.sh 1 | bash fritz-sms.sh '+49151…' --
#   bash fritz-sms.sh '+49151…' 3   (holt + sendet in einem Schritt)
#
# Aufruf:
#   bash fritz-ticket.sh <anzahl>             <anzahl> Tickets abrufen (1-12,
#                                             je eine Nummer pro Zeile)
#   bash fritz-ticket.sh 0                    alle markierten Tickets verwerfen
#                                             (explizites Aufraeumen)
#   bash fritz-ticket.sh --check <nummer>     Ticket-Status abfragen
#   bash fritz-ticket.sh --status <ip>        Host-Status abfragen
#   bash fritz-ticket.sh --extend <ip> --yes  Zeit direkt buchen (mit Bestaetigung)
#   bash fritz-ticket.sh --list               Alle Hosts mit Status auflisten
#   bash fritz-ticket.sh --profile <id>       Hosts nach Filterprofil filtern
#   bash fritz-ticket.sh --whoami             Internen Benutzernamen ermitteln
#                                             (hilft bei HTTP-401-Diagnose, kein Auth noetig)
#   bash fritz-ticket.sh --help               Hilfe anzeigen
# Ohne Argumente wird eine kurze Syntax-Beschreibung ausgegeben.
#
# Exit-Codes: 0 = alle Tickets erhalten (bzw. Hilfe/Aufraeumen),
#             2 = Teilerfolg (714 beim Abruf, Nummern bleiben gueltig),
#             1 = Fehler oder keine Tickets erhalten
# Bei errorCode 714 wird niemals automatisch verworfen — aufgeraumt wird
# nur explizit mit Anzahl 0.
#
# TR-064-Service:  urn:dslforum-org:service:X_AVM-DE_HostFilter:1
# Control-URL:     http://<FRITZ_HOST>:49000/upnp/control/x_hostfilter
# Auth:            HTTP Digest (Benutzer benoetigt App-Rechte / TR-064-Zugriff)
#
# Hinweis: Eine Ticketnummer ist eine zufaellige 6-stellige Zahl und wird im
# Browser auf der Sperrseite der Kindersicherung eingeloest (einmalig
# 45 Minuten Online-Zeit, geraeteuebergreifend gueltig).

set -u

FRITZ_HOST="${FRITZ_HOST:-fritz.box}"
FRITZ_USER="${FRITZ_USER:-}"
FRITZ_PASS="${FRITZ_PASS:-}"
FRITZ_NETRC="${FRITZ_NETRC:-}"

# Netrc-Auto-Erkennung: Existiert ~/.fritz-netrc, wird diese Datei
# automatisch fuer die Authentifizierung verwendet — FRITZ_NETRC muss
# dafuer nicht gesetzt sein. Eine explizit gesetzte Variable FRITZ_NETRC
# hat Vorrang (abweichender Dateiname/Pfad). FRITZ_USER/FRITZ_PASS
# bleiben der Fallback, wenn keine Netrc-Datei gefunden wird.
if [ -z "$FRITZ_NETRC" ] && [ -n "${HOME:-}" ] && [ -f "$HOME/.fritz-netrc" ]; then
    FRITZ_NETRC="$HOME/.fritz-netrc"
    echo "Info: ~/.fritz-netrc automatisch verwendet (FRITZ_NETRC ueberschreibt den Pfad)." >&2
fi

BASE_URL="http://${FRITZ_HOST}:49000"
HOSTFILTER_URL="${BASE_URL}/upnp/control/x_hostfilter"
HOSTFILTER_SVC="urn:dslforum-org:service:X_AVM-DE_HostFilter:1"
LANCONF_URL="${BASE_URL}/upnp/control/lanconfigsecurity"
LANCONF_SVC="urn:dslforum-org:service:LANConfigSecurity:1"
DEVICEINFO_URL="${BASE_URL}/upnp/control/deviceinfo"
DEVICEINFO_SVC="urn:dslforum-org:service:DeviceInfo:1"
HOSTS_URL="${BASE_URL}/upnp/control/hosts"
HOSTS_SVC="urn:dslforum-org:service:Hosts:1"

# ---------------------------------------------------------------------------
# SOAP-Grundgeruest (zum Kopieren fuer weitere Aktionen):
#
# <?xml version="1.0" encoding="utf-8"?>
# <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"
#             s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
#   <s:Body>
#     <u:AKTION_NAME xmlns:u="SERVICE_TYPE">
#       <!-- hier Eingangsparameter, z. B.: -->
#       <!-- <NewIPv4Address>192.168.178.20</NewIPv4Address> -->
#     </u:AKTION_NAME>
#   </s:Body>
# </s:Envelope>
#
# curl-Aufruf dazu (--anyauth, siehe Hinweis in soap_call):
#   curl -sS --anyauth --user "$FRITZ_USER:$FRITZ_PASS" \
#     -H 'Content-Type: text/xml; charset="utf-8"' \
#     -H 'SOAPAction: "SERVICE_TYPE#AKTION_NAME"' \
#     --data-binary "$ENVELOPE" \
#     "http://$FRITZ_HOST:49000/upnp/control/x_hostfilter"
# ---------------------------------------------------------------------------

# soap_call <control-url> <service-type> <action> <inner-xml> [noauth]
# Sendet eine SOAP-Aktion. Setzt die globalen Variablen HTTP_CODE und RESPONSE.
# Bricht bei Transport-/HTTP-Fehlern mit klarer Diagnose ab.
soap_call() {
    local url="$1" svc="$2" action="$3" inner="$4" noauth="${5:-}"
    local envelope result rc

    # SOAP-Envelope zusammenbauen (Standard-Envelope mit s:encodingStyle)
    envelope="<?xml version=\"1.0\" encoding=\"utf-8\"?>
<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">
  <s:Body>
    <u:${action} xmlns:u=\"${svc}\">${inner}</u:${action}>
  </s:Body>
</s:Envelope>"

    if [ "$noauth" = "noauth" ]; then
        result="$(curl -sS --max-time 20 \
            -H 'Content-Type: text/xml; charset="utf-8"' \
            -H "SOAPAction: \"${svc}#${action}\"" \
            --data-binary "$envelope" \
            -w $'\n%{http_code}' \
            "$url")"
    elif [ -n "$FRITZ_NETRC" ]; then
        # Auth via Netrc-Datei (Alternative zu --user)
        result="$(curl -sS --max-time 20 \
            --anyauth --netrc-file "$FRITZ_NETRC" \
            -H 'Content-Type: text/xml; charset="utf-8"' \
            -H "SOAPAction: \"${svc}#${action}\"" \
            --data-binary "$envelope" \
            -w $'\n%{http_code}' \
            "$url")"
    else
        # WICHTIG: --anyauth statt --digest verwenden!
        # curl sendet bei --digest zuerst einen "Probe"-Request mit
        # Content-Length: 0 (ohne Body), um die Auth-Challenge zu erhalten.
        # Die FRITZ!Box antwortet auf den leeren Body mit HTTP 500
        # (SOAP errorCode 502 "XML error") statt 401 — dadurch bricht
        # curl ab, bevor der eigentliche Request mit Body + Digest-Auth
        # gesendet wird. --anyauth sendet den Body sofort mit.
        result="$(curl -sS --max-time 20 \
            --anyauth --user "${FRITZ_USER}:${FRITZ_PASS}" \
            -H 'Content-Type: text/xml; charset="utf-8"' \
            -H "SOAPAction: \"${svc}#${action}\"" \
            --data-binary "$envelope" \
            -w $'\n%{http_code}' \
            "$url")"
    fi
    rc=$?

    if [ "$rc" -ne 0 ]; then
        echo "Fehler: curl-Aufruf fehlgeschlagen (RC=$rc)." >&2
        echo "  FRITZ!Box erreichbar? FRITZ_HOST=$FRITZ_HOST (Port 49000 = TR-064)" >&2
        exit 1
    fi

    HTTP_CODE="${result##*$'\n'}"
    RESPONSE="${result%$'\n'*}"

    case "$HTTP_CODE" in
        200)
            ;;
        401)
            echo "Fehler: HTTP 401 — Authentifizierung abgelehnt." >&2
            echo "Bitte pruefen:" >&2
            if [ -n "$FRITZ_NETRC" ]; then
                echo "  a) Ist die Netrc-Datei korrekt? (verwendet: $FRITZ_NETRC)" >&2
                echo "     Format: machine <host> login <user> password <pass>" >&2
            else
                echo "  a) Sind FRITZ_USER und FRITZ_PASS als Umgebungsvariablen gesetzt?" >&2
                if [ -n "$FRITZ_PASS" ]; then PW_STATE="gesetzt"; else PW_STATE="NICHT gesetzt"; fi
                echo "     Aktuell: FRITZ_USER='${FRITZ_USER}' FRITZ_PASS=${PW_STATE}" >&2
                echo "     Alternativ: FRITZ_NETRC=<pfad> fuer Netrc-Auth verwenden." >&2
            fi
            echo "  b) Ist 'Zugriff fuer Anwendungen zulassen' aktiv?" >&2
            echo "     (FRITZ!Box-Oberflaeche: Heimnetz > Netzwerkeinstellungen)" >&2
            echo "  c) Hat der Benutzer App-Rechte (TR-064), nicht nur Benutzeroberflaeche?" >&2
            echo "     (Heimnetz > Benutzer > Berechtigungen: 'FRITZ!Box App' / Heimnetz-)" >&2
            echo "  d) Ohne Benutzerkonten laesst sich der interne Benutzer so ermitteln:" >&2
            echo "     bash fritz-ticket.sh --whoami" >&2
            echo "     (Action X_AVM-DE_GetCurrentUser am Service LANConfigSecurity," >&2
            echo "      Control-URL /upnp/control/lanconfigsecurity, kein Auth noetig)" >&2
            exit 1
            ;;
        503)
            echo "Fehler: HTTP 503 — Rate-Limit der FRITZ!Box erreicht." >&2
            echo "  Zu viele (unauthentifizierte) Versuche in kurzer Zeit." >&2
            echo "  Bitte ca. 60 Sekunden warten und es erneut versuchen." >&2
            exit 1
            ;;
        *)
            # WICHTIG: Die FRITZ!Box sendet SOAP-Faults mit HTTP 500
            # (z. B. errorCode 714, 402, 501, 880). Antworten, die einen
            # SOAP-Fault enthalten, werden daher NICHT als Transportfehler
            # behandelt, sondern an fault_handling / mark_ticket
            # weitergereicht, damit die Fehlercodes ausgewertet werden koennen.
            if printf '%s' "$RESPONSE" | grep -qE '<[^>]*Fault'; then
                :
            else
                echo "Fehler: HTTP $HTTP_CODE von $url" >&2
                printf '%s\n' "$RESPONSE" | grep -oE '<(errorDescription|errorCode|UPnPError)[^>]*>[^<]*' >&2
                exit 1
            fi
            ;;
    esac
}

# soap_fault_code — liefert den UPnP-errorCode aus RESPONSE (oder leer)
soap_fault_code() {
    printf '%s' "$RESPONSE" | grep -oE -m1 'errorCode>[0-9]+' | grep -oE '[0-9]+'
}

# soap_fault_desc — liefert die errorDescription aus RESPONSE (oder leer)
soap_fault_desc() {
    printf '%s' "$RESPONSE" | grep -oE -m1 'errorDescription>[^<]*' | grep -oE '[^>]+$'
}

# xml_get <tag> — liefert den Textinhalt des ersten <tag>…</tag> aus RESPONSE.
# Funktioniert auch mit Namensraum-Praefixen (z. B. <u:NewTicketID>…).
xml_get() {
    printf '%s' "$RESPONSE" | grep -oE -m1 "[A-Za-z0-9_]*:?${1}>[^<]*" | grep -oE '[^>]+$'
}

# fault_handling — zentrale Auswertung eines SOAP-Faults in RESPONSE.
# Kein Fault: Return 0. Fault: klare Diagnose auf stderr, exit 1.
# errorCode 714 wird NICHT hier behandelt (das macht mark_ticket vorher).
fault_handling() {
    local code desc
    if ! printf '%s' "$RESPONSE" | grep -qE '<[^>]*Fault'; then
        return 0
    fi
    code="$(soap_fault_code)"
    desc="$(soap_fault_desc)"
    case "$code" in
        501)
            echo "Fehler: SOAP errorCode 501 — Aktion nicht verfuegbar." >&2
            echo "  Die FRITZ!Box laeuft vermutlich im IP_Bridged-Modus (Bridge-Modus)," >&2
            echo "  in dem die Kindersicherung / dieser TR-064-Service nicht arbeitet." >&2
            ;;
        880)
            echo "Fehler: SOAP errorCode 880 — Aktion fuer dieses Geraet nicht erlaubt." >&2
            echo "  Moegliche Ursachen: FRITZ!OS-/PLC-Geraet ohne Kindersicherung," >&2
            echo "  oder das Profil hat keinen Zeitplan / kein Budget konfiguriert." >&2
            ;;
        *)
            echo "Fehler: SOAP-Fault${code:+ (errorCode $code)}: ${desc:-unbekannt}" >&2
            ;;
    esac
    exit 1
}

# mark_ticket — ruft MarkTicket und gibt die 6-stellige Ticketnummer auf
# stdout aus. Läuft in der Haupt-Shell (keine Subshell), damit Fehler
# (exit) nicht verschluckt werden.
#
# errorCode 714 (kein unmarkiertes Ticket uebrig): Return 42 — Abbruch
# OHNE DiscardAllTickets. Es wird niemals automatisch verworfen, damit
# andere markierte Tickets nicht verfallen. Aufgeraumt wird nur noch
# explizit mit "bash fritz-ticket.sh 0" (siehe Hauptlogik).
mark_ticket() {
    local ticket code
    soap_call "$HOSTFILTER_URL" "$HOSTFILTER_SVC" "MarkTicket" ""

    # SOAP-Fault auswerten
    if printf '%s' "$RESPONSE" | grep -qE '<[^>]*Fault'; then
        code="$(soap_fault_code)"
        if [ "$code" = "714" ]; then
            return 42
        fi
        fault_handling
    fi

    ticket="$(xml_get NewTicketID)"
    if ! printf '%s' "$ticket" | grep -qE '^[0-9]{6}$'; then
        echo "Fehler: Keine 6-stellige Ticketnummer in der Antwort gefunden." >&2
        printf '%s\n' "$RESPONSE" >&2
        exit 1
    fi
    printf '%s\n' "$ticket"
    return 0
}

# seconds_human <sekunden> — Seconds als "Xh Ym" ausgeben (nur bash-Arithmetik)
seconds_human() {
    local s="$1"
    case "$s" in
        ''|*[!0-9]*) printf '%s' "$s" ;;
        *)   printf '%ss (%dh %02dmin)' "$s" "$((s / 3600))" "$(( (s % 3600) / 60 ))" ;;
    esac
}

usage() {
    cat <<'EOF'
fritz-ticket.sh — Kindersicherungs-Ticket per TR-064 von der FRITZ!Box abrufen

Aufruf:
  bash fritz-ticket.sh <anzahl>              <anzahl> Tickets abrufen (1-12),
                                              je eine Nummer pro Zeile auf stdout
  bash fritz-ticket.sh 0                     alle markierten Tickets verwerfen
                                              (explizites Aufraeumen)
  bash fritz-ticket.sh --check <nummer>       Ticket-Status (unmarked/marked/invalid)
  bash fritz-ticket.sh --status <ip>          Host-Status (HostName, TimeUsed, TimeMax,
                                              WANAccess, TicketValid)
  bash fritz-ticket.sh --extend <ip> --yes    Zeit direkt auf das Geraet buchen
                                              (nur mit --yes, bucht sofort 45 Min!)
  bash fritz-ticket.sh --list                 Alle Hosts mit Kindersicherungs-Status
                                              auflisten (IP, Name, Zeit, Profil)
  bash fritz-ticket.sh --profile <id>         Hosts mit bestimmtem Filterprofil anzeigen
  bash fritz-ticket.sh --whoami               Internen FRITZ!Box-Benutzernamen
                                              ermitteln (ohne Auth, bei HTTP 401 hilfreich)
  bash fritz-ticket.sh --help                 diese Hilfe anzeigen

Ohne Argumente wird diese Syntax-Beschreibung ausgegeben.

Umgebungsvariablen:
  FRITZ_HOST   (Default: fritz.box)
  FRITZ_USER   Benutzername mit App-Rechten
  FRITZ_PASS   Passwort (alternativ: Netrc-Datei verwenden)
  FRITZ_NETRC  Pfad zu Netrc-Datei (Alternative zu FRITZ_USER/FRITZ_PASS)
               Format: machine <host> login <user> password <pass>
               Ohne diese Variable wird ~/.fritz-netrc automatisch
               verwendet, sobald die Datei existiert.

SMS-Versand: separates Skript fritz-sms.sh, z. B.
  bash fritz-ticket.sh 1 | bash fritz-sms.sh '+49151…' --
  bash fritz-sms.sh '+49151…' 3   (holt + sendet in einem Schritt)

Exit-Codes:
  0  alle angefragten Tickets erhalten (bzw. Hilfe/Aufraeumen angezeigt)
  2  Teilerfolg: 714 beim Abruf — einige Nummern wurden
     ausgegeben und bleiben gueltig
  1  Fehler oder keine Tickets erhalten

Bei 714 (keine unmarkierten Tickets uebrig) wird niemals automatisch
verworfen — aufgeraumt wird nur explizit mit "bash fritz-ticket.sh 0".
EOF
}

# usage_err <meldung> — Fehlermeldung + Hilfe auf stderr, Exit 1
usage_err() {
    echo "Fehler: $1" >&2
    usage >&2
    exit 1
}

# ---------------------------------------------------------------------------
# Hauptlogik
# ---------------------------------------------------------------------------

MODE=""
ARG=""
COUNT=""
YES=0

# Ohne Argumente: kurze Syntax-Beschreibung ausgeben
if [ $# -eq 0 ]; then
    usage
    exit 0
fi

while [ $# -gt 0 ]; do
    case "$1" in
        --check)  MODE="check";  ARG="${2:-}"; shift; [ $# -gt 0 ] && shift ;;
        --status) MODE="status"; ARG="${2:-}"; shift; [ $# -gt 0 ] && shift ;;
        --extend) MODE="extend"; ARG="${2:-}"; shift; [ $# -gt 0 ] && shift ;;
        --list)   MODE="list"; shift ;;
        --profile) MODE="profile"; ARG="${2:-}"; shift; [ $# -gt 0 ] && shift ;;
        --yes)    YES=1; shift ;;
        --whoami) MODE="whoami"; shift ;;
        -h|--help) usage; exit 0 ;;
        *[!0-9]*)
            usage_err "Ungueltiges Argument: $1 — erwartet wird eine Anzahl (positive Ganzzahl) oder eine Option (siehe --help)."
            ;;
        *)
            # Reine Ziffern: Anzahl der abzurufenden Tickets
            MODE="ticket"; COUNT="$1"; shift
            ;;
    esac
done

[ -n "$MODE" ] || usage_err "Keine Aktion angegeben (siehe --help)."

# Credential-Check fuer alle Modi ausser whoami (das braucht kein Auth).
# Entweder FRITZ_USER+FRITZ_PASS oder FRITZ_NETRC muessen gesetzt sein.
if [ "$MODE" != "whoami" ]; then
    if [ -z "$FRITZ_NETRC" ] && { [ -z "$FRITZ_USER" ] || [ -z "$FRITZ_PASS" ]; }; then
        echo "Fehler: Authentifizierung nicht konfiguriert." >&2
        echo "  Entweder FRITZ_USER und FRITZ_PASS setzen:" >&2
        echo "    FRITZ_USER=name FRITZ_PASS='passwort' bash fritz-ticket.sh 1" >&2
        echo "  oder eine Netrc-Datei anlegen — ~/.fritz-netrc wird automatisch" >&2
        echo "  verwendet, sobald die Datei existiert:" >&2
        echo "    machine fritz.box / login <user> / password <pass>" >&2
        echo "  Abweichender Dateiname/Pfad: FRITZ_NETRC=<pfad> setzen." >&2
        exit 1
    fi
fi

case "$MODE" in
    whoami)
        # X_AVM-DE_GetCurrentUser am Service LANConfigSecurity — kein Auth noetig.
        # Hilft bei der HTTP-401-Diagnose (Hinweis d).
        soap_call "$LANCONF_URL" "$LANCONF_SVC" "X_AVM-DE_GetCurrentUser" "" "noauth"
        fault_handling
        echo "Interner FRITZ!Box-Benutzer: $(xml_get NewCurrentUser)"
        ;;

    check)
        [ -n "$ARG" ] || usage_err "--check benoetigt eine Ticketnummer."
        # Ticketnummer validieren: muss 6-stellig sein
        if ! printf '%s' "$ARG" | grep -qE '^[0-9]{6}$'; then
            usage_err "Ticketnummer muss 6-stellig sein (uebergeben: '$ARG')."
        fi
        # SOAP-Body (zum Kopieren, Argumentnamen gemaess x_hostfilterSCPD.xml):
        #   <u:GetTicketIDStatus xmlns:u="…X_AVM-DE_HostFilter:1">
        #     <NewTicketID>123456</NewTicketID>
        #   </u:GetTicketIDStatus>
        # Out: NewTicketIDStatus (unmarked|marked|invalid)
        soap_call "$HOSTFILTER_URL" "$HOSTFILTER_SVC" "GetTicketIDStatus" \
            "<NewTicketID>${ARG}</NewTicketID>"
        fault_handling
        # Laut TR-064-Spec ist der Output-Parameter NewTicketIDStatus.
        status="$(xml_get NewTicketIDStatus)"
        if [ -z "$status" ]; then
            echo "Fehler: Parameter NewTicketIDStatus nicht in der Antwort gefunden." >&2
            printf '%s\n' "$RESPONSE" >&2
            exit 1
        fi
        case "$status" in
            unmarked) echo "Ticket $ARG: unmarked (nicht markiert, frei verfuegbar)" ;;
            marked)   echo "Ticket $ARG: marked (markiert/reserviert, einloesbar)" ;;
            invalid)  echo "Ticket $ARG: invalid (ungueltig oder unbekannt)" ;;
            *)        echo "Ticket $ARG: Status '$status'" ;;
        esac
        ;;

    status)
        [ -n "$ARG" ] || usage_err "--status benoetigt eine IP-Adresse."
        # SOAP-Body (zum Kopieren, Argumentnamen gemaess x_hostfilterSCPD.xml):
        #   <u:GetHostEntryByIP xmlns:u="…X_AVM-DE_HostFilter:1">
        #     <NewIPv4Address>192.168.178.20</NewIPv4Address>
        #   </u:GetHostEntryByIP>
        # Out: NewHostName, NewFilterProfileID, NewTimeUsed, NewTimeMax,
        #      NewTicketsInAdvance, NewTicketValid, NewIsTimeShared, NewWANAccess
        soap_call "$HOSTFILTER_URL" "$HOSTFILTER_SVC" "GetHostEntryByIP" \
            "<NewIPv4Address>${ARG}</NewIPv4Address>"
        fault_handling
        echo "Host-Status fuer $ARG:"
        echo "  HostName:         $(xml_get NewHostName)"
        echo "  TimeUsed:         $(seconds_human "$(xml_get NewTimeUsed)")"
        echo "  TimeMax:          $(seconds_human "$(xml_get NewTimeMax)")"
        echo "  WANAccess:        $(xml_get NewWANAccess)"
        echo "  TicketValid:      $(xml_get NewTicketValid)"
        echo "  TicketsInAdvance: $(xml_get NewTicketsInAdvance)"
        echo "  FilterProfileID:  $(xml_get NewFilterProfileID)"
        ;;

    extend)
        [ -n "$ARG" ] || usage_err "--extend benoetigt eine IP-Adresse."
        if [ "$YES" -ne 1 ]; then
            echo "Fehler: --extend bucht sofort Online-Zeit auf das Geraet $ARG." >&2
            echo "  Bitte explizit mit --yes bestaetigen:" >&2
            echo "    bash fritz-ticket.sh --extend $ARG --yes" >&2
            exit 1
        fi
        # SOAP-Body (zum Kopieren, Argumentnamen gemaess x_hostfilterSCPD.xml):
        #   <u:AddTicketTimeToHostEntryByIP xmlns:u="…X_AVM-DE_HostFilter:1">
        #     <NewIPv4Address>192.168.178.20</NewIPv4Address>
        #   </u:AddTicketTimeToHostEntryByIP>
        # Out: NewTimeUsed, NewTimeMax, NewTicketsInAdvance, NewTicketValid
        soap_call "$HOSTFILTER_URL" "$HOSTFILTER_SVC" "AddTicketTimeToHostEntryByIP" \
            "<NewIPv4Address>${ARG}</NewIPv4Address>"
        fault_handling
        echo "Info: Ticket-Zeit wurde dem Geraet $ARG gutgeschrieben."
        echo "  TimeUsed:    $(seconds_human "$(xml_get NewTimeUsed)")"
        echo "  TimeMax:     $(seconds_human "$(xml_get NewTimeMax)")"
        echo "  TicketValid: $(xml_get NewTicketValid)"
        ;;

    list)
        # Alle Hosts auflisten mit Kindersicherungs-Status.
        # Iteriert GetGenericHostEntry (Hosts-Service) ab Index 0, bis ein
        # SOAP-Fault das Listenende signalisiert. Fuer jeden Host mit IP
        # wird GetHostEntryByIP (HostFilter-Service) abgefragt.
        # Sicherheitslimit: max. 254 Eintraege (entspricht /24-Subnetz).
        printf '%-18s %-22s %-14s %-14s %-5s %-5s %s\n' \
            "IP" "HostName" "TimeUsed" "TimeMax" "WAN" "Tick" "Profile"
        i=0
        while [ "$i" -lt 254 ]; do
            soap_call "$HOSTS_URL" "$HOSTS_SVC" "GetGenericHostEntry" \
                "<NewIndex>$i</NewIndex>"
            # SOAP-Fault bei ungueltigem Index = Ende der Liste
            if printf '%s' "$RESPONSE" | grep -qE '<[^>]*Fault'; then
                break
            fi
            ip="$(xml_get NewIPAddress)"
            hostname="$(xml_get NewHostName)"
            active="$(xml_get NewActive)"
            # Nur aktive Hosts mit IP anzeigen
            if [ -n "$ip" ] && [ "$active" = "1" ]; then
                soap_call "$HOSTFILTER_URL" "$HOSTFILTER_SVC" "GetHostEntryByIP" \
                    "<NewIPv4Address>${ip}</NewIPv4Address>"
                if printf '%s' "$RESPONSE" | grep -qE '<[^>]*Fault'; then
                    # Kein HostFilter-Eintrag (z.B. Geraet ohne Kindersicherung)
                    printf '%-18s %-22s %-14s %-14s %-5s %-5s %s\n' \
                        "$ip" "${hostname:-?}" "-" "-" "-" "-" "-"
                else
                    tu="$(xml_get NewTimeUsed)"
                    tm="$(xml_get NewTimeMax)"
                    wan="$(xml_get NewWANAccess)"
                    tv="$(xml_get NewTicketValid)"
                    profile="$(xml_get NewFilterProfileID)"
                    # "filtprof"-Praefix entfernen (z.B. "filtprof7345" -> "7345")
                    profile="${profile#filtprof}"
                    printf '%-18s %-22s %-14s %-14s %-5s %-5s %s\n' \
                        "$ip" "${hostname:-?}" \
                        "$(seconds_human "$tu")" "$(seconds_human "$tm")" \
                        "$wan" "$tv" "$profile"
                fi
            fi
            i=$((i + 1))
        done
        ;;

    profile)
        [ -n "$ARG" ] || usage_err "--profile benoetigt eine Profil-ID."
        # Zeigt alle Hosts, die einem bestimmten Filterprofil zugeordnet sind.
        # Iteriert wie --list ueber alle Hosts und filtert nach Profil-ID.
        found=0
        i=0
        while [ "$i" -lt 254 ]; do
            soap_call "$HOSTS_URL" "$HOSTS_SVC" "GetGenericHostEntry" \
                "<NewIndex>$i</NewIndex>"
            if printf '%s' "$RESPONSE" | grep -qE '<[^>]*Fault'; then
                break
            fi
            ip="$(xml_get NewIPAddress)"
            hostname="$(xml_get NewHostName)"
            active="$(xml_get NewActive)"
            if [ -n "$ip" ] && [ "$active" = "1" ]; then
                soap_call "$HOSTFILTER_URL" "$HOSTFILTER_SVC" "GetHostEntryByIP" \
                    "<NewIPv4Address>${ip}</NewIPv4Address>"
                if ! printf '%s' "$RESPONSE" | grep -qE '<[^>]*Fault'; then
                    profile_id="$(xml_get NewFilterProfileID)"
                    # "filtprof"-Praefix entfernen fuer Vergleich mit numerischer ID
                    profile_id="${profile_id#filtprof}"
                    if [ "$profile_id" = "$ARG" ]; then
                        if [ "$found" -eq 0 ]; then
                            echo "Hosts mit Filterprofil $ARG:"
                            printf '%-18s %-22s %-14s %-14s %-5s %-5s\n' \
                                "IP" "HostName" "TimeUsed" "TimeMax" "WAN" "Tick"
                        fi
                        tu="$(xml_get NewTimeUsed)"
                        tm="$(xml_get NewTimeMax)"
                        wan="$(xml_get NewWANAccess)"
                        tv="$(xml_get NewTicketValid)"
                        printf '%-18s %-22s %-14s %-14s %-5s %-5s\n' \
                            "$ip" "${hostname:-?}" \
                            "$(seconds_human "$tu")" "$(seconds_human "$tm")" \
                            "$wan" "$tv"
                        found=$((found + 1))
                    fi
                fi
            fi
            i=$((i + 1))
        done
        if [ "$found" -eq 0 ]; then
            echo "Keine aktiven Hosts mit Filterprofil $ARG gefunden."
        fi
        ;;

    ticket)
        # Anzahl validieren:
        #   0        = ausdrueckliches Aufraeumen (DiscardAllTickets)
        #   1-12     = so viele Tickets abrufen
        # (10# erzwingt Dezimal-Interpretation, damit fuehrende Nullen
        #  wie "08" nicht als Oktalzahl fehlschlagen)
        COUNT=$((10#$COUNT))
        if [ "$COUNT" -eq 0 ]; then
            # Explizites Aufraeumen: alle markierten Tickets verwerfen.
            # Passiert nur hier, niemals automatisch beim Abruf.
            soap_call "$HOSTFILTER_URL" "$HOSTFILTER_SVC" "DiscardAllTickets" ""
            fault_handling
            echo "Info: Alle markierten Tickets wurden verworfen (DiscardAllTickets)."
            exit 0
        fi
        if [ "$COUNT" -lt 1 ] || [ "$COUNT" -gt 12 ]; then
            usage_err "Anzahl muss 0 (Aufraeumen) oder zwischen 1 und 12 liegen (uebergeben: $COUNT)."
        fi

        # Tickets abrufen — je eine Nummer pro Zeile auf stdout.
        # mark_ticket läuft in der Haupt-Shell: SOAP-Fehler beenden das
        # Skript direkt mit Diagnose (kein Verschlucken in einer Subshell).
        # Bei 714 wird niemals automatisch verworfen.
        issued=0
        while [ "$issued" -lt "$COUNT" ]; do
            mark_ticket
            rc=$?
            if [ "$rc" -eq 42 ]; then
                # 714: abbrechen, nichts verwerfen
                if [ "$issued" -gt 0 ]; then
                    echo "Warnung: Nur $issued von $COUNT Tickets erhalten (errorCode 714 — keine unmarkierten Tickets mehr uebrig)." >&2
                    echo "  Die $issued bereits ausgegebenen Nummern bleiben gueltig." >&2
                    # Teilerfolg: eigener Exit-Code 2
                    # (0 = komplett erhalten, 1 = Fehler / keine erhalten)
                    exit 2
                fi
                echo "Warnung: Kein unmarkiertes Ticket uebrig (errorCode 714) — es wurde nichts verworfen." >&2
                echo "  Zum expliziten Aufraeumen: bash fritz-ticket.sh 0" >&2
                exit 1
            fi
            [ "$rc" -ne 0 ] && exit "$rc"
            issued=$((issued + 1))
        done
        ;;
esac

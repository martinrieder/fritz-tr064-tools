#!/usr/bin/env bash
#
# fritz-sms.sh — SMS-Versand von FRITZ!Box-Ticketnummern via termux-sms-send
#
# Bewusst getrennt von fritz-ticket.sh: Ticket-Abruf (TR-064) und
# SMS-Versand sind zwei unabhängige Skripte, lassen sich aber kombinieren.
# Alle Ticketnummern werden in EINER gemeinsamen SMS versendet — bei
# mehreren Tickets mit Angabe der Anzahl.
#
# Benoetigt: bash, grep, termux-sms-send (Termux-Paket 'termux-api')
# Fuer den Anzahl-Modus zusaetzlich: fritz-ticket.sh im gleichen Verzeichnis
#   sowie FRITZ_USER / FRITZ_PASS oder eine Netrc-Datei in der Umgebung
#   (~/.fritz-netrc wird automatisch verwendet; FRITZ_NETRC fuer
#   abweichende Dateinamen/Pfade).
#
# Aufruf:
#   bash fritz-sms.sh <rufnummer> <ticketnummer>...   Nummern als Argumente
#   bash fritz-sms.sh <rufnummer> <anzahl>            <anzahl> Tickets (1-12)
#                                                     von der Box holen + senden
#   bash fritz-ticket.sh <anzahl> | bash fritz-sms.sh <rufnummer> --
#                                                     Nummern von stdin (Pipe);
#                                                     -- aktiviert stdin explizit
#   bash fritz-sms.sh --help                          Hilfe anzeigen
#   bash fritz-sms.sh                                 interaktiv: Hilfe
#
# Es wird EINE gemeinsame SMS versendet: bei einem Ticket im klassischen
# Format, bei mehreren Tickets als Kurzliste mit Anzahl, z. B.:
#   Deine FRITZ!Box-Tickets (3): 123456, 234567, 345678 (je 45 Min)
# Das Kurzformat haelt auch 12 Tickets (Maximum der Box) unter 160 Zeichen.
#
# Argumente:
#   $1  <rufnummer>   Empfaenger-Rufnummer (Pflicht), z. B. '+4915100000000'
#   $2  optional, eine von drei Formen:
#         --              stdin aktivieren (Ticketnummern von stdin lesen)
#         <zzz…>          6-stellige Zahl = Ticketnummer; weitere 6-stellige
#                         Argumente = weitere Ticketnummern
#         <zahl>          andere Zahl = Anzahl (1-12): so viele Tickets per
#                         fritz-ticket.sh von der Box holen und senden
#
# Exit-Codes:  0 = alle SMS gesendet (bzw. Hilfe angezeigt)
#              2 = Teilerfolg (Ticket-Abruf teilweise)
#              1 = Fehler (Diagnose auf stderr)
#
# Beispiele:
#   bash fritz-sms.sh '+4915100000000' 123456 234567
#   bash fritz-sms.sh '+4915100000000' 3
#   bash fritz-ticket.sh 3 | bash fritz-sms.sh '+4915100000000' --

set -u

usage() {
    cat <<'EOF'
fritz-sms.sh — Ticketnummern per SMS versenden (termux-sms-send)

Aufruf:
  bash fritz-sms.sh <rufnummer> <ticketnummer>...   Nummern als Argumente
  bash fritz-sms.sh <rufnummer> <anzahl>            <anzahl> Tickets (1-12)
                                                    von der Box holen + senden
  bash fritz-ticket.sh <anzahl> | bash fritz-sms.sh <rufnummer> --
                                                    Nummern von stdin (Pipe)
  bash fritz-sms.sh --help                          diese Hilfe anzeigen

Argumente:
  <rufnummer>     Empfaenger-Rufnummer (Pflicht), z. B. '+4915100000000'
  zweites Argument (optional), eine von drei Formen:
    --            stdin aktivieren — Ticketnummern werden von stdin gelesen
    <6-stellig>   Ticketnummer; weitere 6-stellige Argumente = weitere Tickets
    <zahl>        Anzahl (1-12): so viele Tickets per fritz-ticket.sh von der
                  Box holen und senden (braucht FRITZ_USER/FRITZ_PASS oder
                  eine Netrc-Datei — ~/.fritz-netrc automatisch, FRITZ_NETRC
                  fuer abweichende Pfade — sowie fritz-ticket.sh im gleichen
                  Verzeichnis)

Es wird EINE gemeinsame SMS versendet (bei mehreren Tickets mit Anzahl,
Kurzformat: auch 12 Tickets passen in 160 Zeichen). Bei sehr vielen Nummern
gibt es eine Längenwarnung, da der Netzbetreiber den Text dann aufteilt.

Voraussetzung: Termux-Paket 'termux-api' (pkg install termux-api)

Beispiele:
  bash fritz-sms.sh '+4915100000000' 123456 234567
  bash fritz-sms.sh '+4915100000000' 3
  bash fritz-ticket.sh 3 | bash fritz-sms.sh '+4915100000000' --

Exit-Codes: 0 = alle SMS gesendet (bzw. Hilfe),
            2 = Teilerfolg, 1 = Fehler
EOF
}

# ---------------------------------------------------------------------------
# Argumente parsen
# ---------------------------------------------------------------------------

if [ $# -eq 0 ]; then
    if [ -t 0 ]; then
        # Interaktiv ohne Argumente: Hilfe anzeigen
        usage
        exit 0
    fi
    echo "Fehler: Rufnummer als Argument fehlt." >&2
    echo "  Aufruf: bash fritz-sms.sh <rufnummer> [-- | <anzahl> | <ticketnummer>...]" >&2
    exit 1
fi

EMPFAENGER=""
SOURCE=""          # stdin | count | tickets
ANZAHL=""
TICKETS=()

while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --)
            # stdin explizit aktivieren
            if [ -n "$SOURCE" ]; then
                echo "Fehler: '--' nicht mit anderen Ticketquellen kombinieren." >&2
                exit 1
            fi
            SOURCE="stdin"
            shift
            ;;
        *)
            if [ -z "$EMPFAENGER" ]; then
                EMPFAENGER="$1"
                shift
            elif [ -z "$SOURCE" ]; then
                # Zweites positionsbasiertes Argument: Ticketnummer oder Anzahl
                if printf '%s' "$1" | grep -qE '^[0-9]{6}$'; then
                    SOURCE="tickets"
                    TICKETS+=("$1")
                    shift
                elif printf '%s' "$1" | grep -qE '^[0-9]+$'; then
                    SOURCE="count"
                    ANZAHL="$1"
                    shift
                else
                    echo "Fehler: Ungueltiges zweites Argument: '$1'." >&2
                    echo "  Erlaubt: -- (stdin), 6-stellige Ticketnummer oder Anzahl (1-12)." >&2
                    exit 1
                fi
            elif [ "$SOURCE" = "tickets" ]; then
                # Weitere Ticketnummern nur im Ticket-Modus erlaubt
                TICKETS+=("$1")
                shift
            else
                echo "Fehler: Weitere Argumente sind nur bei Ticketnummern erlaubt." >&2
                echo "  (Quelle ist bereits: $SOURCE)" >&2
                exit 1
            fi
            ;;
    esac
done

if [ -z "$EMPFAENGER" ]; then
    echo "Fehler: Rufnummer als Argument fehlt." >&2
    exit 1
fi

if [ -z "$SOURCE" ]; then
    echo "Fehler: Keine Ticketquelle angegeben." >&2
    echo "  Nutze eines von:" >&2
    echo "    bash fritz-sms.sh <rufnummer> --            (Nummern von stdin)" >&2
    echo "    bash fritz-sms.sh <rufnummer> <anzahl>      (1-12 von der Box holen)" >&2
    echo "    bash fritz-sms.sh <rufnummer> <ticketnummer>..." >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Ticketnummern bestimmen
# ---------------------------------------------------------------------------

FETCH_RC=0

case "$SOURCE" in
    stdin)
        if [ -t 0 ]; then
            echo "Fehler: '--' aktiviert stdin, aber stdin ist ein Terminal." >&2
            echo "  Nutze '--' in einer Pipe oder gib Nummern als Argumente an." >&2
            exit 1
        fi
        while IFS= read -r line; do
            [ -n "$line" ] && TICKETS+=("$line")
        done
        ;;

    count)
        # Anzahl validieren und Tickets per fritz-ticket.sh von der Box holen
        ANZAHL=$((10#$ANZAHL))
        if [ "$ANZAHL" -lt 1 ] || [ "$ANZAHL" -gt 12 ]; then
            echo "Fehler: Anzahl muss zwischen 1 und 12 liegen (uebergeben: $ANZAHL)." >&2
            exit 1
        fi

        # fritz-ticket.sh liegt neben diesem Skript
        SELF="${BASH_SOURCE[0]}"
        case "$SELF" in
            */*) SCRIPT_DIR="${SELF%/*}" ;;
            *)   SCRIPT_DIR="." ;;
        esac
        TICKET_SCRIPT="$SCRIPT_DIR/fritz-ticket.sh"
        if [ ! -f "$TICKET_SCRIPT" ]; then
            echo "Fehler: fritz-ticket.sh nicht gefunden (erwartet: $TICKET_SCRIPT)." >&2
            exit 1
        fi

        echo "Info: Hole $ANZAHL Ticket(s) von der FRITZ!Box …" >&2
        # stdout = Nummern (eine pro Zeile), stderr wird direkt durchgereicht,
        # damit Warnungen/Diagnosen von fritz-ticket.sh sichtbar bleiben.
        FETCH_OUTPUT="$(bash "$TICKET_SCRIPT" "$ANZAHL")"
        FETCH_RC=$?
        if [ "$FETCH_RC" -eq 1 ]; then
            echo "Fehler: Ticket-Abruf fehlgeschlagen — es wird nichts gesendet." >&2
            exit 1
        fi
        if [ "$FETCH_RC" -eq 2 ]; then
            echo "Warnung: Ticket-Abruf nur teilweise erfolgreich (siehe oben)." >&2
        fi
        # Nummern aus der Ausgabe sammeln (Here-String: keine Subshell)
        while IFS= read -r line; do
            [ -n "$line" ] && TICKETS+=("$line")
        done <<< "$FETCH_OUTPUT"
        ;;

    tickets)
        # Nummern stehen bereits in TICKETS
        ;;
esac

if [ "${#TICKETS[@]}" -eq 0 ]; then
    echo "Fehler: Keine Ticketnummern uebergeben — es wird nichts gesendet." >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Validieren (ungueltige Nummern werden uebersprungen, nicht abortiert)
# ---------------------------------------------------------------------------

VALID=()
for t in "${TICKETS[@]}"; do
    if printf '%s' "$t" | grep -qE '^[0-9]{6}$'; then
        VALID+=("$t")
    else
        echo "Warnung: '$t' ist keine gueltige 6-stellige Ticketnummer — wird uebersprungen." >&2
    fi
done

if [ "${#VALID[@]}" -eq 0 ]; then
    echo "Fehler: Keine gueltige Ticketnummer dabei — es wird nichts gesendet." >&2
    exit 1
fi

if ! command -v termux-sms-send >/dev/null 2>&1; then
    echo "Fehler: termux-sms-send nicht gefunden." >&2
    echo "  Unter Termux installieren: pkg install termux-api" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Versand: EINE gemeinsame SMS fuer alle Tickets (bei mehreren mit Anzahl)
# termux-sms-send erwartet die Rufnummer ueber die Option -n:
#   termux-sms-send -n <nummer> [text]
# ---------------------------------------------------------------------------

if [ "${#VALID[@]}" -eq 1 ]; then
    TEXT="Dein FRITZ!Box-Kindersicherungs-Ticket: ${VALID[0]} (45 Min Online-Zeit)"
else
    # Nummernliste mit Komma trennen (ohne externe Tools), Anzahl voranstellen.
    # Kurzformat, damit auch 12 Tickets (Maximum der Box) in 160 Zeichen passen:
    #   Deine FRITZ!Box-Tickets (12): 111222, 333444, … (je 45 Min)   = 136 Zeichen
    LIST="$(printf '%s, ' "${VALID[@]}")"
    LIST="${LIST%, }"
    TEXT="Deine FRITZ!Box-Tickets (${#VALID[@]}): $LIST (je 45 Min)"
    if [ "${#TEXT}" -gt 160 ]; then
        echo "Warnung: SMS-Text ist ${#TEXT} Zeichen lang (>160) und wird vom Netzbetreiber ggf. in mehrere SMS aufgeteilt." >&2
    fi
fi

if termux-sms-send -n "$EMPFAENGER" "$TEXT"; then
    echo "Info: 1 SMS mit ${#VALID[@]} Ticket(s) an $EMPFAENGER gesendet." >&2
    if [ "$FETCH_RC" -eq 2 ]; then
        # Teilerfolg beim Abruf (714): Nummern wurden gesendet, aber nicht alle angefragten
        exit 2
    fi
    exit 0
else
    rc=$?
    echo "Fehler: SMS-Versand an $EMPFAENGER fehlgeschlagen (RC=$rc)." >&2
    exit 1
fi

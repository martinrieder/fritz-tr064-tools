successfully downloaded text file (SHA: ad593834fb30770e4854717383b18e92dd8edc8b)
# fritz-ticket.sh & fritz-sms.sh

> **Hinweis:** Alle Beispiele in dieser Datei verwenden fiktive Platzhalter
> (Rufnummern, IP-Adressen, Hostnamen, Ticketnummern, Benutzernamen).
> Reale Zugangsdaten gehören ausschließlich in Umgebungsvariablen oder eine
> Netrc-Datei (siehe `.gitignore`) — niemals ins Repo.

Werkzeug-Set mit zwei bewusst **getrennten** Skripten:

| Datei | Aufgabe |
|---|---|
| `fritz-ticket.sh` | Kindersicherungs-Ticket per **TR-064** von der FRITZ!Box abrufen und die 6-stellige Ticketnummer ausgeben |
| `fritz-sms.sh` | Ticketnummer per **SMS** versenden (`termux-sms-send`, Termux) |

Ticket-Abruf und SMS-Versand laufen in unabhängigen Schritten und lassen
sich über eine Pipe kombinieren:

```bash
bash fritz-ticket.sh 1 | bash fritz-sms.sh '+4915100000000' --
```

Abhängigkeiten: `fritz-ticket.sh` nur **bash, curl, grep**;
`fritz-sms.sh` nur **bash, grep, termux-sms-send**.
Keine Credentials in den Skripten — alles kommt aus Umgebungsvariablen.

## fritz-ticket.sh — Funktionsumfang

| Aufruf | Aktion |
|---|---|
| `bash fritz-ticket.sh <anzahl>` | `MarkTicket` — `<anzahl>` Tickets abrufen (1–12), je eine Nummer pro Zeile auf stdout |
| `bash fritz-ticket.sh 0` | `DiscardAllTickets` — **alle** markierten Tickets verwerfen (explizites Aufräumen) |
| `bash fritz-ticket.sh --check <nummer>` | `GetTicketIDStatus` — Status: `unmarked` / `marked` / `invalid` |
| `bash fritz-ticket.sh --status <ip>` | `GetHostEntryByIP` — HostName, TimeUsed, TimeMax, WANAccess, TicketValid u. a. |
| `bash fritz-ticket.sh --extend <ip> --yes` | `AddTicketTimeToHostEntryByIP` — bucht sofort Zeit (nur mit `--yes`) |
| `bash fritz-ticket.sh --list` | `GetGenericHostEntry` (iterativ) + `GetHostEntryByIP` — alle Hosts mit Kindersicherungs-Status auflisten |
| `bash fritz-ticket.sh --profile <id>` | Wie `--list`, aber nur Hosts mit bestimmtem `FilterProfileID` |
| `bash fritz-ticket.sh --whoami` | `X_AVM-DE_GetCurrentUser` — interner Benutzername (ohne Auth, bei HTTP 401 hilfreich) |
| `bash fritz-ticket.sh --help` | Syntax-Beschreibung anzeigen (exit 0) |

**Ohne Argumente** gibt das Skript eine kurze Syntax-Beschreibung aus (exit 0) —
der Ticket-Abruf erfolgt über die Angabe einer Anzahl (z. B. `bash fritz-ticket.sh 1`).

**Anzahl:** `0` = aufräumen (alle markierten Tickets verwerfen) oder eine
Ganzzahl zwischen 1 und 12 pro Aufruf. Jede Nummer ist 45 Min Online-Zeit
wert — die Obergrenze verhindert, dass ein Tippfehler hunderte Tickets
blockiert.

**SOAP-Fehler 714** (kein unmarkiertes Ticket übrig): Es wird **niemals
automatisch verworfen** — andere markierte Tickets bleiben immer unangetastet.
- Bei Anzahl **1**: Warnung „Kein unmarkiertes Ticket übrig — es wurde
  nichts verworfen" mit Hinweis auf das Aufräumen, Exit 1.
- Bei Anzahl **> 1**: Abbruch mit Meldung „nur x von y Tickets erhalten" —
  die bereits ausgegebenen Nummern bleiben gültig, Exit 2 (Teilerfolg).
- **Aufräumen** geht nur noch explizit: `bash fritz-ticket.sh 0`.

**Exit-Codes:** `0` = alle angefragten Tickets erhalten (bzw. Hilfe angezeigt) ·
`2` = Teilerfolg (714 beim Mehrfach-Abruf, einige Nummern ausgegeben, diese
bleiben gültig) · `1` = Fehler oder keine Tickets erhalten.

### Konfiguration (Umgebungsvariablen)

| Variable | Pflicht | Beschreibung |
|---|---|---|
| `FRITZ_HOST` | optional | Hostname/IP der FRITZ!Box, Default: `fritz.box` |
| `FRITZ_USER` | Pflicht* | Benutzername mit App-Rechten |
| `FRITZ_PASS` | Pflicht* | Passwort |
| `FRITZ_NETRC` | optional | Pfad zu Netrc-Datei — überschreibt die Auto-Erkennung von `~/.fritz-netrc` |

\* Entweder `FRITZ_USER`+`FRITZ_PASS` **oder** `FRITZ_NETRC` muessen gesetzt sein.

### Netrc-Authentifizierung (Alternative)

Statt `FRITZ_USER`/`FRITZ_PASS` als Umgebungsvariablen kann eine Netrc-Datei
verwendet werden. Format der Datei (z. B. `~/.fritz-netrc`):

```
machine fritz.box
login meinbenutzer
password geheim
```

Liegt die Datei unter `~/.fritz-netrc`, wird sie **automatisch verwendet**,
sobald sie existiert — ganz ohne Umgebungsvariable:

```bash
bash fritz-ticket.sh 1
```

Für einen abweichenden Dateinamen oder Pfad setzt man `FRITZ_NETRC`
(dieses hat Vorrang vor der Auto-Erkennung):

```bash
export FRITZ_NETRC=~/.meine-netrc
bash fritz-ticket.sh 1
```

**Reihenfolge der Authentifizierung:** `FRITZ_NETRC` (explizit gesetzt) →
`~/.fritz-netrc` (automatisch, falls die Datei existiert) →
`FRITZ_USER`/`FRITZ_PASS` (Fallback).

Die Datei sollte nur fuer den eigenen Benutzer lesbar sein: `chmod 600 ~/.fritz-netrc`.

### Beispiele

```bash
export FRITZ_USER=meinbenutzer FRITZ_PASS='geheim'

# Ticket abrufen (Nummer erscheint allein auf stdout)
# Bei 714 (keine freien Tickets) wird NICHTS verworfen — andere
# markierte Tickets bleiben gueltig.
bash fritz-ticket.sh 1
# → 456789

# Explizit aufraeumen: alle markierten Tickets verwerfen
bash fritz-ticket.sh 0
# → Info: Alle markierten Tickets wurden verworfen (DiscardAllTickets).

# Mehrere Tickets abrufen (eine Nummer pro Zeile)
bash fritz-ticket.sh 3
# → 456789
#   567890
#   345678

# Ticket-Status prüfen
bash fritz-ticket.sh --check 456789
# → Ticket 456789: marked (markiert/reserviert, einlösbar)

# Gerätestatus abfragen (TimeUsed/TimeMax in Sekunden, zusätzlich als h/min)
bash fritz-ticket.sh --status 192.168.178.20

# Zeit direkt auf ein Gerät buchen (mit Bestätigung)
bash fritz-ticket.sh --extend 192.168.178.20 --yes

# Alle Hosts mit Kindersicherungs-Status auflisten
bash fritz-ticket.sh --list
# → IP              HostName             TimeUsed      TimeMax       WAN   Tick  Profile
#   192.168.178.20    beispiel-tablet          1200s (0h 20min) 2700s (0h 45min) 1     0     2
#   192.168.178.21    beispiel-handy           0s (0h 00min)    2700s (0h 45min) 1     0     2

# Hosts mit bestimmtem Filterprofil anzeigen (numerische ID, ohne "filtprof"-Praefix)
bash fritz-ticket.sh --profile 2
# → Hosts mit Filterprofil 2:
#   IP              HostName             TimeUsed      TimeMax       WAN   Tick
#   192.168.178.20    beispiel-tablet          1200s (0h 20min) 2700s (0h 45min) 1     0

# Internen Benutzernamen ermitteln (Diagnose bei HTTP 401)
bash fritz-ticket.sh --whoami
```

## fritz-sms.sh — SMS-Versand (Termux)

```bash
pkg install termux-api   # stellt termux-sms-send bereit
```

| Aufruf | Verhalten |
|---|---|
| `bash fritz-sms.sh <rufnummer> <ticketnummer>...` | ein oder mehrere Tickets als Argumente |
| `bash fritz-sms.sh <rufnummer> <anzahl>` | `<anzahl>` Tickets (1–12) **selbst von der Box holen** und senden — kein Pipe nötig |
| `bash fritz-ticket.sh <anzahl> \| bash fritz-sms.sh <rufnummer> --` | Ticketnummern von stdin (Pipe); `--` aktiviert stdin explizit |
| `bash fritz-sms.sh --help` | Hilfe anzeigen |
| `bash fritz-sms.sh` (interaktiv) | Hilfe anzeigen |

**Argumente:** `<rufnummer>` (Pflicht, String z. B. `'+4915100000000'`).
Das **zweite Argument** (optional) hat eine von drei Formen:

| Zweites Argument | Bedeutung |
|---|---|
| `--` | stdin aktivieren — alle Zeilen von stdin werden als Ticketnummern gelesen |
| 6-stellige Zahl | Ticketnummer; weitere 6-stellige Argumente = weitere Tickets |
| andere Zahl | **Anzahl** (1–12): so viele Tickets per `fritz-ticket.sh` von der Box holen und senden |

Ohne zweites Argument gibt es einen Fehler mit Hinweis — stdin wird **nur**
mit explizitem `--` gelesen. Es gibt **keine Umgebungsvariable** für die
Rufnummer.

**Anzahl-Modus:** Holt die Tickets selbst über `fritz-ticket.sh` (im
gleichen Verzeichnis) von der Box und sendet sie — ein einziger Befehl
statt Pipe. Voraussetzung: `FRITZ_USER`/`FRITZ_PASS` oder eine Netrc-Datei
(`~/.fritz-netrc` wird automatisch verwendet, `FRITZ_NETRC` für
abweichende Pfade) in der Umgebung.

**Es wird EINE gemeinsame SMS für alle Tickets versendet.** Bei einem
einzelnen Ticket im klassischen Format („Dein FRITZ!Box-…-Ticket: 123456
(45 Min Online-Zeit)"), bei mehreren als Kurzliste **mit Anzahl**:
„Deine FRITZ!Box-Tickets (3): 123456, 234567, 345678 (je 45 Min)".
Das Kurzformat hält auch die maximal 12 verfügbaren Tickets mit 136
Zeichen unter der 160-Zeichen-Grenze einer einzelnen SMS. Bei sehr vielen
Nummern (>160 Zeichen) gibt das Skript eine Längenwarnung aus, da der
Netzbetreiber den Text dann in mehrere SMS-Teile aufteilen würde.
Ungültige Nummern werden mit Warnung übersprungen; die Anzahl in der SMS
bezieht sich auf die gültigen Nummern.

**Exit-Codes von fritz-sms.sh:** `0` = SMS gesendet (bzw. Hilfe) ·
`2` = Teilerfolg (Ticket-Abruf teilweise, SMS trotzdem raus) ·
`1` = Fehler (nichts gesendet).

Das Skript prüft **vor** dem Versand: Rufnummer als Argument vorhanden,
gültige 6-stellige Ticketnummer(n), `termux-sms-send` vorhanden. Fehlende
Voraussetzungen → klare Fehlermeldung auf stderr, Exit 1, es wird nichts
gesendet.

```bash
# Rufnummer und eine Ticketnummer als Argumente
bash fritz-sms.sh '+4915100000000' 123456

# Mehrere Ticketnummern als Argumente
bash fritz-sms.sh '+4915100000000' 123456 234567 345678

# Direkt aus dem Ticket-Abruf heraus (Pipe) — eine gemeinsame SMS
# mit allen Nummern, -- aktiviert stdin explizit
bash fritz-ticket.sh 3 | bash fritz-sms.sh '+4915100000000' --

# Oder in einem Schritt: 3 Tickets von der Box holen und senden
bash fritz-sms.sh '+4915100000000' 3
```

**Bekannte, harmlose Warnung:** Bei dem Versand kann auf stderr
`Unsupported argument type: --el api_server_starttime …` erscheinen. Das
kommt aus dem Zusammenspiel von termux-api (0.60.1) mit dem Android-`am`-
Kommando auf deinem Gerät — das Zeitstempel-Extra lässt sich nicht
anhängen, **der SMS-Versand funktioniert trotzdem** (Exit 0). Ein
`pkg update termux-api` kann das ggf. beheben; ignorieren ist aber auch
in Ordnung.

## Voraussetzungen (FRITZ!Box)

- TR-064-Zugang (Port 49000)
- In der FRITZ!Box-Oberfläche aktiviert: **Heimnetz → Netzwerkeinstellungen →
  „Zugriff für Anwendungen zulassen"**
- Ein FRITZ!Box-Benutzer mit **App-Rechten** (nicht nur Benutzeroberfläche)

## Installation

```bash
chmod +x fritz-ticket.sh fritz-sms.sh
# Unter Termux mit Shebang direkt ausführbar machen:
#   #!/data/data/com.termux/files/usr/bin/bash
```

## Fehlerdiagnose (fritz-ticket.sh)

| Fehler | Bedeutung | Hinweis |
|---|---|---|
| HTTP 401 | Authentifizierung abgelehnt | Skript gibt Checkliste aus: Env-Variablen gesetzt? „Zugriff für Anwendungen zulassen" aktiv? App-Rechte? `--whoami` nutzen |
| HTTP 503 | Rate-Limit | kurz warten (zu viele unauthentifizierte Versuche) |
| SOAP 501 | Aktion nicht verfügbar | Box läuft im IP_Bridged-Modus |
| SOAP 880 | Aktion für Gerät nicht erlaubt | FRITZ!OS-/PLC-Gerät oder Profil ohne Zeitplan/Budget |
| SOAP 714 | kein unmarkiertes Ticket übrig | niemals automatisch verwerfen; Aufräumen nur explizit mit `bash fritz-ticket.sh 0` |
| SOAP 402 | Invalid Args | IP kein bekannter Host-Eintrag |

## Technische Notizen

- **Service:** `urn:dslforum-org:service:X_AVM-DE_HostFilter:1`,
  Control-URL `http://<host>:49000/upnp/control/x_hostfilter`
- **Hosts-Service** (für `--list`/`--profile`): `urn:dslforum-org:service:Hosts:1`,
  Control-URL `http://<host>:49000/upnp/control/hosts` — Action
  `GetGenericHostEntry` (iterativ ab Index 0, bis SOAP-Fault = Listenende)
- **Auth:** HTTP Digest. **Wichtig:** Das Skript nutzt `--anyauth` statt
  `--digest`, weil curl bei `--digest` zuerst einen Probe-Request mit
  `Content-Length: 0` sendet, auf den die FRITZ!Box mit HTTP 500 (XML error)
  statt 401 antwortet — dadurch käme der authentifizierte Request nie zustande.
- **Argumentnamen** wurden gegen die SCPD der Box verifiziert
  (`/x_hostfilterSCPD.xml`): In-Parameter `NewIPv4Address`,
  Ticket-Status-Out-Parameter `NewTicketIDStatus`.
- Die SOAP-Envelope-Blöcke in `fritz-ticket.sh` sind kommentiert und können
  für weitere Aktionen kopiert werden.
- Getestet gegen eine FRITZ!Box mit TR-064-Zugang (Heimnetz).

## Sicherheit

- Credentials ausschließlich über Umgebungsvariablen oder Netrc-Datei, nie in den Skripten.
- Bei Netrc-Nutzung: `chmod 600` auf die Datei setzen (nur eigener Benutzer lesbar).
- `--extend` bucht echte Online-Zeit und ist deshalb hinter `--yes` gesperrt.
- `fritz-sms.sh` versendet nur, wenn alle Prüfungen bestanden sind; der
  eigentliche SMS-Versand wurde nicht automatisiert getestet (würde eine
  echte SMS auslösen).
- Die Ticketnummer ist 45 Minuten Online-Zeit wert — stdout-Ausgabe nicht
  ungeprüft in Logs schreiben.

## Lizenz

[MIT](LICENSE) — Copyright (c) 2026 Martin Rieder

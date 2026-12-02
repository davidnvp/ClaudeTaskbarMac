# ClaudeTaskbarMac

Kleine macOS-Menüleisten-App, die das Claude-5h-Limit und die Wochen-Nutzung in % anzeigt.

## Anzeige-Modi

Umschaltbar im Klick-Menü (Auswahl bleibt gespeichert):

- **Zahlen:** obere Zeile 5h, untere Zeile 7d. Zahl beige unter 33 %, ab 33 % Claude-Orange, danach immer dunkler.
- **Totenkopf-Tacho:** gezeichneter Totenkopf links, rechts ein Tacho-Bogen mit Wassertropfen. Der Bogen füllt sich in Claude-Orange nach dem 5h-Wert.

Das Klick-Menü zeigt außerdem beide Werte mit Reset-Zeit und den Stand der letzten Abfrage.

## Funktionsweise

- Liest das Claude-Code-Login aus dem Schlüsselbund (`Claude Code-credentials`) und fragt `api.anthropic.com/api/oauth/usage` ab. Der Endpunkt ist inoffiziell und kann sich ändern. Beim ersten Start fragt macOS einmal nach Schlüsselbund-Zugriff ("Immer erlauben").
- Abfrage alle 15 Minuten. Bei HTTP 429 (Rate-Limit) pausiert die App mindestens 30 Minuten und behält die letzten Werte.

## Logs

- Datei: `~/Library/Logs/ClaudeUsage/usage.log` (wird bei ca. 1 MB gekürzt).
- Menü → **Logs öffnen** öffnet die Datei.
- Menü → **Deep-Log (Debugging)** schreibt zusätzlich Antwort-Header, Antwort-Body (bis 2000 Zeichen), Token-Ablaufzeit und übersprungene Abrufe. Das Token selbst wird nie geloggt.

## Build

```bash
mkdir -p ClaudeUsage.app/Contents/MacOS
swiftc -O main.swift -o ClaudeUsage.app/Contents/MacOS/ClaudeUsage
cp Info.plist ClaudeUsage.app/Contents/Info.plist
codesign --force --sign - ClaudeUsage.app
open ClaudeUsage.app
```

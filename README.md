# ClaudeTaskbarMac

Kleine macOS-Menüleisten-App, die das Claude-5h-Limit und die Wochen-Nutzung in % anzeigt (obere Zeile 5h, untere Zeile 7d).

- Liest das Claude-Code-Login aus dem Schlüsselbund (`Claude Code-credentials`) und fragt `api.anthropic.com/api/oauth/usage` ab (inoffizieller Endpunkt).
- Zahl beige unter 33 %, ab 33 % Claude-Orange, danach immer dunkler.
- Aktualisiert jede Minute.

## Build

```bash
mkdir -p ClaudeUsage.app/Contents/MacOS
swiftc -O main.swift -o ClaudeUsage.app/Contents/MacOS/ClaudeUsage
cp Info.plist ClaudeUsage.app/Contents/Info.plist
codesign --force --sign - ClaudeUsage.app
open ClaudeUsage.app
```

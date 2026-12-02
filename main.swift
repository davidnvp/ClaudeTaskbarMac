import AppKit
import Foundation

// MARK: - Logging

let logURL: URL = {
    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ClaudeUsage")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("usage.log")
}()
var deepLog: Bool { UserDefaults.standard.bool(forKey: "deepLog") }
let logQueue = DispatchQueue(label: "log")

/// deep = true: nur schreiben, wenn Deep-Log aktiv ist
func log(_ msg: String, deep: Bool = false) {
    if deep && !deepLog { return }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let line = "\(f.string(from: Date())) \(deep ? "[deep] " : "")\(msg)\n"
    logQueue.async {
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? Data(line.utf8).write(to: logURL)
        }
        // Log auf ca. 1 MB begrenzen
        if let a = try? FileManager.default.attributesOfItem(atPath: logURL.path), (a[.size] as? Int ?? 0) > 1_000_000,
           let d = try? Data(contentsOf: logURL) {
            try? d.suffix(500_000).write(to: logURL)
        }
    }
}

// MARK: - Datenabruf

struct Usage {
    var fiveHour: Double
    var sevenDay: Double
    var fiveHourReset: Date?
    var sevenDayReset: Date?
}

enum UsageError: Error { case noToken, http(Int), rateLimited(TimeInterval), parse }

func readToken() throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = Pipe()
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0,
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let oauth = json["claudeAiOauth"] as? [String: Any],
          let token = oauth["accessToken"] as? String else { throw UsageError.noToken }
    if let ms = (oauth["expiresAt"] as? NSNumber)?.doubleValue {
        let exp = Date(timeIntervalSince1970: ms / 1000)
        log("Token-Ablauf: \(exp) (in \(Int(exp.timeIntervalSinceNow / 60)) min), Subscription: \(oauth["subscriptionType"] ?? "?")", deep: true)
    }
    return token
}

func parseDate(_ s: Any?) -> Date? {
    guard let s = s as? String else { return nil }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: s)
}

func fetchUsage(completion: @escaping (Result<Usage, Error>) -> Void) {
    DispatchQueue.global().async {
        do {
            let token = try readToken()
            var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
            req.timeoutInterval = 15
            URLSession.shared.dataTask(with: req) { data, resp, err in
                if let err = err {
                    log("Netzwerkfehler: \(err.localizedDescription)")
                    return completion(.failure(err))
                }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                log("Abruf: HTTP \(code)")
                if deepLog, let h = resp as? HTTPURLResponse {
                    let hdrs = h.allHeaderFields.map { "\($0.key): \($0.value)" }.sorted().joined(separator: " | ")
                    log("Antwort-Header: \(hdrs)", deep: true)
                    let body = String(data: data ?? Data(), encoding: .utf8) ?? "<binär>"
                    log("Antwort-Body: \(body.prefix(2000))", deep: true)
                }
                if code == 429 {
                    let ra = Double((resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 600
                    return completion(.failure(UsageError.rateLimited(max(ra, 1800))))
                }
                guard code == 200, let data = data else { return completion(.failure(UsageError.http(code))) }
                guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return completion(.failure(UsageError.parse))
                }
                let five = j["five_hour"] as? [String: Any]
                let seven = j["seven_day"] as? [String: Any]
                let u = Usage(
                    fiveHour: (five?["utilization"] as? NSNumber)?.doubleValue ?? 0,
                    sevenDay: (seven?["utilization"] as? NSNumber)?.doubleValue ?? 0,
                    fiveHourReset: parseDate(five?["resets_at"]),
                    sevenDayReset: parseDate(seven?["resets_at"]))
                completion(.success(u))
            }.resume()
        } catch {
            completion(.failure(error))
        }
    }
}

// MARK: - Menüleisten-UI

final class AppDelegate: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let fiveItem = NSMenuItem(title: "5h: …", action: nil, keyEquivalent: "")
    let sevenItem = NSMenuItem(title: "Woche: …", action: nil, keyEquivalent: "")
    let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    var timer: Timer?
    var nextFetch = Date.distantPast
    let interval: TimeInterval = 900
    var last: Usage?
    var mode: Int = UserDefaults.standard.integer(forKey: "mode")  // 0 = Zahlen, 1 = Totenkopf
    let modeItems = [NSMenuItem(title: "Anzeige: Zahlen", action: nil, keyEquivalent: ""),
                     NSMenuItem(title: "Anzeige: Totenkopf-Tacho", action: nil, keyEquivalent: "")]

    let deepItem = NSMenuItem(title: "Deep-Log (Debugging)", action: nil, keyEquivalent: "")
    let openLogItem = NSMenuItem(title: "Logs öffnen", action: nil, keyEquivalent: "")

    @objc func toggleDeep() {
        let on = !deepLog
        UserDefaults.standard.set(on, forKey: "deepLog")
        deepItem.state = on ? .on : .off
        log("Deep-Log \(on ? "aktiviert" : "deaktiviert")")
    }

    @objc func openLogs() {
        if !FileManager.default.fileExists(atPath: logURL.path) { log("Log angelegt") }
        logQueue.sync {}
        NSWorkspace.shared.open(logURL)
    }

    func updateIcon() {
        item.button?.image = mode == 0
            ? renderText(five: last?.fiveHour, seven: last?.sevenDay)
            : renderSkull(five: last?.fiveHour, seven: last?.sevenDay)
        for (i, mi) in modeItems.enumerated() { mi.state = i == mode ? .on : .off }
    }

    @objc func setMode(_ sender: NSMenuItem) {
        mode = sender.tag
        UserDefaults.standard.set(mode, forKey: "mode")
        updateIcon()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        menu.addItem(fiveItem)
        menu.addItem(sevenItem)
        menu.addItem(statusLine)
        menu.addItem(.separator())
        for (i, mi) in modeItems.enumerated() {
            mi.tag = i; mi.action = #selector(setMode(_:)); mi.target = self
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        deepItem.action = #selector(toggleDeep); deepItem.target = self
        deepItem.state = deepLog ? .on : .off
        openLogItem.action = #selector(openLogs); openLogItem.target = self
        menu.addItem(deepItem)
        menu.addItem(openLogItem)
        menu.addItem(.separator())
        let r = NSMenuItem(title: "Aktualisieren", action: #selector(refresh), keyEquivalent: "r")
        r.target = self
        menu.addItem(r)
        let q = NSMenuItem(title: "Beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(q)
        item.menu = menu
        log("App gestartet, Deep-Log: \(deepLog ? "an" : "aus")")
        updateIcon()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refresh() }
    }

    @objc func refresh() {
        if Date() < nextFetch {
            let f = DateFormatter(); f.timeStyle = .short
            log("Übersprungen (pausiert bis \(nextFetch))", deep: true)
            statusLine.title = "Pausiert bis \(f.string(from: nextFetch)) (Rate-Limit)"
            return
        }
        nextFetch = Date().addingTimeInterval(interval)
        fetchUsage { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let u):
                    self.last = u
                    self.updateIcon()
                    self.fiveItem.title = "5h-Limit: \(Int(u.fiveHour.rounded()))%" + self.resetText(u.fiveHourReset)
                    self.sevenItem.title = "Woche: \(Int(u.sevenDay.rounded()))%" + self.resetText(u.sevenDayReset)
                    let f = DateFormatter(); f.timeStyle = .short
                    self.statusLine.title = "Stand: \(f.string(from: Date()))"
                case .failure(let e):
                    if case UsageError.rateLimited(let wait) = e {
                        self.nextFetch = Date().addingTimeInterval(wait)
                    }
                    self.updateIcon()   // letzte Werte bleiben stehen
                    self.statusLine.title = "Fehler: \(self.describe(e))"
                }
            }
        }
    }

    func describe(_ e: Error) -> String {
        if let u = e as? UsageError {
            switch u {
            case .noToken: return "Kein Claude-Code-Login im Schlüsselbund"
            case .http(let c): return "HTTP \(c) (ggf. in Claude Code neu einloggen)"
            case .rateLimited: return "Zu viele Anfragen (429), versuche es später erneut"
            case .parse: return "Antwort nicht lesbar"
            }
        }
        return e.localizedDescription
    }

    func resetText(_ d: Date?) -> String {
        guard let d = d else { return "" }
        let s = max(0, Int(d.timeIntervalSinceNow))
        let days = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        if days > 0 { return "  (Reset in \(days)d \(h)h)" }
        if h > 0 { return "  (Reset in \(h)h \(m)m)" }
        return "  (Reset in \(m)m)"
    }

    /// Farbe der Zahl: <33% beige, ab 33% Claude-Orange, danach immer dunkler
    func color(for v: Double) -> NSColor {
        let beige = NSColor(srgbRed: 0.94, green: 0.93, blue: 0.90, alpha: 1)
        if v < 33 { return beige }
        let t = CGFloat(min(1, (v - 33) / 67))
        let (r0, g0, b0): (CGFloat, CGFloat, CGFloat) = (0.85, 0.47, 0.34)
        let (r1, g1, b1): (CGFloat, CGFloat, CGFloat) = (0.50, 0.17, 0.06)
        return NSColor(srgbRed: r0 + (r1 - r0) * t, green: g0 + (g1 - g0) * t, blue: b0 + (b1 - b0) * t, alpha: 1)
    }

    func line(_ label: String, _ v: Double?) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold)
        let beige = NSColor(srgbRed: 0.94, green: 0.93, blue: 0.90, alpha: 1)
        let out = NSMutableAttributedString(string: label + " ", attributes: [.font: font, .foregroundColor: beige])
        let txt = v.map { "\(Int($0.rounded()))%" } ?? "?"
        out.append(NSAttributedString(string: txt, attributes: [.font: font, .foregroundColor: v.map(color) ?? beige]))
        return out
    }

    func renderText(five: Double?, seven: Double?) -> NSImage {
        let t = line("5h", five), b = line("7d", seven)
        let w = ceil(max(t.size().width, b.size().width)) + 2
        let img = NSImage(size: NSSize(width: w, height: 22), flipped: false) { _ in
            t.draw(at: NSPoint(x: 1, y: 11))
            b.draw(at: NSPoint(x: 1, y: 0))
            return true
        }
        img.isTemplate = false
        return img
    }

    func renderSkull(five: Double?, seven: Double?) -> NSImage {
        let beige = NSColor(srgbRed: 0.94, green: 0.93, blue: 0.90, alpha: 1)
        let orange = NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        let pct = CGFloat(min(100, max(0, five ?? 0))) / 100
        let sw: CGFloat = 13.5
        let gx = sw + 3.4 + 11   // Mittelpunkt des Tachos
        let img = NSImage(size: NSSize(width: gx + 12, height: 22), flipped: false) { _ in
            // Totenkopf (gezeichnet), flacher
            let cx = sw / 2
            let sk = NSBezierPath(ovalIn: NSRect(x: cx - 6.25, y: 8, width: 12.5, height: 10.5))
            sk.append(NSBezierPath(roundedRect: NSRect(x: cx - 3.7, y: 3.5, width: 7.4, height: 7), xRadius: 1.6, yRadius: 1.6))
            beige.setFill()
            sk.fill()
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: NSRect(x: cx - 4.3, y: 9.6, width: 3.7, height: 4.0)).fill()
            NSBezierPath(ovalIn: NSRect(x: cx + 0.6, y: 9.6, width: 3.7, height: 4.0)).fill()
            let nose = NSBezierPath()
            nose.move(to: NSPoint(x: cx, y: 8.8))
            nose.line(to: NSPoint(x: cx - 1.2, y: 6.9))
            nose.line(to: NSPoint(x: cx + 1.2, y: 6.9))
            nose.close()
            nose.fill()
            for k in [-1.4, 0.0, 1.4] {
                NSBezierPath(rect: NSRect(x: cx + CGFloat(k) - 0.3, y: 3.5, width: 0.6, height: 2.6)).fill()
            }
            NSGraphicsContext.current?.compositingOperation = .sourceOver

            // Tacho-Bogen (270°, unten offen) wie im Vorbild
            let c = NSPoint(x: gx, y: 11), R: CGFloat = 9.5
            let track = NSBezierPath()
            track.appendArc(withCenter: c, radius: R, startAngle: 225, endAngle: -45, clockwise: true)
            track.lineWidth = 1.8; track.lineCapStyle = .round
            beige.withAlphaComponent(0.35).setStroke()
            track.stroke()
            if pct > 0.005 {
                let prog = NSBezierPath()
                prog.appendArc(withCenter: c, radius: R, startAngle: 225, endAngle: 225 - 270 * pct, clockwise: true)
                prog.lineWidth = 1.8; prog.lineCapStyle = .round
                orange.setStroke()
                prog.stroke()
            }

            // Kleiner, schlanker, massiver Wassertropfen in der Mitte
            let r: CGFloat = 1.9, bottom: CGFloat = 7.0, top: CGFloat = 15.0
            let cy = bottom + r
            let drop = NSBezierPath()
            drop.move(to: NSPoint(x: gx, y: top))
            drop.curve(to: NSPoint(x: gx - r, y: cy), controlPoint1: NSPoint(x: gx - 0.4, y: top - 3), controlPoint2: NSPoint(x: gx - r, y: cy + 2))
            drop.appendArc(withCenter: NSPoint(x: gx, y: cy), radius: r, startAngle: 180, endAngle: 360)
            drop.curve(to: NSPoint(x: gx, y: top), controlPoint1: NSPoint(x: gx + r, y: cy + 2), controlPoint2: NSPoint(x: gx + 0.4, y: top - 3))
            drop.close()
            orange.setFill()
            drop.fill()
            return true
        }
        img.isTemplate = false
        return img
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()

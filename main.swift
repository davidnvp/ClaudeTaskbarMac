import AppKit
import Foundation

// MARK: - Datenabruf

struct Usage {
    var fiveHour: Double
    var sevenDay: Double
    var fiveHourReset: Date?
    var sevenDayReset: Date?
}

enum UsageError: Error { case noToken, http(Int), parse }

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
                if let err = err { return completion(.failure(err)) }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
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

    func applicationDidFinishLaunching(_ n: Notification) {
        menu.addItem(fiveItem)
        menu.addItem(sevenItem)
        menu.addItem(statusLine)
        menu.addItem(.separator())
        let r = NSMenuItem(title: "Aktualisieren", action: #selector(refresh), keyEquivalent: "r")
        r.target = self
        menu.addItem(r)
        let q = NSMenuItem(title: "Beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(q)
        item.menu = menu
        item.button?.image = render(five: nil, seven: nil)
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refresh() }
    }

    @objc func refresh() {
        fetchUsage { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let u):
                    self.item.button?.image = self.render(five: u.fiveHour, seven: u.sevenDay)
                    self.fiveItem.title = "5h-Limit: \(Int(u.fiveHour.rounded()))%" + self.resetText(u.fiveHourReset)
                    self.sevenItem.title = "Woche: \(Int(u.sevenDay.rounded()))%" + self.resetText(u.sevenDayReset)
                    let f = DateFormatter(); f.timeStyle = .short
                    self.statusLine.title = "Stand: \(f.string(from: Date()))"
                case .failure(let e):
                    self.item.button?.image = self.render(five: nil, seven: nil)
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

    func render(five: Double?, seven: Double?) -> NSImage {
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
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()

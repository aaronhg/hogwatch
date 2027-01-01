import AppKit
import ServiceManagement
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let sampler = Sampler()
    private let panel = PanelView()
    private var shown: BarText?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let content = NSMenuItem()
        content.view = panel
        menu.addItem(content)
        menu.delegate = self
        item.menu = menu
        show(Totals())

        sampler.onTotals = { [weak self] in
            self?.show($0)
            self?.panel.totals = $0
            LastReading.save(BarText($0).description)
        }
        sampler.onDetails = { [weak self] in self?.panel.update($0) }
        sampler.onWatching = { [weak self] in self?.panel.watch($0) }
        sampler.onAlerts = { $0.forEach(notify) }
        sampler.start()

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        openAtLogin()
    }

    // Redraw only when the text changed
    private func show(_ totals: Totals) {
        let text = BarText(totals)
        if text != shown {
            shown = text
            item.button?.image = text.image()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        panel.opened()
        sampler.panelOpened()
    }

    func menuDidClose(_ menu: NSMenu) {
        sampler.panelClosed()
        panel.closed()
    }

    /// Always on. If the user turned it off in System Settings the status is .requiresApproval, and that choice stays.
    private func openAtLogin() {
        guard SMAppService.mainApp.status != .enabled, SMAppService.mainApp.status != .requiresApproval else { return }
        do { try SMAppService.mainApp.register() } catch { NSLog("hogwatch: cannot open at login: \(error.localizedDescription)") }
    }
}

private func notify(_ alert: Alert) {
    let content = UNMutableNotificationContent()
    let id: String
    switch alert {
    case .busy(let u):
        id = "busy-\(u.pid)"
        content.title = "\(Identities.displayName(u)) has kept a core busy for \(longDuration(minutes: Settings.busy.minutes))"
        content.body = "PID \(u.pid), running for \(shortAge(u.age))"
    case .steady(let u):
        id = "steady-\(u.pid)"
        content.title = "\(Identities.displayName(u)) has been using CPU for \(longDuration(minutes: Settings.steady.minutes))"
        content.body = String(format: "About %.0f%% of a core. ", u.percent) + "PID \(u.pid), running for \(shortAge(u.age))"
    case .hot(let part, let degrees):
        id = "hot-\(part)"
        content.title = "The \(part) has been hot for \(longDuration(minutes: Settings.heat.minutes))"
        content.body = String(format: "Now around %.0f°", degrees)
    }
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
}

/// The numbers in the menu bar, for --last
private enum LastReading {
    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("dev.aatt.hogwatch")
    private static let file = folder.appendingPathComponent("last")

    static func save(_ text: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? text.write(to: file, atomically: true, encoding: .utf8)
    }

    /// nil if the app has skipped a round: it does not run, or the Mac slept
    static func load() -> String? {
        guard let saved = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
              (0...Settings.menuBarEvery * 1.5).contains(-saved.timeIntervalSinceNow) else { return nil }
        return try? String(contentsOf: file, encoding: .utf8)
    }
}

// --last: print the numbers in the menu bar without taking a new reading, or take one if they are old
if CommandLine.arguments.contains("--last") {
    print(LastReading.load() ?? BarText(Sampler().totalsOnce(seconds: 0.5)).description)
    exit(0)
}

// --dump [seconds]: print one reading in the terminal, without the menu bar item
if let i = CommandLine.arguments.firstIndex(of: "--dump") {
    let seconds = CommandLine.arguments.dropFirst(i + 1).first.flatMap(Double.init) ?? Settings.panelEvery
    let (totals, details, sensors) = Sampler().once(seconds: seconds)
    print(BarText(totals).description)
    print(panelText(panelRows(details)))
    print("Temperature sensors: \(sensors)")
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()

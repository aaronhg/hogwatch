import AppKit

// The look follows Stats.

private func number(_ v: Double?, _ format: String) -> String { v.map { String(format: format, $0) } ?? "—" }

// MARK: - Menu bar

/// Four numbers: CPU % and temperature on top, GPU % and temperature below
struct BarText: Equatable {
    let cpu, cpuTemp, gpu, gpuTemp: String

    init(_ t: Totals) {
        cpu = number(t.cpu, "%.0f%%")
        cpuTemp = number(t.cpuTemp, "%.0f°")
        gpu = number(t.gpu, "%.0f%%")
        gpuTemp = number(t.gpuTemp, "%.0f°")
    }

    var description: String { "CPU \(cpu), \(cpuTemp). GPU \(gpu), \(gpuTemp)." }

    /// A template image, so the system colors it to suit the menu bar.
    /// The width is fixed: neighboring icons stay put when the numbers change.
    func image() -> NSImage {
        let image = NSImage(size: NSSize(width: 60, height: 22), flipped: true) { _ in
            func draw(_ s: String, right: CGFloat, y: CGFloat) {
                let a = NSAttributedString(string: s, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.black])
                a.draw(at: NSPoint(x: right - a.size().width, y: y))
            }
            draw(cpu, right: 29, y: -1)
            draw(cpuTemp, right: 60, y: -1)
            draw(gpu, right: 29, y: 10)
            draw(gpuTemp, right: 60, y: 10)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }
}

// MARK: - Panel

/// A row the user clicked. It keeps its place, and its icon turns into a quit button.
struct Pin {
    let list: Int            // 0 CPU, 1 GPU, 2 watching
    let slot: Int
    let pid: Int32
    let name: String
    let canQuit: Bool
    var asked = false        // quit was requested once; the next click forces it
}

enum Row {
    case section(String)
    case process(list: Int, slot: Int, Usage?)     // nil is an empty row
    case watch(slot: Int, Watch)

    static let processHeight: CGFloat = 22

    var height: CGFloat {
        switch self {
        case .section: return 30
        case .process, .watch: return Self.processHeight
        }
    }
}

/// The number of rows depends only on watchSlots, so the panel keeps its size while it is open
func panelRows(_ d: Details, pin: Pin? = nil, watching: [Watch] = [], watchSlots: Int = 0) -> [Row] {
    func topList(_ list: Int, _ usages: [Usage]) -> [Row] {
        var pinned: Usage?
        if let pin, pin.list == list {
            pinned = usages.first { $0.pid == pin.pid }
                ?? Usage(pid: pin.pid, name: pin.name, age: d.procs[pin.pid]?.age ?? "", percent: 0)
        }
        return arrange(usages, pinned: pinned, slot: pin?.slot ?? 0).enumerated().map { .process(list: list, slot: $0, $1) }
    }
    let window = d.window > 0 ? " · LAST \(Int(d.window.rounded()))S" : ""
    var rows: [Row] = [.section("CPU TOP \(Settings.topRows)\(window)")] + topList(0, d.cpu)
    rows += [.section("GPU TOP \(Settings.topRows)")] + topList(1, d.gpu)
    if watchSlots > 0 { rows.append(.section("WATCHING")) }
    for slot in 0..<watchSlots {
        rows.append(slot < watching.count ? .watch(slot: slot, watching[slot]) : .process(list: 2, slot: slot, nil))
    }
    return rows
}

private func percentText(_ u: Usage) -> String { String(format: u.percent < 1000 ? "%.1f%%" : "%.0f%%", u.percent) }

/// Plain text, for --dump and accessibility
func panelText(_ rows: [Row]) -> String {
    rows.compactMap { row in
        switch row {
        case .section(let s): return "— \(s) —"
        case .watch(_, let w): return "\(w.status)\t\(w.name)\t\(w.detail)"
        case .process(_, _, let u): return u.map { "\(percentText($0))\t\($0.name)\t\($0.pid) · \(shortAge($0.age))" }
        }
    }.joined(separator: "\n")
}

/// Draws all rows itself instead of holding dozens of subviews
final class PanelView: NSView {
    private static let width: CGFloat = 290
    private static let margin: CGFloat = 14
    private static let header: CGFloat = 70
    private static let ring: CGFloat = 40
    private static let percentWidth: CGFloat = 52
    private static let statusWidth: CGFloat = 80
    private static let notifiedWidth: CGFloat = 56      // leaves more room for the name, next to a longer detail
    private var rows: [Row] = []
    private let identities = Identities()
    private var details = Details()
    private var watching: [Watch] = []
    private var watchSlots = 0
    private var isOpen = false
    var totals = Totals() { didSet { contentChanged() } }
    private var picture: NSImage?  // the drawn panel, until its content changes
    private var pin: Pin?
    private var copied: String?    // the temperature row that was clicked last
    private var hovered: Int?      // index into rows
    var pasteboard = NSPasteboard.general
    private let highlight = Highlight()

    init() {
        super.init(frame: .zero)
        fitWatching()
        addButton("chart.bar.fill", size: Settings.activityMonitorIcon, "Open Activity Monitor", x: Self.margin - 4, #selector(activityMonitor))
        addButton("power", size: Settings.quitIcon, "Quit hogwatch", x: Self.width - Self.margin - 20, #selector(quit))
        addSubview(highlight)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var allowsVibrancy: Bool { true }
    override func accessibilityValue() -> Any? { BarText(totals).description + "\n" + panelText(rows) }

    private func addButton(_ symbol: String, size: CGFloat, _ label: String, x: CGFloat, _ action: Selector) {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)!
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))!
        let button = NSButton(image: image, target: self, action: action)
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = label
        button.frame = NSRect(x: x, y: 2, width: 24, height: 24)
        addSubview(button)
    }

    @objc private func activityMonitor() {
        enclosingMenuItem?.menu?.cancelTracking()
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }

    @objc private func quit() { NSApp.terminate(nil) }

    func update(_ d: Details) {
        details = d
        // Gone, or its PID now belongs to another process
        if let p = pin, d.procs[p.pid]?.name != p.name { pin = nil }
        refresh()
    }

    /// What is on its way to a notification. A new number of rows waits until the panel is closed.
    func watch(_ list: [Watch]) {
        watching = list
        if isOpen { refresh() } else { fitWatching() }
    }

    private func fitWatching() {
        watchSlots = watching.count
        refresh()
        setFrameSize(NSSize(width: Self.width, height: rows.reduce(Self.header + 6) { $0 + $1.height }))
    }

    private func refresh() {
        // Leave out processes that ended since the last check
        let alive = watching.filter { w in
            guard isOpen, let u = w.usage, !details.procs.isEmpty else { return true }
            return details.procs[u.pid]?.name == u.name
        }
        if let p = pin, p.list == 2, !alive.prefix(watchSlots).contains(where: { $0.usage?.pid == p.pid }) { pin = nil }
        rows = panelRows(details, pin: pin, watching: alive, watchSlots: watchSlots)
        contentChanged()
        if let hovered, case .process(_, _, nil) = rows[hovered] { hover(nil) }
    }

    // MARK: Mouse

    /// watch is nil in the top lists, usage is nil for a temperature
    private typealias Hit = (index: Int, y: CGFloat, list: Int, slot: Int, usage: Usage?, watch: Watch?)

    /// The row at a point that reacts to a click, with its index and top edge
    private func row(at point: NSPoint) -> Hit? {
        var y = Self.header
        for (i, row) in rows.enumerated() {
            if point.y >= y, point.y < y + row.height {
                guard bounds.contains(point) else { return nil }
                switch row {
                case .process(let list, let slot, let usage?): return (i, y, list, slot, usage, nil)
                case .watch(let slot, let w): return (i, y, 2, slot, w.usage, w)
                default: return nil
                }
            }
            y += row.height
        }
        return nil
    }

    private func iconRect(_ y: CGFloat) -> NSRect {
        NSRect(x: Self.margin, y: y + (Row.processHeight - 16) / 2, width: 16, height: 16)
    }

    override func mouseMoved(with event: NSEvent) { hover(row(at: convert(event.locationInWindow, from: nil))) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { hover(nil) }

    /// Only moves the highlight. Redrawing the panel on every row the pointer crosses costs far more.
    private func hover(_ hit: Hit?) {
        guard hit?.index != hovered else { return }
        hovered = hit?.index
        highlight.isHidden = hit == nil
        if let hit { highlight.frame = highlightRect(hit.y) }
    }

    private func highlightRect(_ y: CGFloat) -> NSRect {
        NSRect(x: Self.margin - 6, y: y, width: Self.width - 2 * Self.margin + 12, height: Row.processHeight)
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // Only the first click of a double click counts: the second one would land on the new quit button
        guard event.clickCount == 1, let hit = row(at: point) else { return }
        guard let usage = hit.usage else {       // a temperature: nothing to pin or quit
            hit.watch.map(copy)
            pin = nil
            copied = hit.watch?.name
            return refresh()
        }
        copied = nil
        if let p = pin, p.list == hit.list, p.pid == usage.pid {
            if p.canQuit, iconRect(hit.y).insetBy(dx: -3, dy: -3).contains(point) {
                quitProcess(p.pid, force: p.asked)
                pin?.asked = true
            } else {
                pin = nil
            }
        } else {
            // Signal 0 only checks whether we are allowed to signal it
            pin = Pin(list: hit.list, slot: hit.slot, pid: usage.pid, name: usage.name, canQuit: kill(usage.pid, 0) == 0)
            hit.watch.map(copy)
        }
        refresh()
    }

    /// Leaves out the arguments of the process, because they can hold passwords
    private func copy(_ w: Watch) {
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "yyyy-MM-dd HH:mm"
        let text = report(w, app: w.usage.map(Identities.displayName), path: w.usage.flatMap { Identities.executablePath($0.pid) },
                          latest: w.usage.flatMap { details.procs[$0.pid] }, now: w.name == "CPU TEMP" ? totals.cpuTemp : totals.gpuTemp,
                          cpu: details.cpu, gpu: details.gpu, window: details.window,
                          system: "macOS \(ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: "Version ", with: "")), \(time.string(from: Date()))")
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func opened() {
        details.procs = [:]      // from the last time it was open
        isOpen = true
    }

    func closed() {
        isOpen = false
        identities.forget()
        pin = nil
        copied = nil
        hover(nil)
        fitWatching()
    }

    private func contentChanged() {
        picture = nil
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        contentChanged()
    }

    /// NSMenu asks its item views to redraw on every mouse move, so this has to be cheap:
    /// it puts up the finished picture and draws the content again only after a change.
    override func draw(_ dirtyRect: NSRect) {
        let image = picture ?? NSImage(size: bounds.size, flipped: true) { [unowned self] _ in
            drawContent()
            return true
        }
        image.cacheMode = .always
        picture = image
        image.draw(in: bounds)
    }

    private func drawContent() {
        drawGauges()
        var y = Self.header
        for row in rows {
            draw(row, y)
            y += row.height
        }
    }

    /// The four menu bar numbers in the same order, each as a ring from 0 to 100
    private func drawGauges() {
        let bar = BarText(totals)
        let gauges = [("CPU", totals.cpu, bar.cpu), ("CPU TEMP", totals.cpuTemp, bar.cpuTemp),
                      ("GPU", totals.gpu, bar.gpu), ("GPU TEMP", totals.gpuTemp, bar.gpuTemp)]
        let line: CGFloat = 4, pitch: CGFloat = 54
        for (i, (label, value, number)) in gauges.enumerated() {
            let center = NSPoint(x: Self.width / 2 + (CGFloat(i) - 1.5) * pitch, y: 8 + Self.ring / 2)
            func arc(_ share: Double, _ color: NSColor) {
                let path = NSBezierPath()
                // Flipped view: angles run clockwise, so -90 is the top
                path.appendArc(withCenter: center, radius: (Self.ring - line) / 2, startAngle: -90, endAngle: -90 + 360 * share)
                path.lineWidth = line
                path.lineCapStyle = .round
                color.setStroke()
                path.stroke()
            }
            arc(1, .quaternaryLabelColor)
            if let v = value, v >= 1 {
                arc(min(v, 100) / 100, v >= Settings.redFrom ? .systemRed : v >= Settings.orangeFrom ? .systemOrange : .systemBlue)
            }
            let number = text(number, 10, .medium, .labelColor)
            number.draw(at: NSPoint(x: center.x - number.size().width / 2, y: center.y - number.size().height / 2))
            let label = text(label, 9, .medium, .secondaryLabelColor)
            label.draw(at: NSPoint(x: center.x - label.size().width / 2, y: 8 + Self.ring + 4))
        }
    }

    private func text(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, kern: CGFloat = 0) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: s, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: color, .paragraphStyle: style, .kern: kern])
    }

    private func draw(_ row: Row, _ y: CGFloat) {
        let left = Self.margin
        switch row {
        case .section(let s):
            let a = text(s, 10, .semibold, .tertiaryLabelColor, kern: 1)
            let x = (Self.width - a.size().width) / 2
            a.draw(at: NSPoint(x: x, y: y + (row.height - a.size().height) / 2))
            NSColor.separatorColor.setFill()
            NSRect(x: left, y: y + row.height / 2, width: x - 8 - left, height: 1).fill()
            NSRect(x: Self.width - x + 8, y: y + row.height / 2, width: x - 8 - left, height: 1).fill()
        case .process(let list, _, let usage):
            guard let usage else { return }
            drawItem(usage, list: list, y, detail: shortAge(usage.age), value: percentText(usage), valueWidth: Self.percentWidth)
        case .watch(_, let w):
            if let usage = w.usage {
                drawItem(usage, list: 2, y, detail: w.detail, value: w.status, valueWidth: w.notified ? Self.notifiedWidth : Self.statusWidth)
            } else {
                drawSymbol("thermometer.medium", .secondaryLabelColor, y)
                drawTexts(w.name, detail: copied == w.name ? "Copied" : w.detail, value: w.status, valueWidth: w.notified ? Self.notifiedWidth : Self.statusWidth, y)
            }
        }
    }

    private func drawItem(_ usage: Usage, list: Int, _ y: CGFloat, detail: String, value: String, valueWidth: CGFloat) {
        let pin = self.pin.flatMap { $0.list == list && $0.pid == usage.pid ? $0 : nil }
        if pin != nil {
            NSColor.labelColor.withAlphaComponent(0.1).setFill()
            NSBezierPath(roundedRect: highlightRect(y), xRadius: 5, yRadius: 5).fill()
        }
        let identity = identities.identity(of: usage)
        if let pin, pin.canQuit {
            drawSymbol("xmark", pin.asked ? .systemRed : .labelColor, y)
        } else {
            identity.icon.draw(in: iconRect(y))
        }
        drawTexts(identity.name, detail: pin.map { $0.asked ? "Quitting…" : (list == 2 ? "Copied · " : "") + "PID \($0.pid)" } ?? detail,
                  value: value, valueWidth: valueWidth, y)
    }

    private func drawSymbol(_ name: String, _ color: NSColor, _ y: CGFloat) {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(
            .init(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [color])))!
        let r = iconRect(y)
        image.draw(in: NSRect(x: r.midX - image.size.width / 2, y: r.midY - image.size.height / 2,
                              width: image.size.width, height: image.size.height))
    }

    private func drawTexts(_ name: String, detail: String, value: String, valueWidth: CGFloat, _ y: CGFloat) {
        let left = Self.margin + 22, right = Self.width - Self.margin
        func centerY(_ a: NSAttributedString) -> CGFloat { y + (Row.processHeight - a.size().height) / 2 }
        func drawRight(_ a: NSAttributedString, _ x: CGFloat) { a.draw(at: NSPoint(x: x - a.size().width, y: centerY(a))) }
        drawRight(text(value, 12, .regular, .labelColor), right)
        let detail = text(detail, 11, .regular, .secondaryLabelColor)
        drawRight(detail, right - valueWidth)
        let name = text(name, 12, .regular, .labelColor)
        // A long name gives way to the text on its right
        name.draw(with: NSRect(x: left, y: centerY(name), width: right - valueWidth - detail.size().width - 8 - left,
                               height: name.size().height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// The light background under the pointer. It lets clicks through to the panel.
private final class Highlight: NSBox {
    init() {
        super.init(frame: .zero)
        boxType = .custom
        borderWidth = 0
        cornerRadius = 5
        fillColor = .labelColor.withAlphaComponent(0.05)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Asks politely first, so an app can offer to save; force cannot be refused
private func quitProcess(_ pid: Int32, force: Bool) {
    if !force, let app = NSRunningApplication(processIdentifier: pid), app.terminate() { return }
    kill(pid, force ? SIGKILL : SIGTERM)
}

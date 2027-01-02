import Foundation

// Pure calculations, no system calls. Covered by test.swift.

struct ProcSample {
    let name: String
    let age: String       // etime from ps, such as 02-05:32:36
    let cpuSeconds: Double
}

struct Usage {
    let pid: Int32
    let name: String
    let age: String
    let percent: Double   // 100 = one core (CPU) or the whole GPU
}

/// ps times: 289:00.73, 1:02:03, 02-05:32:36
func parseTime(_ text: Substring) -> Double? {
    var days = 0.0
    var rest = text
    if let dash = text.firstIndex(of: "-") {
        guard let d = Double(text[..<dash]) else { return nil }
        days = d
        rest = text[text.index(after: dash)...]
    }
    var seconds = 0.0
    for part in rest.split(separator: ":", omittingEmptySubsequences: false) {
        guard let value = Double(part) else { return nil }
        seconds = seconds * 60 + value
    }
    return days * 86400 + seconds
}

/// Parses `ps -Aceo pid=,etime=,time=,comm=`
func parsePS(_ text: String) -> [Int32: ProcSample] {
    var result: [Int32: ProcSample] = [:]
    for line in text.split(separator: "\n") {
        let f = line.split(separator: " ", maxSplits: 3)
        guard f.count == 4, let pid = Int32(f[0]), let cpu = parseTime(f[2]) else { continue }
        result[pid] = ProcSample(name: f[3].trimmingCharacters(in: .whitespaces), age: String(f[1]), cpuSeconds: cpu)
    }
    return result
}

/// Average share of a core each process used between two samples.
/// A process missing from the first sample, or a reused PID (its time went down), counts from 0.
func cpuUsage(from old: [Int32: ProcSample], to new: [Int32: ProcSample], seconds: Double) -> [Usage] {
    guard seconds > 0 else { return [] }
    return new.compactMap { pid, now in
        var base = 0.0
        if let before = old[pid], before.cpuSeconds <= now.cpuSeconds { base = before.cpuSeconds }
        let percent = (now.cpuSeconds - base) / seconds * 100
        return percent > 0 ? Usage(pid: pid, name: now.name, age: now.age, percent: percent) : nil
    }
}

struct GPUClient {
    let pid: Int32
    let nanoseconds: UInt64
}

/// A process can hold several GPU clients, so match clients by id and then add them up per process.
func gpuUsage(from old: [UInt64: GPUClient], to new: [UInt64: GPUClient], seconds: Double,
              procs: [Int32: ProcSample]) -> [Usage] {
    guard seconds > 0 else { return [] }
    var total: [Int32: UInt64] = [:]
    for (id, now) in new {
        guard let before = old[id], before.pid == now.pid, now.nanoseconds > before.nanoseconds else { continue }
        total[now.pid, default: 0] += now.nanoseconds - before.nanoseconds
    }
    return total.map { pid, ns in
        Usage(pid: pid, name: procs[pid]?.name ?? "PID \(pid)", age: procs[pid]?.age ?? "",
              percent: Double(ns) / 1e9 / seconds * 100)
    }
}

/// The sensors of a core that is switched off report exactly 40, or something below 10 (seen on an M4 Pro).
/// Stats counts the 40, so it shows 40° whenever the large cores are idle.
func hottest(_ temperatures: [Double]) -> Double? {
    temperatures.filter { (10...120).contains($0) && $0 != 40 }.max()
}

func top(_ list: [Usage], _ count: Int = Settings.topRows, atLeast: Double = Settings.topAtLeast) -> [Usage] {
    Array(list.filter { $0.percent >= atLeast }
        .sorted { $0.percent != $1.percent ? $0.percent > $1.percent : $0.pid < $1.pid }
        .prefix(count))
}

/// The rows of one list. A pinned process stays in its slot and the others flow around it; nil is an empty row.
func arrange(_ list: [Usage], pinned: Usage? = nil, slot: Int = 0, count: Int = Settings.topRows) -> [Usage?] {
    var rows: [Usage?] = top(list.filter { $0.pid != pinned?.pid }, pinned == nil ? count : count - 1)
    if let pinned {
        while rows.count < slot { rows.append(nil) }
        rows.insert(pinned, at: slot)
    }
    while rows.count < count { rows.append(nil) }
    return rows
}

/// /Applications/A.app/Contents/Helpers/B.app/Contents/MacOS/B → /Applications/A.app
func outermostApp(_ path: String) -> String? {
    path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" }
}

// MARK: - Alerts

struct Rule {
    let atLeast: Double
    let minutes: Double
    var seconds: Double { minutes * 60 }
}

/// Reports a key once its value has stayed at or above the threshold for long enough.
/// It reports the same key again only after the value dropped in between.
struct StretchTracker {
    let rule: Rule
    private(set) var lasted: [Int32: Double] = [:]
    private(set) var reported: Set<Int32> = []

    init(_ rule: Rule) { self.rule = rule }

    /// values: the average of each key over the last `seconds`. A missing key counts as a drop.
    mutating func add(_ values: [Int32: Double], seconds: Double) -> Set<Int32> {
        lasted = values.filter { $0.value >= rule.atLeast }.reduce(into: [:]) { $0[$1.key] = (lasted[$1.key] ?? 0) + seconds }
        reported.formIntersection(lasted.keys)
        // A second of slack, because the rounds are not exactly evenly spaced
        let fresh = Set(lasted.filter { $0.value >= rule.seconds - 1 }.keys).subtracting(reported)
        reported.formUnion(fresh)
        return fresh
    }
}

enum Alert {
    case busy(Usage)                          // close to a full core
    case steady(Usage)                        // a little CPU, but for hours
    case hot(part: String, degrees: Double)
}

/// Something on its way to a notification, or already reported and still going on
struct Watch {
    let usage: Usage?       // nil for a temperature
    let name: String
    let rule: String        // what it has to stay above
    let lasted: Double
    let limit: Double
    let notified: Bool

    var progress: Double { lasted / limit }
    /// After the notification the status has no time, so it goes here
    var detail: String { notified ? "\(rule) · \(shortDuration(lasted))" : rule }
    var status: String { notified ? "Notified" : "\(shortDuration(lasted)) / \(shortDuration(limit))" }
}

/// What a click on a watched row copies: plain facts to paste into a question about it.
/// app: the name the system shows, if it differs; latest: the process in the newest sample; now: the temperature
func report(_ w: Watch, app: String? = nil, path: String? = nil, latest: ProcSample? = nil, now: Double? = nil,
            cpu: [Usage], gpu: [Usage], window: Double, system: String) -> String {
    let share = { (p: Double) in String(format: "%.1f%%", p) }
    let over = "average over the last \(Int(window.rounded()))s"
    var lines: [String] = []
    if let u = w.usage {
        let age = latest?.age ?? u.age
        lines += ["Process: \(u.name), PID \(u.pid), running for \(shortAge(age))"]
        if let app, app != u.name { lines.append("Shown as: \(app)") }
        if let path { lines.append("Path: \(path)") }
        lines.append("At or above \(w.rule) for \(shortDuration(w.lasted)) at the last check (100% = one core; time asleep not counted)")
        if window > 0 {
            let gpuShare = gpu.first { $0.pid == u.pid }.map { ", GPU \(share($0.percent))" } ?? ""
            lines.append("Now: CPU \(share(cpu.first { $0.pid == u.pid }?.percent ?? 0))\(gpuShare) (\(over))")
        }
        if let used = latest?.cpuSeconds, let lived = parseTime(Substring(age)), lived > 0 {
            lines.append("Since it started: \(shortDuration(used)) of CPU time, \(share(used / lived * 100)) on average")
        }
    } else {
        lines.append("\(w.name == "CPU TEMP" ? "CPU" : "GPU") temperature: at or above \(w.rule) for \(shortDuration(w.lasted)) at the last check (time asleep not counted)")
        if let now { lines.append(String(format: "Now: %.0f°", now)) }
        func list(_ title: String, _ usages: [Usage]) {
            let busiest = top(usages).map { "\($0.name) \(share($0.percent)) (PID \($0.pid))" }
            if !busiest.isEmpty { lines.append("\(title), \(over): \(busiest.joined(separator: ", "))") }
        }
        list("Most CPU (100% = one core)", cpu)
        list("Most GPU (100% = the whole GPU)", gpu)
    }
    return (["Reported by hogwatch, a menu bar monitor on this Mac"] + lines + [system]).joined(separator: "\n")
}

struct AlertRules {
    private var busy, steady, heat: StretchTracker
    private let steadyIgnores: Set<String>
    private var latest: [Int32: Usage] = [:]     // names for the processes being tracked

    init(busy: Rule = Settings.busy, steady: Rule = Settings.steady, heat: Rule = Settings.heat,
         steadyIgnores: Set<String> = Settings.steadyIgnores) {
        self.busy = StretchTracker(busy)
        self.steady = StretchTracker(steady)
        self.heat = StretchTracker(heat)
        self.steadyIgnores = steadyIgnores
    }

    /// The busy and heat rules, with the averages since the last call
    mutating func check(_ usages: [Usage], cpuTemp: Double?, gpuTemp: Double?, seconds: Double) -> [Alert] {
        let fresh = busy.add(Self.byPID(usages), seconds: seconds)
        remember(usages)
        var temps: [Int32: Double] = [:]
        temps[0] = cpuTemp
        temps[1] = gpuTemp
        let hot = heat.add(temps, seconds: seconds)
        return usages.filter { fresh.contains($0.pid) }.map(Alert.busy)
            + hot.sorted().map { .hot(part: $0 == 0 ? "CPU" : "GPU", degrees: temps[$0]!) }
    }

    /// The steady rule, called less often because it needs longer averages
    mutating func checkSteady(_ usages: [Usage], seconds: Double) -> [Alert] {
        let list = usages.filter { !steadyIgnores.contains($0.name) }
        let fresh = steady.add(Self.byPID(list), seconds: seconds)
        remember(list)
        return list.filter { fresh.contains($0.pid) && !busy.reported.contains($0.pid) }.map(Alert.steady)
    }

    /// What is on its way to a notification, furthest first. A process that meets both rules is listed once.
    func watching(_ count: Int = Settings.watchingRows, from share: Double = Settings.watchingFrom) -> [Watch] {
        func watches(_ tracker: StretchTracker) -> [Watch] {
            let rule = String(format: "%g%% CPU", tracker.rule.atLeast)
            return tracker.lasted.compactMap { pid, lasted in
                latest[pid].map { Watch(usage: $0, name: $0.name, rule: rule, lasted: lasted, limit: tracker.rule.seconds,
                                        notified: tracker.reported.contains(pid)) }
            }
        }
        var byPID: [Int32: Watch] = [:]
        for w in watches(busy) + watches(steady) {
            if let other = byPID[w.usage!.pid], min(other.progress, 1) >= min(w.progress, 1) { continue }
            byPID[w.usage!.pid] = w
        }
        let hot = heat.lasted.map { Watch(usage: nil, name: $0 == 0 ? "CPU TEMP" : "GPU TEMP", rule: String(format: "%g°", heat.rule.atLeast), lasted: $1,
                                          limit: heat.rule.seconds, notified: heat.reported.contains($0)) }
        return Array((byPID.values + hot).filter { $0.lasted >= $0.limit * share - 1 }
            .sorted { $0.progress != $1.progress ? $0.progress > $1.progress : $0.name < $1.name }
            .prefix(count))
    }

    private mutating func remember(_ usages: [Usage]) {
        for u in usages { latest[u.pid] = u }
        latest = latest.filter { busy.lasted[$0.key] != nil || steady.lasted[$0.key] != nil }
    }

    private static func byPID(_ usages: [Usage]) -> [Int32: Double] {
        Dictionary(uniqueKeysWithValues: usages.map { ($0.pid, $0.percent) })
    }
}

/// 02-05:32:36 → 2d 5h; 00:27 → 27s
func shortAge(_ etime: String) -> String {
    guard let s = parseTime(Substring(etime)).map({ Int($0) }) else { return "" }
    if s >= 86400 { return "\(s / 86400)d \(s % 86400 / 3600)h" }
    if s >= 3600 { return "\(s / 3600)h \(s % 3600 / 60)m" }
    if s >= 60 { return "\(s / 60)m" }
    return "\(s)s"
}

/// Whole minutes: 420 → 7m; 6000 → 1h 40m; 10800 → 3h; 183600 → 2d 3h
func shortDuration(_ seconds: Double) -> String {
    let m = Int((seconds / 60).rounded())
    if m >= 1440 { return "\(m / 1440)d \(m % 1440 / 60)h" }
    return m < 60 ? "\(m)m" : m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m"
}

/// 10 → 10 minutes; 180 → 3 hours
func longDuration(minutes: Double) -> String {
    let (n, unit) = minutes >= 60 && minutes.truncatingRemainder(dividingBy: 60) == 0 ? (minutes / 60, "hour") : (minutes, "minute")
    return String(format: "%g ", n) + unit + (n == 1 ? "" : "s")
}

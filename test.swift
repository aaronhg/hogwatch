import Foundation

@main struct Tests {
    static var failed = 0
    static func check(_ ok: Bool, _ name: String) { print(ok ? "ok   \(name)" : "FAIL \(name)"); if !ok { failed += 1 } }
    static func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.001 } ?? false }
    static func p(_ cpu: Double, _ name: String = "x") -> ProcSample { ProcSample(name: name, age: "01:00", cpuSeconds: cpu) }

    static func main() {
        check(near(parseTime("289:00.73"), 17340.73), "parseTime min:sec")
        check(near(parseTime("02-05:32:36"), 192756), "parseTime day-hour:min:sec")
        check(parseTime("abc") == nil, "parseTime returns nil for garbage")

        let ps = parsePS("    1 08-17:21:08   5:00.10 launchd\n  397    12:58:40   0:01.50 Google Chrome He\ngarbage\n")
        check(ps.count == 2 && ps[397]?.name == "Google Chrome He" && near(ps[397]?.cpuSeconds, 1.5), "parsePS keeps spaces in names")

        let u = cpuUsage(from: [1: p(10), 2: p(50), 4: p(3)], to: [1: p(12), 2: p(1), 3: p(0.5), 4: p(3)], seconds: 2)
        let by = Dictionary(uniqueKeysWithValues: u.map { ($0.pid, $0.percent) })
        check(near(by[1], 100), "a full core is 100%")
        check(near(by[2], 50), "a reused PID counts from 0")
        check(near(by[3], 25), "a new process counts")
        check(by[4] == nil, "an idle process is left out")

        let g = gpuUsage(from: [10: .init(pid: 7, nanoseconds: 0), 11: .init(pid: 7, nanoseconds: 5), 12: .init(pid: 8, nanoseconds: 9)],
                         to: [10: .init(pid: 7, nanoseconds: 500_000_000), 11: .init(pid: 7, nanoseconds: 500_000_005),
                              12: .init(pid: 8, nanoseconds: 1), 13: .init(pid: 9, nanoseconds: 999)], seconds: 2, procs: [7: p(0, "app")])
        check(g.count == 1 && g[0].name == "app" && near(g[0].percent, 50), "GPU clients add up per process; reset and new clients are skipped")

        check(hottest([40, 40, 29.9, 2.2, -4]) == 29.9 && hottest([40, 47.3]) == 47.3 && hottest([40, 0]) == nil, "hottest skips cores that are switched off")

        // Alert rules. Each helper feeds `n` rounds and returns the rounds that raised an alert.
        func proc(_ pid: Int32, _ percent: Double, _ name: String = "x") -> Usage { Usage(pid: pid, name: name, age: "", percent: percent) }
        // Fixed values, so changing Settings does not break the tests
        func newRules() -> AlertRules {
            AlertRules(busy: Rule(atLeast: 80, minutes: 10), steady: Rule(atLeast: 5, minutes: 180),
                       heat: Rule(atLeast: 60, minutes: 30), steadyIgnores: ["WindowServer"])
        }
        var rules = newRules()
        func minutes(_ n: Int, _ list: [Usage], cpu: Double? = 40, gpu: Double? = 40) -> [Int] {
            (1...n).filter { _ in !rules.check(list, cpuTemp: cpu, gpuTemp: gpu, seconds: 60).isEmpty }
        }
        func tens(_ n: Int, _ list: [Usage]) -> [Int] { (1...n).filter { _ in !rules.checkSteady(list, seconds: 600).isEmpty } }

        check(minutes(25, [proc(5, 98)]) == [10], "busy: once, at 10 minutes")
        check(minutes(1, [proc(5, 20)]) == [] && minutes(9, [proc(5, 98)]) == [], "busy: starts over after a drop")
        check(minutes(1, [proc(5, 98)]) == [1], "busy: reports again after another 10 minutes")
        check(minutes(30, [proc(6, 79)]) == [], "busy: 79% is not enough")

        rules = newRules()
        check(tens(40, [proc(7, 9, "ReportCrash")]) == [18], "steady: 9% is reported once, at 3 hours")
        check(tens(40, [proc(8, 6, "WindowServer")]) == [], "steady: WindowServer is left out")
        check(tens(1, [proc(9, 90)]) == [] && tens(17, [proc(9, 1)]) == [], "steady: one burst does not count as 3 hours")
        rules = newRules()
        _ = minutes(10, [proc(5, 98)])
        check(tens(18, [proc(5, 98)]) == [], "steady: skipped when already reported as busy")

        rules = newRules()
        check(minutes(60, [], cpu: 61) == [30], "heat: once, at 30 minutes")
        check(minutes(1, [], cpu: 55) == [] && minutes(29, [], cpu: 61) == [], "heat: starts over after cooling down")
        rules = newRules()
        check(minutes(40, [], cpu: 59, gpu: 59) == [] && minutes(40, [], cpu: nil, gpu: nil) == [], "heat: not below 60 or without a reading")
        check(minutes(30, [], cpu: 50, gpu: 65) == [30], "heat: GPU counts on its own")

        // What the panel lists on the way to a notification
        func list() -> [String] { rules.watching(5, from: 0.5).map { "\($0.name) \($0.detail) \($0.status)" } }
        rules = newRules()
        _ = minutes(4, [proc(5, 98, "node")])
        check(list() == [], "watching: nothing before half way")
        _ = minutes(1, [proc(5, 98, "node")])
        check(list() == ["node 80% CPU 5m / 10m"], "watching: shows up half way")
        _ = minutes(7, [proc(5, 98, "node")])
        check(list() == ["node 80% CPU · 12m Notified"], "watching: stays after the notification, with the time so far")
        _ = minutes(1, [])
        check(list() == [], "watching: gone after a drop")
        _ = tens(12, [proc(7, 9, "ReportCrash")])
        _ = minutes(18, [], cpu: 65)
        check(list() == ["ReportCrash 5% CPU 2h / 3h", "CPU TEMP 60° 18m / 30m"], "watching: furthest first, with temperature")
        rules = newRules()
        _ = tens(10, [proc(5, 98, "node")]); _ = minutes(7, [proc(5, 98, "node")])
        check(list() == ["node 80% CPU 7m / 10m"], "watching: one line for a process that meets both rules")
        _ = minutes(9, (10...19).map { proc($0, 99) })
        check(rules.watching(5, from: 0.5).count == 5, "watching: at most 5")
        check(shortDuration(6000) == "1h 40m" && shortDuration(10800) == "3h" && shortDuration(419.8) == "7m" && shortDuration(183600) == "2d 3h", "shortDuration")

        let watched = Watch(usage: proc(409, 7, "audiod"), name: "audiod", rule: "5% CPU", lasted: 11400, limit: 10800, notified: true)
        check(report(watched, app: "Audio", path: "/usr/sbin/audiod", latest: ProcSample(name: "audiod", age: "01:00:00", cpuSeconds: 360),
                     cpu: [proc(409, 6.5)], gpu: [proc(409, 2)], window: 2, system: "macOS") == """
              Reported by hogwatch, a menu bar monitor on this Mac
              Process: audiod, PID 409, running for 1h 0m
              Shown as: Audio
              Path: /usr/sbin/audiod
              At or above 5% CPU for 3h 10m at the last check (100% = one core; time asleep not counted)
              Now: CPU 6.5%, GPU 2.0% (average over the last 2s)
              Since it started: 6m of CPU time, 10.0% on average
              macOS
              """, "report: a process")
        let warm = Watch(usage: nil, name: "GPU TEMP", rule: "60°", lasted: 1080, limit: 1800, notified: false)
        check(report(warm, now: 64.6, cpu: [proc(5, 98, "node"), proc(6, 120, "swift")], gpu: [], window: 2, system: "macOS") == """
              Reported by hogwatch, a menu bar monitor on this Mac
              GPU temperature: at or above 60° for 18m at the last check (time asleep not counted)
              Now: 65°
              Most CPU (100% = one core), average over the last 2s: swift 120.0% (PID 6), node 98.0% (PID 5)
              macOS
              """, "report: a temperature")

        check([10, 180, 60, 90].map { longDuration(minutes: $0) } == ["10 minutes", "3 hours", "1 hour", "90 minutes"], "longDuration")
        check(shortAge("02-05:32:36") == "2d 5h" && shortAge("00:27") == "27s" && shortAge("") == "", "shortAge")
        let six = (1...6).map { Usage(pid: $0, name: "", age: "", percent: Double($0)) }
        check(arrange(six, count: 5).map { $0?.pid } == [6, 5, 4, 3, 2], "arrange without a pin")
        check(arrange(six, pinned: six[0], slot: 1, count: 5).map { $0?.pid } == [6, 1, 5, 4, 3], "a pinned process keeps its slot below the top 5")
        check(arrange(six, pinned: six[5], slot: 4, count: 5).map { $0?.pid } == [5, 4, 3, 2, 6], "a pinned process is not listed twice")
        check(arrange([], pinned: six[0], slot: 2, count: 5).map { $0?.pid } == [nil, nil, 1, nil, nil], "a pin in an empty list")
        check(outermostApp("/Applications/A.app/Contents/Helpers/B.app/Contents/MacOS/B") == "/Applications/A.app"
              && outermostApp("/usr/libexec/duetexpertd") == nil, "outermostApp")
        exit(failed == 0 ? 0 : 1)
    }
}

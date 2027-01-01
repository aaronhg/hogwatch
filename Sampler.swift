import Foundation

/// One process sample: ps plus the GPU clients
struct Snapshot {
    let time: Double
    let procs: [Int32: ProcSample]
    let gpu: [UInt64: GPUClient]
}

struct Totals {
    var cpu: Double?
    var gpu: Double?
    var cpuTemp: Double?
    var gpuTemp: Double?
}

struct Details {
    var cpu: [Usage] = []
    var gpu: [Usage] = []
    var procs: [Int32: ProcSample] = [:]
    var window = 0.0          // the usages are averages over this many seconds

    init() {}
    init(from old: Snapshot, to now: Snapshot) {
        window = now.time - old.time
        cpu = cpuUsage(from: old.procs, to: now.procs, seconds: window)
        gpu = gpuUsage(from: old.gpu, to: now.gpu, seconds: window, procs: now.procs)
        procs = now.procs
    }
}

/// Reads everything on one background queue and hands results to the main thread.
/// - menuBarEvery: totals and temperatures
/// - rulesEvery: a process sample kept as the baseline, and the alert rules
/// - panelEvery, while the panel is open: the top lists
final class Sampler {
    var onTotals: ((Totals) -> Void)?
    var onDetails: ((Details) -> Void)?
    var onAlerts: (([Alert]) -> Void)?
    var onWatching: (([Watch]) -> Void)?

    private let queue = DispatchQueue(label: "hogwatch.sampler", qos: .utility)
    private let smc = SMC()
    private let cpu = CPUReader()
    private let gpu = GPUReader()
    private var baseline: Snapshot?
    private var live: Snapshot?
    private var steadyBaseline: Snapshot?
    private var rules = AlertRules()
    private var recent: [Totals] = []      // since the last check of the rules
    private var timers: [DispatchSourceTimer] = []
    private var liveTimer: DispatchSourceTimer?

    func start() {
        queue.async { [self] in
            _ = cpu.read()
            baseline = snapshot()
            steadyBaseline = baseline
            timers = [
                timer(every: Settings.menuBarEvery, first: 1) { [self] in if liveTimer == nil { publishTotals() } },   // an open panel reads more often
                timer(every: Settings.rulesEvery, first: Settings.rulesEvery) { [self] in checkAlerts() },
            ]
        }
    }

    func panelOpened() {
        queue.async { [self] in
            guard liveTimer == nil else { return }
            // The first round compares with the last check of the rules, so numbers show up right away.
            liveTimer = timer(every: Settings.panelEvery, first: 0) { [self] in publishTotals(); publishDetails() }
        }
    }

    func panelClosed() {
        queue.async { [self] in
            liveTimer?.cancel()
            liveTimer = nil
            live = nil
        }
    }

    private func timer(every: Double, first: Double, _ work: @escaping () -> Void) -> DispatchSourceTimer {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + first, repeating: every, leeway: .milliseconds(Int(every * 100)))
        t.setEventHandler { autoreleasepool(invoking: work) }
        t.resume()
        return t
    }

    private func snapshot() -> Snapshot {
        let procs = readProcesses()
        return Snapshot(time: uptimeSeconds(), procs: procs, gpu: gpu.clients())
    }

    private func totals() -> Totals {
        Totals(cpu: cpu.read(), gpu: gpu.read(), cpuTemp: smc.cpuTemperature, gpuTemp: smc.gpuTemperature)
    }

    private func publishTotals() {
        let t = totals()
        recent.append(t)
        DispatchQueue.main.async { self.onTotals?(t) }
    }

    private func publishDetails() {
        let now = snapshot()
        guard !now.procs.isEmpty, let old = live ?? baseline else { return }
        live = now
        let d = Details(from: old, to: now)
        DispatchQueue.main.async { self.onDetails?(d) }
    }

    private func checkAlerts() {
        let now = snapshot()
        guard !now.procs.isEmpty, let old = baseline, let oldSteady = steadyBaseline else { return }
        baseline = now
        func average(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
        let seconds = now.time - old.time
        var alerts = rules.check(cpuUsage(from: old.procs, to: now.procs, seconds: seconds),
                                 cpuTemp: average(recent.compactMap(\.cpuTemp)),
                                 gpuTemp: average(recent.compactMap(\.gpuTemp)), seconds: seconds)
        recent = []
        let steadySeconds = now.time - oldSteady.time
        if steadySeconds >= Settings.steadyAverage * 60 - Settings.rulesEvery / 2 {      // the nearest round
            steadyBaseline = now
            alerts += rules.checkSteady(cpuUsage(from: oldSteady.procs, to: now.procs, seconds: steadySeconds), seconds: steadySeconds)
        }
        let watching = rules.watching()
        DispatchQueue.main.async {
            self.onWatching?(watching)
            if !alerts.isEmpty { self.onAlerts?(alerts) }
        }
    }

    /// For --last: only the numbers in the menu bar
    func totalsOnce(seconds: Double) -> Totals {
        queue.sync {
            _ = cpu.read()
            Thread.sleep(forTimeInterval: seconds)
            return totals()
        }
    }

    /// For --dump: samples for the given seconds and returns the result
    func once(seconds: Double) -> (Totals, Details, sensors: String) {
        queue.sync {
            _ = cpu.read()
            let old = snapshot()
            Thread.sleep(forTimeInterval: seconds)
            let t = totals()
            return (t, Details(from: old, to: snapshot()), smc.keyCounts)
        }
    }
}

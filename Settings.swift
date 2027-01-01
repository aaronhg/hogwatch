/// Everything meant to be changed. Afterwards run ./build.sh, quit hogwatch and open it again.
enum Settings {
    // How often things update, in seconds
    static let menuBarEvery = 10.0
    static let panelEvery = 2.0           // only while the panel is open
    static let rulesEvery = 60.0          // also how long each CPU and temperature average is

    // Notifications: at least this much, for this long without a break
    static let busy = Rule(atLeast: 80, minutes: 10)        // % of a core; a process that fills a core still yields a little
    static let steady = Rule(atLeast: 5, minutes: 3 * 60)   // % of a core, in every average of steadyAverage minutes
    static let heat = Rule(atLeast: 60, minutes: 30)        // CPU or GPU temperature in °C

    // Averages this long hide short pauses, while one short burst cannot pass for 3 hours of use
    static let steadyAverage = 10.0
    static let steadyIgnores: Set = ["WindowServer"]        // draws the screen, normally around 6%

    // Panel lists
    static let topRows = 5
    static let topAtLeast = 0.1           // % of a core; less than this is not listed
    static let watchingRows = 5
    static let watchingFrom = 0.5         // listed from this share of the way to a notification

    // Ring colors, for % and °C alike; blue below orange
    static let orangeFrom = 70.0
    static let redFrom = 90.0

    // Corner icons, in points
    static let activityMonitorIcon = 10.0
    static let quitIcon = 12.0
}

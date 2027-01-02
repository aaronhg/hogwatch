# hogwatch

A macOS menu bar app that shows CPU and GPU load and temperature. Click it for the five processes using the most CPU and GPU. No network access, no sudo, no dependencies.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/panel-dark.png">
  <img src="docs/panel-light.png" width="338" alt="Four numbers in the menu bar, and the open panel with four rings, the top 5 CPU and GPU processes, and two items on their way to a notification">
</picture>

*Shown with sample data.*

The menu bar shows four numbers:

```
CPU %   CPU temperature
GPU %   GPU temperature
```

The panel shows the same four numbers as rings from 0 to 100. A ring turns orange at 70 and red at 90. The top left button opens Activity Monitor and the top right button quits hogwatch.

Click a process to pin it: the row stays in place while the numbers keep updating, shows the PID, and its icon turns into ✕. Click ✕ to quit the process. If it is still there, the ✕ turns red and a second click forces it to quit. Processes you have no permission to quit, such as `WindowServer`, get no ✕. Click the row again to unpin it.

Clicking a row under WATCHING also copies what hogwatch knows about it, ready to paste into a question to an AI: for a process its PID, path, how long it has been busy and its CPU use now and since it started; for a temperature the busiest processes. The arguments of a process are left out, because they can hold passwords.

## Install

Needs macOS 13 or later and the Command Line Tools (`xcode-select --install`).

```
./build.sh
open ~/Applications/hogwatch.app
```

To update, run `./build.sh` again (it runs the tests first), then quit hogwatch and open it again.

hogwatch registers itself to open at login. To stop that, turn it off in System Settings > General > Login Items.

For one reading in the terminal: `~/Applications/hogwatch.app/Contents/MacOS/hogwatch --dump 2`. With `--last` instead, it prints only the numbers in the menu bar: at most 15 seconds old and without a new reading while the app runs, otherwise measured for half a second.

## Settings

The intervals, notification rules, list lengths, ring colors and corner icon sizes are all in `Settings.swift`. The values in this README are the ones it comes with. After a change, run `./build.sh`, quit hogwatch and open it again.

## How often it reads

| What | Interval |
|---|---|
| Menu bar | 10 s |
| Notification rules | 60 s |
| Open panel | 2 s |

When the panel opens, the first lists compare with the last sample of the notification rules, so they appear at once. The heading says how many seconds they cover. In the CPU list 100% is one core; in the GPU list it is the whole GPU.

## Notifications

| When | For how long |
|---|---|
| A process uses 80% of a core or more | 10 minutes |
| A process uses 5% of a core or more, in every 10-minute average (`WindowServer` is left out) | 3 hours |
| The CPU or GPU is at 60° or more, as an average over each minute | 30 minutes |

From half way on, the panel lists them under WATCHING with the time so far. After the notification the row says "Notified", still with the time, until the process ends or a later average is below the limit. For the 5% rule that can take up to 20 minutes, because its averages are 10 minutes long. The section is hidden when it is empty, and new rows appear the next time the panel opens.

Each one is sent once, and again only if it drops and comes back. A process already reported for the first rule is not reported for the second. Time asleep does not count, and quitting hogwatch starts the clocks over. Allow notifications in System Settings > Notifications > hogwatch.

## Limits

- Temperatures work on M4 and M5 chips; tested on an M4 Pro and an M5. For a newer chip, copy its keys from `Modules/Sensors/values.swift` in Stats into `Readers.swift`; until then they show as "—".
- The sensors of a core that is switched off report exactly 40° and are left out, so an idle Mac can read lower here than in Stats. While the whole GPU is off, its last temperature stays for up to a minute, then shows as "—".
- Apple does not document the temperature keys or the GPU time per process, so a system update can break them.
- A process that ends between two readings is not in the lists, even if it used a lot of CPU.
- `kernel_task` never appears in the list, because `ps` leaves it out.
- The GPU total is the load at that moment and the list is an average, so the two do not add up.

## Files

- `Settings.swift`: everything meant to be changed
- `Core.swift`: pure calculations (parsing `ps`, usage, the notification rules), tested by `test.swift`
- `Readers.swift`: reads temperatures, CPU, GPU and the process list
- `Sampler.swift`: when to read, and what to cache
- `Identity.swift`: display names and icons of processes
- `Panel.swift`: the menu bar image and the panel
- `main.swift`: app setup, notifications, open at login
- `LICENSE-Stats`: the readers and sensor keys follow [Stats](https://github.com/exelban/stats) (MIT)

## License

MIT, see `LICENSE`.

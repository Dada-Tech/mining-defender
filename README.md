# mining-defender

Catches hidden crypto-miners on macOS, including ones that drop to 0% CPU
when you open Activity Monitor.

You switch it on, let it watch in the background, and switch it off when
you're done. While it's on, it records evidence that a miner can't easily
undo:

- **CPU used per process every 30 seconds**, plus whether a monitoring app
  (Activity Monitor, top, htop, iStat Menus, …) was open at the time. A process
  that is busy while nobody is watching and quiet while someone is gets flagged.
- **Kernel process accounting** (`accton`): the kernel records every process
  that exits, with its CPU time, so short-lived processes that start and finish
  between two samples are caught too.
- **Busy only while you're away**: it records whether you've touched the
  keyboard or mouse in the last 2 minutes. Miners in pirated apps often wait
  until you're idle. macOS's own idle-time maintenance is left out (System
  Integrity Protection means it can't be modified).
- **Programs started by an app but living outside it**, e.g. a
  `Final Cut Pro.app` launching something stored in `~/Library`. This was the
  pattern in the 2023 pirated Final Cut Pro, Logic Pro and Photoshop miners.
  It also lists processes running on their own from your home folder.
- **Known miner or emulator names**: XMRig and friends, and `qemu-system`
  running outside an app, which is how the "Bird Miner" in pirated Ableton
  Live hid.
- **Miner code inside programs**, which catches renamed miners: the program
  files of the heaviest processes are searched for text a miner needs to
  work (`stratum+tcp://`, `RandomX`, `cryptonight`, `--donate-level`, …).
  Running processes' command lines are checked for pool addresses and miner
  options; only the matched term is reported, never the full command line.
- **Connections to mining pools**: to common pool ports (3333, 4444, 5555,
  14444, …), or to the addresses of well-known pools (supportxmr, nanopool,
  2miners, MoneroOcean, c3pool, …), looked up every 10 minutes. This catches
  miners that use port 443 to look like normal HTTPS. Pools behind Cloudflare
  are skipped, because their addresses are shared with ordinary websites.
- **One connection held open for hours by a CPU-heavy program**: a miner
  keeps a single connection to its pool for as long as it runs. Every
  connection's lifetime is tracked; programs holding one open for an hour or
  more while using 10+ minutes of CPU are listed for review.
- **Processes in odd places**: temp folders, `/Users/Shared`, hidden folders,
  or executables that have been deleted from disk. Apps that update
  themselves while running (browsers, Electron apps) leave their old
  version running from deleted files; these are recognised and left out.
  An app deleted from `/Applications` while running is shown as a likely
  uninstall rather than flagged.
- **Launch items added while it was on**: LaunchAgents and LaunchDaemons.

## Usage

```bash
./start.sh    # start; asks for your password. Keeps running across restarts.
./status.sh   # on or off, and since when
./report.sh   # findings so far; keeps running
./mw update   # load edited scripts without losing the data collected so far
./stop.sh     # final report, then stops and removes everything
```

Each one is a shortcut for `./mw on|status|report|off`. They work from any
directory, so you can bind them to aliases or launchers.

Leave it on for at least a day if you can. Use the Mac normally and leave it
idle for stretches, because some miners only start when you're away. A few
times, open Activity Monitor for 2–3 minutes so the report can compare
"watched" with "unwatched".

The terminal shows just the verdict. The full report is saved to `results/report-<date>_<time>.txt` (git-ignored).

Flags in the report:

- `!!` means worth a closer look.
- `??` means review it; it's often normal, e.g. compilers in the
  exited-process list.

## How it works

`./mw on` copies `dsync` and `report.sh` to
`/Library/Application Support/com.local.miningdefender/`, owned by root and
writable only by root, and loads a LaunchDaemon
(`/Library/LaunchDaemons/com.local.miningdefender.plist`) that runs `dsync` as
root every 30 seconds. `./mw off` unloads it, turns process accounting off,
and deletes both. If you edit the scripts, run `./mw update` to pick up
the changes without losing data. (Switching off and on also works, but
starts over.)

| File | What it does |
|---|---|
| `start.sh` `stop.sh` `report.sh` `status.sh` | Shortcuts for the `mw` commands. |
| `mw` | The on/off/status/report switch. |
| `lib/dsync` | Takes one sample. Run by launchd while monitoring is on. |
| `lib/report.sh` | Reads the collected data and prints the findings. |

Logs are capped at 50 MB each, with one old copy kept.

## Testing without root

`lib/dsync` and `lib/report.sh` work as a normal user when `DSYNC_DIR` is set.
Accounting is skipped in that case.

```bash
export DSYNC_DIR=/tmp/mw-test
lib/dsync; sleep 30; lib/dsync
lib/report.sh
```

`DSYNC_LASTCOMM_TEXT=<file>` makes the report read `lastcomm`-style text
from that file instead of the accounting file.

## Limitations

- When a monitoring app is detected, the time is labelled "watched". A miner
  that watches for something else, such as user activity, still shows up in
  CPU time, accounting and network data, just not in the "hiding" section.
- Accounting records only the first 10 characters of a command name.
- For full launch details (paths and arguments of every exec), macOS 13+ has
  `eslogger`, which needs Full Disk Access.

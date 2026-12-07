# miner-watch

Catches hidden crypto-miners on macOS, including ones that drop to 0% CPU
when you open Activity Monitor.

It runs in the background as a root LaunchDaemon (`com.local.dsync`) and
records evidence a miner can't easily undo:

- **CPU used per process every 30 seconds**, plus whether a monitoring app
  (Activity Monitor, top, htop, iStat Menus, …) was open at the time. A process
  that is busy while nobody is watching and quiet while someone is gets flagged.
- **Kernel process accounting** (`accton`): the kernel records every process
  that exits, with its CPU time, so short-lived processes that start and finish
  between two samples are caught too.
- **Connections to common mining-pool ports** (3333, 4444, 5555, 14444, …).
- **Processes in odd places**: temp folders, `/Users/Shared`, hidden folders,
  or executables that have been deleted from disk.
- **Launch items added since install**: LaunchAgents and LaunchDaemons.

## Usage

```bash
./install.sh          # asks for your password; starts sampling every 30s
```

Use your Mac normally for a day. A few times, open Activity Monitor for 2–3
minutes so the report can compare "watched" with "unwatched".

```bash
sudo "/Library/Application Support/com.local.dsync/report.sh"
```

Flags in the report:

- `!!` means worth a closer look.
- `??` means review it; it's often normal, e.g. compilers in the
  exited-process list.

After editing the scripts here, run `./install.sh` again to update the
installed copy.

### Uninstall

```bash
sudo "/Library/Application Support/com.local.dsync/uninstall.sh"
```

This stops the daemon, turns process accounting off, and deletes the logs.

## Files

| File | What it does |
|---|---|
| `dsync` | The sampler that launchd runs every 30 seconds. |
| `install.sh` | Copies the scripts to `/Library/Application Support/com.local.dsync/` (owned by root and editable only by root) and loads the LaunchDaemon. |
| `report.sh` | Reads the logs and prints the findings. |
| `uninstall.sh` | Removes everything `install.sh` created. |

Logs are capped at 50 MB each, with one old copy kept.

## Testing without installing

`dsync` and `report.sh` honour `DSYNC_DIR`, so you can try them as a normal
user. Accounting needs root, so it is skipped.

```bash
export DSYNC_DIR=/tmp/dsync-test
./dsync; sleep 30; ./dsync
./report.sh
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

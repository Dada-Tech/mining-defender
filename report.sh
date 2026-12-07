#!/bin/bash
# Summarises what dsync recorded and flags anything that looks like a
# hidden miner. Needs root to read the logs: run with sudo.
if [ -z "${DSYNC_DIR:-}" ] && [ "$(id -u)" -ne 0 ]; then exec sudo "$0" "$@"; fi
DIR="${DSYNC_DIR:-/Library/Application Support/com.local.dsync}"
LOG="$DIR/samples.log"

if [ ! -s "$LOG" ] && [ ! -s "$LOG.1" ]; then
    echo "No data yet in: $DIR"
    echo "Is dsync installed? It needs at least a minute to collect anything."
    exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cat "$LOG.1" "$LOG" 2>/dev/null > "$TMP/all"
: > "$TMP/procs"; : > "$TMP/net"

awk -F'\t' -v out="$TMP" '
$1 == "S" { n++; if ($3) wt += $4; else ut += $4; if (!first) first = $2; last = $2 }
$1 == "P" { tot[$6] += $5; if ($3) w[$6] += $5; else u[$6] += $5 }
$1 == "N" {
    k = $5 " (pid " $4 ") -> " $6
    if (!(k in nf)) nf[k] = $2
    nl[k] = $2; nc[k]++
}
END {
    printf "%d\t%d\t%d\t%d\t%d\n", n, ut, wt, first, last > (out "/meta")
    for (p in tot)
        printf "%.0f\t%.1f\t%.1f\t%s\n", tot[p], (ut ? 100*u[p]/ut : 0), (wt ? 100*w[p]/wt : -1), p > (out "/procs")
    for (k in nc) printf "%d\t%d\t%d\t%s\n", nc[k], nf[k], nl[k], k > (out "/net")
}' "$TMP/all"

IFS=$'\t' read -r n ut wt first last < "$TMP/meta"
dur() { printf "%dh %02dm" $(($1 / 3600)) $(($1 % 3600 / 60)); }
cpu() { printf "%dh%02dm" $(($1 / 3600)) $(($1 % 3600 / 60)); }
flags=0

echo "=== dsync report ==="
if [ "${n:-0}" -eq 0 ]; then
    echo "Only one sample so far. Check back in a few minutes."
    exit 0
fi
echo "Covering $(date -r "$first" '+%a %d %b %H:%M') to $(date -r "$last" '+%a %d %b %H:%M')  ($n samples)"
echo "Time with no monitor open: $(dur "$ut")   with a monitor open: $(dur "$wt")"
echo "(CPU % below = average share of one core over that time)"

echo
echo "--- Top CPU users ---"
printf "%9s  %10s  %10s  %s\n" "CPU time" "unwatched" "watched" "process"
sort -t$'\t' -k1,1nr "$TMP/procs" | head -15 | while IFS=$'\t' read -r t u w p; do
    if [ "${w%.*}" -lt 0 ]; then ws="n/a"; else ws="$w%"; fi
    printf "%9s  %10s  %10s  %s\n" "$(cpu "$t")" "$u%" "$ws" "$p"
done

echo
echo "--- Possible hiding (busy when unwatched, quiet when a monitor is open) ---"
if [ "$wt" -lt 60 ]; then
    echo "Not enough time with a monitor open to test this yet."
    echo "Open Activity Monitor for 2-3 minutes a few times, then run this again."
else
    hits=$(awk -F'\t' '$2 >= 20 && $3 >= 0 && $3 < $2 * 0.2' "$TMP/procs" | sort -t$'\t' -k2,2nr)
    if [ -z "$hits" ]; then
        echo "Nothing found."
    else
        echo "$hits" | while IFS=$'\t' read -r t u w p; do
            printf "  !! %s\n     %s%% of a core unwatched, %s%% while watched, %s CPU total\n" "$p" "$u" "$w" "$(cpu "$t")"
        done
        flags=$((flags + $(echo "$hits" | wc -l)))
    fi
fi

echo
echo "--- Heavy processes in unusual places or deleted from disk ---"
odd=0
while IFS=$'\t' read -r t u w p; do
    [ "$t" -ge 30 ] || continue
    reason=""
    case "$p" in
        /tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*|/Users/Shared/*) reason="runs from a temp/shared folder" ;;
        */.*/*) reason="runs from a hidden folder" ;;
    esac
    if [ -z "$reason" ] && [ "${p#/}" != "$p" ] && [ ! -e "$p" ]; then
        reason="executable no longer exists on disk"
    fi
    if [ -n "$reason" ]; then
        printf "  !! %s\n     %s, %s CPU total\n" "$p" "$reason" "$(cpu "$t")"
        odd=$((odd + 1))
    fi
done < <(sort -t$'\t' -k1,1nr "$TMP/procs")
[ "$odd" -eq 0 ] && echo "Nothing found."
flags=$((flags + odd))

echo
echo "--- Connections to common mining-pool ports ---"
if [ -s "$TMP/net" ]; then
    sort -t$'\t' -k1,1nr "$TMP/net" | while IFS=$'\t' read -r c f l k; do
        printf "  !! %s\n     seen in %s samples, %s to %s\n" "$k" "$c" "$(date -r "$f" '+%d %b %H:%M')" "$(date -r "$l" '+%d %b %H:%M')"
    done
    flags=$((flags + $(wc -l < "$TMP/net")))
    echo "  (Some legit apps use these ports too; look the remote address up before panicking.)"
else
    echo "Nothing found."
fi

echo
echo "--- Exited processes (kernel accounting: catches short-lived ones too) ---"
if [ -n "${DSYNC_LASTCOMM_TEXT:-}" ]; then
    cat "$DSYNC_LASTCOMM_TEXT"
else
    for f in "$DIR/acct.1" "$DIR/acct"; do [ -s "$f" ] && lastcomm -f "$f"; done
fi 2>/dev/null > "$TMP/lastcomm"
if [ ! -s "$TMP/lastcomm" ]; then
    echo "No accounting data yet."
else
    # lastcomm line: <command, 10 chars> [flags] <user> <tty> <cpu> secs <start> (<elapsed>)
    awk '{
        for (i = NF; i > 0; i--) if ($i == "secs") break
        if (i < 4) next
        cmd = substr($0, 1, 10); sub(/ +$/, "", cmd)
        k = cmd "\t" $(i-3)
        c[k]++; t[k] += $(i-1); if ($(i-1) > m[k]) m[k] = $(i-1)
    }
    END { for (k in c) printf "%.0f\t%d\t%.1f\t%s\n", t[k], c[k], m[k], k }' "$TMP/lastcomm" \
        | sort -t$'\t' -k1,1nr > "$TMP/exited"
    printf "%9s  %6s  %10s  %-10s  %s\n" "CPU time" "runs" "max 1 run" "command" "user"
    head -15 "$TMP/exited" | while IFS=$'\t' read -r t c m cmd user; do
        mark="  "
        if [ "$t" -ge 600 ] && [ "$c" -ge 5 ]; then mark="??"; fi
        printf "%9s  %6s  %9ss  %-10s  %s %s\n" "$(cpu "$t")" "$c" "$m" "$cmd" "$user" "$mark"
    done
    echo "  ?? = 10+ min of CPU spread over many separate runs. Normal for compilers,"
    echo "     build tools and scripts you ran; suspicious for a name you don't know."
fi

echo
echo "--- Launch items added since install ---"
if [ -f "$DIR/launch-baseline.txt" ]; then
    for d in /Users/*/Library/LaunchAgents /Library/LaunchAgents /Library/LaunchDaemons; do
        for f in "$d"/*; do [ -e "$f" ] && echo "$f"; done
    done | sort > "$TMP/launch-now"
    sort "$DIR/launch-baseline.txt" > "$TMP/launch-base"
    new=$(comm -13 "$TMP/launch-base" "$TMP/launch-now")
    if [ -z "$new" ]; then
        echo "Nothing new."
    else
        echo "$new" | while read -r f; do
            prog=$(/usr/libexec/PlistBuddy -c "Print :Program" "$f" 2>/dev/null \
                || /usr/libexec/PlistBuddy -c "Print :ProgramArguments:0" "$f" 2>/dev/null)
            printf "  ?? %s\n     runs: %s\n" "$f" "${prog:-unknown}"
        done
        echo "  (New items are often legit updaters; check any you don't recognise.)"
    fi
else
    echo "No baseline (install.sh was not used)."
fi

echo
if [ "$flags" -eq 0 ]; then
    echo "Result: nothing suspicious found."
else
    echo "Result: $flags item(s) flagged with !! above. Worth a closer look."
fi

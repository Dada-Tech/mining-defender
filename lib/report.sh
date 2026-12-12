#!/bin/bash
# Summarises what dsync recorded and flags anything that looks like a
# hidden miner. Called by mw, which sets DSYNC_DIR.
DIR="${DSYNC_DIR:?use ./mw report instead}"
LOG="$DIR/samples.log"

if [ ! -s "$LOG" ] && [ ! -s "$LOG.1" ]; then
    echo "No data yet in: $DIR"
    echo "It needs about a minute after switching on to collect anything."
    exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cat "$LOG.1" "$LOG" 2>/dev/null > "$TMP/all"
# Connections still open count too: add them as if they closed just now.
# conn.state: <pid> <local->remote> <first> <last> <path>
if [ -f "$DIR/conn.state" ]; then
    awk -F'\t' '{ split($2, a, "->"); printf "C\t%s\t%s\t%s\t%s\t%s\n", $4, $3, $1, $5, a[2] }' "$DIR/conn.state" >> "$TMP/all"
fi
: > "$TMP/procs"; : > "$TMP/net"; : > "$TMP/idle"; : > "$TMP/spawn"; : > "$TMP/orphans"; : > "$TMP/conns"

awk -F'\t' -v out="$TMP" '
$1 == "S" {
    n++; if ($3) wt += $4; else ut += $4; if (!first) first = $2; last = $2
    known = ($5 != ""); away = $5 + 0          # older samples have no idle field
    if (known) { if (away) it += $4; else at += $4 }
}
$1 == "P" {
    tot[$6] += $5; if ($3) w[$6] += $5; else u[$6] += $5
    if (known) { if (away) iu[$6] += $5; else au[$6] += $5 }
    if ($7 != "") { sp[$6 "\t" $8] += $5; if ($7 == 1) orph[$6] += $5 }
}
$1 == "N" {
    k = $5 " (pid " $4 ") -> " $6 ($7 != "" ? "  [known pool: " $7 "]" : "")
    if (!(k in nf)) nf[k] = $2
    nl[k] = $2; nc[k]++
}
$1 == "C" {
    h = $6; sub(/:[0-9]+$/, "", h); gsub(/[\[\]]/, "", h)
    k = $5 "\t" h; d = $2 - $3
    if (d > cd[k]) cd[k] = d
}
END {
    printf "%d\t%d\t%d\t%d\t%d\t%d\t%d\n", n, ut, wt, first, last, it, at > (out "/meta")
    for (p in tot) {
        printf "%.0f\t%.1f\t%.1f\t%s\n", tot[p], (ut ? 100*u[p]/ut : 0), (wt ? 100*w[p]/wt : -1), p > (out "/procs")
        if ((p in iu) || (p in au))
            printf "%.0f\t%.1f\t%.1f\t%s\n", tot[p], (it ? 100*iu[p]/it : 0), (at ? 100*au[p]/at : 0), p > (out "/idle")
    }
    for (k in sp) printf "%.0f\t%s\n", sp[k], k > (out "/spawn")
    for (p in orph) printf "%.0f\t%s\n", orph[p], p > (out "/orphans")
    for (k in nc) printf "%d\t%d\t%d\t%s\n", nc[k], nf[k], nl[k], k > (out "/net")
    for (k in cd) printf "%d\t%s\n", cd[k], k > (out "/conns")
}' "$TMP/all"

# Kernel accounting records of every process that exited.
if [ -n "${DSYNC_LASTCOMM_TEXT:-}" ]; then
    cat "$DSYNC_LASTCOMM_TEXT"
else
    for f in "$DIR/acct.1" "$DIR/acct"; do [ -s "$f" ] && lastcomm -f "$f"; done
fi 2>/dev/null > "$TMP/lastcomm"

# Paths protected by System Integrity Protection: nothing (not even root)
# can modify these, so they're left out of the behaviour checks.
SYSTEM_RE='^/(System|bin|sbin)/|^/usr/(bin|sbin|lib|libexec|share)/'

IFS=$'\t' read -r n ut wt first last it at < "$TMP/meta"
dur() { printf "%dh %02dm" $(($1 / 3600)) $(($1 % 3600 / 60)); }
cpu() { printf "%dh%02dm" $(($1 / 3600)) $(($1 % 3600 / 60)); }
flags=0

echo "=== mining-defender report ==="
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
echo "--- Busy only while you're away (no keyboard/mouse for 2+ min) ---"
if [ "${it:-0}" -lt 300 ] || [ "${at:-0}" -lt 300 ]; then
    echo "Not enough data yet: needs 5+ min of you away and 5+ min of you using the Mac"
    echo "(so far: away $(dur "${it:-0}"), using it $(dur "${at:-0}"))."
else
    hits=$(awk -F'\t' -v sys="$SYSTEM_RE" '$2 >= 50 && $3 < $2 * 0.2 && $4 !~ sys' "$TMP/idle" | sort -t$'\t' -k2,2nr)
    if [ -z "$hits" ]; then
        echo "Nothing found."
    else
        echo "$hits" | while IFS=$'\t' read -r t i a p; do
            printf "  !! %s\n     %s%% of a core while you were away, %s%% while you were using the Mac\n" "$p" "$i" "$a"
        done
        flags=$((flags + $(echo "$hits" | wc -l)))
    fi
    echo "  (macOS's own idle-time maintenance is left out: it can't be modified.)"
fi

echo
echo "--- Programs started by an app but living outside it ---"
# e.g. "Final Cut Pro.app" launching a program stored in ~/Library. Skips
# children inside their own .app bundle and protected system tools.
awk -F'\t' -v sys="$SYSTEM_RE" '
$1 >= 60 && $3 ~ /\.app\// && $2 !~ sys && $2 !~ /\.app\// {
    root = substr($3, 1, index($3, ".app/") + 3)
    if (index($2, root "/") != 1) {
        app = root; sub(/^.*\//, "", app)
        printf "%s\t%s\t%s\n", $1, $2, app
    }
}' "$TMP/spawn" | sort -t$'\t' -k1,1nr > "$TMP/spawned"
awk -F'\t' '$1 >= 60 && $2 ~ /^\/Users\// && $2 !~ /\.app\//' "$TMP/orphans" | sort -t$'\t' -k1,1nr > "$TMP/detached"
if [ ! -s "$TMP/spawned" ] && [ ! -s "$TMP/detached" ]; then
    echo "Nothing found."
else
    while IFS=$'\t' read -r t p app; do
        printf "  ?? %s\n     started by %s, %s CPU total\n" "$p" "$app" "$(cpu "$t")"
    done < "$TMP/spawned"
    while IFS=$'\t' read -r t p; do
        printf "  ?? %s\n     running on its own from your home folder, %s CPU total\n" "$p" "$(cpu "$t")"
    done < "$TMP/detached"
    echo "  (Plugins and dev tools do this legitimately. A name you don't recognise,"
    echo "   started by an app that shouldn't need it, is the pirated-app pattern.)"
fi

echo
echo "--- Known miner or emulator names ---"
MINER_RE='^(xmrig|xmr-stak|minerd|cpuminer|ccminer|cgminer|bfgminer|ethminer|nbminer|lolminer|t-rex|phoenixmin|gminer|teamredmi|nanominer|srbminer)'
names=$( {
    awk -F'\t' -v re="$MINER_RE" '{ b = $4; sub(/^.*\//, "", b); b = tolower(b)
        if (b ~ re) print $4 "\tminer program, " $1 "s CPU"
        else if (b ~ /^qemu-system/ && $4 !~ /^\/Applications\/[^\/]+\.app\//)
            print $4 "\temulator running outside an app (how Bird Miner hid), " $1 "s CPU" }' "$TMP/procs"
    awk -v re="$MINER_RE" '{ c = tolower(substr($0, 1, 10)); sub(/ +$/, "", c)
        if (c ~ re && !(c in seen)) { seen[c] = 1; print c "\tminer program (seen exiting in accounting)" } }' "$TMP/lastcomm"
} )
if [ -z "$names" ]; then
    echo "Nothing found."
else
    echo "$names" | while IFS=$'\t' read -r p why; do printf "  !! %s\n     %s\n" "$p" "$why"; done
    flags=$((flags + $(echo "$names" | wc -l)))
fi

echo
echo "--- Miner code inside programs (catches renamed miners) ---"
# A renamed miner still contains the text it needs to work: the pool
# protocol (stratum), mining algorithms, and its own option names.
CODE_RE='stratum[+](tcp|ssl|tls)://|randomx|cryptonight|donate-level|xmrig'
ARGS_RE='stratum[+](tcp|ssl|tls)://|--donate-level|--cpu-max-threads-hint|--algo[= ](rx|cn)/|--coin[= ]monero'
code_hits=$(
    # 1) The program files of the 40 heaviest processes (skipping protected
    #    system files and anything over 200 MB).
    sort -t$'\t' -k1,1nr "$TMP/procs" | awk -F'\t' -v sys="$SYSTEM_RE" '$1 >= 30 && $4 ~ /^\// && $4 !~ sys { print $4 }' \
        | head -40 | while IFS= read -r p; do
        [ -f "$p" ] || continue
        [ "$(stat -f %z "$p" 2>/dev/null || echo 0)" -le 209715200 ] || continue
        terms=$(LC_ALL=C grep -a -o -i -E "$CODE_RE" "$p" 2>/dev/null | tr 'A-Z' 'a-z' | sort -u | paste -sd ',' - | sed 's/,/, /g')
        [ -n "$terms" ] && printf '%s\tprogram contains: %s\n' "$p" "$terms"
    done
    # 2) The command lines of processes running right now. Only the matched
    #    term is shown, never the full command line (it may hold secrets).
    ps -axww -o pid=,args= 2>/dev/null > "$TMP/args"
    LC_ALL=C awk -v re="$ARGS_RE" '{
        line = tolower($0)
        if (match(line, re)) {
            prog = $2; sub(/^.*\//, "", prog)
            printf "%s (pid %s)\tstarted with miner options: %s\n", prog, $1, substr(line, RSTART, RLENGTH)
        }
    }' "$TMP/args"
)
if [ -z "$code_hits" ]; then
    echo "Nothing found."
else
    echo "$code_hits" | while IFS=$'\t' read -r p why; do printf "  !! %s\n     %s\n" "$p" "$why"; done
    flags=$((flags + $(echo "$code_hits" | wc -l)))
fi

echo
echo "--- Heavy processes in unusual places or deleted from disk ---"
odd=0; updated=0; removed=0
# Apps update themselves while running: the updater deletes the old version's
# files, but its processes keep running until the app restarts. So a deleted
# program counts as "updated" if a program at the same path, ignoring folder
# names with digits in them (version folders such as 158.1.100.62), was seen
# running from a file that still exists.
vkey() { sed -E 's#/[^/]*[0-9][^/]*##g'; }
cut -f4 "$TMP/procs" | while IFS= read -r p; do [ -e "$p" ] && printf '%s\n' "$p"; done | vkey | sort -u > "$TMP/livekeys"
while IFS=$'\t' read -r t u w p; do
    [ "$t" -ge 30 ] || continue
    reason=""
    case "$p" in
        /tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*|/Users/Shared/*) reason="runs from a temp/shared folder" ;;
        # Well-known developer-tool folders: normal to run from. (Anything
        # hiding here is still caught by the behaviour checks above.)
        /Users/*/.vscode/*|/Users/*/.cursor/*|/Users/*/.nvm/*|/Users/*/.cargo/*|/Users/*/.rustup/*|\
        /Users/*/.npm/*|/Users/*/.bun/*|/Users/*/.deno/*|/Users/*/.pyenv/*|/Users/*/.rbenv/*|\
        /Users/*/.docker/*|/Users/*/.orbstack/*|/Users/*/.claude/*|\
        /Users/*/.cache/puppeteer/*) ;;
        */.*/*) reason="runs from a hidden folder" ;;
    esac
    if [ -z "$reason" ] && [ "${p#/}" != "$p" ] && [ ! -e "$p" ]; then
        if grep -qxF -- "$(printf '%s\n' "$p" | vkey)" "$TMP/livekeys"; then
            updated=$((updated + 1)); continue
        fi
        app="${p%%.app/*}.app"
        case "$p" in
            /Applications/*.app/*|/Users/*/Applications/*.app/*)
                if [ ! -e "$app" ]; then
                    # Not counted as a flag: almost always an uninstall.
                    printf "  ?? %s\n     %s was deleted while this was running (uninstalled?), %s CPU total\n" \
                        "$p" "${app##*/}" "$(cpu "$t")"
                    removed=$((removed + 1)); continue
                fi ;;
        esac
        reason="executable no longer exists on disk"
    fi
    if [ -n "$reason" ]; then
        printf "  !! %s\n     %s, %s CPU total\n" "$p" "$reason" "$(cpu "$t")"
        odd=$((odd + 1))
    fi
done < <(sort -t$'\t' -k1,1nr "$TMP/procs")
[ "$odd" -eq 0 ] && [ "$removed" -eq 0 ] && echo "Nothing found."
[ "$updated" -gt 0 ] && echo "  ($updated process(es) from apps that updated themselves while running are left out.)"
flags=$((flags + odd))

echo
echo "--- Connections to mining pools (known pool addresses or common pool ports) ---"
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
echo "--- One connection held open for hours by a CPU-heavy program ---"
# A miner keeps a single connection to its pool open for as long as it runs,
# and burns CPU the whole time. Needs 1h+ on one connection and 10+ min of
# CPU. Protected system programs are left out.
if [ ! -s "$TMP/conns" ]; then
    echo "No connection data yet (added in a newer version: switch off and on, or run ./mw update)."
else
    awk -F'\t' -v sys="$SYSTEM_RE" -v procs="$TMP/procs" '
    BEGIN { while ((getline line < procs) > 0) { split(line, f, "\t"); cpu[f[4]] = f[1] } }
    $1 >= 3600 && $2 !~ sys && cpu[$2] >= 600 {
        if ($1 > best[$2]) { best[$2] = $1; host[$2] = $3 }
        n[$2]++
    }
    END { for (p in best) printf "%d\t%d\t%s\t%s\t%d\n", best[p], cpu[p], p, host[p], n[p] }' "$TMP/conns" \
        | sort -t$'\t' -k1,1nr > "$TMP/longconn"
    if [ ! -s "$TMP/longconn" ]; then
        echo "Nothing found."
    else
        head -10 "$TMP/longconn" | while IFS=$'\t' read -r d c p h k; do
            more=""; [ "$k" -gt 1 ] && more=" (and $((k - 1)) other long connection(s))"
            printf "  ?? %s\n     %s open to %s%s, %s CPU total\n" "$p" "$(dur "$d")" "$h" "$more" "$(cpu "$c")"
        done
        echo "  (Browsers, sync, chat and mail apps hold connections open too. Look for a"
        echo "   program you don't recognise, or one with no reason to be online.)"
    fi
fi

echo
echo "--- Exited processes (kernel accounting: catches short-lived ones too) ---"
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
echo "--- Launch items added since monitoring started ---"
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
    echo "No baseline."
fi

echo
if [ "$flags" -eq 0 ]; then
    echo "Result: nothing suspicious found."
else
    echo "Result: $flags item(s) flagged. Look for !! in the full report."
fi

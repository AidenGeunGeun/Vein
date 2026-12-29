#!/bin/zsh
# Stop with Ctrl-C once Vein is at rest. The peak is one sample, not the sum of column maxima.
if [[ $# != 1 || $1 != <1-> ]]; then
    echo "usage: $0 PID" >&2
    exit 1
fi

typeset -F 2 SECONDS
trap '' INT
(
    trap - INT
    while kill -0 "$1" 2>/dev/null; do
        echo "seconds $SECONDS"
        footprint -f bytes --wired --swapped "$1" || break
        sleep .1
    done
) | awk '
BEGIN { print "seconds held_MB dirty_MB neural_MB large_MB graphics_MB wired_files_MB reclaimable_MB neural_outside_dirty_MB" }
/^seconds/ { t = $2; neural = outside = large = gpu = files = 0 }
# macOS can charge Core ML to the footprint or list it separately as clean, wired memory.
/\(neural\)/ { neural += $1; if ($NF == "(nofootprint)") outside += $9 }
/\(graphics\)$/ { gpu += $1 }
/Malloc Large$/ { large += $1 }
/mapped file$/  { files += $9 }
$NF == "TOTAL" && $1 > 0 {
    held = $1 + files + outside
    last = sprintf("%.2f %.1f %.1f %.1f %.1f %.1f %.1f %.1f %.1f",
        t, held/1e6, $1/1e6, (neural+outside)/1e6, large/1e6, gpu/1e6, files/1e6, $7/1e6, outside/1e6)
    print last
    fflush()
    if (held > max) { max = held; peak = last }
}
END {
    if (!last) exit 1
    print "peak", peak
    print "last", last
}'

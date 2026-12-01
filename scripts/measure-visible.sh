#!/bin/zsh
# 量“窗口可见”时的自身开销，并核对测量期间窗口真的在画。
# 用法：scripts/measure-visible.sh <App 路径> [秒数，默认 60] [附加环境变量，如 MM_OPAQUE=1 ...]
# 做法：带 MM_STATS 重启 App（它会把“画了多少次”写进文件），量一段时间里用掉的 CPU 时间，
# 同时报出这段时间画了多少次。画的次数明显少于“秒数 ÷ 刷新间隔”，说明窗口被挡住了，这次不算数。
set -euo pipefail
APP=$1; SECS=${2:-60}; shift; [[ $# -gt 0 ]] && shift
STATS=$(/usr/bin/mktemp -t mmstats)
ARGS=(-g --env "MM_STATS=$STATS" --env MM_NOACTIVATE=1)   # -g 和 MM_NOACTIVATE：不把 App 切到最前，免得抢走用户正在打字的焦点; for e in "$@"; do ARGS+=(--env "$e"); done
/usr/bin/pkill -x MacMonitor || true; /bin/sleep 1
/usr/bin/open "$APP" "${ARGS[@]}"; /bin/sleep 5
PID=$(/usr/bin/pgrep -x MacMonitor)
cpu() { /bin/ps -o time= -p "$PID" | /usr/bin/awk '{n=split($1,a,":"); t=0; for(i=1;i<=n;i++) t=t*60+a[i]; print t}'; }
A=$(cpu); DA=$(/bin/cat "$STATS"); /bin/sleep "$SECS"; B=$(cpu); DB=$(/bin/cat "$STATS")
/usr/bin/awk -v a="$A" -v b="$B" -v s="$SECS" -v d="$((DB-DA))" -v e="$*" \
  'BEGIN{printf "[%s] CPU 时间 %.2f 秒 / %d 秒 = %.2f%%（单核）；画了 %d 次；每画一次 %.1f 毫秒\n", e, b-a, s, (b-a)/s*100, d, (d>0 ? (b-a)/d*1000 : 0)}'
/bin/rm -f "$STATS"

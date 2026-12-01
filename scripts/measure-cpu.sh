#!/bin/zsh
# 量 App 自身的 CPU 开销：读某个进程在一段时间里累计用掉的 CPU 时间，除以这段时间。
# 用法：scripts/measure-cpu.sh <进程号> [秒数，默认 60]
# 结果是“占一个核心的百分之几”，和“活动监视器”的 % CPU 同口径。
set -euo pipefail
PID=$1; SECS=${2:-60}
cpu() { /bin/ps -o time= -p "$PID" | /usr/bin/awk '{n=split($1,a,":"); t=0; for(i=1;i<=n;i++) t=t*60+a[i]; print t}'; }
A=$(cpu); /bin/sleep "$SECS"; B=$(cpu)
/usr/bin/awk -v a="$A" -v b="$B" -v s="$SECS" 'BEGIN{printf "CPU 时间 %.2f 秒 / %d 秒 = %.2f%%（单核）\n", b-a, s, (b-a)/s*100}'
/bin/ps -o rss= -p "$PID" | /usr/bin/awk '{printf "常驻内存 %.1f MB\n", $1/1024}'

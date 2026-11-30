#!/bin/bash
# Follow-up runs after the first A/B pass: mix12_max (lost to a full disk), plus the p4 scan runs
# that failed on the original build. Same settings as run_ab.sh, but each run is capped at 20 MB
# of log, sampled for memory use, and takes its own duration.
OUT=${OUT:-$HOME/mbe-ab/results}
CLIENTS=10; DB=mbe-ab-db; NET=mbenet
URL=mysql://root:root@$DB/wlib_test
MIX12="p1=7,p2=45,p5=45,p4=3"
STATUS="'Questions','Com_begin','Com_commit','Com_rollback','Com_set_option','Com_stmt_prepare','Com_stmt_execute','Com_stmt_close','Com_select','Com_update','Com_insert','Innodb_data_fsyncs','Innodb_os_log_fsyncs','Bytes_received','Bytes_sent','Connections'"
mkdir -p "$OUT"/logs "$OUT"/status
log() { echo "$(date '+%F %T') $*" | tee -a "$OUT/run.log"; }
dbq() { docker exec $DB mariadb -uroot -proot -N -e "$1"; }
snap() { dbq "show global status where Variable_name in ($STATUS)" | sort; }

# tag variant mix duration
run_one() {
  local tag=$1 v=$2 mix=$3 dur=$4 cname="mbe-ab-run-$1"
  [ -s "$OUT/$tag.csv" ] && { log "skip $tag (done)"; return 0; }
  log "start $tag: clients=$CLIENTS mix=$mix duration=${dur}s load=$(cut -d' ' -f1-3 /proc/loadavg) disk=$(df -h / | awk 'NR==2{print $4}')"
  docker run --rm --network $NET wlib-mbe-sql:ab-$v mbeperf -f mbeperf-my.mbe.ini --url $URL --no-progress \
      -d 0 -n 1 -w 0 -j 1 -m p1=1 >"$OUT/logs/${tag}_setup.log" 2>&1 || { log "FAILED setup $tag"; return 1; }
  snap > "$OUT/status/$tag.before"
  : > "$OUT/logs/$tag.mem"
  ( sleep 5; while docker inspect $cname >/dev/null 2>&1; do
      echo "$(date +%s) $(docker stats --no-stream --format '{{.MemUsage}}' $cname 2>/dev/null)" >> "$OUT/logs/$tag.mem"; sleep 20; done ) &
  local sampler=$!
  docker run --rm --name $cname --network $NET -v "$OUT":/out wlib-mbe-sql:ab-$v bash -c \
    "TIMEFORMAT='client_cpu user=%U sys=%S real=%R'; time mbeperf -f mbeperf-my.mbe.ini --url $URL --no-progress --no-setup \
       -d $dur -j $CLIENTS -m '$mix' -R 0 --p5-lock direct --key-offset 0 --csv /out/$tag.csv" 2>&1 \
    | (head -c 20000000 >"$OUT/logs/$tag.log"; cat >/dev/null)
  local rc=${PIPESTATUS[0]}
  kill $sampler 2>/dev/null; wait $sampler 2>/dev/null
  snap > "$OUT/status/$tag.after"
  if [ $rc = 0 ] && [ -s "$OUT/$tag.csv" ]; then
    log "done  $tag: $(awk -F, '$1=="total"{printf "%.1f ops/s, %d errors", $6, $10}' "$OUT/$tag.csv")"
  else
    log "FAILED $tag rc=$rc (first error: $(grep -a -m1 ERROR "$OUT/logs/$tag.log" | sed 's/\x1b\[[0-9;]*m//g' | cut -c1-200))"
    docker rm -f $cname >/dev/null 2>&1; docker run --rm -v "$OUT":/o alpine rm -f /o/$tag.csv 2>/dev/null
    return 1
  fi
}

log "== extra start"
run_one mix12_max__opt  opt  "$MIX12" 600; sleep 10
run_one mix12_max__orig orig "$MIX12" 600; sleep 10
run_one p4mem__orig     orig "p4=1" 600; sleep 10
run_one p4mem__opt      opt  "p4=1" 600; sleep 10
run_one p4_scan__orig   orig "p4=1" 240
log "== extra end"
echo EXTRA_DONE >> "$OUT/run.log"

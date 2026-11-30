#!/bin/bash
# A/B comparison: wlib-mbe-sql with the original my.c (ab-orig) vs the optimised one (ab-opt).
# Alternates the variants within every scenario (order flipped each time) so that drift on the
# host is shared. Resumable: a finished run (its .csv) is skipped.
#   DURATION  seconds per run (default 600)    CLIENTS  client processes (default 10)
DURATION=${DURATION:-600}
CLIENTS=${CLIENTS:-10}
OUT=${OUT:-$HOME/mbe-ab/results}
DB=mbe-ab-db; NET=mbenet
URL=mysql://root:root@$DB/wlib_test
MIX12="p1=7,p2=45,p5=45,p4=3"
# name:mix:rate(0=unthrottled)
SCENARIOS=("p1_peek:p1=1:0" "p2_upsert:p2=1:0" "p5_altkey:p5=1:0" "p4_scan:p4=1:0" "mix12_max:$MIX12:0" "mix12_paced:$MIX12:2000")
VARS=(orig opt)
STATUS="'Questions','Com_begin','Com_commit','Com_rollback','Com_set_option','Com_stmt_prepare','Com_stmt_execute','Com_stmt_close','Com_select','Com_update','Com_insert','Innodb_data_fsyncs','Innodb_os_log_fsyncs','Bytes_received','Bytes_sent','Connections'"

mkdir -p "$OUT"/logs "$OUT"/status
log() { echo "$(date '+%F %T') $*" | tee -a "$OUT/run.log"; }
dbq() { docker exec $DB mariadb -uroot -proot -N -e "$1"; }
snap() { dbq "show global status where Variable_name in ($STATUS)" | sort; }

run_one() { # scenario-spec variant
  IFS=: read -r name mix rate <<<"$1"; local v=$2 tag="${1%%:*}__$2"
  [ -s "$OUT/$tag.csv" ] && { log "skip $tag (done)"; return 0; }
  log "start $tag: clients=$CLIENTS mix=$mix rate=$rate duration=${DURATION}s load=$(cut -d' ' -f1-3 /proc/loadavg)"
  # fresh table, loaded once, then the clients run with --no-setup
  docker run --rm --network $NET wlib-mbe-sql:ab-$v mbeperf -f mbeperf-my.mbe.ini --url $URL --no-progress \
      -d 0 -n 1 -w 0 -j 1 -m p1=1 >"$OUT/logs/${tag}_setup.log" 2>&1 || { log "FAILED setup $tag"; return 1; }
  snap > "$OUT/status/$tag.before"
  docker run --rm --network $NET -v "$OUT":/out wlib-mbe-sql:ab-$v bash -c \
    "TIMEFORMAT='client_cpu user=%U sys=%S real=%R'; time mbeperf -f mbeperf-my.mbe.ini --url $URL --no-progress --no-setup \
       -d $DURATION -j $CLIENTS -m '$mix' -R $rate --p5-lock direct --key-offset 0 --csv /out/$tag.csv" \
    >"$OUT/logs/$tag.log" 2>&1
  local rc=$?
  snap > "$OUT/status/$tag.after"
  [ $rc = 0 ] && [ -s "$OUT/$tag.csv" ] || { log "FAILED $tag rc=$rc"; rm -f "$OUT/$tag.csv"; return 1; }
  log "done  $tag: $(awk -F, '$1=="total"{printf "%.1f ops/s, %d errors", $6, $10}' "$OUT/$tag.csv")"
}

log "== A/B start: clients=$CLIENTS duration=${DURATION}s db=$(dbq 'select version()') flush=$(dbq 'select @@innodb_flush_log_at_trx_commit')"
i=0
for s in "${SCENARIOS[@]}"; do
  if [ $((i % 2)) = 0 ]; then order=(orig opt); else order=(opt orig); fi
  for v in "${order[@]}"; do
    run_one "$s" $v || { log "retry ${s%%:*}/$v in 30s"; sleep 30; run_one "$s" $v || echo "${s%%:*}__$v" >> "$OUT/failed.txt"; }
    sleep 10
  done
  i=$((i+1))
done
log "== A/B end (failed: $(cat "$OUT/failed.txt" 2>/dev/null | tr '\n' ' '))"
echo ALL_DONE >> "$OUT/run.log"

#!/bin/bash
# A/B against a managed MariaDB instance over TLS, run from a workstation with Docker.
# Needs in the environment: CLOUD_HOST CLOUD_USER CLOUD_PW (never written to disk; scrubbed from logs).
#   DURATION seconds per run (default 180)  CLIENTS (default 10)  ROWS (default 2000)  OUT results dir
DURATION=${DURATION:-180}; CLIENTS=${CLIENTS:-10}; ROWS=${ROWS:-2000}
OUT=${OUT:?}; DBN=wlib_test; PORT=3306
URL="mysql://$CLOUD_USER:$CLOUD_PW@$CLOUD_HOST:$PORT/$DBN"
MIX12="p1=7,p2=45,p5=45,p4=3"
SCENARIOS=("p1_peek:p1=1" "p2_upsert:p2=1" "p5_altkey:p5=1" "p4_scan:p4=1" "mix12:$MIX12")
STATUS="'Questions','Com_begin','Com_commit','Com_rollback','Com_set_option','Com_stmt_execute','Com_select','Com_update','Com_insert','Bytes_received','Bytes_sent','Connections'"
mkdir -p "$OUT"/logs "$OUT"/status
scrub() { sed "s|$CLOUD_PW|***|g"; }
log() { echo "$(date '+%F %T') $*" | tee -a "$OUT/run.log"; }
dbq() { docker run --rm -e MYSQL_PWD="$CLOUD_PW" mariadb:11.4 mariadb -h $CLOUD_HOST -P $PORT -u $CLOUD_USER -N -e "$1" 2>/dev/null; }
snap() { dbq "show global status where Variable_name in ($STATUS)" | sort; }
# perf LIMIT_SECONDS NAME docker-args...: a run that is killed if it takes longer than LIMIT
perf() { local lim=$1 name=$2; shift 2
  ( exec >/dev/null 2>&1; sleep $lim; docker rm -f $name ) & local w=$!
  docker run --rm --name $name --platform linux/amd64 -e WMBE_MYSQL_SSL=1 "$@"; local rc=$?
  kill $w 2>/dev/null; wait $w 2>/dev/null; return $rc; }

run_one() { # name:mix variant
  local name=${1%%:*} mix=${1#*:} v=$2 tag="${1%%:*}__$2"
  [ -s "$OUT/$tag.csv" ] && { log "skip $tag"; return 0; }
  log "start $tag: clients=$CLIENTS rows=$ROWS mix=$mix duration=${DURATION}s"
  perf 300 mbeperf-setup wlib-mbe-sql:cloud-$v mbeperf -f mbeperf-my.mbe.ini --url "$URL" --no-progress -r $ROWS \
      -d 0 -n 1 -w 0 -j 1 -m p1=1 2>&1 | scrub >"$OUT/logs/${tag}_setup.log"
  [ "${PIPESTATUS[0]}" = 0 ] || { log "FAILED setup $tag"; return 1; }
  snap > "$OUT/status/$tag.before"
  perf $((DURATION+180)) mbeperf-run -v "$OUT":/out wlib-mbe-sql:cloud-$v bash -c \
    "TIMEFORMAT='client_cpu user=%U sys=%S real=%R'; time mbeperf -f mbeperf-my.mbe.ini --url '$URL' --no-progress --no-setup -r $ROWS \
       -d $DURATION -j $CLIENTS -m '$mix' --p5-lock direct --key-offset 0 --csv /out/$tag.csv" 2>&1 \
    | scrub | (head -c 5000000 >"$OUT/logs/$tag.log"; cat >/dev/null)
  local rc=${PIPESTATUS[0]}
  snap > "$OUT/status/$tag.after"
  if [ -s "$OUT/$tag.csv" ]; then
    log "done  $tag: $(awk -F, '$1=="total"{printf "%.1f ops/s, %d errors", $6, $10}' "$OUT/$tag.csv")"
  else log "FAILED $tag rc=$rc"; return 1; fi
}

log "== cloud A/B start: host=$CLOUD_HOST clients=$CLIENTS duration=${DURATION}s rows=$ROWS server=$(dbq 'select version()')"
i=0
for s in "${SCENARIOS[@]}"; do
  if [ $((i % 2)) = 0 ]; then order=(orig opt); else order=(opt orig); fi
  for v in "${order[@]}"; do
    run_one "$s" $v || { log "retry ${s%%:*}/$v in 20s"; sleep 20; run_one "$s" $v || echo "${s%%:*}__$v" >> "$OUT/failed.txt"; }
    sleep 5
  done
  i=$((i+1))
done
log "== cloud A/B end (failed: $(cat "$OUT/failed.txt" 2>/dev/null | tr '\n' ' '))"
echo ALL_DONE >> "$OUT/run.log"

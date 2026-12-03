#!/bin/bash
# "Enscribe Performance Test.md" matrix against a managed MariaDB instance over TLS, load generated on llama.local.
# Resumable: a run whose CSV exists is skipped. A fresh table (ROWS rows) is created before every run.
# Needs in the environment: CLOUD_HOST CLOUD_USER CLOUD_PW (never written to disk; scrubbed from logs).
#   DURATION (600)  CLIENTS_LIST ("1 10 100 1000")  ROWS (10000)  VARIANT (opt)  MIXSEL  OUT  PER_POD (100)
DURATION=${DURATION:-600}; CLIENTS_LIST=${CLIENTS_LIST:-"1 10 100 1000"}; ROWS=${ROWS:-10000}; V=${VARIANT:-opt}
PER_POD=${PER_POD:-100}; OUT=${OUT:?}; DBN=wlib_test; PORT=3306; HERE=$(cd "$(dirname "$0")" && pwd)
URL="mysql://$CLOUD_USER:$CLOUD_PW@$CLOUD_HOST:$PORT/$DBN"
# mix 06 (p6) does not exist: the EIR analysis has no p6
declare -A MIX=( [01]="p1=1" [02]="p2=1" [03]="p3=1" [04]="p4=1" [05]="p5=1" [07]="p7=1"
  [08]="p1=49,p2=49,p4=2" [09]="p1=33,p2=33,p3=33" [10]="p1=49,p5=49,p4=2"
  [11]="p1=33,p5=33,p3=33" [12]="p1=7,p2=45,p5=45,p4=3" )
MIXSEL=${MIXSEL:-"01 02 03 04 05 07 08 09 10 11 12"}
STATUS="'Questions','Com_begin','Com_commit','Com_rollback','Com_set_option','Com_stmt_execute','Com_select','Com_update','Com_insert','Bytes_received','Bytes_sent','Connections','Max_used_connections','Aborted_connects'"
mkdir -p "$OUT"/logs "$OUT"/status "$OUT"/raw
scrub() { sed "s|$CLOUD_PW|***|g"; }
log() { echo "$(date '+%F %T') $*" | tee -a "$OUT/run.log"; }
dbq() { docker run --rm -e MYSQL_PWD="$CLOUD_PW" mariadb:11.4 mariadb -h $CLOUD_HOST -P $PORT -u $CLOUD_USER -N -e "$1" 2>/dev/null; }
snap() { dbq "show global status where Variable_name in ($STATUS)" | sort; }
pods_running() { docker ps -q --filter "name=mbeperf-$1-" | wc -l; }

run_one() { # clients mixnum
  local c=$1 n=$2 mix=${MIX[$2]} tag="c$1_mix$2" pods=1 j=$1 k
  [ "$c" -gt "$PER_POD" ] && { pods=$((c / PER_POD)); j=$PER_POD; }
  [ -s "$OUT/$tag.csv" ] && { log "skip $tag (done)"; return 0; }
  log "start $tag: clients=$c ($pods x $j) mix=$mix duration=${DURATION}s rows=$ROWS load=$(cut -d' ' -f1-3 /proc/loadavg)"
  rm -f "$OUT"/raw/${tag}_pod*.csv
  # fresh table: the setup run drops and recreates it and loads $ROWS rows
  timeout 900 docker run --rm --name mbeperf-setup-$tag -e WMBE_MYSQL_SSL=1 wlib-mbe-sql:cloud-$V mbeperf -f mbeperf-my.mbe.ini \
      --url "$URL" --no-progress -r $ROWS -d 0 -n 1 -w 0 -j 1 -m p1=1 2>&1 | scrub >"$OUT/logs/${tag}_setup.log"
  [ "${PIPESTATUS[0]}" = 0 ] || { docker rm -f mbeperf-setup-$tag >/dev/null 2>&1; log "FAILED setup $tag"; return 1; }
  snap > "$OUT/status/$tag.before"
  for k in $(seq 1 $pods); do
    docker run -d --name mbeperf-$tag-$k -e WMBE_MYSQL_SSL=1 -v "$OUT":/out wlib-mbe-sql:cloud-$V mbeperf -f mbeperf-my.mbe.ini \
      --url "$URL" --no-progress --no-setup -r $ROWS -d $DURATION -j $j -m "$mix" --p5-lock direct \
      --key-offset $(( (k - 1) * 1000000000 )) --csv /out/raw/${tag}_pod$k.csv >/dev/null
  done
  # wait for the pods, but no longer than DURATION + 300 s
  local deadline=$(( $(date +%s) + DURATION + 300 ))
  while [ "$(pods_running $tag)" != 0 ] && [ $(date +%s) -lt $deadline ]; do sleep 5; done
  local bad=0
  for k in $(seq 1 $pods); do
    local name=mbeperf-$tag-$k rc
    if docker ps -q --filter name=$name | grep -q .; then docker rm -f $name >/dev/null 2>&1; rc=timeout
    else rc=$(docker inspect -f '{{.State.ExitCode}}' $name 2>/dev/null); fi
    docker logs $name 2>&1 | scrub | head -c 2000000 > "$OUT/logs/${tag}_pod$k.log"
    docker rm $name >/dev/null 2>&1
    { [ "$rc" != 0 ] || [ ! -s "$OUT/raw/${tag}_pod$k.csv" ]; } && { bad=1; log "pod $k of $tag failed ($rc)"; }
  done
  snap > "$OUT/status/$tag.after"
  log "table after $tag: $(dbq "select table_rows, round(data_length/1048576), round(index_length/1048576) from information_schema.tables where table_schema='$DBN' and table_name='mbeperf'" | tr '\t' ' ') (rows, data MB, index MB)"
  [ $bad = 1 ] && return 1
  python3 "$HERE/combine.py" "$OUT" "$tag" || return 1
  log "done  $tag: $(awk -F, '$1=="total"{printf "%.1f ops/s, %d errors", $6, $10}' "$OUT/$tag.csv")"
}

log "== matrix start: build=$V clients=[$CLIENTS_LIST] mixes=[$MIXSEL] duration=${DURATION}s rows=$ROWS server=$(dbq 'select version()') max_connections=$(dbq 'select @@max_connections')"
dbq "create database if not exists $DBN"
for c in $CLIENTS_LIST; do for n in $MIXSEL; do
  run_one $c $n || { log "retry c$c/mix$n in 30s"; sleep 30; run_one $c $n || echo "c${c}_mix$n" >> "$OUT/failed.txt"; }
  sleep 10
done; done
# leave the instance as it was found
dbq "drop database if exists $DBN" && log "dropped scratch database $DBN"
log "== matrix end (failed: $(cat "$OUT/failed.txt" 2>/dev/null | tr '\n' ' '))"
echo ALL_DONE >> "$OUT/run.log"

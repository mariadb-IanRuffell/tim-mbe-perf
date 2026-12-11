#!/bin/bash
# 1,000-client runs of the "Enscribe Performance Test.md" matrix with the load generated from GCP VMs
# (europe-west2). Runs from a workstation; drives the VMs over ssh. Resumable: a run whose CSV exists is skipped.
# Needs in the environment: CLOUD_HOST CLOUD_USER CLOUD_PW  (never written to disk; scrubbed from logs)
#   VMS: space separated VM external IPs (default: the five mbe-lg VMs)   OUT: results dir
#   DURATION (600)  MIXSEL ("01 02 03 04 05 07 08 09 10 11 12")  ROWS (10000)  PODS (10)  POD_CLIENTS (100)
#   EXTRA_ENV: more docker run options for the pods, e.g. "-e WMBE_MYSQL_COMMIT_PIGGYBACK=0"
#   IMG (wlib-mbe-sql:cloud-opt)  PIGGY (1): WMBE_MYSQL_TX_PIGGYBACK for builds that have it
#   SSH_USER (ian_ruffell) / SSH_KEY (~/.ssh/google_compute_engine): how to log in to the VMs (gcp_setup.sh creates them)
#   SKIP_SETUP: set to use the table already in the database (preloaded another way)
#   WARMUP (0): seconds of warm-up per pod (mbeperf -w), not measured; the server counters are then read over the
#   window in which all pods are measuring (status/<tag>.window holds its start and end, in epoch seconds)
#   BULKLOAD: set to load ROWS rows with SQL (about 25 s for 10 million) instead of mbeperf's loader (about 700 rows/s)
#   STAGGER (2): seconds between starting pods on different VMs;  WAVE_GAP (8): seconds between a VM's 1st and 2nd pod
DURATION=${DURATION:-600}; WARMUP=${WARMUP:-0}; ROWS=${ROWS:-10000}; PODS=${PODS:-10}; PC=${POD_CLIENTS:-100}
STAGGER=${STAGGER:-2}; WAVE_GAP=${WAVE_GAP:-8}; OUT=${OUT:?}; DBN=wlib_test; PORT=3306; IMG=${IMG:-wlib-mbe-sql:cloud-opt}; PIGGY=${PIGGY:-1}
SSH_USER=${SSH_USER:-ian_ruffell}; SSH_KEY=${SSH_KEY:-$HOME/.ssh/google_compute_engine}
HERE=$(cd "$(dirname "$0")" && pwd); read -r -a VM <<< "${VMS:-35.246.90.41 34.105.166.81 34.147.162.105 34.153.137.189 34.153.166.192}"
NV=${#VM[@]}
mixof() { case $1 in 01) echo p1=1;; 02) echo p2=1;; 03) echo p3=1;; 04) echo p4=1;; 05) echo p5=1;; 07) echo p7=1;;
  08) echo p1=49,p2=49,p4=2;; 09) echo p1=33,p2=33,p3=33;; 10) echo p1=49,p5=49,p4=2;; 11) echo p1=33,p5=33,p3=33;;
  12) echo p1=7,p2=45,p5=45,p4=3;; esac; }   # mix 06 does not exist: the EIR analysis has no p6
MIXSEL=${MIXSEL:-"01 02 03 04 05 07 08 09 10 11 12"}
STATUS="'Questions','Com_begin','Com_commit','Com_rollback','Com_set_option','Com_stmt_execute','Bytes_received','Bytes_sent','Connections','Max_used_connections','Aborted_connects','Innodb_log_waits','Innodb_os_log_fsyncs','Innodb_row_lock_waits','Innodb_data_fsyncs'"
URL="mysql://$CLOUD_USER:$CLOUD_PW@$CLOUD_HOST:$PORT/$DBN"
SSHO=(-i "$SSH_KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
      -o ConnectTimeout=15 -o ServerAliveInterval=20 -o ControlMaster=auto -o ControlPath=/tmp/mbe-ssh-%h -o ControlPersist=600)
mkdir -p "$OUT"/logs "$OUT"/status "$OUT"/raw
scrub() { sed "s|$CLOUD_PW|***|g"; }
log() { echo "$(date '+%F %T') $*" | tee -a "$OUT/run.log"; }
# on <vm index> <command...>: run on a VM; the secrets travel over stdin, not the command line
on() { local i=$1; shift; { printf 'export CLOUD_PW=%q CLOUD_HOST=%q CLOUD_USER=%q URL=%q\n' "$CLOUD_PW" "$CLOUD_HOST" "$CLOUD_USER" "$URL"; echo "$*"; } \
         | ssh "${SSHO[@]}" "$SSH_USER@${VM[$i]}" 'bash -s'; }
dbq() { on 0 "sudo docker run --rm -e MYSQL_PWD=\"\$CLOUD_PW\" mariadb:11.4 mariadb -h \$CLOUD_HOST -P $PORT -u \$CLOUD_USER --ssl --skip-ssl-verify-server-cert -N -e \"$1\" 2>/dev/null"; }
snap() { dbq "show global status where Variable_name in ($STATUS)" | sort; }

run_one() { # mixnum
  local n=$1 mix=$(mixof $1) tag="c1000_mix$1" p v
  [ -s "$OUT/$tag.csv" ] && { log "skip $tag (done)"; return 0; }
  log "start $tag: clients=$((PODS*PC)) ($PODS pods x $PC on $NV VMs) mix=$mix duration=${DURATION}s rows=$ROWS"
  rm -f "$OUT"/raw/${tag}_pod*.csv
  if [ -n "$BULKLOAD" ]; then
    on 0 "q() { sudo docker run --rm -e MYSQL_PWD=\"\$CLOUD_PW\" mariadb:11.4 mariadb -h \$CLOUD_HOST -P $PORT -u \$CLOUD_USER -D $DBN -N -e \"\$1\" 2>&1 | grep -vi warning; }
      [ \"\$(q \"select count(*) from information_schema.tables where table_schema='$DBN' and table_name='mbeperf'\")\" = 1 ] || \
        sudo docker run --rm -e WMBE_MYSQL_SSL=1 $IMG mbeperf -f mbeperf-my.mbe.ini --url \"\$URL\" --no-progress -r 1 -d 0 -n 1 -w 0 -j 1 -m p1=1 >/dev/null 2>&1
      q 'truncate table mbeperf'
      for k in \$(seq 0 $(( (ROWS + 999999) / 1000000 - 1 ))); do ( lo=\$((k*1000000)); hi=\$((lo+999999)); [ \$hi -ge $ROWS ] && hi=$((ROWS-1)); q \"insert into mbeperf (uid,rkey,data) select seq+1000000, hex(concat(lpad(10000000000000+floor(seq/3),14,'0'), lpad(2220100000000000+seq,16,'0'))), repeat('0',84) from seq_\${lo}_to_\${hi}\" ) & done; wait
      echo loaded \$(q 'select count(*) from mbeperf')" 2>&1 | scrub >"$OUT/logs/${tag}_setup.log"
    grep -q "^loaded $ROWS\$" "$OUT/logs/${tag}_setup.log" || { log "FAILED bulk load $tag: $(tail -2 "$OUT/logs/${tag}_setup.log" | tr '\n' ' ')"; return 1; }
  elif [ -z "$SKIP_SETUP" ]; then
  on 0 "sudo docker rm -f setup >/dev/null 2>&1; timeout 900 sudo docker run --rm --name setup -e WMBE_MYSQL_SSL=1 $IMG mbeperf -f mbeperf-my.mbe.ini --url \"\$URL\" --no-progress -r $ROWS -d 0 -n 1 -w 0 -j 1 -m p1=1" 2>&1 \
    | scrub >"$OUT/logs/${tag}_setup.log"
  [ "${PIPESTATUS[0]}" = 0 ] || { log "FAILED setup $tag"; return 1; }
  fi
  [ "$WARMUP" = 0 ] && snap > "$OUT/status/$tag.before"
  for v in $(seq 0 $((NV-1))); do on $v "sudo docker rm -f \$(sudo docker ps -aq --filter name=pod) >/dev/null 2>&1; rm -rf ~/out; mkdir -p ~/out" ; done
  for v in $(seq 0 $((NV-1))); do on $v 'rm -f ~/cpu.txt; nohup sar -u 5 >~/cpu.txt 2>&1 </dev/null &' ; done
  # pods go out in waves: pod p runs on VM (p-1) mod NV; a VM's second pod starts WAVE_GAP seconds after its first
  local t_first=0 t_last=0
  for p in $(seq 1 $PODS); do
    v=$(( (p-1) % NV ))
    [ $p = $PODS ] && t_last=$(date +%s)
    on $v "sudo docker run -d --name pod$p -e WMBE_MYSQL_SSL=1 -e WMBE_MYSQL_TX_PIGGYBACK=$PIGGY $EXTRA_ENV -v ~/out:/out $IMG mbeperf -f mbeperf-my.mbe.ini --url \"\$URL\" --no-progress --no-setup -r $ROWS -w $WARMUP -d $DURATION -j $PC -m '$mix' --p5-lock direct --key-offset $(( (p-1) * 1000000000 )) --csv /out/pod$p.csv >/dev/null"
    [ $p = 1 ] && t_first=$(date +%s)
    if [ $(( p % NV )) = 0 ] && [ $p -lt $PODS ]; then sleep $WAVE_GAP; else sleep $STAGGER; fi
  done
  if [ "$WARMUP" != 0 ]; then
    # the window in which every pod is measuring: from the last pod's warm-up end to the first pod's end
    local w0=$(( t_last + WARMUP )) w1=$(( t_first + WARMUP + DURATION ))
    while [ $(date +%s) -lt $w0 ]; do sleep 1; done; snap > "$OUT/status/$tag.before"; w0=$(date +%s)
    while [ $(date +%s) -lt $w1 ]; do sleep 1; done; snap > "$OUT/status/$tag.after"; w1=$(date +%s)
    echo "$w0 $w1" > "$OUT/status/$tag.window"
  fi
  local deadline=$(( $(date +%s) + DURATION + 300 )) running=1
  while [ $running != 0 ] && [ $(date +%s) -lt $deadline ]; do
    sleep 10; running=0
    for v in $(seq 0 $((NV-1))); do running=$(( running + $(on $v "sudo docker ps -q --filter name=pod | wc -l" 2>/dev/null || echo 1) )); done
  done
  for v in $(seq 0 $((NV-1))); do on $v 'pkill sar' >/dev/null 2>&1; on $v 'cat ~/cpu.txt' > "$OUT/logs/${tag}_cpu_vm$v.txt"; done
  local bad=0
  for p in $(seq 1 $PODS); do
    v=$(( (p-1) % NV )); local rc
    if [ "$(on $v "sudo docker ps -q --filter name=pod$p | wc -l")" != 0 ]; then on $v "sudo docker rm -f pod$p >/dev/null"; rc=timeout
    else rc=$(on $v "sudo docker inspect -f '{{.State.ExitCode}}' pod$p"); fi
    on $v "sudo docker logs pod$p 2>&1 | head -c 2000000" | scrub > "$OUT/logs/${tag}_pod$p.$(date +%H%M%S).log"
    on $v "cat ~/out/pod$p.csv 2>/dev/null" > "$OUT/raw/${tag}_pod$p.csv"
    on $v "sudo docker rm pod$p >/dev/null 2>&1; rm -f ~/out/pod$p.csv"
    { [ "$rc" != 0 ] || [ ! -s "$OUT/raw/${tag}_pod$p.csv" ]; } && { bad=1; rm -f "$OUT/raw/${tag}_pod$p.csv"; log "pod $p of $tag failed ($rc)"; }
  done
  [ "$WARMUP" = 0 ] && snap > "$OUT/status/$tag.after"
  log "table after $tag: $(dbq "select table_rows, round(data_length/1048576), round(index_length/1048576) from information_schema.tables where table_schema='$DBN' and table_name='mbeperf'" | tr '\t' ' ') (rows, data MB, index MB)"
  [ $bad = 1 ] && return 1
  python3 -I "$HERE/combine.py" "$OUT" "$tag" || return 1
  log "done  $tag: $(awk -F, '$1=="total"{printf "%.1f ops/s, %d errors", $6, $10}' "$OUT/$tag.csv")"
}

log "== gcp matrix start: build=opt VMs=$NV pods=$PODS x $PC mixes=[$MIXSEL] duration=${DURATION}s rows=$ROWS server=$(dbq 'select version()') max_connections=$(dbq 'select @@max_connections')"
dbq "create database if not exists $DBN" >/dev/null
for n in $MIXSEL; do
  run_one $n || { log "retry mix$n in 30s"; sleep 30; run_one $n || echo "c1000_mix$n" >> "$OUT/failed.txt"; }
  sleep 10
done
dbq "drop database if exists $DBN" >/dev/null && log "dropped scratch database $DBN"
log "== gcp matrix end (failed: $(cat "$OUT/failed.txt" 2>/dev/null | tr '\n' ' '))"
echo ALL_DONE >> "$OUT/run.log"

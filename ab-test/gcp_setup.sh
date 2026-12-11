#!/bin/bash
# Creates and removes the load-generator VMs that run_gcp.sh drives.
#
#   ./gcp_setup.sh up       create the firewall rule and the VMs, load the benchmark image on them, print VMS
#   ./gcp_setup.sh status   list the VMs
#   ./gcp_setup.sh down     delete the VMs (with their disks), the reserved addresses and the firewall rules
#
#   ./gcp_setup.sh dash            deploy the live dashboard (dashboard/) on one of the VMs and print its address
#   ./gcp_setup.sh dash-sync DIR   keep copying the run files of the results directory DIR to the dashboard (until ctrl-c)
#   ./gcp_setup.sh dash-stop       stop the dashboard processes on the VM
#   "dash" needs CLOUD_HOST, CLOUD_USER and CLOUD_PW in the environment (the collector reads the server's status counters).
#
# Needs gcloud (logged in, with access to the project) and, for "up", docker with the image IMAGE on this machine.
# The address list it prints has to be allowlisted on the MariaDB instance before run_gcp.sh can connect.

# ============================ settings: override any of them from the environment ============================
PROJECT=${PROJECT:-mariadb-tam}                         # GCP project
REGION=${REGION:-europe-west2}                          # region of the VMs and of the reserved addresses
ZONES=${ZONES:-"europe-west2-a europe-west2-b europe-west2-c"}   # tried in this order, per VM, if a zone has no capacity
VM_COUNT=${VM_COUNT:-5}                                 # run_gcp.sh runs PODS (10) pods over these: 2 per VM with 5
MACHINE_TYPE=${MACHINE_TYPE:-n2-standard-8}             # 8 vCPU 
BOOT_DISK_GB=${BOOT_DISK_GB:-30}
IMAGE_FAMILY=${IMAGE_FAMILY:-debian-12}                 # the VM operating system image
IMAGE_PROJECT=${IMAGE_PROJECT:-debian-cloud}
NAME_PREFIX=${NAME_PREFIX:-mbe-lg}                      # VMs are <prefix>-1 ... <prefix>-N, the firewall rule <prefix>-ssh
LABEL=${LABEL:-purpose=mbe-perf-loadgen}                # put on the VMs; "status" and "down" find them by it
NETWORK=${NETWORK:-default}
RESERVE_IPS=${RESERVE_IPS:-no}                          # yes: reserve static external addresses (kept when a VM is stopped)
SSH_SOURCE=${SSH_SOURCE:-auto}                          # CIDR allowed to ssh in; auto = this machine's public address
SSH_USER=${SSH_USER:-ian_ruffell}                       # the user ssh logs in as (run_gcp.sh uses the same SSH_USER)
SSH_KEY=${SSH_KEY:-$HOME/.ssh/google_compute_engine}    # (and the same SSH_KEY)
IMAGE=${IMAGE:-wlib-mbe-sql:cloud-opt}                  # benchmark image: must exist in the local docker
IMAGE_TGZ=${IMAGE_TGZ:-/tmp/mbe-img.tgz}                # where the saved image is kept; reused if it is there
STARTUP_WAIT_S=${STARTUP_WAIT_S:-600}                   # how long to wait for a VM to install docker
DASH_VM=${DASH_VM:-last}                                # the VM that serves the dashboard: its number (1..N), or "last"
DASH_PORT=${DASH_PORT:-8765}
DASH_SOURCE=${DASH_SOURCE:-$SSH_SOURCE}                 # CIDR allowed to open the dashboard (it has no login); auto = this machine
DASH_SYNC_S=${DASH_SYNC_S:-20}                          # seconds between copies of the run files in dash-sync
# ==============================================================================================================

G() { gcloud --project "$PROJECT" "$@"; }
SSHO=(-i "$SSH_KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=15)
STATE=$(mktemp -d)
trap 'rm -rf "$STATE"' EXIT

startup_script() {
  cat <<'EOF'
#!/bin/bash
command -v docker >/dev/null || { apt-get update -qq && apt-get install -y -qq docker.io python3 sysstat >/dev/null; }
sysctl -w net.ipv4.ip_local_port_range="1024 65535" net.core.somaxconn=4096 >/dev/null
echo ready > /tmp/startup-done
EOF
}

vm_list() {  # name zone external-ip, one VM per line, sorted by name
  G compute instances list --filter="labels.${LABEL%%=*}=${LABEL#*=}" \
    --format='value(name,zone.basename(),networkInterfaces[0].accessConfigs[0].natIP)' 2>/dev/null | sort
}

up() {
  command -v gcloud >/dev/null || { echo "gcloud not found" >&2; exit 1; }
  [ -f "$SSH_KEY" ] || { echo "no ssh key at $SSH_KEY: run 'gcloud compute ssh' against any VM once to create it, or set SSH_KEY" >&2; exit 1; }
  docker image inspect "$IMAGE" >/dev/null 2>&1 || [ -s "$IMAGE_TGZ" ] || { echo "image $IMAGE is not in the local docker and $IMAGE_TGZ does not exist" >&2; exit 1; }
  [ -n "$(vm_list)" ] && { echo "VMs with the label ${LABEL} exist already (run '$0 down' first):"; vm_list; exit 1; }

  local src=$SSH_SOURCE
  [ "$src" = auto ] && src="$(curl -s https://checkip.amazonaws.com)/32"
  echo "firewall: ssh from $src to VMs tagged $NAME_PREFIX"
  G compute firewall-rules create "$NAME_PREFIX-ssh" --network="$NETWORK" --allow=tcp:22 --source-ranges="$src" \
    --target-tags="$NAME_PREFIX" >/dev/null || exit 1
  startup_script > "$STATE/startup.sh"

  echo "creating $VM_COUNT x $MACHINE_TYPE"
  local i
  for i in $(seq 1 "$VM_COUNT"); do
    (
      addr=()
      if [ "$RESERVE_IPS" = yes ]; then
        G compute addresses create "$NAME_PREFIX-ip-$i" --region="$REGION" >/dev/null 2>&1
        addr=(--address="$(G compute addresses describe "$NAME_PREFIX-ip-$i" --region="$REGION" --format='value(address)')")
      fi
      for z in $ZONES; do
        if G compute instances create "$NAME_PREFIX-$i" --zone="$z" --machine-type="$MACHINE_TYPE" --image-family="$IMAGE_FAMILY" \
             --image-project="$IMAGE_PROJECT" --boot-disk-size="${BOOT_DISK_GB}GB" --tags="$NAME_PREFIX" "${addr[@]}" \
             --metadata-from-file=startup-script="$STATE/startup.sh" --labels="$LABEL" >/dev/null 2>&1; then
          echo "$z" > "$STATE/zone$i"; break
        fi
      done
    ) &
  done
  wait
  local n=0 ips=""
  for i in $(seq 1 "$VM_COUNT"); do [ -s "$STATE/zone$i" ] && n=$((n+1)) || echo "VM $NAME_PREFIX-$i could not be created in any of: $ZONES" >&2; done
  [ "$n" = "$VM_COUNT" ] || { echo "only $n of $VM_COUNT VMs were created: fix the cause and run '$0 down' before trying again" >&2; exit 1; }
  vm_list | while read -r name zone ip; do echo "  $name  $zone  $ip"; done
  ips=$(vm_list | awk '{printf "%s%s", (NR>1?" ":""), $3}')

  [ -s "$IMAGE_TGZ" ] || { echo "saving $IMAGE to $IMAGE_TGZ"; docker save "$IMAGE" | gzip > "$IMAGE_TGZ"; }
  echo "waiting for docker on the VMs and loading $IMAGE"
  local ip
  for ip in $ips; do
    (
      t=0
      until ssh "${SSHO[@]}" "$SSH_USER@$ip" 'test -f /tmp/startup-done' 2>/dev/null; do
        t=$((t+10)); [ $t -gt "$STARTUP_WAIT_S" ] && { echo "$ip: not ready (ssh failed or docker not installed)"; exit 1; }; sleep 10
      done
      ssh "${SSHO[@]}" "$SSH_USER@$ip" 'sudo docker load' < "$IMAGE_TGZ" > "$STATE/load-$ip" 2>&1 && echo "$ip: $(tail -1 "$STATE/load-$ip")" || { echo "$ip: image load failed"; exit 1; }
    ) &
  done
  wait
  echo
  echo "Allowlist these addresses on the MariaDB instance, then run run_gcp.sh with:"
  echo "  export VMS=\"$ips\""
  echo "(run_gcp.sh logs in as SSH_USER=$SSH_USER with SSH_KEY=$SSH_KEY: export them if they are not the defaults)"
}

down() {
  local rows; rows=$(vm_list)
  if [ -n "$rows" ]; then
    while read -r name zone ip; do
      ( G compute instances delete "$name" --zone="$zone" --delete-disks=all -q >/dev/null 2>&1 && echo "deleted VM $name" ) &
    done <<< "$rows"
    wait
  fi
  local a
  for a in $(G compute addresses list --filter="name~^${NAME_PREFIX}-ip-" --format='value(name)' 2>/dev/null); do
    G compute addresses delete "$a" --region="$REGION" -q >/dev/null 2>&1 && echo "deleted address $a"
  done
  local r
  for r in "$NAME_PREFIX-ssh" "$NAME_PREFIX-dash" "$NAME_PREFIX-internal-ssh"; do
    G compute firewall-rules delete "$r" -q >/dev/null 2>&1 && echo "deleted firewall rule $r"
  done
  echo "left: $(vm_list | wc -l | tr -d ' ') VMs with the label ${LABEL}"
  echo "Remember to remove the VM addresses from the MariaDB instance allowlist."
}

# ---- live dashboard -----------------------------------------------------------------------------------------
HERE=$(cd "$(dirname "$0")" && pwd)

vm_internal() {  # name internal-ip
  G compute instances list --filter="labels.${LABEL%%=*}=${LABEL#*=}" --format='value(name,networkInterfaces[0].networkIP)' 2>/dev/null | sort
}

dash_target() {  # sets DASH_IP (external address of the dashboard VM) and INTERNAL_IPS (all VMs, internal)
  local rows n idx
  rows=$(vm_list); [ -n "$rows" ] || { echo "no VMs with the label $LABEL: run '$0 up' first" >&2; exit 1; }
  n=$(echo "$rows" | wc -l | tr -d ' ')
  idx=$DASH_VM; [ "$idx" = last ] && idx=$n
  DASH_IP=$(echo "$rows" | sed -n "${idx}p" | awk '{print $3}')
  [ -n "$DASH_IP" ] || { echo "there is no VM number $DASH_VM" >&2; exit 1; }
  ALL_IPS=$(echo "$rows" | awk '{printf "%s%s", (NR>1?" ":""), $3}')
  INTERNAL_IPS=$(vm_internal | awk '{printf "%s%s", (NR>1?" ":""), $2}')
}

dash() {
  : "${CLOUD_HOST:?set CLOUD_HOST}" "${CLOUD_USER:?set CLOUD_USER}" "${CLOUD_PW:?set CLOUD_PW}"
  dash_target
  local src=$DASH_SOURCE ssh_src=$SSH_SOURCE
  [ "$src" = auto ] && src="$(curl -s https://checkip.amazonaws.com)/32"
  echo "firewall: port $DASH_PORT open to $src; ssh between the VMs (the collector reads the other VMs over ssh)"
  G compute firewall-rules create "$NAME_PREFIX-dash" --network="$NETWORK" --allow=tcp:$DASH_PORT --source-ranges="$src" \
    --target-tags="$NAME_PREFIX" >/dev/null 2>&1 || echo "  ($NAME_PREFIX-dash exists already, or could not be created)"
  G compute firewall-rules create "$NAME_PREFIX-internal-ssh" --network="$NETWORK" --allow=tcp:22 --source-tags="$NAME_PREFIX" \
    --target-tags="$NAME_PREFIX" >/dev/null 2>&1 || echo "  ($NAME_PREFIX-internal-ssh exists already, or could not be created)"

  # a key pair made on the dashboard VM and authorised on all the VMs: no key of yours leaves this machine
  local pub ip
  pub=$(ssh "${SSHO[@]}" "$SSH_USER@$DASH_IP" 'mkdir -p ~/dash/results ~/.ssh; [ -f ~/.ssh/dash_key ] || ssh-keygen -q -t ed25519 -N "" -f ~/.ssh/dash_key; cat ~/.ssh/dash_key.pub') || exit 1
  for ip in $ALL_IPS; do
    ssh "${SSHO[@]}" "$SSH_USER@$ip" "grep -qF '$pub' ~/.ssh/authorized_keys 2>/dev/null || { mkdir -p ~/.ssh; chmod 700 ~/.ssh; echo '$pub' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys; }" || exit 1
  done
  scp "${SSHO[@]}" "$HERE/dashboard/collect.py" "$HERE/dashboard/index.html" "$SSH_USER@$DASH_IP:~/dash/" >/dev/null || exit 1

  # the password goes over ssh's stdin, into the collector's environment only: it is not written to a file
  {
    printf 'export VMS=%q CLOUD_HOST=%q CLOUD_USER=%q CLOUD_PW=%q SSH_USER=%q SSH_KEY="$HOME/.ssh/dash_key"\n' \
      "$INTERNAL_IPS" "$CLOUD_HOST" "$CLOUD_USER" "$CLOUD_PW" "$SSH_USER"
    cat <<EOF
cd ~/dash
pkill -f 'collect.py' ; pkill -f 'http.server $DASH_PORT'; sleep 1
setsid nohup python3 -I collect.py results > collect.log 2>&1 < /dev/null &
setsid nohup python3 -m http.server $DASH_PORT --bind 0.0.0.0 > http.log 2>&1 < /dev/null &
EOF
  } | ssh "${SSHO[@]}" "$SSH_USER@$DASH_IP" 'bash -s'
  sleep 15
  local code; code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://$DASH_IP:$DASH_PORT/index.html")
  echo "dashboard: http://$DASH_IP:$DASH_PORT/   (HTTP $code; 5 s refresh; starts empty, fills as it samples)"
  echo "To show the mix markers and the results table of a run, in another terminal: $0 dash-sync <results dir>"
  echo "The dashboard runs as plain background processes: they do not survive a reboot of the VM."
}

dash_sync() {
  local dir=${1:?usage: $0 dash-sync <results dir>}
  [ -d "$dir" ] || { echo "$dir is not a directory" >&2; exit 1; }
  dash_target
  echo "copying run.log, c1000_mix*.csv and the load-VM CPU logs of $dir to $DASH_IP every ${DASH_SYNC_S}s (ctrl-c to stop)"
  while :; do
    (cd "$dir" && COPYFILE_DISABLE=1 tar czf - $(ls run.log c1000_mix*.csv logs/*_cpu_vm*.txt 2>/dev/null)) \
      | ssh "${SSHO[@]}" "$SSH_USER@$DASH_IP" 'mkdir -p ~/dash/results && cd ~/dash/results && tar xzf - 2>/dev/null'
    sleep "$DASH_SYNC_S"
  done
}

dash_stop() {
  dash_target
  ssh "${SSHO[@]}" "$SSH_USER@$DASH_IP" "pkill -f 'collect.py'; pkill -f 'http.server $DASH_PORT'; true" && echo "dashboard stopped on $DASH_IP"
}

case "${1:-}" in
  up) up ;;
  down) down ;;
  status) vm_list ;;
  dash) dash ;;
  dash-sync) dash_sync "$2" ;;
  dash-stop) dash_stop ;;
  *) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac

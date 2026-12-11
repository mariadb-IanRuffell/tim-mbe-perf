#!/bin/bash
# Creates and removes the load-generator VMs that run_gcp.sh drives.
#
#   ./gcp_setup.sh up       create the firewall rule and the VMs, load the benchmark image on them, print VMS
#   ./gcp_setup.sh status   list the VMs
#   ./gcp_setup.sh down     delete the VMs (with their disks), the reserved addresses and the firewall rule
#
# Needs gcloud (logged in, with access to the project) and, for "up", docker with the image IMAGE on this machine.
# The address list it prints has to be allowlisted on the MariaDB instance before run_gcp.sh can connect.

# ============================ settings: override any of them from the environment ============================
PROJECT=${PROJECT:-mariadb-tam}                         # GCP project
REGION=${REGION:-europe-west2}                          # region of the VMs and of the reserved addresses
ZONES=${ZONES:-"europe-west2-a europe-west2-b europe-west2-c"}   # tried in this order, per VM, if a zone has no capacity
VM_COUNT=${VM_COUNT:-5}                                 # run_gcp.sh runs PODS (10) pods over these: 2 per VM with 5
MACHINE_TYPE=${MACHINE_TYPE:-n2-standard-16}            # 16 vCPU keeps the load generators below 30% CPU at 1,000 clients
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
  G compute firewall-rules delete "$NAME_PREFIX-ssh" -q >/dev/null 2>&1 && echo "deleted firewall rule $NAME_PREFIX-ssh"
  echo "left: $(vm_list | wc -l | tr -d ' ') VMs with the label ${LABEL}"
  echo "Remember to remove the VM addresses from the MariaDB instance allowlist."
}

case "${1:-}" in
  up) up ;;
  down) down ;;
  status) vm_list ;;
  *) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac

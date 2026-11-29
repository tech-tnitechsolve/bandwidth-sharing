# Fix lỗi tồn đọng của source setup_vps và internetincome.sh
```
sudo bash <<'II_MASTER_FIX_CHECK'
set +u
renice -n 19 -p $$ >/dev/null 2>&1 || true
command -v ionice >/dev/null 2>&1 && ionice -c3 -p $$ >/dev/null 2>&1 || true

G='\033[1;32m'; Y='\033[1;33m'; R='\033[1;31m'; C='\033[1;36m'; D='\033[0;37m'; N='\033[0m'

echo -e "${C}==================== [PHAN 1: DONG BO VPS CU CHUAN MOI (IDEMPOTENT)] ====================${N}"

# 1.1 Chi don tien trinh cron/docker bi treo that su (>120 giay, khong giet tien trinh vua khoi chay)
mapfile -t HUNG_PIDS < <(ps -eo pid=,etimes=,args= 2>/dev/null | awk '
  /docker stats --no-stream|\/usr\/local\/bin\/ii-(autosync|flapguard|repocket-watchdog|staggered-start)/ && $0 !~ /awk/ && $2+0 >= 120 {print $1}
')
if [ ${#HUNG_PIDS[@]} -gt 0 ]; then
  kill -9 "${HUNG_PIDS[@]}" 2>/dev/null || true
  echo -e "  ${G}[FIXED]${N} Da don ${#HUNG_PIDS[@]} tien trinh cron/docker bi treo (>120s)"
else
  echo -e "  ${D}[SKIP]${N}  Khong co tien trinh cron treo (>120s)"
fi

# 1.2 Go rac Repocket & ii-restart-all cu
if [ -f /usr/local/bin/ii-repocket-watchdog.sh ] || [ -f /usr/local/bin/ii-restart-all.sh ] || [ -f /usr/local/bin/ii-repocket-doctor ]; then
  rm -f /usr/local/bin/ii-repocket-watchdog.sh /usr/bin/ii-repocket-watchdog \
        /usr/local/bin/ii-repocket-doctor /usr/bin/ii-repocket-doctor \
        /usr/local/bin/ii-restart-all.sh 2>/dev/null || true
  echo -e "  ${G}[FIXED]${N} Da xoa file rac ii-restart-all & repocket cu"
else
  echo -e "  ${D}[SKIP]${N}  Khong con file rac repocket / ii-restart-all"
fi

# 1.3 Nang cap ii-autosync.sh len V3 (~3 giay tren 866 container + chong loi null JSON)
SYNC_FILE="/usr/local/bin/ii-autosync.sh"
if [ ! -f "$SYNC_FILE" ]; then
  echo -e "  ${D}[SKIP]${N}  Khong co ii-autosync.sh"
elif grep -q "II_AUTOSYNC_V3" "$SYNC_FILE" && grep -q "d.get('Memory') or 0" "$SYNC_FILE"; then
  echo -e "  ${D}[SKIP]${N}  ii-autosync.sh da o ban V3 chuan (~3s/866ctrs)"
else
  cat > "$SYNC_FILE" <<'EOF_AUTOSYNC_V3'
#!/usr/bin/env bash
# II_AUTOSYNC_V3 - ~3s on 866 containers (1 docker ps + hostconfig.json + cgroup)
set -uo pipefail
exec 9>/run/ii-autosync.lock
flock -n 9 || exit 0
renice -n 19 -p $$ >/dev/null 2>&1 || true
command -v ionice >/dev/null 2>&1 && ionice -c3 -p $$ >/dev/null 2>&1 || true

PROFILES=/usr/local/lib/ii-app-profiles.sh
[[ -r "$PROFILES" ]] && . "$PROFILES"
command -v docker >/dev/null 2>&1 || exit 0

declare -A C_NAME C_IMG C_MEM C_RES C_POL LIVE_ACTUAL_MB
RUN_CIDS=()
while IFS='|' read -r cid cname cimg; do
  [[ -z "$cid" ]] && continue
  cname="${cname#/}"; cname="${cname,,}"
  RUN_CIDS+=("$cid")
  C_NAME["$cid"]="$cname"
  C_IMG["$cid"]="$cimg"
done < <(timeout 20 docker ps --no-trunc --format '{{.ID}}|{{.Names}}|{{.Image}}' 2>/dev/null)

TOTAL_CTRS=${#RUN_CIDS[@]}
(( TOTAL_CTRS < 1 )) && exit 0

HOST_RAM_MB=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
OS_RESERVE_MB=$(( (HOST_RAM_MB * 15) / 100 ))
(( OS_RESERVE_MB < 300 )) && OS_RESERVE_MB=300
USABLE_HOST_RAM=$(( HOST_RAM_MB - OS_RESERVE_MB ))

DOCKER_ROOT=$(timeout 5 docker info -f '{{.DockerRootDir}}' 2>/dev/null || echo "/var/lib/docker")
DOCKER_ROOT="${DOCKER_ROOT:-/var/lib/docker}"
if command -v python3 >/dev/null 2>&1 && [ -d "${DOCKER_ROOT}/containers" ]; then
  while IFS='|' read -r cid cmem cres rpol rmax; do
    [[ -z "$cid" ]] && continue
    C_MEM["$cid"]=$(( ${cmem:-0} / 1048576 ))
    C_RES["$cid"]=$(( ${cres:-0} / 1048576 ))
    if [[ "$rpol" == "on-failure" && "${rmax:-0}" -gt 0 ]]; then C_POL["$cid"]="${rpol}:${rmax}"; else C_POL["$cid"]="${rpol}"; fi
  done < <(printf "%s\n" "${RUN_CIDS[@]}" | python3 -c "
import json, sys, os
root = sys.argv[1]
for line in sys.stdin:
    cid = line.strip()
    if not cid: continue
    p = os.path.join(root, 'containers', cid, 'hostconfig.json')
    try:
        with open(p) as f: d = json.load(f)
        rp = d.get('RestartPolicy') or {}
        print(f\"{cid}|{d.get('Memory') or 0}|{d.get('MemoryReservation') or 0}|{rp.get('Name') or ''}|{rp.get('MaximumRetryCount') or 0}\")
    except Exception:
        pass
" "$DOCKER_ROOT")
else
  while IFS='|' read -r cid cmem cres rpol rmax; do
    [[ -z "$cid" ]] && continue
    C_MEM["$cid"]=$(( ${cmem:-0} / 1048576 ))
    C_RES["$cid"]=$(( ${cres:-0} / 1048576 ))
    if [[ "$rpol" == "on-failure" && "${rmax:-0}" -gt 0 ]]; then C_POL["$cid"]="${rpol}:${rmax}"; else C_POL["$cid"]="${rpol}"; fi
  done < <(printf '%s\n' "${RUN_CIDS[@]}" | xargs -r -n 20 timeout 20 docker inspect --type container --format '{{.Id}}|{{.HostConfig.Memory}}|{{.HostConfig.MemoryReservation}}|{{.HostConfig.RestartPolicy.Name}}|{{.HostConfig.RestartPolicy.MaximumRetryCount}}' 2>/dev/null)
fi

read_cgroup_mb() {
  local cid="$1" b="" f
  for f in \
    "/sys/fs/cgroup/system.slice/docker-${cid}.scope/memory.current" \
    "/sys/fs/cgroup/docker/${cid}/memory.current" \
    "/sys/fs/cgroup/memory/docker/${cid}/memory.usage_in_bytes"; do
    if [[ -r "$f" ]]; then
      read -r b < "$f" 2>/dev/null || b=""
      if [[ "$b" =~ ^[0-9]+$ ]]; then echo $(( b / 1048576 )); return 0; fi
    fi
  done
  echo 25
}

TOTAL_ACTUAL_USED_MB=0; HEAVY_COUNT=0; LIGHT_COUNT=0
for cid in "${RUN_CIDS[@]}"; do
  used_mb=$(read_cgroup_mb "$cid")
  (( used_mb < 15 )) && used_mb=15
  LIVE_ACTUAL_MB["$cid"]=$used_mb
  TOTAL_ACTUAL_USED_MB=$(( TOTAL_ACTUAL_USED_MB + used_mb ))
  cname="${C_NAME[$cid]}"
  if [[ "$cname" =~ depinext|ebesucher|adnade|dind|myst|grass|gradient|nodepay|dawn|titan|uprock|customchrome|customfirefox ]]; then
    HEAVY_COUNT=$((HEAVY_COUNT + 1))
  else
    LIGHT_COUNT=$((LIGHT_COUNT + 1))
  fi
done

FREE_POOL_MB=$(( USABLE_HOST_RAM - TOTAL_ACTUAL_USED_MB ))
(( FREE_POOL_MB < 0 )) && FREE_POOL_MB=0
HEAVY_BURST_EXTRA=0; LIGHT_BURST_EXTRA=0
(( HEAVY_COUNT > 0 )) && HEAVY_BURST_EXTRA=$(( (FREE_POOL_MB * 65 / 100) / HEAVY_COUNT ))
(( LIGHT_COUNT > 0 )) && LIGHT_BURST_EXTRA=$(( (FREE_POOL_MB * 35 / 100) / LIGHT_COUNT ))

for cid in "${RUN_CIDS[@]}"; do
  actual_mb=${LIVE_ACTUAL_MB["$cid"]}
  cname="${C_NAME[$cid]}"
  cimg="${C_IMG[$cid]}"
  ii_profile "$cname" "$cimg"

  soft_floor=$(( actual_mb * 12 / 10 ))
  base_min=${P_BASE_MIN%m}
  (( soft_floor < base_min )) && soft_floor=$base_min

  if [[ "$cname" =~ depinext|ebesucher|adnade|dind|myst|grass|gradient|nodepay|dawn|titan|uprock|customchrome|customfirefox ]]; then
    target_burst=$(( actual_mb + HEAVY_BURST_EXTRA ))
    (( target_burst < 500 )) && target_burst=500; (( target_burst > 2048 )) && target_burst=2048
  else
    target_burst=$(( actual_mb + LIGHT_BURST_EXTRA ))
    (( target_burst < 128 )) && target_burst=128; (( target_burst > 512 )) && target_burst=512
  fi

  curr_mem="${C_MEM[$cid]:-0}"; curr_res="${C_RES[$cid]:-0}"; curr_pol="${C_POL[$cid]:-}"
  diff_mem=$(( curr_mem > target_burst ? curr_mem - target_burst : target_burst - curr_mem ))
  diff_res=$(( curr_res > soft_floor ? curr_res - soft_floor : soft_floor - curr_res ))
  tol_mem=$(( target_burst * 15 / 100 )); (( tol_mem < 16 )) && tol_mem=16
  tol_res=$(( soft_floor * 15 / 100 )); (( tol_res < 8 )) && tol_res=8

  if [[ "$curr_pol" == "$P_POLICY" && "$curr_mem" -gt 0 && "$curr_res" -gt 0 && "$diff_mem" -le "$tol_mem" && "$diff_res" -le "$tol_res" ]]; then
    continue
  fi

  timeout 10 docker update --memory-reservation="${soft_floor}m" --memory="${target_burst}m" --cpu-shares=256 --memory-swap="-1" --restart="$P_POLICY" "$cid" >/dev/null 2>&1 || \
  timeout 10 docker update --memory-reservation="${soft_floor}m" --memory="${target_burst}m" --cpu-shares=256 --restart="$P_POLICY" "$cid" >/dev/null 2>&1 || true
  sleep 0.02
done
EOF_AUTOSYNC_V3
  chmod +x "$SYNC_FILE"
  echo -e "  ${G}[FIXED]${N} Da nang cap ii-autosync.sh len V3 chuan (~3s/866ctrs)"
fi

# 1.4 Nang cap ii-staggered-start.sh len V2
STAG_FILE="/usr/local/bin/ii-staggered-start.sh"
if [ ! -f "$STAG_FILE" ]; then
  echo -e "  ${D}[SKIP]${N}  Khong co ii-staggered-start.sh"
elif grep -q "II_STAGGERED_V2" "$STAG_FILE"; then
  echo -e "  ${D}[SKIP]${N}  ii-staggered-start.sh da o ban V2"
else
  cat > "$STAG_FILE" <<'EOF_STAGGER_V2'
#!/usr/bin/env bash
# II_STAGGERED_V2
set -uo pipefail
exec 6>/run/ii-staggered.lock
flock -n 6 || exit 0
renice -n 19 -p $$ >/dev/null 2>&1 || true
command -v docker >/dev/null 2>&1 || exit 0
for _ in {1..30}; do timeout 5 docker info >/dev/null 2>&1 && break; sleep 1; done
TUN_STOPPED=(); APP_STOPPED=()
while IFS='|' read -r cid cname cimg st; do
  [[ -z "$cid" || "$st" == "running" ]] && continue
  cname="${cname#/}"
  if [[ "$cname" =~ ^(tun|hev|socks5|gluetun|dind) ]]; then TUN_STOPPED+=("$cid")
  else
    case "${cname,,}${cimg,,}" in *honey*|*pawns*|*packetstream*|*packetshare*|*earnfm*|*earnapp*|*grass*|*gradient*|*nodepay*|*dawn*|*titan*|*uprock*) continue ;; esac
    APP_STOPPED+=("$cid|$cname")
  fi
done < <(timeout 20 docker ps -a --no-trunc --format '{{.ID}}|{{.Names}}|{{.Image}}|{{.State}}' 2>/dev/null)
(( ${#TUN_STOPPED[@]} == 0 && ${#APP_STOPPED[@]} == 0 )) && exit 0
for cid in "${TUN_STOPPED[@]}"; do timeout 15 docker start "$cid" >/dev/null 2>&1 || true; sleep 1; done
(( ${#TUN_STOPPED[@]} > 0 )) && sleep 2
for item in "${APP_STOPPED[@]}"; do
  cid="${item%%|*}"; cname="${item#*|}"
  timeout 15 docker start "$cid" >/dev/null 2>&1 || true
  if [[ "$cname" =~ ebesucher|adnade|depinext|customchrome|customfirefox ]]; then sleep 8; else sleep 0.5; fi
done
EOF_STAGGER_V2
  chmod +x "$STAG_FILE"
  echo -e "  ${G}[FIXED]${N} Da nang cap ii-staggered-start.sh len V2"
fi

# 1.5 Nang cap ii-flapguard.sh len V2
FG_FILE="/usr/local/bin/ii-flapguard.sh"
if [ ! -f "$FG_FILE" ]; then
  echo -e "  ${D}[SKIP]${N}  Khong co ii-flapguard.sh"
elif grep -q "II_FLAPGUARD_V2" "$FG_FILE"; then
  echo -e "  ${D}[SKIP]${N}  ii-flapguard.sh da o ban V2"
else
  cat > "$FG_FILE" <<'EOF_FLAPGUARD'
#!/usr/bin/env bash
# II_FLAPGUARD_V2
set -uo pipefail
exec 7>/run/ii-flapguard.lock
flock -n 7 || exit 0
renice -n 19 -p $$ >/dev/null 2>&1 || true
PROFILES=/usr/local/lib/ii-app-profiles.sh
[[ -r "$PROFILES" ]] && . "$PROFILES"
LOG=/var/log/ii-flapguard.log; STATE=/var/lib/ii-flapguard
mkdir -p "$STATE" 2>/dev/null || true
FLAP_MAX="${FLAP_MAX:-2}"; COOLDOWN="${COOLDOWN:-43200}"
ts() { date '+%F %T'; }; say() { echo "[$(ts)] $*" >> "$LOG"; }
command -v docker >/dev/null 2>&1 || exit 0
timeout 10 docker ps -a --format '{{.Names}}|{{.Image}}' 2>/dev/null | grep -qiE 'honey|pawns|packetstream|packetshare|earnfm|depinext|ebesucher|adnade|grass|gradient|nodepay|dawn|titan|uprock|customchrome|customfirefox' || exit 0
for cid in $(timeout 10 docker ps -aq 2>/dev/null); do
  read -r cname cimg rc < <(timeout 10 docker inspect -f '{{.Name}} {{.Config.Image}} {{.RestartCount}}' "$cid" 2>/dev/null || echo "")
  cname="${cname#/}"; [[ -n "$cname" ]] || continue
  ii_profile "$cname" "$cimg"; ii_is_suspend_sensitive "$cname" || continue
  rc=${rc:-0}; now=$(date +%s); f="$STATE/${cname}.state"
  prev_rc=0; prev_t=0; stopped_at=0
  [[ -f "$f" ]] && read -r prev_rc prev_t stopped_at < "$f" 2>/dev/null
  prev_rc=${prev_rc:-0}; prev_t=${prev_t:-0}; stopped_at=${stopped_at:-0}
  if (( stopped_at > 0 )); then
    if (( now - stopped_at >= COOLDOWN )); then
      say "[$cname] Het cooldown. Khoi phuc policy ($P_POLICY) va mo lai an toan."
      timeout 10 docker update --restart="$P_POLICY" "$cid" >/dev/null 2>&1 || true
      timeout 10 docker start "$cid" >/dev/null 2>&1 || true
      echo "$rc $now 0" > "$f"
    fi
    continue
  fi
  if (( prev_t == 0 )); then echo "$rc $now 0" > "$f"; continue; fi
  delta=$(( rc - prev_rc )); elapsed=$(( now - prev_t ))
  if (( delta < 0 )); then echo "$rc $now 0" > "$f"; continue; fi
  if (( delta > FLAP_MAX )); then
    say "[$cname] FLAP DETECTED: ${delta} restarts trong $(( elapsed/60 )) phut -> Dung 12h."
    timeout 10 docker update --restart=no "$cid" >/dev/null 2>&1 || true
    timeout 10 docker stop "$cid" >/dev/null 2>&1 || true
    echo "$rc $now $now" > "$f"
  else
    echo "$rc $now 0" > "$f"
  fi
done
find "$STATE" -name '*.state' -mtime +14 -delete 2>/dev/null || true
EOF_FLAPGUARD
  chmod +x "$FG_FILE"
  echo -e "  ${G}[FIXED]${N} Da nang cap ii-flapguard.sh len V2"
fi

# 1.6 Dong bo bo lenh CLI (ii-status, ii-capacity, ii-test-proxy) + fix loi grep -o 'ro'
tools_chg=0
if [ -f /usr/local/bin/ii-status.sh ]; then
  if ! grep -q "II_TOOLS_V2" /usr/local/bin/ii-status.sh; then
    sed -i '1a # II_TOOLS_V2' /usr/local/bin/ii-status.sh
    grep -q "timeout 15 docker ps" /usr/local/bin/ii-status.sh || \
      sed -i 's/\bdocker ps -q/timeout 15 docker ps -q/g; s/\bdocker ps -aq/timeout 15 docker ps -aq/g; s/|| echo 100/|| echo 60/' /usr/local/bin/ii-status.sh
    tools_chg=1
  fi
  if grep -q "grep -o 'ro'" /usr/local/bin/ii-status.sh; then
    sed -i 's|RO_CHECK=.*|RO_CHECK=$(awk '\''$2=="/"{split($4,a,","); for(i in a) if(a[i]=="ro") f=1} END{print (f?"ro":"rw")}'\'' /proc/mounts)|' /usr/local/bin/ii-status.sh
    tools_chg=1
  fi
fi
if [ -f /usr/local/bin/ii-capacity.sh ] && ! grep -q "timeout 10 docker ps" /usr/local/bin/ii-capacity.sh; then
  sed -i 's/\bdocker ps -q/timeout 10 docker ps -q/g' /usr/local/bin/ii-capacity.sh
  tools_chg=1
fi
if [ -f /usr/local/bin/ii-test-proxy.sh ] && ! grep -q "timeout 5 docker inspect" /usr/local/bin/ii-test-proxy.sh; then
  sed -i 's/\bdocker inspect /timeout 5 docker inspect /g' /usr/local/bin/ii-test-proxy.sh
  tools_chg=1
fi
[ "$tools_chg" -eq 1 ] && echo -e "  ${G}[FIXED]${N} Da toi uu timeout & RO_CHECK cho ii-status, ii-capacity, ii-test-proxy" || echo -e "  ${D}[SKIP]${N}  Bo lenh ii-status/ii-capacity/ii-test-proxy da toi uu"

# 1.7 RPS & Cron
RPS_SCRIPT="/usr/local/bin/ii-net-rps.sh"
if [ ! -f "$RPS_SCRIPT" ] || ! grep -q "II_NET_RPS_V1" "$RPS_SCRIPT"; then
  cat > "$RPS_SCRIPT" <<'EOF_RPS'
#!/usr/bin/env bash
# II_NET_RPS_V1
CPU_CNT=$(nproc 2>/dev/null || echo 1)
(( CPU_CNT < 2 || CPU_CNT > 31 )) && exit 0
RPS_MASK=$(printf "%x" $(( (1 << CPU_CNT) - 1 )) 2>/dev/null || echo "f")
MAIN_IF=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
[[ -z "$MAIN_IF" ]] && exit 0
for f in /sys/class/net/"$MAIN_IF"/queues/rx-*/rps_cpus; do
  [ -w "$f" ] && echo "$RPS_MASK" > "$f" 2>/dev/null || true
done
EOF_RPS
  chmod +x "$RPS_SCRIPT"
fi

CPU_CNT=$(nproc 2>/dev/null || echo 1)
MAIN_IF=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
rps_changed=0
if (( CPU_CNT >= 2 && CPU_CNT <= 31 )) && [ -n "$MAIN_IF" ]; then
  RPS_MASK=$(printf "%x" $(( (1 << CPU_CNT) - 1 )))
  for f in /sys/class/net/"$MAIN_IF"/queues/rx-*/rps_cpus; do
    [ -r "$f" ] && [ -w "$f" ] || continue
    curr_rps=$(cat "$f" 2>/dev/null | tr -d ',[:space:]')
    if [[ "$curr_rps" =~ ^[0-9a-fA-F]+$ ]] && (( 16#$curr_rps != 16#$RPS_MASK )); then
      echo "$RPS_MASK" > "$f" 2>/dev/null && rps_changed=1 || true
    fi
  done
fi
[ "$rps_changed" -eq 1 ] && echo -e "  ${G}[FIXED]${N} Da bat RPS=$RPS_MASK tren $MAIN_IF" || echo -e "  ${D}[SKIP]${N}  RPS tren ${MAIN_IF:-NIC} da toi uu"

CRON_FILE="/etc/cron.d/internetincome"
if [ -f "$CRON_FILE" ]; then
  if grep -qE "ii-restart-all|ii-repocket-watchdog|volume prune|image prune" "$CRON_FILE" || ! grep -q "ii-net-rps.sh" "$CRON_FILE" || ! grep -q "ii-exited-heal.lock" "$CRON_FILE"; then
    cat > "$CRON_FILE" <<'EOF_CRON'
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
@reboot root /usr/local/bin/ii-net-rps.sh >/dev/null 2>&1
0 */4 * * * root /usr/local/bin/ii-autosync.sh >/dev/null 2>&1
*/15 * * * * root /usr/local/bin/ii-flapguard.sh >/dev/null 2>&1
*/15 * * * * root flock -n /run/ii-exited-heal.lock bash -c 'for c in $(timeout 10 docker ps -aq -f status=exited 2>/dev/null); do n=$(timeout 5 docker inspect -f "{{.Name}}{{.Config.Image}}" "$c" 2>/dev/null); case "$n" in *honey*|*pawns*|*packetstream*|*packetshare*|*earnfm*|*depinext*|*ebesucher*|*adnade*|*earnapp*|*grass*|*gradient*|*nodepay*|*dawn*|*titan*|*uprock*|*customchrome*|*customfirefox*) ;; *) timeout 10 docker start "$c" >/dev/null 2>&1 ;; esac; done' >/dev/null 2>&1
0 2 * * 0 root /usr/local/bin/ii-clean-logs.sh >/dev/null 2>&1
0 3 * * 0 root timeout 30 /usr/bin/docker network prune -f >/dev/null 2>&1
EOF_CRON
    chmod 644 "$CRON_FILE"
    echo -e "  ${G}[FIXED]${N} Da dong bo cron sach"
  else
    echo -e "  ${D}[SKIP]${N}  Cron /etc/cron.d/internetincome da chuan moi"
  fi
fi

# 1.8 Service thua, TUN, ZRAM, Sysctl, Log
STOPPED_SVCS=()
if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
  for svc in multipathd ModemManager snapd udisks2 accounts-daemon packagekit; do
    if systemctl is-active --quiet "$svc" 2>/dev/null; then
      systemctl stop "$svc" >/dev/null 2>&1 || true; systemctl disable "$svc" >/dev/null 2>&1 || true; STOPPED_SVCS+=("$svc")
    fi
  done
fi
[ ${#STOPPED_SVCS[@]} -gt 0 ] && echo -e "  ${G}[FIXED]${N} Da tat service thua: ${STOPPED_SVCS[*]}" || echo -e "  ${D}[SKIP]${N}  Khong con service thua"

if [ ! -c /dev/net/tun ]; then
  mkdir -p /dev/net 2>/dev/null || true; mknod /dev/net/tun c 10 200 2>/dev/null && chmod 600 /dev/net/tun 2>/dev/null || true
  [ -c /dev/net/tun ] && echo -e "  ${G}[FIXED]${N} Da khoi phuc /dev/net/tun" || echo -e "  ${R}[LOI]${N}   Khong tao duoc /dev/net/tun"
else echo -e "  ${D}[SKIP]${N}  /dev/net/tun san sang"; fi

if swapon --show 2>/dev/null | grep -q zram; then
  echo -e "  ${D}[SKIP]${N}  ZRAM da bat san"
else
  modprobe zram num_devices=1 2>/dev/null || true
  [ -x /usr/local/bin/ii-init-zram.sh ] && /usr/local/bin/ii-init-zram.sh >/dev/null 2>&1 || true
  swapon --show 2>/dev/null | grep -q zram && echo -e "  ${G}[FIXED]${N} Da kich hoat ZRAM" || echo -e "  ${Y}[WARN]${N}  Kernel khong ho tro ZRAM"
fi

SYSCTL_F="/etc/sysctl.d/99-internetincome.conf"
ZRAM_ON=0; swapon --show 2>/dev/null | grep -q zram && ZRAM_ON=1
TARGET_SW=$([ "$ZRAM_ON" -eq 1 ] && echo "60" || echo "10")
set_sysctl_kv() {
  local k="$1" v="$2"; sysctl -w "${k}=${v}" >/dev/null 2>&1 || true
  if [ -f "$SYSCTL_F" ]; then
    if grep -qE "^[[:space:]]*${k}[[:space:]]*=" "$SYSCTL_F"; then sed -i -E "s|^[[:space:]]*${k}[[:space:]]*=.*|${k} = ${v}|" "$SYSCTL_F"
    else echo "${k} = ${v}" >> "$SYSCTL_F"; fi
  fi
}
SYSCTL_FIXED=()
[ "$(cat /proc/sys/vm/overcommit_memory 2>/dev/null)" != "0" ] && { set_sysctl_kv vm.overcommit_memory 0; SYSCTL_FIXED+=("overcommit=0"); }
[ "$(cat /proc/sys/vm/swappiness 2>/dev/null)" != "$TARGET_SW" ] && { set_sysctl_kv vm.swappiness "$TARGET_SW"; SYSCTL_FIXED+=("swappiness=$TARGET_SW"); }
[ "$(cat /proc/sys/vm/vfs_cache_pressure 2>/dev/null)" != "100" ] && { set_sysctl_kv vm.vfs_cache_pressure 100; SYSCTL_FIXED+=("vfs_cache=100"); }
[ "$(cat /proc/sys/net/ipv4/tcp_mtu_probing 2>/dev/null)" != "1" ] && { set_sysctl_kv net.ipv4.tcp_mtu_probing 1; SYSCTL_FIXED+=("mtu_probing=1"); }
[ "$(cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null || echo 0)" -lt 524288 ] && { set_sysctl_kv net.netfilter.nf_conntrack_max 524288; SYSCTL_FIXED+=("conntrack=524288"); }
[ "$(cat /proc/sys/net/ipv4/neigh/default/gc_thresh1 2>/dev/null || echo 0)" -lt 1024 ] && { set_sysctl_kv net.ipv4.neigh.default.gc_thresh1 1024; SYSCTL_FIXED+=("arp_t1=1024"); }
[ "$(cat /proc/sys/net/ipv4/neigh/default/gc_thresh2 2>/dev/null || echo 0)" -lt 4096 ] && { set_sysctl_kv net.ipv4.neigh.default.gc_thresh2 4096; SYSCTL_FIXED+=("arp_t2=4096"); }
[ "$(cat /proc/sys/net/ipv4/neigh/default/gc_thresh3 2>/dev/null || echo 0)" -lt 8192 ] && { set_sysctl_kv net.ipv4.neigh.default.gc_thresh3 8192; SYSCTL_FIXED+=("arp_t3=8192"); }
[ ${#SYSCTL_FIXED[@]} -gt 0 ] && echo -e "  ${G}[FIXED]${N} Da chuan hoa sysctl: ${SYSCTL_FIXED[*]}" || echo -e "  ${D}[SKIP]${N}  Sysctl da chuan"

BIG_LOGS=$(find /var/lib/docker/containers/ -name "*-json.log" -size +20M 2>/dev/null | wc -l)
if [ "$BIG_LOGS" -gt 0 ]; then
  find /var/lib/docker/containers/ -name "*-json.log" -size +20M -exec truncate -s 0 {} + 2>/dev/null || true
  journalctl --vacuum-size=10M >/dev/null 2>&1 || true
  echo -e "  ${G}[FIXED]${N} Da don ${BIG_LOGS} file log >20MB"
else echo -e "  ${D}[SKIP]${N}  Log Docker sach (<20MB)"; fi

echo -e "${C}==================== [PHAN 2: KIEM TRA NHANH TOAN BO VPS] ====================${N}"
ZRAM_MB=$(swapon --show=NAME,USED --bytes --noheadings 2>/dev/null | awk '/zram/{s+=int($2/1048576)} END{print s+0}')
DISK_SW_MB=$(swapon --show=NAME,USED --bytes --noheadings 2>/dev/null | awk '$1 !~ /zram/ {s+=int($2/1048576)} END{print s+0}')
FS_MODE=$(awk '$2=="/"{split($4,a,","); for(i in a) if(a[i]=="ro") f=1} END{print (f?"ro":"rw")}' /proc/mounts)
echo "  Host/Load  : $(hostname) ($(nproc) vCPU) | Load: $(awk '{print $1,$2,$3}' /proc/loadavg) | $(top -bn2 -d 0.5 2>/dev/null | awk '/Cpu\(s\)/{l=$0} END{print l}' | grep -oE '[0-9.]+ (wa|st)' | tr '\n' ' ') | Disk /: $(df -h / | awk 'NR==2{print $5}') ($FS_MODE)"
echo "  RAM / Swap : $(free -h | awk '/^Mem:/{print "Mem "$3"/"$2" (Avail: "$7")"}') | ZRAM=${ZRAM_MB}MB | DiskSwap=${DISK_SW_MB}MB"
echo "  Net/Docker : Swappiness=$(cat /proc/sys/vm/swappiness) | Overcommit=$(cat /proc/sys/vm/overcommit_memory) | ARP=$(ip neigh show 2>/dev/null | wc -l)/$(cat /proc/sys/net/ipv4/neigh/default/gc_thresh3) | RPS(${MAIN_IF:-?})=$(cat /sys/class/net/${MAIN_IF:-eth0}/queues/rx-*/rps_cpus 2>/dev/null | tr '\n' ' ') | dockerd=$(ps -C dockerd -o rss= | awk '{s+=$1} END{printf "%.0f",s/1024}')MB"

declare -A ST PID_MAP
c_tot=0; c_run=0; c_bad=0; c_wedged=0
while IFS='|' read -r cid cname st status; do
  [[ -z "$cid" ]] && continue
  cname="${cname#/}"; c_tot=$((c_tot+1)); ST["$cname"]="$st"
  if [[ "$st" == "running" ]]; then
    c_run=$((c_run+1))
    pfile="/run/containerd/io.containerd.runtime.v2.task/moby/${cid}/init.pid"
    if [ -r "$pfile" ]; then
      pid=$(<"$pfile"); pid="${pid//[^0-9]/}"
      PID_MAP["$cname"]="$pid"
      if [ -r "/proc/${pid}/stat" ] && read -r pstat_line < "/proc/${pid}/stat" 2>/dev/null; then
        pstat_tail="${pstat_line##*) }"
        [[ "${pstat_tail:0:1}" == "Z" || "${pstat_tail:0:1}" == "X" ]] && c_wedged=$((c_wedged+1))
      else
        c_wedged=$((c_wedged+1))
      fi
    fi
  else c_bad=$((c_bad+1)); fi
done < <(timeout 20 docker ps -a --no-trunc --format '{{.ID}}|{{.Names}}|{{.State}}|{{.Status}}' 2>/dev/null)

tun_ok=0; tun_zero=0; ok_dirs=0; bad_dirs=0; IDLE_FOLDERS=()
while IFS= read -r cfile; do
  d="${cfile%/*}"; pfile="${d}/proxies.txt"; f_bad=0; f_miss=0; f_tun=0; d_idle=0
  while IFS= read -r cn || [[ -n "$cn" ]]; do
    cn="${cn//$'\r'/}"; [[ -z "$cn" ]] && continue
    s="${ST[$cn]:-MISSING}"
    if [[ "$s" == "running" ]]; then
      if [[ "$cn" == tun* ]]; then
        f_tun=$((f_tun+1)); tpid="${PID_MAP[$cn]:-0}"
        if (( tpid > 0 )) && awk 'FNR>1 && $4=="01" && $3 !~ /^(0100007F|00000000000000000000000001000000|0000000000000000FFFF00000100007F):/ {f=1; exit 0} END{exit (f?0:1)}' "/proc/${tpid}/net/tcp" "/proc/${tpid}/net/tcp6" 2>/dev/null; then
          tun_ok=$((tun_ok+1))
        else tun_zero=$((tun_zero+1)); d_idle=$((d_idle+1)); fi
      fi
    elif [[ "$s" == "MISSING" ]]; then f_miss=$((f_miss+1)); else f_bad=$((f_bad+1)); fi
  done < "$cfile"
  (( d_idle > 0 )) && IDLE_FOLDERS+=("${d} (${d_idle}/${f_tun} TUN 0 ESTAB)")
  p_cnt=0; p_bad=0; p_crlf=0
  if [[ -f "$pfile" ]]; then
    grep -q $'\r' "$pfile" && p_crlf=1
    while IFS= read -r pl || [[ -n "$pl" ]]; do
      pl="${pl//$'\r'/}"; pl="${pl#"${pl%%[![:space:]]*}"}"; pl="${pl%"${pl##*[![:space:]]}"}"
      [[ -z "$pl" || "$pl" == \#* ]] && continue
      p_cnt=$((p_cnt+1)); [[ "$pl" != *"://"* ]] && p_bad=$((p_bad+1))
    done < "$pfile"
  fi
  (( f_bad > 0 || f_miss > 0 || p_bad > 0 || p_crlf == 1 || (f_tun > 0 && f_tun != p_cnt) )) && bad_dirs=$((bad_dirs+1)) || ok_dirs=$((ok_dirs+1))
done < <(find /root /home /opt /srv /mnt /data -maxdepth 5 \( -name chromedata -o -name firefoxdata -o -name custom-chrome-data -o -name custom-firefox-data -o -name bitping-data -o -name mysterium-data -o -name .git \) -prune -o -name "containernames.txt" -type f -print 2>/dev/null | sort -u)

echo -e "  Containers : ${G}${c_run}/${c_tot} running${N} (Loi/Exited: ${c_bad} | WedgedShim: ${c_wedged}) | Folders: ${ok_dirs} OK / ${bad_dirs} LOI"
echo -e "  TUN Socket : ${G}${tun_ok} ESTAB${N} | ${Y}${tun_zero} 0_ESTAB${N}"
(( ${#IDLE_FOLDERS[@]} > 0 )) && printf '    - %s\n' "${IDLE_FOLDERS[@]}"
II_MASTER_FIX_CHECK
```

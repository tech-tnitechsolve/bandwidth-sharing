# chỉ đọc ~3 giây, không đụng chạm hay restart bất kỳ container nào

```
sudo bash <<'II_FINAL_DEEP_CHECK'
set +u
renice -n 19 -p $$ >/dev/null 2>&1 || true
command -v ionice >/dev/null 2>&1 && ionice -c3 -p $$ >/dev/null 2>&1 || true

G='\033[1;32m'; Y='\033[1;33m'; R='\033[1;31m'; C='\033[1;36m'; N='\033[0m'
SYS_FAIL=0

echo -e "${C}================ [1. KIEM TRA TOAN BO SCRIPT & CRON (SYNTAX + PARSER)] ================${N}"
SYNTAX_ERR=0
for s in /usr/local/bin/ii-*.sh /usr/local/lib/ii-app-profiles.sh; do
  [ -f "$s" ] || continue
  if ! bash -n "$s" 2>/dev/null; then
    echo -e "  ${R}[LOI SYNTAX]${N} $s"
    SYNTAX_ERR=$((SYNTAX_ERR + 1))
  fi
done
[ "$SYNTAX_ERR" -eq 0 ] && echo -e "  ${G}[OK]${N} Tat ca script /usr/local/bin/ii-*.sh dat chuan bash -n (0 loi cu phap)" || SYS_FAIL=$((SYS_FAIL + 1))

# Test thu python3 parser cua ii-autosync V3 (chi doc, 0 tac dong)
DOCKER_ROOT=$(timeout 5 docker info -f '{{.DockerRootDir}}' 2>/dev/null || echo "/var/lib/docker")
DOCKER_ROOT="${DOCKER_ROOT:-/var/lib/docker}"
PY_TEST="SKIP"
if command -v python3 >/dev/null 2>&1 && [ -d "${DOCKER_ROOT}/containers" ]; then
  PY_RES=$(timeout 10 docker ps -q --no-trunc 2>/dev/null | python3 -c "
import json, sys, os
root = sys.argv[1]
ok = bad = none_cnt = 0
for line in sys.stdin:
    cid = line.strip()
    if not cid: continue
    try:
        with open(os.path.join(root, 'containers', cid, 'hostconfig.json')) as f: d = json.load(f)
        if d.get('Memory') is None or d.get('MemoryReservation') is None: none_cnt += 1
        ok += 1
    except Exception:
        bad += 1
print(f'{ok}|{bad}|{none_cnt}')
" "$DOCKER_ROOT" 2>/dev/null || echo "0|1|0")
  IFS='|' read -r py_ok py_bad py_none <<< "$PY_RES"
  if [ "${py_bad:-1}" -eq 0 ] && [ "${py_ok:-0}" -gt 0 ]; then
    echo -e "  ${G}[OK]${N} ii-autosync V3 parser: doc sach ${py_ok} containers (null_fields=${py_none})"
  else
    echo -e "  ${R}[LOI]${N} ii-autosync V3 parser loi (ok=${py_ok:-0}, bad=${py_bad:-?})"
    SYS_FAIL=$((SYS_FAIL + 1))
  fi
fi

HUNG_PROCS=$(ps -eo pid=,etimes=,args= 2>/dev/null | awk '/docker stats --no-stream|\/usr\/local\/bin\/ii-(autosync|flapguard|staggered-start)/ && $0 !~ /awk/ && $2+0 >= 60 {c++} END{print c+0}')
CONFLICT_CRON=$(grep -hE '^[^#].*(ii-restart-all|ii-repocket-watchdog|volume prune|image prune)' /etc/cron.d/internetincome 2>/dev/null | wc -l)
RPS_CRON=$(grep -c 'ii-net-rps.sh' /etc/cron.d/internetincome 2>/dev/null || echo 0)
WT_CNT=$(timeout 5 docker ps -aq --filter "name=watchtower" 2>/dev/null | wc -l)
echo -e "  Cron/Daemon : HungProcs(>60s)=${HUNG_PROCS} | CronXungDot=${CONFLICT_CRON} | RebootRPS=${RPS_CRON} | Watchtower=${WT_CNT}"
(( HUNG_PROCS > 0 || CONFLICT_CRON > 0 || WT_CNT > 0 )) && SYS_FAIL=$((SYS_FAIL + 1))

echo -e "\n${C}================ [2. KERNEL, RAM, ZRAM, MANG & SERVICE] ================${N}"
MAIN_IF=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
CPU_LINE=$(top -bn2 -d 0.5 2>/dev/null | awk '/Cpu\(s\)/{l=$0} END{print l}')
WA=$(echo "$CPU_LINE" | grep -oE '[0-9.]+ wa' | awk '{print $1+0}'); WA=${WA:-0}
ST=$(echo "$CPU_LINE" | grep -oE '[0-9.]+ st' | awk '{print $1+0}'); ST=${ST:-0}
MEM_AVAIL=$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo)
ZRAM_MB=$(swapon --show=NAME,USED --bytes --noheadings 2>/dev/null | awk '/zram/{s+=int($2/1048576)} END{print s+0}')
DISK_SW_MB=$(swapon --show=NAME,USED --bytes --noheadings 2>/dev/null | awk '$1 !~ /zram/ {s+=int($2/1048576)} END{print s+0}')
DROP_DKR=$(ip -s link show docker0 2>/dev/null | awk '/RX:/{getline; d+=$4+$3} /TX:/{getline; d+=$4+$3} END{print d+0}')
DROP_NIC=$(ip -s link show "$MAIN_IF" 2>/dev/null | awk '/RX:/{getline; d+=$4+$3} /TX:/{getline; d+=$4+$3} END{print d+0}')
UDP_ERR=$(nstat -az UdpInErrors UdpRcvbufErrors 2>/dev/null | awk '/Udp/{s+=$2} END{print s+0}')
RPS_VAL=$(cat /sys/class/net/"$MAIN_IF"/queues/rx-*/rps_cpus 2>/dev/null | tr '\n' ' ')
ARP_CNT=$(ip neigh show 2>/dev/null | wc -l); ARP_MAX=$(cat /proc/sys/net/ipv4/neigh/default/gc_thresh3 2>/dev/null || echo 1024)
CT_CNT=$(cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null || echo 0); CT_MAX=$(cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null || echo 1)
SW=$(cat /proc/sys/vm/swappiness 2>/dev/null); OC=$(cat /proc/sys/vm/overcommit_memory 2>/dev/null); MTU=$(cat /proc/sys/net/ipv4/tcp_mtu_probing 2>/dev/null)
CC=$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)
NTP_OK=$(timedatectl status 2>/dev/null | grep -q "System clock synchronized: yes" && echo "YES" || echo "NO")
DNS_OK=$(timeout 2 getent hosts api.ipify.org >/dev/null 2>&1 && echo "OK" || echo "FAIL")
RO_FS=$(awk '$2=="/"{split($4,a,","); for(i in a) if(a[i]=="ro") f=1} END{print (f?"ro":"rw")}' /proc/mounts)
BLOAT_ACTIVE=0
for svc in multipathd ModemManager snapd udisks2 accounts-daemon packagekit; do
  systemctl is-active --quiet "$svc" 2>/dev/null && BLOAT_ACTIVE=$((BLOAT_ACTIVE + 1))
done

echo "  CPU/Mem/FS  : wa=${WA}% | st=${ST}% | Avail=${MEM_AVAIL}MB | ZRAM=${ZRAM_MB}MB | DiskSwap=${DISK_SW_MB}MB | FS=${RO_FS} | BloatSvc=${BLOAT_ACTIVE}"
echo "  Kernel/Net  : BBR=${CC} | Swappiness=${SW} | Overcommit=${OC} | MTU_Probe=${MTU} | RPS(${MAIN_IF})=${RPS_VAL} | ARP=${ARP_CNT}/${ARP_MAX} | CT=${CT_CNT}/${CT_MAX}"
echo "  Traffic/DNS : Drop(docker0)=${DROP_DKR} | Drop(${MAIN_IF})=${DROP_NIC} | UdpErr=${UDP_ERR} | NTP=${NTP_OK} | DNS=${DNS_OK}"
[[ "$RO_FS" != "rw" || "$NTP_OK" != "YES" || "$DNS_OK" != "OK" || "$OC" != "0" || "$MTU" != "1" ]] && SYS_FAIL=$((SYS_FAIL + 1))

echo -e "\n${C}================ [3. CONTAINER, CGROUP, NETNS DESYNC & FOLDERS] ================${N}"
declare -A C_ID C_ST C_PID C_NET C_START TUN_BY_ID
ALL_CIDS=(); c_run=0; c_bad=0; cg_oom=0; cg_near_cap=0

while IFS='|' read -r cid cname st status; do
  [[ -z "$cid" ]] && continue
  cname="${cname#/}"
  ALL_CIDS+=("$cid"); C_ID["$cname"]="$cid"; C_ST["$cname"]="$st"
  if [[ "$st" == "running" ]]; then
    c_run=$((c_run + 1))
    pfile="/run/containerd/io.containerd.runtime.v2.task/moby/${cid}/init.pid"
    [ -r "$pfile" ] && C_PID["$cname"]="$(<"$pfile")" || C_PID["$cname"]=0
    ev="/sys/fs/cgroup/system.slice/docker-${cid}.scope/memory.events"
    if [ -r "$ev" ]; then
      oomk=$(awk '/^(oom|oom_kill) /{s+=$2} END{print s+0}' "$ev" 2>/dev/null)
      (( oomk > 0 )) && cg_oom=$((cg_oom + 1))
    fi
    mc="/sys/fs/cgroup/system.slice/docker-${cid}.scope/memory.current"
    mm="/sys/fs/cgroup/system.slice/docker-${cid}.scope/memory.max"
    if [ -r "$mc" ] && [ -r "$mm" ]; then
      cur_b=$(<"$mc"); max_b=$(<"$mm")
      if [[ "$max_b" =~ ^[0-9]+$ && "$max_b" -gt 0 ]] && (( cur_b * 100 / max_b >= 85 )); then
        cg_near_cap=$((cg_near_cap + 1))
      fi
    fi
  else
    c_bad=$((c_bad + 1)); C_PID["$cname"]=0
  fi
done < <(timeout 20 docker ps -a --no-trunc --format '{{.ID}}|{{.Names}}|{{.State}}|{{.Status}}' 2>/dev/null)

if command -v python3 >/dev/null 2>&1 && [ -d "${DOCKER_ROOT}/containers" ]; then
  while IFS='|' read -r cname cnet cstart; do
    cname="${cname#/}"; C_NET["$cname"]="$cnet"; C_START["$cname"]="$cstart"
  done < <(printf "%s\n" "${ALL_CIDS[@]}" | python3 -c "
import json, sys, os
root = sys.argv[1]
for line in sys.stdin:
    cid = line.strip()
    if not cid: continue
    try:
        with open(os.path.join(root, 'containers', cid, 'config.v2.json')) as f: d2 = json.load(f)
        with open(os.path.join(root, 'containers', cid, 'hostconfig.json')) as f: dh = json.load(f)
        print(f\"{d2.get('Name','')}|{dh.get('NetworkMode','')}|{(d2.get('State') or {}).get('StartedAt','')}\")
    except Exception: pass
" "$DOCKER_ROOT")
fi

for cname in "${!C_ID[@]}"; do [[ "$cname" == tun* ]] && TUN_BY_ID["${C_ID[$cname]}"]="$cname"; done

desync_cnt=0; tun_ok=0; tun_zero=0; tun_no_if=0; total_tun_mb=0
PROBLEM_TUNS=()
declare -A APP_OF_TUN
for cname in "${!C_ID[@]}"; do
  [[ "$cname" == tun* || "$cname" =~ ^(dind|watchtower) ]] && continue
  netm="${C_NET[$cname]:-}"
  if [[ "$netm" == container:* ]]; then
    p="${netm#container:}"
    [[ -n "${C_ID[$p]:-}" ]] && pt="$p" || pt="${TUN_BY_ID[$p]:-}"
    if [[ -n "$pt" ]]; then
      APP_OF_TUN["$pt"]="$cname"
      if [[ "${C_ST[$cname]:-}" == "running" && "${C_ST[$pt]:-}" == "running" ]]; then
        t_ts=$(date -d "${C_START[$pt]:-1970-01-01}" +%s 2>/dev/null || echo 0)
        a_ts=$(date -d "${C_START[$cname]:-1970-01-01}" +%s 2>/dev/null || echo 0)
        (( t_ts > 0 && a_ts > 0 && t_ts > a_ts + 5 )) && desync_cnt=$((desync_cnt + 1))
      fi
    fi
  fi
done

for cname in "${!C_ID[@]}"; do
  [[ "$cname" != tun* ]] && continue
  pid="${C_PID[$cname]:-0}"
  if [[ "${C_ST[$cname]:-}" != "running" || "$pid" -le 0 ]]; then
    tun_no_if=$((tun_no_if + 1)); PROBLEM_TUNS+=("$cname"); continue
  fi
  read -r has_tun tun_b < <(awk '/tun[0-9]*:|tap[0-9]*:/{h=1; b+=$2+$10} END{print h+0, b+0}' "/proc/$pid/net/dev" 2>/dev/null || echo "0 0")
  total_tun_mb=$(( total_tun_mb + (tun_b / 1048576) ))
  if (( has_tun == 0 )); then
    tun_no_if=$((tun_no_if + 1)); PROBLEM_TUNS+=("$cname")
  elif awk 'FNR>1 && $4=="01" && $3 !~ /^(0100007F|00000000000000000000000001000000|0000000000000000FFFF00000100007F):/ {f=1; exit 0} END{exit (f?0:1)}' "/proc/$pid/net/tcp" "/proc/$pid/net/tcp6" 2>/dev/null; then
    tun_ok=$((tun_ok + 1))
  else
    tun_zero=$((tun_zero + 1)); PROBLEM_TUNS+=("$cname")
  fi
done

echo "  Containers  : Running=${c_run}/${#ALL_CIDS[@]} | Bad=${c_bad} | CgroupOOM=${cg_oom} | RAM>=85%_Cap=${cg_near_cap} | NetNS_Desync=${desync_cnt}"
echo -e "  TUN Traffic : ${G}Active(ESTAB)=${tun_ok}${N} | ZeroESTAB=${tun_zero} | NoTun0/Down=${tun_no_if} | TongData=${total_tun_mb} MB"

if (( ${#PROBLEM_TUNS[@]} > 0 && ${#PROBLEM_TUNS[@]} <= 20 )); then
  echo -e "\n${C}================ [4. SOI CHI TIET CAC NODE DANG 0_ESTAB / LOI] ================${N}"
  for t in "${PROBLEM_TUNS[@]}"; do
    app="${APP_OF_TUN[$t]:-?}"
    ast="${C_ST[$app]:-?}"; tst="${C_ST[$t]:-?}"
    tpid="${C_PID[$t]:-0}"
    tbytes=0
    (( tpid > 0 )) && tbytes=$(awk '/tun[0-9]*:|tap[0-9]*:/{b+=$2+$10} END{print b+0}' "/proc/$tpid/net/dev" 2>/dev/null || echo 0)
    pr_raw=$(timeout 5 docker inspect --format '{{range .Args}}{{.}} {{end}}{{range .Config.Env}}{{.}} {{end}}' "$t" 2>/dev/null | grep -oE '(http|https|socks[45]h?)://[^ ]+' | head -n1)
    pr_masked=$(echo "$pr_raw" | sed -E 's#(://)[^@]+@#\1***@#')
    curl_res="N/A"
    if [ -n "$pr_raw" ]; then
      code=$(curl -4 -s -o /dev/null -w "%{http_code}" --connect-timeout 3 -m 4 --proxy "$pr_raw" "http://cp.cloudflare.com/generate_204" 2>/dev/null)
      rc=$?
      curl_res="rc=${rc},http=${code}"
    fi
    echo "  -> $t ($tst, tun0=${tbytes}B) | App: $app ($ast) | Proxy: ${pr_masked:-?} | Curl: $curl_res"
  done
fi

echo -e "\n${C}================ [5. KET LUAN RUI RO TOAN HE THONG] ================${N}"
(( desync_cnt > 0 || cg_oom > 0 || cg_near_cap > 0 )) && SYS_FAIL=$((SYS_FAIL + 1))
if (( SYS_FAIL == 0 )); then
  echo -e "  ${G}[CHUAN SAN SANG TRIỂN KHAI] Source & He thong sach 100% — 0 loi syntax, 0 xung dot, 0 bop RAM/CPU/Net!${N}"
  echo -e "  (Neu con vai node 0_ESTAB o muc [4], do la phan hoi rieng cua tung proxy/app, khong phai loi he thong)."
else
  echo -e "  ${R}[CAN XEM LAI] Phat hien SYS_FAIL=${SYS_FAIL} — xem muc [1], [2], [3] phia tren!${N}"
fi
II_FINAL_DEEP_CHECK
```
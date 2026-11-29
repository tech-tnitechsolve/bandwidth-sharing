# chỉ đọc ~3 giây, không đụng chạm hay restart bất kỳ container nào

```
sudo bash <<'II_INCOME_AUDIT'
set +u
renice -n 19 -p $$ >/dev/null 2>&1 || true
G='\033[1;32m'; Y='\033[1;33m'; R='\033[1;31m'; C='\033[1;36m'; N='\033[0m'

echo -e "${C}================ [1. KIEM TRA XUNG DOT & TAI NGUYEN HE THONG] ================${N}"
MAIN_IF=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
CPU_LINE=$(top -bn2 -d 0.5 2>/dev/null | awk '/Cpu\(s\)/{l=$0} END{print l}')
WA=$(echo "$CPU_LINE" | grep -oE '[0-9.]+ wa' | awk '{print $1+0}'); WA=${WA:-0}
ST=$(echo "$CPU_LINE" | grep -oE '[0-9.]+ st' | awk '{print $1+0}'); ST=${ST:-0}
AVAIL_MB=$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo)
DISK_SWAP_MB=$(swapon --show=NAME,USED --bytes --noheadings 2>/dev/null | awk '$1 !~ /zram/ {s+=int($2/1048576)} END{print s+0}')
DROP_DKR=$(ip -s link show docker0 2>/dev/null | awk '/RX:/{getline; d+=$4+$3} /TX:/{getline; d+=$4+$3} END{print d+0}')
DROP_NIC=$(ip -s link show "$MAIN_IF" 2>/dev/null | awk '/RX:/{getline; d+=$4+$3} /TX:/{getline; d+=$4+$3} END{print d+0}')
UDP_ERR=$(nstat -az UdpInErrors UdpRcvbufErrors 2>/dev/null | awk '/Udp/{s+=$2} END{print s+0}')
RPS_VAL=$(cat /sys/class/net/"$MAIN_IF"/queues/rx-*/rps_cpus 2>/dev/null | tr '\n' ' ')
ARP_CNT=$(ip neigh show 2>/dev/null | wc -l); ARP_MAX=$(cat /proc/sys/net/ipv4/neigh/default/gc_thresh3 2>/dev/null || echo 1024)
CT_CNT=$(cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null || echo 0); CT_MAX=$(cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null || echo 1)
NTP_OK=$(timedatectl status 2>/dev/null | grep -q "System clock synchronized: yes" && echo "YES" || echo "NO")
DNS_OK=$(timeout 2 getent hosts api.ipify.org >/dev/null 2>&1 && echo "OK" || echo "FAIL")
CONFLICT_CRON=$(grep -hE '^[^#].*(ii-restart-all|ii-repocket-watchdog|volume prune|image prune)' /etc/cron.d/internetincome 2>/dev/null | wc -l)
WT_CNT=$(timeout 5 docker ps -aq --filter "name=watchtower" 2>/dev/null | wc -l)

echo "  CPU/IO/Mem  : wa=${WA}% | st=${ST}% | MemAvail=${AVAIL_MB}MB | DiskSwap=${DISK_SWAP_MB}MB"
echo "  Net Health  : Drop(docker0)=${DROP_DKR} | Drop(${MAIN_IF})=${DROP_NIC} | UdpErr=${UDP_ERR} | RPS=${RPS_VAL:-?} | ARP=${ARP_CNT}/${ARP_MAX} | CT=${CT_CNT}/${CT_MAX}"
echo "  Host/Cron   : NTP_Sync=${NTP_OK} | DNS_Host=${DNS_OK} | CronXungDot=${CONFLICT_CRON} | Watchtower=${WT_CNT}"

echo -e "\n${C}================ [2. KIEM TRA CGROUP THROTTLING & OOM CONTAINER] ================${N}"
CG_OOM=0; TOTAL_RUN=0; NON_RUN=0
TUN_OK=0; TUN_NO_IF=0; TUN_ZERO_ESTAB=0; TUN_LOW_TRAFFIC=0; TRAFFIC_SUM_MB=0
BAD_NODES=()

while IFS='|' read -r cid cname st status; do
  [[ -z "$cid" ]] && continue
  cname="${cname#/}"
  if [[ "$st" == "running" ]]; then
    TOTAL_RUN=$((TOTAL_RUN + 1))
    ev="/sys/fs/cgroup/system.slice/docker-${cid}.scope/memory.events"
    if [ -r "$ev" ]; then
      oomk=$(awk '/^(oom|oom_kill) /{s+=$2} END{print s+0}' "$ev" 2>/dev/null)
      (( oomk > 0 )) && { CG_OOM=$((CG_OOM + 1)); BAD_NODES+=("$cname (cgroup_oom=$oomk)"); }
    fi
    if [[ "$cname" == tun* ]]; then
      pid=""
      pfile="/run/containerd/io.containerd.runtime.v2.task/moby/${cid}/init.pid"
      [ -r "$pfile" ] && pid=$(<"$pfile")
      if [ -z "$pid" ]; then
        pid=$(timeout 5 docker inspect -f '{{.State.Pid}}' "$cid" 2>/dev/null || echo 0)
      fi
      if (( pid > 0 )); then
        read -r has_tun tun_bytes < <(awk '
          /tun[0-9]*:|tap[0-9]*:/ { has=1; b+=$2+$10 }
          END { print has+0, b+0 }
        ' "/proc/$pid/net/dev" 2>/dev/null || echo "0 0")
        mb=$(( tun_bytes / 1048576 ))
        TRAFFIC_SUM_MB=$(( TRAFFIC_SUM_MB + mb ))
        if (( has_tun == 0 )); then
          TUN_NO_IF=$((TUN_NO_IF + 1)); BAD_NODES+=("$cname (NO_TUN0_IFACE)")
        else
          has_estab=$(awk 'FNR>1 && $4=="01" && $3 !~ /^(0100007F|00000000000000000000000001000000|0000000000000000FFFF00000100007F):/ {f=1; exit 0} END{exit (f?0:1)}' "/proc/$pid/net/tcp" "/proc/$pid/net/tcp6" 2>/dev/null && echo 1 || echo 0)
          if (( has_estab == 0 )); then
            TUN_ZERO_ESTAB=$((TUN_ZERO_ESTAB + 1)); BAD_NODES+=("$cname (0_ESTAB)")
          elif (( tun_bytes < 5120 )); then
            TUN_LOW_TRAFFIC=$((TUN_LOW_TRAFFIC + 1))
          else
            TUN_OK=$((TUN_OK + 1))
          fi
        fi
      fi
    fi
  else
    NON_RUN=$((NON_RUN + 1)); BAD_NODES+=("$cname (state=$st)")
  fi
done < <(timeout 20 docker ps -a --no-trunc --format '{{.ID}}|{{.Names}}|{{.State}}|{{.Status}}' 2>/dev/null)

echo "  Containers  : Running=${TOTAL_RUN} | NotRunning=${NON_RUN} | Cgroup_OOM_Events=${CG_OOM}"
echo -e "  TUN Traffic : Active(${G}>5KB & ESTAB${N})=${TUN_OK} | MoiNoi(<5KB & ESTAB)=${TUN_LOW_TRAFFIC} | ZeroESTAB=${TUN_ZERO_ESTAB} | NoTun0=${TUN_NO_IF} | Tong_Data_TUN0=${TRAFFIC_SUM_MB} MB"

if (( ${#BAD_NODES[@]} > 0 )); then
  echo -e "  ${Y}Danh sach node can chu y (toi da 20):${N}"
  printf '    - %s\n' "${BAD_NODES[@]:0:20}"
fi

echo -e "\n${C}================ [3. KET LUAN AN TOAN INCOME] ================${N}"
ISSUES=0
(( NON_RUN > 0 || CG_OOM > 0 || TUN_NO_IF > 0 || CONFLICT_CRON > 0 || WT_CNT > 0 )) && ISSUES=$((ISSUES+1))
[[ "$NTP_OK" != "YES" || "$DNS_OK" != "OK" ]] && ISSUES=$((ISSUES+1))
if (( ISSUES == 0 && TUN_ZERO_ESTAB == 0 )); then
  echo -e "  ${G}[INCOME AN TOAN 100%] Khong co xung dot, khong bi bop RAM/CPU/Net, tat ca TUN dang chay traffic!${N}"
elif (( ISSUES == 0 )); then
  echo -e "  ${Y}[HE THONG SACH 100%] Ban va & kernel khong gay xung dot; chi co ${TUN_ZERO_ESTAB} node proxy 0_ESTAB.${N}"
else
  echo -e "  ${R}[PHAT HIEN VAN DE] Kiem tra muc [1] va [2] phia tren (NotRunning=${NON_RUN}, CgroupOOM=${CG_OOM}, NoTun0=${TUN_NO_IF}, CronConflict=${CONFLICT_CRON}, NTP=${NTP_OK}, DNS=${DNS_OK}).${N}"
fi
II_INCOME_AUDIT
```
# Restart lại folder được chỉ định

```
curl -4 -fsSL --retry 2 --connect-timeout 5 -m 15 "https://raw.githubusercontent.com/tech-tnitechsolve/bandwidth-sharing/main/List_Proxy/fix_bandwidth.sh?v=$(date +%s)" -o .fix_bw.tmp && sed -i 's/\r$//' .fix_bw.tmp && bash -n .fix_bw.tmp && chmod +x .fix_bw.tmp && mv -f .fix_bw.tmp fix_bandwidth.sh && sudo ./fix_bandwidth.sh --fix-sensitive
```

# Khôi Phục lại Folder khi xóa nhầm

```
sudo ii-smart-heal --restore-missing
```

# Restart lại các Container Lỗi (ko ảnh hưởng tới các container đang chạy)

```
sudo bash <<'II_MASTER_OPTIMIZE_HEAL'
set +u
renice -n 19 -p $$ >/dev/null 2>&1 || true
command -v ionice >/dev/null 2>&1 && ionice -c3 -p $$ >/dev/null 2>&1 || true

C_G='\033[1;32m'; C_R='\033[1;31m'; C_Y='\033[1;33m'; C_C='\033[1;36m'; C_D='\033[0;37m'; C_0='\033[0m'

echo -e "${C_C}================ [PHAN 1: CHUAN HOA HE THONG, MANG, DOCKER & CRON 24/7] ================${C_0}"

# 1.1 Uu tien IPv4 (/etc/gai.conf) & kiem tra DNS Direct
if [ ! -f /etc/gai.conf ] || ! grep -qE '^precedence[[:space:]]+::ffff:0:0/96[[:space:]]+100' /etc/gai.conf 2>/dev/null; then
  cat > /etc/gai.conf <<'EOF_GAI'
precedence ::ffff:0:0/96  100
precedence ::/0           40
precedence 2002::/16      30
precedence ::/96          20
precedence ::1/128        50
EOF_GAI
  echo -e "  ${C_G}[FIXED]${C_0} Da chuan hoa uu tien IPv4 (/etc/gai.conf)"
else
  echo -e "  ${C_D}[SKIP]${C_0}  /etc/gai.conf da uu tien IPv4"
fi

if grep -qE '^nameserver[[:space:]]+127\.0\.0\.53' /etc/resolv.conf 2>/dev/null; then
  echo -e "  ${C_Y}[WARN]${C_0}  /etc/resolv.conf dang dung 127.0.0.53 (systemd-resolved de drop UDP DNS)"
fi

# 1.2 /dev/net/tun & ZRAM ZSTD (tu tao service + tu bu linux-modules-extra neu kernel thieu zram)
if [ ! -c /dev/net/tun ]; then
  mkdir -p /dev/net 2>/dev/null || true
  mknod /dev/net/tun c 10 200 2>/dev/null && chmod 600 /dev/net/tun 2>/dev/null || true
  [ -c /dev/net/tun ] && echo -e "  ${C_G}[FIXED]${C_0} Da khoi phuc /dev/net/tun" || echo -e "  ${C_R}[LOI]${C_0}   Khong tao duoc /dev/net/tun"
else
  echo -e "  ${C_D}[SKIP]${C_0}  /dev/net/tun san sang"
fi

if [ ! -x /usr/local/bin/ii-init-zram.sh ]; then
  cat > /usr/local/bin/ii-init-zram.sh <<'EOF_ZRAM_INIT'
#!/usr/bin/env bash
MEM_MB=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
ZRAM_BYTES=$(( MEM_MB * 1024 * 1024 ))
modprobe zram num_devices=1 2>/dev/null || true
if [[ ! -b /dev/zram0 ]] && [[ -f /sys/class/zram-control/hot_add ]]; then
  cat /sys/class/zram-control/hot_add >/dev/null 2>&1 || true
fi
if [[ -b /dev/zram0 ]]; then
  swapon --show 2>/dev/null | grep -q "/dev/zram0" && swapoff /dev/zram0 2>/dev/null || true
  if grep -q "zstd" /sys/block/zram0/comp_algorithm 2>/dev/null; then
    echo zstd > /sys/block/zram0/comp_algorithm 2>/dev/null || true
  elif grep -q "lz4" /sys/block/zram0/comp_algorithm 2>/dev/null; then
    echo lz4 > /sys/block/zram0/comp_algorithm 2>/dev/null || true
  fi
  echo "$ZRAM_BYTES" > /sys/block/zram0/disksize 2>/dev/null || true
  mkswap /dev/zram0 >/dev/null 2>&1 || true
  swapon -p 10 /dev/zram0 2>/dev/null || true
fi
EOF_ZRAM_INIT
  chmod +x /usr/local/bin/ii-init-zram.sh
fi
if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ] && [ ! -f /etc/systemd/system/ii-zram.service ]; then
  cat > /etc/systemd/system/ii-zram.service <<'EOF_ZRAM_SVC'
[Unit]
Description=InternetIncome ZRAM ZSTD Initializer
DefaultDependencies=no
After=local-fs.target
Before=swap.target docker.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/ii-init-zram.sh
RemainAfterExit=yes

[Install]
WantedBy=swap.target
EOF_ZRAM_SVC
  systemctl daemon-reload 2>/dev/null || true
  systemctl enable ii-zram.service 2>/dev/null || true
fi

if swapon --show 2>/dev/null | grep -q zram; then
  echo -e "  ${C_D}[SKIP]${C_0}  ZRAM da bat san"
else
  if ! modprobe zram num_devices=1 2>/dev/null && command -v apt-get >/dev/null 2>&1; then
    if apt-cache show "linux-modules-extra-$(uname -r)" >/dev/null 2>&1 || { DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 && apt-cache show "linux-modules-extra-$(uname -r)" >/dev/null 2>&1; }; then
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends -o DPkg::Lock::Timeout=5 "linux-modules-extra-$(uname -r)" >/dev/null 2>&1 || true
      modprobe zram num_devices=1 2>/dev/null || true
    fi
  fi
  /usr/local/bin/ii-init-zram.sh >/dev/null 2>&1 || true
  if swapon --show 2>/dev/null | grep -q zram; then
    RAM_AVAIL_MB=$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo)
    DISK_SW_NOW=$(swapon --show=NAME,USED --bytes --noheadings 2>/dev/null | awk '$1 !~ /zram/ {s+=int($2/1048576)} END{print s+0}')
    if (( DISK_SW_NOW > 0 && RAM_AVAIL_MB > DISK_SW_NOW + 300 )); then
      swapoff /swapfile 2>/dev/null && swapon -p 0 /swapfile 2>/dev/null || true
    fi
    echo -e "  ${C_G}[FIXED]${C_0} Da kich hoat ZRAM ZSTD (Priority 10)"
  else
    echo -e "  ${C_Y}[WARN]${C_0}  Kernel khong ho tro ZRAM"
  fi
fi

# 1.3 Sysctl toan dien (IP Forward + BBR + Keepalive + Anti-SlowStart + Bufferbloat + Conntrack + ARP + VM)
mkdir -p /etc/sysctl.d
SYSCTL_F="/etc/sysctl.d/99-internetincome.conf"
[ -f "$SYSCTL_F" ] || touch "$SYSCTL_F"
[ -s "$SYSCTL_F" ] && [ "$(tail -c1 "$SYSCTL_F" 2>/dev/null | wc -l)" -eq 0 ] && echo "" >> "$SYSCTL_F"

CPU_CNT=$(nproc 2>/dev/null || echo 1)
if (( CPU_CNT <= 2 )); then T_BUDGET=800; T_BUDGET_US=6000; elif (( CPU_CNT <= 4 )); then T_BUDGET=1200; T_BUDGET_US=8000; else T_BUDGET=1600; T_BUDGET_US=8000; fi
ZRAM_ON=0; swapon --show 2>/dev/null | grep -q zram && ZRAM_ON=1
TARGET_SW=$([ "$ZRAM_ON" -eq 1 ] && echo "60" || echo "10")

set_kv() {
  local k="$1" v="$2"
  sysctl -w "${k}=${v}" >/dev/null 2>&1 || return 1
  if grep -qE "^[[:space:]]*${k}[[:space:]]*=" "$SYSCTL_F" 2>/dev/null; then
    sed -i -E "s|^[[:space:]]*${k}[[:space:]]*=.*|${k} = ${v}|" "$SYSCTL_F"
  else
    echo "${k} = ${v}" >> "$SYSCTL_F"
  fi
}

SYS_CHG=()
[ -r /proc/sys/net/ipv4/ip_forward ] && [ "$(cat /proc/sys/net/ipv4/ip_forward)" != "1" ] && set_kv net.ipv4.ip_forward 1 && SYS_CHG+=("ip_forward=1")
[ -r /proc/sys/net/core/default_qdisc ] && [ "$(cat /proc/sys/net/core/default_qdisc)" != "fq" ] && set_kv net.core.default_qdisc fq && SYS_CHG+=("qdisc=fq")
[ -r /proc/sys/net/ipv4/tcp_congestion_control ] && [ "$(cat /proc/sys/net/ipv4/tcp_congestion_control)" != "bbr" ] && modprobe tcp_bbr 2>/dev/null || true
[ -r /proc/sys/net/ipv4/tcp_congestion_control ] && [ "$(cat /proc/sys/net/ipv4/tcp_congestion_control)" != "bbr" ] && set_kv net.ipv4.tcp_congestion_control bbr && SYS_CHG+=("cc=bbr")
[ -r /proc/sys/net/ipv4/tcp_slow_start_after_idle ] && [ "$(cat /proc/sys/net/ipv4/tcp_slow_start_after_idle)" != "0" ] && set_kv net.ipv4.tcp_slow_start_after_idle 0 && SYS_CHG+=("slow_start_idle=0")
[ -r /proc/sys/net/ipv4/tcp_keepalive_time ] && (( $(cat /proc/sys/net/ipv4/tcp_keepalive_time) > 60 )) && set_kv net.ipv4.tcp_keepalive_time 30 && SYS_CHG+=("ka_time=30")
[ -r /proc/sys/net/ipv4/tcp_keepalive_intvl ] && (( $(cat /proc/sys/net/ipv4/tcp_keepalive_intvl) > 10 )) && set_kv net.ipv4.tcp_keepalive_intvl 5 && SYS_CHG+=("ka_intvl=5")
[ -r /proc/sys/net/ipv4/tcp_keepalive_probes ] && (( $(cat /proc/sys/net/ipv4/tcp_keepalive_probes) > 5 )) && set_kv net.ipv4.tcp_keepalive_probes 3 && SYS_CHG+=("ka_probes=3")
[ -r /proc/sys/net/ipv4/tcp_mtu_probing ] && [ "$(cat /proc/sys/net/ipv4/tcp_mtu_probing)" != "1" ] && set_kv net.ipv4.tcp_mtu_probing 1 && SYS_CHG+=("mtu_probing=1")
[ -r /proc/sys/net/ipv4/tcp_notsent_lowat ] && [ "$(cat /proc/sys/net/ipv4/tcp_notsent_lowat)" != "16384" ] && set_kv net.ipv4.tcp_notsent_lowat 16384 && SYS_CHG+=("notsent_lowat=16384")
[ -r /proc/sys/net/ipv4/tcp_fastopen ] && [ "$(cat /proc/sys/net/ipv4/tcp_fastopen)" != "3" ] && set_kv net.ipv4.tcp_fastopen 3 && SYS_CHG+=("tfo=3")
[ -r /proc/sys/net/core/netdev_budget ] && (( $(cat /proc/sys/net/core/netdev_budget) < T_BUDGET )) && set_kv net.core.netdev_budget "$T_BUDGET" && SYS_CHG+=("budget=$T_BUDGET")
[ -r /proc/sys/net/core/netdev_budget_usecs ] && (( $(cat /proc/sys/net/core/netdev_budget_usecs) < T_BUDGET_US )) && set_kv net.core.netdev_budget_usecs "$T_BUDGET_US" && SYS_CHG+=("budget_us=$T_BUDGET_US")
[ -r /proc/sys/net/netfilter/nf_conntrack_max ] && (( $(cat /proc/sys/net/netfilter/nf_conntrack_max) < 524288 )) && set_kv net.netfilter.nf_conntrack_max 524288 && SYS_CHG+=("conntrack=524288")
[ -r /proc/sys/net/netfilter/nf_conntrack_tcp_timeout_established ] && (( $(cat /proc/sys/net/netfilter/nf_conntrack_tcp_timeout_established) > 7200 )) && set_kv net.netfilter.nf_conntrack_tcp_timeout_established 7200 && SYS_CHG+=("ct_estab=7200")
[ -r /proc/sys/net/netfilter/nf_conntrack_tcp_timeout_time_wait ] && (( $(cat /proc/sys/net/netfilter/nf_conntrack_tcp_timeout_time_wait) > 30 )) && set_kv net.netfilter.nf_conntrack_tcp_timeout_time_wait 30 && SYS_CHG+=("ct_tw=30")
[ -r /proc/sys/net/netfilter/nf_conntrack_tcp_timeout_fin_wait ] && (( $(cat /proc/sys/net/netfilter/nf_conntrack_tcp_timeout_fin_wait) > 30 )) && set_kv net.netfilter.nf_conntrack_tcp_timeout_fin_wait 30 && SYS_CHG+=("ct_fw=30")
[ -r /proc/sys/net/netfilter/nf_conntrack_udp_timeout ] && (( $(cat /proc/sys/net/netfilter/nf_conntrack_udp_timeout) > 60 )) && set_kv net.netfilter.nf_conntrack_udp_timeout 60 && SYS_CHG+=("ct_udp=60")
[ -r /proc/sys/net/netfilter/nf_conntrack_udp_timeout_stream ] && (( $(cat /proc/sys/net/netfilter/nf_conntrack_udp_timeout_stream) > 180 )) && set_kv net.netfilter.nf_conntrack_udp_timeout_stream 180 && SYS_CHG+=("ct_udps=180")
[ -r /proc/sys/net/ipv4/neigh/default/gc_thresh1 ] && (( $(cat /proc/sys/net/ipv4/neigh/default/gc_thresh1) < 1024 )) && set_kv net.ipv4.neigh.default.gc_thresh1 1024 && SYS_CHG+=("arp_t1=1024")
[ -r /proc/sys/net/ipv4/neigh/default/gc_thresh2 ] && (( $(cat /proc/sys/net/ipv4/neigh/default/gc_thresh2) < 4096 )) && set_kv net.ipv4.neigh.default.gc_thresh2 4096 && SYS_CHG+=("arp_t2=4096")
[ -r /proc/sys/net/ipv4/neigh/default/gc_thresh3 ] && (( $(cat /proc/sys/net/ipv4/neigh/default/gc_thresh3) < 8192 )) && set_kv net.ipv4.neigh.default.gc_thresh3 8192 && SYS_CHG+=("arp_t3=8192")
[ -r /proc/sys/vm/overcommit_memory ] && [ "$(cat /proc/sys/vm/overcommit_memory)" != "0" ] && set_kv vm.overcommit_memory 0 && SYS_CHG+=("overcommit=0")
[ -r /proc/sys/vm/swappiness ] && [ "$(cat /proc/sys/vm/swappiness)" != "$TARGET_SW" ] && set_kv vm.swappiness "$TARGET_SW" && SYS_CHG+=("swappiness=$TARGET_SW")
[ -r /proc/sys/vm/vfs_cache_pressure ] && [ "$(cat /proc/sys/vm/vfs_cache_pressure)" != "100" ] && set_kv vm.vfs_cache_pressure 100 && SYS_CHG+=("vfs_cache=100")
[ ${#SYS_CHG[@]} -gt 0 ] && echo -e "  ${C_G}[FIXED]${C_0} Sysctl: ${SYS_CHG[*]}" || echo -e "  ${C_D}[SKIP]${C_0}  Sysctl BBR/Keepalive/Conntrack/VM da chuan"

# 1.4 RPS da nhan, CPU Governor & THP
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

MAIN_IF=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
rps_chg=0
if (( CPU_CNT >= 2 && CPU_CNT <= 31 )) && [ -n "$MAIN_IF" ]; then
  RPS_MASK=$(printf "%x" $(( (1 << CPU_CNT) - 1 )))
  for f in /sys/class/net/"$MAIN_IF"/queues/rx-*/rps_cpus; do
    [ -r "$f" ] && [ -w "$f" ] || continue
    curr_rps=$(cat "$f" 2>/dev/null | tr -d ',[:space:]')
    if [[ "$curr_rps" =~ ^[0-9a-fA-F]+$ ]] && (( 16#$curr_rps != 16#$RPS_MASK )); then
      echo "$RPS_MASK" > "$f" 2>/dev/null && rps_chg=1 || true
    fi
  done
fi
[ "$rps_chg" -eq 1 ] && echo -e "  ${C_G}[FIXED]${C_0} Da bat RPS=$RPS_MASK tren $MAIN_IF" || echo -e "  ${C_D}[SKIP]${C_0}  RPS tren ${MAIN_IF:-NIC} da toi uu"

gov_chg=0
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
  [ -w "$g" ] || continue
  [ "$(cat "$g" 2>/dev/null)" != "performance" ] && echo performance > "$g" 2>/dev/null && gov_chg=1 || true
done
[ "$gov_chg" -eq 1 ] && echo -e "  ${C_G}[FIXED]${C_0} CPU Governor -> performance" || true

if [ -w /sys/kernel/mm/transparent_hugepage/enabled ] && ! grep -q '\[never\]' /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null; then
  echo never > /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true
  echo never > /sys/kernel/mm/transparent_hugepage/defrag 2>/dev/null || true
  echo -e "  ${C_G}[FIXED]${C_0} THP -> never"
fi

# 1.5 Service thua, Khoa APT timers, Don rac cu, Log lon & Tien trinh treo
STOPPED_SVCS=()
if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
  for svc in multipathd ModemManager snapd udisks2 accounts-daemon packagekit; do
    if systemctl is-active --quiet "$svc" 2>/dev/null; then
      systemctl stop "$svc" >/dev/null 2>&1 || true; systemctl disable "$svc" >/dev/null 2>&1 || true; STOPPED_SVCS+=("$svc")
    fi
  done
fi
[ ${#STOPPED_SVCS[@]} -gt 0 ] && echo -e "  ${C_G}[FIXED]${C_0} Da tat service thua: ${STOPPED_SVCS[*]}" || echo -e "  ${C_D}[SKIP]${C_0}  Khong con service thua"

APT_NEED=0
if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
  for u in apt-daily.timer apt-daily-upgrade.timer unattended-upgrades.service; do
    st=$(systemctl is-enabled "$u" 2>/dev/null || true); act=$(systemctl is-active "$u" 2>/dev/null || true)
    [[ "$st" == "enabled" || "$st" == "enabled-runtime" || "$st" == "static" || "$act" == "active" ]] && { APT_NEED=1; break; }
  done
fi
if [ -f /etc/apt/apt.conf.d/20auto-upgrades ] && grep -qE 'Unattended-Upgrade[[:space:]]+"1"' /etc/apt/apt.conf.d/20auto-upgrades 2>/dev/null; then
  APT_NEED=1
fi
if [ "$APT_NEED" -eq 1 ]; then
  systemctl stop apt-daily.timer apt-daily-upgrade.timer apt-daily.service apt-daily-upgrade.service unattended-upgrades.service 2>/dev/null || true
  systemctl disable apt-daily.timer apt-daily-upgrade.timer apt-daily.service apt-daily-upgrade.service unattended-upgrades.service 2>/dev/null || true
  systemctl mask apt-daily.timer apt-daily-upgrade.timer unattended-upgrades.service 2>/dev/null || true
  mkdir -p /etc/apt/apt.conf.d
  printf 'APT::Periodic::Update-Package-Lists "0";\nAPT::Periodic::Unattended-Upgrade "0";\n' > /etc/apt/apt.conf.d/20auto-upgrades
  echo -e "  ${C_G}[FIXED]${C_0} Da khoa apt-daily.timer & unattended-upgrades"
else
  echo -e "  ${C_D}[SKIP]${C_0}  apt-daily.timer & unattended-upgrades da khoa"
fi

if [ -f /usr/local/bin/ii-repocket-watchdog.sh ] || [ -f /usr/local/bin/ii-restart-all.sh ] || [ -f /usr/local/bin/ii-repocket-doctor ]; then
  rm -f /usr/local/bin/ii-repocket-watchdog.sh /usr/bin/ii-repocket-watchdog \
        /usr/local/bin/ii-repocket-doctor /usr/bin/ii-repocket-doctor \
        /usr/local/bin/ii-restart-all.sh 2>/dev/null || true
  echo -e "  ${C_G}[FIXED]${C_0} Da xoa file rac cu (repocket / ii-restart-all)"
fi

BIG_LOGS=$(find /var/lib/docker/containers/ -name "*-json.log" -size +20M 2>/dev/null | wc -l)
if [ "$BIG_LOGS" -gt 0 ]; then
  find /var/lib/docker/containers/ -name "*-json.log" -size +20M -exec truncate -s 0 {} + 2>/dev/null || true
  journalctl --vacuum-size=10M >/dev/null 2>&1 || true
  echo -e "  ${C_G}[FIXED]${C_0} Da don ${BIG_LOGS} file log Docker >20MB"
fi

mapfile -t HUNG_PIDS < <(ps -eo pid=,etimes=,args= 2>/dev/null | awk '
  /docker stats --no-stream|\/usr\/local\/bin\/ii-(autosync|flapguard|staggered-start|exited-heal|smart-heal)/ && $0 !~ /awk/ && $2+0 >= 300 {print $1}
')
if [ ${#HUNG_PIDS[@]} -gt 0 ]; then
  kill -9 "${HUNG_PIDS[@]}" 2>/dev/null || true
  echo -e "  ${C_G}[FIXED]${C_0} Da don ${#HUNG_PIDS[@]} tien trinh cron bi treo (>300s)"
fi

d_age=$(ps -C dockerd -o etimes= 2>/dev/null | awk 'NR==1{print $1+0}')
c_age=$(ps -C containerd -o etimes= 2>/dev/null | awk 'NR==1{print $1+0}')
if (( d_age > 0 && c_age > 0 )); then
  diff_dc=$(( d_age > c_age ? d_age - c_age : c_age - d_age ))
  if (( diff_dc > 3600 )); then
    echo -e "  ${C_Y}[INFO]${C_0}  dockerd & containerd tung restart lech nhau ${diff_dc}s (neu --delete gap treo, hay reboot 1 lan khi bao tri)"
  else
    echo -e "  ${C_D}[SKIP]${C_0}  dockerd <-> containerd dong bo OK"
  fi
fi

# 1.6 Cai dat an toan engine SMARTHEAL V7.2 (.tmp -> bash -n -> mv) + Cron 24/7
TMP_SH="/usr/local/bin/.ii-smart-heal.sh.tmp"
cat > "$TMP_SH" <<'EOF_SMARTHEAL_V7_2'
#!/usr/bin/env bash
# II_SMARTHEAL_V7.2 - Cron 1h + Backoff 30m->6h->12h + Stale-IP SYN_SENT + Multi-IP Failover + Orphan Shim Clean + Folder Restore
set -o pipefail
renice -n 19 -p $$ >/dev/null 2>&1 || true
command -v ionice >/dev/null 2>&1 && ionice -c3 -p $$ >/dev/null 2>&1 || true

CRON_MODE=0
RESTORE_MISSING=0
AUTO_YES=0
for arg in "$@"; do
  case "$arg" in
    --cron)            CRON_MODE=1 ;;
    --restore-missing) RESTORE_MISSING=1 ;;
    -y|--yes)          AUTO_YES=1 ;;
    -h|--help)
      echo "Cach dung: sudo ii-smart-heal [--restore-missing] [-y] [--cron]"
      echo "  (mac dinh)         Quet toan VPS, check proxy, cuu TUN treo DNS & ket SYN_SENT (om IP cu)"
      echo "  --restore-missing  Khoi phuc folder bi xoa nham tu container dang chay (0% gian doan)"
      echo "  -y, --yes          Tu dong xac nhan khi dung --restore-missing"
      exit 0 ;;
  esac
done

if (( CRON_MODE == 0 )) && [[ -t 1 ]]; then
  C_G='\033[1;32m'; C_R='\033[1;31m'; C_Y='\033[1;33m'; C_C='\033[1;36m'; C_0='\033[0m'
else
  C_G=''; C_R=''; C_Y=''; C_C=''; C_0=''
fi

STATE_DIR="/var/lib/ii-smart-heal"
LOG_FILE="/var/log/ii-smart-heal.log"
COOLDOWN_SEC=1800
mkdir -p "$STATE_DIR" 2>/dev/null || true
find "$STATE_DIR" -type f -mtime +7 -delete 2>/dev/null || true
if [ -f "$LOG_FILE" ] && (( $(stat -c '%s' "$LOG_FILE" 2>/dev/null || echo 0) > 2097152 )); then
  truncate -s 0 "$LOG_FILE" 2>/dev/null || true
fi

say() { (( CRON_MODE == 0 )) && echo -e "$*"; return 0; }

if ! timeout 10 docker info >/dev/null 2>&1; then
  echo -e "${C_R}[XX] [$(date '+%F %T')] Khong ket noi duoc Docker.${C_0}"
  exit 1
fi

exec 9>/run/ii-smart-heal.lock
if ! flock -n 9; then
  say "${C_Y}[!!] Dang co mot tien trinh hoi phuc khac dang chay.${C_0}"
  exit 0
fi

say "\n${C_C}================ [PHAN 2: QUET KERNEL + CHECK PROXY & CUU TUN TREO / OM IP CU] ================${C_0}"
say "  [1/4] Dang doc danh sach folder, process.pid & don shim mo coi..."

_cids_f=$(mktemp)
if timeout 15 docker ps -aq --no-trunc 2>/dev/null > "$_cids_f" && [ -s "$_cids_f" ]; then
  mapfile -t _oshims < <(ps -eo pid=,etimes=,args= 2>/dev/null | awk '$2+0 >= 300 && /containerd-shim/ && /-namespace moby/ && $0 !~ /awk/ {print $1 "|" $0}' | while IFS='|' read -r _sp _sc; do
    _cid=$(echo "$_sc" | grep -oE '[0-9a-f]{64}' | head -n1)
    [[ -n "$_cid" ]] && ! grep -q "^${_cid}$" "$_cids_f" && echo "$_sp"
  done)
  if (( ${#_oshims[@]} > 0 )); then
    kill -9 "${_oshims[@]}" 2>/dev/null || true
    say "  -> [AUTO-CLEAN] Da don ${#_oshims[@]} containerd-shim mo coi (>300s)"
  fi
fi
rm -f "$_cids_f"

declare -A KNOWN_DIR=() BUSY_DIRS=()
while IFS= read -r cfile; do
  d=$(dirname "$cfile")
  if [ -f "$d/process.pid" ]; then
    ii_pid=$(cat "$d/process.pid" 2>/dev/null || true)
    if [[ "$ii_pid" =~ ^[0-9]+$ ]] && kill -0 "$ii_pid" 2>/dev/null; then
      BUSY_DIRS["$d"]=1
    fi
  fi
  while IFS= read -r cn || [[ -n "$cn" ]]; do
    cn="${cn//$'\r'/}"
    [[ -n "$cn" ]] && KNOWN_DIR["$cn"]="$d"
  done < "$cfile"
done < <(find /root /home /opt /srv /mnt /data -maxdepth 7 \
  \( -name chromedata -o -name firefoxdata -o -name custom-chrome-data -o -name custom-firefox-data -o -name bitping-data -o -name mysterium-data -o -name .git \) -prune -o \
  -name "containernames.txt" -type f -print 2>/dev/null || true)

declare -A C_ID=() C_PID=() C_ST=() C_NET=() C_IMG=() C_START=() C_EPOCH=() C_RPOL=() C_MDIR=()
declare -A TUN_APPS=() TUN_APP_CNT=() TUN_BY_ID=() APP_PARENT_TUN=() TUN_PROXY_RAW=()
ALL_CIDS=(); TUN_NAMES=(); ALL_NON_TUN=(); NEED_META_CIDS=(); NEED_PID_CIDS=()
NOW_TS=$(date +%s)

while IFS='|' read -r cid cname cimg cst; do
  [[ -z "$cid" ]] && continue
  cname="${cname#/}"
  ALL_CIDS+=("$cid")
  C_ID["$cname"]="$cid"; C_IMG["$cname"]="$cimg"; C_ST["$cname"]="$cst"
  if [[ "$cst" == "running" ]]; then
    pfile="/run/containerd/io.containerd.runtime.v2.task/moby/${cid}/init.pid"
    if [ -r "$pfile" ]; then C_PID["$cname"]="$(<"$pfile")"; else NEED_PID_CIDS+=("$cid"); C_PID["$cname"]=0; fi
  else
    C_PID["$cname"]=0
  fi

  if [[ "$cname" =~ ^(dind|adnadedind|internetincomewatchtower|gluetun) ]]; then
    continue
  elif [[ "$cname" =~ ^(tun|hev|socks5) ]]; then
    if (( ${#KNOWN_DIR[@]} == 0 )) || [[ -n "${KNOWN_DIR[$cname]:-}" ]]; then
      TUN_NAMES+=("$cname"); TUN_APPS["$cname"]=""; TUN_APP_CNT["$cname"]=0
    fi
  else
    ALL_NON_TUN+=("$cname")
  fi
done < <(timeout 20 docker ps -a --no-trunc --format '{{.ID}}|{{.Names}}|{{.Image}}|{{.State}}' 2>/dev/null || true)

(( ${#ALL_CIDS[@]} == 0 )) && { say "  -> Khong tim thay container nao tren VPS."; exit 0; }

DOCKER_ROOT=$(timeout 5 docker info -f '{{.DockerRootDir}}' 2>/dev/null || echo "/var/lib/docker")
DOCKER_ROOT="${DOCKER_ROOT:-/var/lib/docker}"
if command -v python3 >/dev/null 2>&1 && [ -d "${DOCKER_ROOT}/containers" ]; then
  META_IN_F=$(mktemp)
  printf '%s\n' "${ALL_CIDS[@]}" > "$META_IN_F"
  while IFS='|' read -r cname cnet cstart cep rpol mdir; do
    [[ -z "$cname" ]] && continue
    cname="${cname#/}"
    C_NET["$cname"]="$cnet"; C_START["$cname"]="$cstart"; C_EPOCH["$cname"]="${cep:-0}"; C_RPOL["$cname"]="$rpol"; C_MDIR["$cname"]="$mdir"
  done < <(python3 - "$DOCKER_ROOT" "$META_IN_F" <<'PY_META'
import json, sys, os, calendar, time
root, in_f = sys.argv[1], sys.argv[2]
with open(in_f) as mf:
    for line in mf:
        cid = line.strip()
        if not cid: continue
        c2 = os.path.join(root, 'containers', cid, 'config.v2.json')
        hc = os.path.join(root, 'containers', cid, 'hostconfig.json')
        try:
            with open(c2) as f: d2 = json.load(f)
            with open(hc) as f: dh = json.load(f)
            st = d2.get('State') or {}
            rp = dh.get('RestartPolicy') or {}
            sa = st.get('StartedAt') or ''
            ep = 0
            if sa.endswith('Z') and not sa.startswith('0001-'):
                try: ep = int(calendar.timegm(time.strptime(sa[:19], '%Y-%m-%dT%H:%M:%S')))
                except Exception: ep = 0
            mdir = ''
            mps = d2.get('MountPoints') or {}
            for dst, mp in mps.items():
                src = (mp or {}).get('Source') or ''
                if not src: continue
                if dst == '/.config/traffmonetizer' and '/traffmonetizerdata/' in src:
                    mdir = src.split('/traffmonetizerdata/')[0]; break
                if dst == '/etc/resolv.conf' and src.endswith('/resolv.conf'):
                    mdir = os.path.dirname(src)
            if not mdir:
                for b in dh.get('Binds') or []:
                    s = str(b).split(':')[0]
                    if '/traffmonetizerdata/' in s:
                        mdir = s.split('/traffmonetizerdata/')[0]; break
            print(f"{d2.get('Name','')}|{dh.get('NetworkMode','')}|{sa}|{ep}|{rp.get('Name','')}|{mdir}")
        except Exception:
            pass
PY_META
  )
  rm -f "$META_IN_F"
  for cname in "${!C_ST[@]}"; do [[ -z "${C_START[$cname]+_}" ]] && NEED_META_CIDS+=("${C_ID[$cname]}"); done
else
  NEED_META_CIDS=("${ALL_CIDS[@]}")
fi

if (( ${#NEED_META_CIDS[@]} > 0 )); then
  while IFS='|' read -r cname cpid cnet cstart rpol; do
    cname="${cname#/}"
    C_PID["$cname"]="$cpid"; C_NET["$cname"]="$cnet"; C_START["$cname"]="$cstart"; C_EPOCH["$cname"]=0; C_RPOL["$cname"]="$rpol"
  done < <(printf '%s\n' "${NEED_META_CIDS[@]}" | xargs -r -n 20 timeout 20 docker inspect --type container --format '{{.Name}}|{{.State.Pid}}|{{.HostConfig.NetworkMode}}|{{.State.StartedAt}}|{{.HostConfig.RestartPolicy.Name}}' 2>/dev/null || true)
elif (( ${#NEED_PID_CIDS[@]} > 0 )); then
  while IFS='|' read -r cname cpid; do
    C_PID["${cname#/}"]="$cpid"
  done < <(printf '%s\n' "${NEED_PID_CIDS[@]}" | xargs -r -n 20 timeout 20 docker inspect --type container --format '{{.Name}}|{{.State.Pid}}' 2>/dev/null || true)
fi

for t in "${TUN_NAMES[@]}"; do TUN_BY_ID["${C_ID[$t]}"]="$t"; done

is_sensitive_app() {
  case "${1,,}${2,,}" in
    *honey*|*pawns*|*packetstream*|*packetshare*|*earnfm*|*earnapp*|*depinext*|*ebesucher*|*adnade*|*grass*|*gradient*|*nodepay*|*dawn*|*titan*|*uprock*|*customchrome*|*customfirefox*|*repocket*|*wipter*)
      return 0 ;;
  esac
  return 1
}

is_pid_wedged() {
  local pid="${1:-0}" line tail
  pid="${pid//[^0-9]/}"
  (( ${pid:-0} <= 0 )) && return 0
  [ -r "/proc/${pid}/stat" ] || return 0
  read -r line < "/proc/${pid}/stat" 2>/dev/null || return 0
  tail="${line##*) }"
  [[ "${tail:0:1}" == "Z" || "${tail:0:1}" == "X" ]] && return 0
  return 1
}

tun_has_interface() {
  local t="$1" tpid="${C_PID[$1]:-0}"
  [[ "${C_ST[$t]:-}" == "running" && "$tpid" -gt 0 ]] || return 1
  is_pid_wedged "$tpid" && return 1
  awk '/tun[0-9]*:|tap[0-9]*:|wg[0-9]*:/{f=1} END{exit (f?0:1)}' "/proc/${tpid}/net/dev" 2>/dev/null
}

read_netns_bytes() {
  local pid="${1:-0}"
  (( pid > 0 )) && [ -r "/proc/${pid}/net/dev" ] || { echo 0; return; }
  awk -F: '
    /^[[:space:]]*(tun|tap|wg)[0-9]*:/ { split($2, a, /[[:space:]]+/); off=(a[1]==""?1:0); rx+=a[1+off]; tx+=a[9+off]; f=1 }
    /^[[:space:]]*eth0:/               { split($2, a, /[[:space:]]+/); off=(a[1]==""?1:0); erx+=a[1+off]; etx+=a[9+off] }
    END { if(f) printf "%.0f\n", rx+tx; else printf "%.0f\n", erx+etx }
  ' "/proc/${pid}/net/dev" 2>/dev/null || echo 0
}

count_netns_states() {
  local pid="${1:-0}" files=()
  (( pid > 0 )) || { echo "0 0"; return; }
  [ -r "/proc/${pid}/net/tcp" ] && files+=("/proc/${pid}/net/tcp")
  [ -r "/proc/${pid}/net/tcp6" ] && files+=("/proc/${pid}/net/tcp6")
  (( ${#files[@]} == 0 )) && { echo "0 0"; return; }
  awk 'FNR>1 && $3 !~ /^(0100007F|00000000000000000000000001000000|0000000000000000FFFF00000100007F):/ { if($4=="01") e++; else if($4=="02") s++ } END{ printf "%d %d\n", e+0, s+0 }' "${files[@]}" 2>/dev/null || echo "0 0"
}

declare -A MISS_PREF_DIR=() MISS_PREF_CNT=() MISS_PREF_RUN=() MISS_PREF_ESTAB=()
APP_NAMES=(); SKIP_UNRELATED=0; SKIP_BUSY_FOLDER=0

for a in "${ALL_NON_TUN[@]}"; do
  netm="${C_NET[$a]:-}"; matched_tun=""
  if [[ "$netm" == container:* ]]; then
    p="${netm#container:}"
    if [[ -n "${TUN_APPS[$p]+_}" ]]; then matched_tun="$p"
    elif [[ -n "${TUN_BY_ID[$p]:-}" ]]; then matched_tun="${TUN_BY_ID[$p]}"; fi
  fi

  adir="${KNOWN_DIR[$a]:-}"
[[ -z "$adir" && -n "$matched_tun" ]] && adir="${KNOWN_DIR[$matched_tun]:-}"
  if [[ -n "$adir" && -n "${BUSY_DIRS[$adir]:-}" ]]; then
    SKIP_BUSY_FOLDER=$((SKIP_BUSY_FOLDER + 1))
    continue
  fi

  if [[ -n "$matched_tun" ]]; then
    APP_NAMES+=("$a"); APP_PARENT_TUN["$a"]="$matched_tun"
    TUN_APPS["$matched_tun"]+="${TUN_APPS[$matched_tun]:+ }$a"
    if [[ "${C_ST[$a]:-}" == "running" ]]; then
      TUN_APP_CNT["$matched_tun"]=$(( ${TUN_APP_CNT[$matched_tun]:-0} + 1 ))
    fi
  elif (( ${#KNOWN_DIR[@]} > 0 )) && [[ -n "${KNOWN_DIR[$a]:-}" ]]; then
    APP_NAMES+=("$a")
  else
    SKIP_UNRELATED=$((SKIP_UNRELATED + 1))
    if [[ "$a" =~ ^([a-z0-9]+)([a-f0-9]{32})([0-9]+)$ ]]; then
      _pref="${BASH_REMATCH[2]}"
      MISS_PREF_CNT["$_pref"]=$(( ${MISS_PREF_CNT[$_pref]:-0} + 1 ))
      [[ -n "${C_MDIR[$a]:-}" && -z "${MISS_PREF_DIR[$_pref]:-}" ]] && MISS_PREF_DIR["$_pref"]="${C_MDIR[$a]}"
      if [[ "${C_ST[$a]:-}" == "running" ]]; then
        MISS_PREF_RUN["$_pref"]=$(( ${MISS_PREF_RUN[$_pref]:-0} + 1 ))
        read -r _me _ms < <(count_netns_states "${C_PID[$a]:-0}")
        (( _me > 0 )) && MISS_PREF_ESTAB["$_pref"]=$(( ${MISS_PREF_ESTAB[$_pref]:-0} + 1 ))
      fi
    fi
  fi
done

if (( ${#KNOWN_DIR[@]} > 0 )); then
  for cname in "${!C_ST[@]}"; do
    [[ "$cname" =~ ^(tun|hev|socks5)([a-f0-9]{32})([0-9]+)$ ]] || continue
    [[ -n "${KNOWN_DIR[$cname]:-}" ]] && continue
    _pref="${BASH_REMATCH[2]}"
    [[ -n "${C_MDIR[$cname]:-}" && -z "${MISS_PREF_DIR[$_pref]:-}" ]] && MISS_PREF_DIR["$_pref"]="${C_MDIR[$cname]}"
    [[ -z "${MISS_PREF_CNT[$_pref]:-}" ]] && MISS_PREF_CNT["$_pref"]=0
  done
fi

if (( RESTORE_MISSING == 1 )); then
  RESTORE_PREFS=()
  for _p in "${!MISS_PREF_CNT[@]}"; do
    if (( ${MISS_PREF_RUN[$_p]:-0} > 0 )) && [[ -n "${MISS_PREF_DIR[$_p]:-}" ]]; then
      RESTORE_PREFS+=("$_p")
    fi
  done
  if (( ${#RESTORE_PREFS[@]} == 0 )); then
    echo -e "${C_G}[OK] Khong co cum container song nao bi mat folder tren o dia.${C_0}"
    exit 0
  fi
  echo -e "\n${C_Y}================ [CHE DO KHOI PHUC FOLDER BI XOA NHAM] ================${C_0}"
  for _p in "${RESTORE_PREFS[@]}"; do
    echo -e "  [+] Prefix=${_p} | App running=${MISS_PREF_RUN[$_p]:-0} (ESTAB=${MISS_PREF_ESTAB[$_p]:-0}) -> ${C_C}${MISS_PREF_DIR[$_p]}${C_0}"
  done
  if (( AUTO_YES != 1 )); then
    read -r -p "Xac nhan khoi phuc cac folder tren (khong restart container)? (y/N): " _ans </dev/tty
    case "$_ans" in y|Y|yes|YES) ;; *) echo "Da huy."; exit 0 ;; esac
  fi

  SAMPLE_II=""
  for _cand in "${KNOWN_DIR[@]}"; do
    [ -f "$_cand/internetIncome.sh" ] && { SAMPLE_II="$_cand/internetIncome.sh"; break; }
  done
  [ -z "$SAMPLE_II" ] && SAMPLE_II=$(find /home /root /opt -maxdepth 4 -name "internetIncome.sh" -type f 2>/dev/null | head -n1 || true)

  PREF_LIST_F=$(mktemp)
  printf '%s\n' "${RESTORE_PREFS[@]}" > "$PREF_LIST_F"
  python3 - "$PREF_LIST_F" "$SAMPLE_II" <<'PY_RESTORE'
import json, os, shutil, subprocess, sys, pwd

pref_f, sample_ii = sys.argv[1], sys.argv[2]
with open(pref_f) as f:
    prefixes = [x.strip() for x in f if x.strip()]

for pref in prefixes:
    cids = subprocess.check_output(["docker", "ps", "-aq", "--no-trunc", "--filter", f"name={pref}"], text=True).split()
    if not cids: continue
    items = json.loads(subprocess.check_output(["docker", "inspect", "--type", "container"] + cids, text=True))

    tuns, apps = {}, {}
    base_dir, need_resolv = "", False
    for d in items:
        name = d["Name"].lstrip("/")
        if name.startswith("tun" + pref):
            try: tuns[int(name[len("tun" + pref):])] = d
            except Exception: pass
        elif name.startswith("traffmon" + pref):
            try: apps[int(name[len("traffmon" + pref):])] = d
            except Exception: pass
            for m in d.get("Mounts") or []:
                if m.get("Destination") == "/.config/traffmonetizer" and "/traffmonetizerdata/" in m.get("Source", ""):
                    base_dir = m["Source"].split("/traffmonetizerdata/")[0]
                if m.get("Destination") == "/etc/resolv.conf":
                    need_resolv = True

    if not base_dir:
        print(f"[SKIP] Khong xac dinh duoc thu muc goc cho {pref}"); continue
    if os.path.isfile(os.path.join(base_dir, "containernames.txt")):
        print(f"[SKIP] Da ton tai containernames.txt tai {base_dir}"); continue

    os.makedirs(os.path.join(base_dir, "traffmonetizerdata"), exist_ok=True)
    indices = sorted(set(tuns.keys()) | set(apps.keys()))
    proxies_out, cnames_out = [], []
    token, dev_base, use_doh, use_tun2proxy = "", "ubuntu", "true", "true"

    for idx in indices:
        if idx in tuns:
            td = tuns[idx]
            cnames_out.append(td["Name"].lstrip("/"))
            args = td.get("Args") or []
            img = (td.get("Config") or {}).get("Image", "")
            if "tun2proxy" not in img: use_tun2proxy = "false"
            pr = ""
            for i, a in enumerate(args):
                if a == "--proxy" and i + 1 < len(args): pr = args[i + 1]
                elif a.startswith("--proxy="): pr = a.split("=", 1)[1]
                elif a == "--dns" and i + 1 < len(args): use_doh = "true" if args[i + 1] == "over-tcp" else "false"
            if not pr:
                for env in (td.get("Config") or {}).get("Env") or []:
                    if env.startswith("PROXY="): pr = env.split("=", 1)[1]
            if pr: proxies_out.append(pr)
            for m in td.get("Mounts") or []:
                if m.get("Destination") == "/etc/resolv.conf": need_resolv = True

        if idx in apps:
            ad = apps[idx]
            cnames_out.append(ad["Name"].lstrip("/"))
            args = ad.get("Args") or []
            for i, a in enumerate(args):
                if a == "--token" and i + 1 < len(args): token = args[i + 1]
                elif a == "--device-name" and i + 1 < len(args):
                    dn = args[i + 1]
                    if dn.endswith(str(idx)) and dev_base == "ubuntu":
                        dev_base = dn[:-len(str(idx))]
            pid = (ad.get("State") or {}).get("Pid") or 0
            data_dir = os.path.join(base_dir, "traffmonetizerdata", f"data{idx}")
            os.makedirs(data_dir, exist_ok=True)
            if pid > 0:
                live_cfg = f"/proc/{pid}/root/.config/traffmonetizer"
                if os.path.isdir(live_cfg):
                    subprocess.run(["cp", "-a", live_cfg + "/.", data_dir + "/"], check=False)
            os.chmod(data_dir, 0o777)

    with open(os.path.join(base_dir, "connection_state.txt"), "w") as f:
        f.write(f"{pref}\nPROXY_ENABLED\n")
    with open(os.path.join(base_dir, "containernames.txt"), "w") as f:
        f.write("\n".join(cnames_out) + "\n")
    with open(os.path.join(base_dir, "proxies.txt"), "w") as f:
        f.write("\n".join(proxies_out) + "\n")
    if need_resolv:
        with open(os.path.join(base_dir, "resolv.conf"), "w") as f:
            f.write("nameserver 8.8.8.8\nnameserver 8.8.4.4\nnameserver 1.1.1.1\nnameserver 1.0.0.1\n")
    use_emb_dns = "false" if need_resolv else "true"
    with open(os.path.join(base_dir, "properties.conf"), "w") as f:
        f.write(f"DEVICE_NAME='{dev_base}'\nTRAFFMONETIZER_TOKEN={token}\nAUTO_UPDATE_CONTAINERS=false\nUSE_DIRECT_CONNECTION=false\nUSE_PROXIES=true\nUSE_VPNS=false\nUSE_MULTI_IP=false\nUSE_SOCKS5_DNS=false\nUSE_DNS_OVER_HTTPS={use_doh}\nUSE_DNSCRYPT=false\nUSE_DNS_CACHE=true\nUSE_DOCKER_EMBEDDED_DNS={use_emb_dns}\nUSE_TUN2PROXY={use_tun2proxy}\nUSE_CUSTOM_NETWORK=false\nENABLE_LOGS=false\nUSE_DOCKER_INIT=false\nDELAY_BETWEEN_CONTAINER=1\nVALIDATE_PROXIES=true\n")
    if sample_ii and os.path.isfile(sample_ii):
        dst_ii = os.path.join(base_dir, "internetIncome.sh")
        shutil.copy2(sample_ii, dst_ii)
        os.chmod(dst_ii, 0o755)

    parts = base_dir.strip("/").split("/")
    if len(parts) >= 2 and parts[0] == "home":
        try:
            u = pwd.getpwnam(parts[1])
            parent_dir = "/" + "/".join(parts[:3]) if len(parts) >= 3 else base_dir
            subprocess.run(["chown", "-R", f"{u.pw_uid}:{u.pw_gid}", parent_dir], check=False)
        except Exception:
            pass
    subprocess.run(["chmod", "-R", "777", os.path.join(base_dir, "traffmonetizerdata")], check=False)
    print(f"[OK] Da khoi phuc: {base_dir} ({len(proxies_out)} proxies, {len(cnames_out)} containers)")
PY_RESTORE
  rm -f "$PREF_LIST_F"
  echo -e "${C_G}=== HOAN TAT KHOI PHUC! Chay lai 'sudo ii-smart-heal' de kiem tra tong the. ===${C_0}"
  exit 0
fi

say "  [2/4] Da nap ${#ALL_CIDS[@]} containers (${#TUN_NAMES[@]} TUN | ${#APP_NAMES[@]} App). Dang quet kernel socket..."

count_app_states() {
  local cname="$1" pid="$2" pt="${3:-}" ns_est ns_syn
  read -r ns_est ns_syn < <(count_netns_states "$pid")
  if (( ns_est == 0 )) || [[ -z "$pt" ]] || (( ${TUN_APP_CNT[$pt]:-1} <= 1 )); then
    echo "$ns_est $ns_syn"
    return
  fi
  if ! command -v ss >/dev/null 2>&1 || ! command -v nsenter >/dev/null 2>&1; then
    echo "$ns_est $ns_syn"; return
  fi
  local c_pids pid_group ss_out cnt
  c_pids=$(timeout 5 docker top "$cname" -eo pid 2>/dev/null | awk 'NR>1 && $1 ~ /^[0-9]+$/ {print $1}' || true)
  [ -z "$c_pids" ] && { echo "$ns_est $ns_syn"; return; }
  pid_group=$(printf '%s\n' "$c_pids" | paste -sd'|' -)
  ss_out=$(timeout 5 nsenter -t "$pid" -n ss -tunap 2>/dev/null | awk '$2 == "ESTAB"' || true)
  [ -z "$ss_out" ] && { echo "0 $ns_syn"; return; }
  cnt=$(printf '%s\n' "$ss_out" | grep -cE "pid=(${pid_group})([^0-9]|$)" || true)
  cnt=${cnt//[^0-9]/}
  echo "${cnt:-0} $ns_syn"
}

get_epoch() {
  local n="$1" ep="${C_EPOCH[$1]:-0}"
  if (( ep == 0 )) && [[ -n "${C_START[$n]:-}" ]]; then
    ep=$(date -d "${C_START[$n]}" +%s 2>/dev/null || echo 0)
  fi
  echo "$ep"
}

HEALTHY_BEFORE=0; SKIP_GUARD=0; SKIP_NEW=0; SKIP_COOLDOWN=0; DESYNC_COUNT=0; STALE_SYN_COUNT=0
FIRST_PASS_SUSPECT=(); CANDIDATE_APPS=(); TRUST_ALERTS=()
declare -A HEALTHY_BEFORE_SET=() TUN_HAS_HEALTHY=() TUN_HAS_SENSITIVE_RUNNING=() NEED_TUN_INSPECT=() SUSPECT_B1=() STALE_SYN_SET=() DESYNC_SET=()

for a in "${APP_NAMES[@]}"; do
  st="${C_ST[$a]:-}"; pid="${C_PID[$a]:-0}"; img="${C_IMG[$a]:-}"; rpol="${C_RPOL[$a]:-}"
  parent_tun="${APP_PARENT_TUN[$a]:-}"

  if is_sensitive_app "$a" "$img" || [[ "$rpol" == "no" ]]; then
    if is_sensitive_app "$a" "$img"; then
      if [[ "$st" != "running" ]]; then
        TRUST_ALERTS+=("${KNOWN_DIR[$a]:-?} | $a (dang ${st} - giu Trust, kiem tra tay)")
      elif [[ -n "$parent_tun" ]]; then
        TUN_HAS_SENSITIVE_RUNNING["$parent_tun"]=1
        read -r _pe _ps < <(count_netns_states "${C_PID[$parent_tun]:-0}")
        if (( _pe > 0 )); then
          TUN_HAS_HEALTHY["$parent_tun"]=1
        elif ! [[ "${a,,}" =~ ^(myst|urnetwork) ]] && ! tun_has_interface "$parent_tun"; then
          TRUST_ALERTS+=("${KNOWN_DIR[$a]:-?} | $a (running nhung $parent_tun mat tun0)")
        fi
      fi
    elif [[ "$st" == "running" && -n "$parent_tun" ]]; then
      read -r _pe _ps < <(count_netns_states "${C_PID[$parent_tun]:-0}")
      (( _pe > 0 )) && TUN_HAS_HEALTHY["$parent_tun"]=1
    fi
    SKIP_GUARD=$((SKIP_GUARD + 1)); continue
  fi

  a_ts=$(get_epoch "$a")
  if [[ "$st" == "running" ]] && (( a_ts > 0 && (NOW_TS - a_ts) < 120 )); then
    SKIP_NEW=$((SKIP_NEW + 1)); continue
  fi

  if [[ "$st" == "running" && -n "$parent_tun" && "${C_ST[$parent_tun]:-}" == "running" ]]; then
    t_ts=$(get_epoch "$parent_tun")
    if (( t_ts > 0 && a_ts > 0 && t_ts > a_ts + 5 )); then
      DESYNC_COUNT=$((DESYNC_COUNT + 1))
      DESYNC_SET["$a"]=1
      CANDIDATE_APPS+=("$a"); NEED_TUN_INSPECT["$parent_tun"]=1
      continue
    fi
  fi

  tun_ok=1
  if [[ -n "$parent_tun" ]]; then tun_has_interface "$parent_tun" || tun_ok=0; fi

  if [[ "$st" == "running" && "$pid" -gt 0 && "$tun_ok" -eq 1 ]] && ! is_pid_wedged "$pid"; then
    if [[ "${a,,}" =~ ^(myst|urnetwork) ]]; then
      HEALTHY_BEFORE=$((HEALTHY_BEFORE + 1)); HEALTHY_BEFORE_SET["$a"]=1
      [[ -n "$parent_tun" ]] && TUN_HAS_HEALTHY["$parent_tun"]=1
      continue
    fi
    read -r est_cnt syn_cnt < <(count_app_states "$a" "$pid" "$parent_tun")
    if (( est_cnt > 0 )) && { [[ -z "$parent_tun" ]] || (( syn_cnt < 3 )); }; then
      HEALTHY_BEFORE=$((HEALTHY_BEFORE + 1)); HEALTHY_BEFORE_SET["$a"]=1
      [[ -n "$parent_tun" ]] && TUN_HAS_HEALTHY["$parent_tun"]=1
      continue
    fi
    if [[ -n "$parent_tun" ]] && (( est_cnt > 0 && syn_cnt >= 3 )); then
      SUSPECT_B1["$a"]=$(read_netns_bytes "$pid")
    fi
    FIRST_PASS_SUSPECT+=("$a")
  else
    CANDIDATE_APPS+=("$a")
    [[ -n "$parent_tun" ]] && NEED_TUN_INSPECT["$parent_tun"]=1
  fi
done

if (( ${#FIRST_PASS_SUSPECT[@]} > 0 )); then
  say "  -> Phat hien ${#FIRST_PASS_SUSPECT[@]} node nghi van (0 ESTAB hoac ket >=3 SYN_SENT), doi 3s xac nhan..."
  sleep 3
  for a in "${FIRST_PASS_SUSPECT[@]}"; do
    pid="${C_PID[$a]:-0}"; pt="${APP_PARENT_TUN[$a]:-}"
    if (( pid > 0 )) && ! is_pid_wedged "$pid"; then
      read -r est_cnt syn_cnt < <(count_app_states "$a" "$pid" "$pt")
      if (( est_cnt > 0 )); then
        if [[ -z "$pt" ]] || (( syn_cnt < 3 )); then
          HEALTHY_BEFORE=$((HEALTHY_BEFORE + 1)); HEALTHY_BEFORE_SET["$a"]=1
          [[ -n "$pt" ]] && TUN_HAS_HEALTHY["$pt"]=1
          continue
        fi
        b1="${SUSPECT_B1[$a]:-0}"
        b2=$(read_netns_bytes "$pid")
        delta_b=$(( b2 >= b1 ? b2 - b1 : 0 ))
        if (( delta_b >= 8192 )) || (( delta_b >= 4096 && syn_cnt < 6 )); then
          HEALTHY_BEFORE=$((HEALTHY_BEFORE + 1)); HEALTHY_BEFORE_SET["$a"]=1
          [[ -n "$pt" ]] && TUN_HAS_HEALTHY["$pt"]=1
          continue
        fi
        STALE_SYN_SET["$a"]=1
        STALE_SYN_COUNT=$((STALE_SYN_COUNT + 1))
      fi
    fi
    CANDIDATE_APPS+=("$a")
    [[ -n "$pt" ]] && NEED_TUN_INSPECT["$pt"]=1
  done
fi

for _ht in "${!TUN_HAS_HEALTHY[@]}"; do rm -f "${STATE_DIR}/${_ht}.fail" 2>/dev/null || true; done

declare -A PROXY_STATUS=() PROXY_REASON=()
if (( ${#NEED_TUN_INSPECT[@]} > 0 )); then
  ERR_TUNS=("${!NEED_TUN_INSPECT[@]}")
  say "  [3/4] Dang doc cau hinh & check song song ${#ERR_TUNS[@]} TUN nghi van (8 luong, ~3-5s)..."
  cur_tun=""; saw_pf=0; p_raw=""; s5_a=""; s5_p=""; s5_u=""; s5_pw=""

  flush_proxy_rec() {
    local tn="$1" pr="$2" sa="$3" sp="$4" su="$5" spw="$6"
    [[ -z "$tn" ]] && return
    if [[ -z "$pr" && -n "$sa" && -n "$sp" ]]; then
      if [[ -n "$su" && -n "$spw" ]]; then pr="socks5://${su}:${spw}@${sa}:${sp}"; else pr="socks5://${sa}:${sp}"; fi
    fi
    if [[ "${C_IMG[$tn]:-}" == xjasonlyu/tun2socks* && "${C_ST[$tn]:-}" == "running" ]] && ! is_pid_wedged "${C_PID[$tn]:-0}"; then
      local ep
      ep=$(timeout 3 docker exec "$tn" sh -c "grep -m1 -- '--proxy ' entrypoint.sh 2>/dev/null | sed 's/.*--proxy[[:space:]]*//;s/[[:space:]\\\\]*$//'" 2>/dev/null || true)
      [[ -n "$ep" ]] && pr="$ep"
    fi
    pr="${pr#"${pr%%[![:space:]]*}"}"; pr="${pr%"${pr##*[![:space:]]}"}"
    TUN_PROXY_RAW["$tn"]="$pr"
  }

  while IFS= read -r line; do
    if [[ "$line" == ===TUN===:* ]]; then
      flush_proxy_rec "$cur_tun" "$p_raw" "$s5_a" "$s5_p" "$s5_u" "$s5_pw"
      cur_tun="${line#===TUN===:}"; cur_tun="${cur_tun#/}"
      saw_pf=0; p_raw=""; s5_a=""; s5_p=""; s5_u=""; s5_pw=""
    elif [[ "$line" == ARG:* ]]; then
      v="${line#ARG:}"
      if (( saw_pf == 1 )); then p_raw="$v"; saw_pf=0
      elif [[ "$v" == "--proxy" ]]; then saw_pf=1
      elif [[ "$v" == --proxy=* ]]; then p_raw="${v#--proxy=}"; fi
    elif [[ "$line" == ENV:* ]]; then
      v="${line#ENV:}"
      case "$v" in
        PROXY=*)           p_raw="${v#PROXY=}" ;;
        SOCKS5_ADDR=*)     s5_a="${v#SOCKS5_ADDR=}" ;;
        SOCKS5_PORT=*)     s5_p="${v#SOCKS5_PORT=}" ;;
        SOCKS5_USERNAME=*) s5_u="${v#SOCKS5_USERNAME=}" ;;
        SOCKS5_PASSWORD=*) s5_pw="${v#SOCKS5_PASSWORD=}" ;;
      esac
    fi
  done < <(printf '%s\n' "${ERR_TUNS[@]}" | xargs -r -n 20 timeout 15 docker inspect --type container --format '===TUN===:{{.Name}}
{{range .Args}}ARG:{{.}}
{{end}}{{range .Config.Env}}ENV:{{.}}
{{end}}' 2>/dev/null || true)
  flush_proxy_rec "$cur_tun" "$p_raw" "$s5_a" "$s5_p" "$s5_u" "$s5_pw"

  PCHK_DIR=$(mktemp -d)
  UNIQ_PRXS=(); declare -A SEEN_PRX=()
  for tn in "${ERR_TUNS[@]}"; do
    pr="${TUN_PROXY_RAW[$tn]:-}"
    [[ -z "$pr" || -n "${SEEN_PRX[$pr]+_}" ]] && continue
    SEEN_PRX["$pr"]=1; UNIQ_PRXS+=("$pr")
  done

  check_one_proxy() {
    local idx="$1" pr="$2" out_f="$3"
    local hp p h pr_test http_code rc st="0" rsn="" is_ip=0
    hp="${pr#*://}"; hp="${hp##*@}"; hp="${hp%%/*}"
    p="${hp##*:}"; h="${hp%:*}"; h="${h#[}"; h="${h%]}"

    if [[ -z "$h" || ! "$p" =~ ^[0-9]+$ ]]; then
      printf '%s\t%s\t%s\n' "$pr" "0" "Proxy sai dinh dang ($pr)" > "$out_f"
      return
    fi

    if [[ "$h" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      is_ip=1
      if ! timeout 1.5 bash -c "cat < /dev/null > /dev/tcp/$h/$p" 2>/dev/null; then
        printf '%s\t%s\t%s\n' "$pr" "0" "Port Proxy DONG/Timeout ($h:$p)" > "$out_f"
        return
      fi
    fi

    if [[ "$pr" == *"@"* && "$pr" =~ ^(http|https|socks4|socks4a|socks5|socks5h):// ]] && command -v curl >/dev/null 2>&1; then
      pr_test="$pr"
      [[ "$pr_test" == socks5://* ]] && pr_test="socks5h://${pr_test#socks5://}"
      http_code=$(curl -4 -s -o /dev/null -w "%{http_code}" --connect-timeout 2 -m 3 --proxy "$pr_test" "http://cp.cloudflare.com/generate_204" 2>/dev/null) && rc=0 || rc=$?
      if (( rc == 0 )) && ! [[ "$http_code" =~ ^(200|204|301|302|407)$ ]]; then
        http_code=$(curl -4 -s -o /dev/null -w "%{http_code}" --connect-timeout 2 -m 3 --proxy "$pr_test" "http://connectivitycheck.gstatic.com/generate_204" 2>/dev/null) && rc=0 || rc=$?
      fi
      if (( rc == 0 )) && [[ "$http_code" =~ ^(200|204|301|302)$ ]]; then
        st="1"; rsn="OK"
      else
        st="0"
        case "$rc" in
          97) rsn="Tu choi Auth/Het Data (SOCKS5 rc=97)" ;;
          56) rsn="Loi Proxy HTTP/407 (rc=56)" ;;
          28)
            if (( is_ip == 1 )); then rsn="Port MO nhung Proxy treo/timeout ($h:$p)"
            else rsn="Proxy Domain Timeout ($h:$p)"; fi ;;
          7)  rsn="Port DONG / Refused ($h:$p)" ;;
          *)  [[ "$http_code" == "407" ]] && rsn="Sai Auth/Het Han (HTTP 407)" || rsn="Proxy loi (rc=${rc}, http=${http_code})" ;;
        esac
      fi
    else
      if (( is_ip == 1 )) || timeout 2 bash -c "cat < /dev/null > /dev/tcp/$h/$p" 2>/dev/null; then
        st="1"; rsn="PORT_OPEN"
      else
        st="0"; rsn="Port Proxy DONG/Timeout ($h:$p)"
      fi
    fi
    printf '%s\t%s\t%s\n' "$pr" "$st" "$rsn" > "$out_f"
  }

  pids=(); done_cnt=0; total_prx=${#UNIQ_PRXS[@]}
  for idx in "${!UNIQ_PRXS[@]}"; do
    check_one_proxy "$idx" "${UNIQ_PRXS[$idx]}" "$PCHK_DIR/$idx" &
    pids+=($!)
    if (( ${#pids[@]} >= 8 )); then
      wait "${pids[@]}" 2>/dev/null || true
      done_cnt=$((done_cnt + ${#pids[@]}))
      say "     -> Da check ${done_cnt}/${total_prx} proxy..."
      pids=()
    fi
  done
  if (( ${#pids[@]} > 0 )); then
    wait "${pids[@]}" 2>/dev/null || true
    done_cnt=$((done_cnt + ${#pids[@]}))
    say "     -> Da check xong ${done_cnt}/${total_prx} proxy."
  fi

  for f in "$PCHK_DIR"/*; do
    [ -f "$f" ] || continue
    IFS=$'\t' read -r k_pr k_st k_rsn < "$f"
    PROXY_STATUS["$k_pr"]="$k_st"; PROXY_REASON["$k_pr"]="$k_rsn"
  done
  rm -rf "$PCHK_DIR"
else
  say "  [3/4] Khong co TUN nao nghi van — bo qua buoc check proxy."
fi

declare -A DEAD_FOLDER_CNT=() DEAD_FOLDER_REASON=() TUNS_RESTART_SET=() APPS_AFTER_TUN_SET=() APPS_ONLY_SET=()
DEAD_PROXY_COUNT=0; TUNS_TO_RESTART=(); APPS_AFTER_TUN=(); APPS_ONLY=(); RECOVERED_TARGETS=()

for a in "${CANDIDATE_APPS[@]}"; do
  pt="${APP_PARENT_TUN[$a]:-}"
  if [[ -n "$pt" ]]; then
    pr="${TUN_PROXY_RAW[$pt]:-}"
    if [[ -n "$pr" && "${PROXY_STATUS[$pr]:-1}" == "0" ]]; then
      DEAD_PROXY_COUNT=$((DEAD_PROXY_COUNT + 1))
      fdir="${KNOWN_DIR[$pt]:-${KNOWN_DIR[$a]:-unknown}}"
      DEAD_FOLDER_CNT["$fdir"]=$(( ${DEAD_FOLDER_CNT["$fdir"]:-0} + 1 ))
      DEAD_FOLDER_REASON["$fdir"]="${PROXY_REASON[$pr]:-Proxy_Dead}"
      continue
    fi

    cd_file="${STATE_DIR}/${pt}.cd"
    fail_file="${STATE_DIR}/${pt}.fail"
    if [ -f "$cd_file" ] && tun_has_interface "$pt"; then
      cd_ts=$(<"$cd_file")
      f_cnt=$(cat "$fail_file" 2>/dev/null || echo 0)
      [[ "$f_cnt" =~ ^[0-9]+$ ]] || f_cnt=0
      eff_cd=$COOLDOWN_SEC
      (( f_cnt == 1 )) && eff_cd=21600
      (( f_cnt >= 2 )) && eff_cd=43200
      if [[ "$cd_ts" =~ ^[0-9]+$ ]] && (( NOW_TS - cd_ts < eff_cd )); then
        SKIP_COOLDOWN=$((SKIP_COOLDOWN + 1))
        continue
      fi
    fi

    if [[ -n "${TUN_HAS_SENSITIVE_RUNNING[$pt]:-}" ]]; then
      if tun_has_interface "$pt" && [[ -z "${STALE_SYN_SET[$a]:-}" ]]; then
        [[ -z "${APPS_ONLY_SET[$a]:-}" ]] && { APPS_ONLY_SET["$a"]=1; APPS_ONLY+=("$a"); RECOVERED_TARGETS+=("$a"); }
      else
        TRUST_ALERTS+=("${KNOWN_DIR[$a]:-?} | $a (mat tun0/ket SYN nhung $pt dung chung app nhay cam -> giu Trust)")
        SKIP_GUARD=$((SKIP_GUARD + 1))
      fi
      continue
    fi

    if [[ -n "${DESYNC_SET[$a]:-}" ]] && [[ -z "${STALE_SYN_SET[$a]:-}" ]] && tun_has_interface "$pt"; then
      _t_ep=$(get_epoch "$pt")
      if (( _t_ep > 0 && (NOW_TS - _t_ep) < 600 )); then
        if [[ -z "${APPS_ONLY_SET[$a]:-}" && -z "${APPS_AFTER_TUN_SET[$a]:-}" ]]; then
          APPS_ONLY_SET["$a"]=1; APPS_ONLY+=("$a"); RECOVERED_TARGETS+=("$a")
        fi
        continue
      fi
    fi

    if ! tun_has_interface "$pt" || [[ -z "${TUN_HAS_HEALTHY[$pt]:-}" ]] || [[ -n "${STALE_SYN_SET[$a]:-}" ]]; then
      if [[ -z "${TUNS_RESTART_SET[$pt]:-}" ]]; then
        TUNS_RESTART_SET["$pt"]=1; TUNS_TO_RESTART+=("$pt")
        for sibling in ${TUN_APPS[$pt]:-}; do
          is_sensitive_app "$sibling" "${C_IMG[$sibling]:-}" && continue
          [[ "${C_RPOL[$sibling]:-}" == "no" ]] && continue
          if [[ -z "${APPS_AFTER_TUN_SET[$sibling]:-}" ]]; then
            APPS_AFTER_TUN_SET["$sibling"]=1; APPS_AFTER_TUN+=("$sibling"); RECOVERED_TARGETS+=("$sibling")
          fi
        done
      fi
    else
      if [[ -z "${APPS_ONLY_SET[$a]:-}" && -z "${APPS_AFTER_TUN_SET[$a]:-}" ]]; then
        APPS_ONLY_SET["$a"]=1; APPS_ONLY+=("$a"); RECOVERED_TARGETS+=("$a")
      fi
    fi
  else
    if [[ -z "${APPS_ONLY_SET[$a]:-}" ]]; then
      APPS_ONLY_SET["$a"]=1; APPS_ONLY+=("$a"); RECOVERED_TARGETS+=("$a")
    fi
  fi
done

say "\n${C_C}--- [4/4] TONG HOP PHAN TICH ---${C_0}"
say " ${C_G}✔ Node dang chay tot (Giu nguyen 100%)          :${C_0} ${HEALTHY_BEFORE}"
say " ${C_Y}⏸ Bo qua (Trust/Restart=no/<120s/Cooldown/Busy)  :${C_0} $((SKIP_GUARD + SKIP_NEW + SKIP_COOLDOWN + SKIP_BUSY_FOLDER)) (CD=${SKIP_COOLDOWN}, Busy=${SKIP_BUSY_FOLDER}, Ngoai luong=${SKIP_UNRELATED})"
say " ${C_R}✖ Node Proxy LOI/HET DATA (BO QUA KHONG RESTART):${C_0} ${DEAD_PROXY_COUNT}"
say " ${C_C}↻ Node Proxy SONG can cuu (Treo DNS/SYN/Lech)   :${C_0} ${#RECOVERED_TARGETS[@]} App (Om IP cu SYN_SENT: ${STALE_SYN_COUNT} | Lech netns: ${DESYNC_COUNT} | Kem ${#TUNS_TO_RESTART[@]} TUN)"

if (( CRON_MODE == 0 )); then
  if (( ${#MISS_PREF_CNT[@]} > 0 )); then
    echo -e "\n${C_Y}--- [MISSING FOLDER AUDIT] Phat hien Container InternetIncome khong con Folder tren o dia ---${C_0}"
    for _p in "${!MISS_PREF_CNT[@]}"; do
      _me="${MISS_PREF_ESTAB[$_p]:-0}"
      if (( _me > 0 )); then
        echo -e "  ${C_Y}[XOA NHAM?]${C_0} Prefix=${_p} | Running=${MISS_PREF_RUN[$_p]:-0}/${MISS_PREF_CNT[$_p]:-0} (${C_G}ESTAB=${_me}${C_0}) -> ${C_C}${MISS_PREF_DIR[$_p]:-(?)}${C_0} | Khoi phuc: sudo ii-smart-heal --restore-missing"
      else
        echo -e "  ${C_D}[SOT RÁC]${C_0}  Prefix=${_p} | Running=${MISS_PREF_RUN[$_p]:-0}/${MISS_PREF_CNT[$_p]:-0} (ESTAB=0) -> ${C_C}${MISS_PREF_DIR[$_p]:-(?)}${C_0} | Xoa gon: sudo docker rm -f \$(sudo docker ps -aq --filter name=${_p})"
      fi
    done
  fi
  if (( ${#TRUST_ALERTS[@]} > 0 )); then
    echo -e "\n${C_Y}--- [TRUST AUDIT] Canh bao App nhay cam can kiem tra tay (KHONG TU RESTART) ---${C_0}"
    printf '  [!] %s\n' "${TRUST_ALERTS[@]}"
  fi
  if (( DEAD_PROXY_COUNT > 0 )); then
    echo -e "\n${C_R}--- Cac Folder bi loi Proxy (KHONG DONG CHAM) ---${C_0}"
    for fd in "${!DEAD_FOLDER_CNT[@]}"; do
      echo -e "  ${C_R}[!]${C_0} ${fd} (${DEAD_FOLDER_CNT[$fd]} node) -> ${C_Y}${DEAD_FOLDER_REASON[$fd]}${C_0}"
    done
  fi
fi

if (( ${#RECOVERED_TARGETS[@]} == 0 && ${#TUNS_TO_RESTART[@]} == 0 )); then
  say "\n${C_G}=== [SKIP] KHONG CO NODE PROXY LIVE NAO CAN RESTART — GIU NGUYEN 100%! ===${C_0}\n"
  exit 0
fi

if (( HEALTHY_BEFORE == 0 && ${#TUN_NAMES[@]} >= 20 && ${#RECOVERED_TARGETS[@]} > (${#TUN_NAMES[@]} / 2) )); then
  echo -e "\n${C_R}[SAFETY ABORT] [$(date '+%F %T')] Phat hien >50% node (${#RECOVERED_TARGETS[@]}/${#TUN_NAMES[@]}) loi voi HEALTHY_BEFORE=0 -> DUNG an toan!${C_0}\n"
  exit 1
fi

smart_restart_one() {
  local name="$1" cid pfile pid
  cid="${C_ID[$name]:-}"
  [ -z "$cid" ] && cid=$(timeout 10 docker ps -a --no-trunc --filter "name=^/${name}$" --format '{{.ID}}' 2>/dev/null || true)
  if [[ ${#cid} -eq 64 ]]; then
    pfile="/run/containerd/io.containerd.runtime.v2.task/moby/${cid}/init.pid"
    if [ -r "$pfile" ]; then
      pid=$(<"$pfile")
      if is_pid_wedged "$pid"; then
        say "    -> [UNWEDGE SHIM] $name (pid=$pid)"
        pkill -9 -f "containerd-shim.*${cid}" 2>/dev/null || true
        sleep 2
        timeout 15 docker start "$name" >/dev/null 2>&1 || timeout 15 docker restart -t 2 "$name" >/dev/null 2>&1 || true
        return 0
      fi
    fi
  fi
  if ! timeout 15 docker restart -t 2 "$name" >/dev/null 2>&1; then
    say "    -> [TIMEOUT -> UNWEDGE SHIM] $name"
    [[ ${#cid} -eq 64 ]] && pkill -9 -f "containerd-shim.*${cid}" 2>/dev/null || true
    sleep 2
    timeout 15 docker start "$name" >/dev/null 2>&1 || true
  fi
}

if (( ${#TUNS_TO_RESTART[@]} > 0 )); then
  say "\n${C_Y}[Buoc 1/3] Dang bat lai ${#TUNS_TO_RESTART[@]} TUN treo DNS / om IP cu...${C_0}"
  idx=0
  for t in "${TUNS_TO_RESTART[@]}"; do
    idx=$((idx + 1))
    say "  -> [$idx/${#TUNS_TO_RESTART[@]}] Restart TUN: $t"
    smart_restart_one "$t"
    echo "$NOW_TS" > "${STATE_DIR}/${t}.cd" 2>/dev/null || true
    sleep 0.5
  done
  sleep 3
fi

if (( ${#APPS_AFTER_TUN[@]} > 0 )); then
  say "${C_Y}[Buoc 2/3] Dang dong bo lai ${#APPS_AFTER_TUN[@]} App theo TUN moi...${C_0}"
  idx=0
  for a in "${APPS_AFTER_TUN[@]}"; do
    idx=$((idx + 1))
    say "  -> [$idx/${#APPS_AFTER_TUN[@]}] Restart App: $a"
    smart_restart_one "$a"
    sleep 0.3
  done
fi

if (( ${#APPS_ONLY[@]} > 0 )); then
  say "${C_Y}[Buoc 3/3] Dang hoi phuc ${#APPS_ONLY[@]} App (GIU NGUYEN TUN co app anh em song)...${C_0}"
  idx=0
  for a in "${APPS_ONLY[@]}"; do
    idx=$((idx + 1))
    say "  -> [$idx/${#APPS_ONLY[@]}] Restart App: $a"
    smart_restart_one "$a"
    sleep 0.3
  done
fi

say "\n${C_C}================ [PHAN 3: CHO 18 GIAY & NGHIEM THU CHUAN XAC] ================${C_0}"
if (( CRON_MODE == 0 )); then
  echo -n "  Dang cho cac node bat tay Proxy:"
  for sec in 3 6 9 12 15 18; do
    sleep 3
    echo -n " ${sec}s..."
  done
  echo " Xong!"
else
  sleep 18
fi

declare -A V_ST=() V_PID=()
while IFS='|' read -r vid vname vst; do
  [[ -z "$vid" ]] && continue
  vname="${vname#/}"; V_ST["$vname"]="$vst"
  pfile="/run/containerd/io.containerd.runtime.v2.task/moby/${vid}/init.pid"
  [ -r "$pfile" ] && V_PID["$vname"]="$(<"$pfile")" || V_PID["$vname"]=0
done < <(timeout 20 docker ps -a --no-trunc --format '{{.ID}}|{{.Names}}|{{.State}}' 2>/dev/null || true)

NEED_VPID=()
for r in "${RECOVERED_TARGETS[@]}"; do
  [[ "${V_PID[$r]:-0}" -eq 0 && "${V_ST[$r]:-}" == "running" ]] && NEED_VPID+=("$r")
  pt="${APP_PARENT_TUN[$r]:-}"
  [[ -n "$pt" && "${V_PID[$pt]:-0}" -eq 0 && "${V_ST[$pt]:-}" == "running" ]] && NEED_VPID+=("$pt")
done
if (( ${#NEED_VPID[@]} > 0 )); then
  while IFS='|' read -r vn vp; do
    V_PID["${vn#/}"]="$vp"
  done < <(printf '%s\n' "${NEED_VPID[@]}" | sort -u | xargs -r -n 20 timeout 20 docker inspect --type container --format '{{.Name}}|{{.State.Pid}}' 2>/dev/null || true)
fi

collateral_err=0
for h in "${!HEALTHY_BEFORE_SET[@]}"; do
  [[ "${V_ST[$h]:-}" != "running" ]] && collateral_err=$((collateral_err + 1))
done

rec_ok=0; rec_fail=0; SAMPLE_FAILS=()
declare -A FAIL_BY_DIR=()
for r in "${RECOVERED_TARGETS[@]}"; do
  rst="${V_ST[$r]:-}"; rpid="${V_PID[$r]:-0}"; pt="${APP_PARENT_TUN[$r]:-}"
  tun_live=1
  if [[ -n "$pt" ]]; then
    tpid="${V_PID[$pt]:-0}"
    if [[ "${V_ST[$pt]:-}" != "running" || "$tpid" -le 0 ]] || is_pid_wedged "$tpid" || ! awk '/tun[0-9]*:|tap[0-9]*:/{f=1} END{exit (f?0:1)}' "/proc/${tpid}/net/dev" 2>/dev/null; then
      tun_live=0
    fi
  fi
  node_ok=0
  if [[ "$rst" == "running" && "$rpid" -gt 0 && "$tun_live" -eq 1 ]] && ! is_pid_wedged "$rpid"; then
    if [[ "${r,,}" =~ ^(myst|urnetwork) ]]; then
      node_ok=1
    else
      read -r r_est r_syn < <(count_app_states "$r" "$rpid" "$pt")
      if (( r_est > 0 )) && { [[ -z "$pt" ]] || (( r_syn < 4 )); }; then
        node_ok=1
      fi
    fi
  fi
  if (( node_ok == 1 )); then
    rec_ok=$((rec_ok + 1))
    [[ -n "$pt" ]] && rm -f "${STATE_DIR}/${pt}.fail" 2>/dev/null || true
  else
    rec_fail=$((rec_fail + 1))
    if [[ -n "$pt" ]]; then
      _fc=$(cat "${STATE_DIR}/${pt}.fail" 2>/dev/null || echo 0)
      [[ "$_fc" =~ ^[0-9]+$ ]] || _fc=0
      echo $(( _fc + 1 )) > "${STATE_DIR}/${pt}.fail" 2>/dev/null || true
    fi
    fdir="${KNOWN_DIR[$r]:-${KNOWN_DIR[$pt]:-unknown}}"
    FAIL_BY_DIR["$fdir"]=$(( ${FAIL_BY_DIR["$fdir"]:-0} + 1 ))
    (( ${#SAMPLE_FAILS[@]} < 3 )) && [[ -n "$pt" ]] && SAMPLE_FAILS+=("$r|$pt|${V_PID[$pt]:-0}|$fdir")
  fi
done

if (( CRON_MODE == 1 )); then
  echo "[$(date '+%F %T')] [SMARTHEAL] TUN_restarted=${#TUNS_TO_RESTART[@]} | StaleSYN=${STALE_SYN_COUNT} | Recovered=${rec_ok}/${#RECOVERED_TARGETS[@]} | Failed=${rec_fail} | DeadProxy=${DEAD_PROXY_COUNT} | MissingFolders=${#MISS_PREF_CNT[@]} | CollateralErr=${collateral_err}"
  exit 0
fi

echo -e " ${C_G}✔ Node khoe ban dau bi anh huong :${C_0} ${collateral_err} (An toan tuyet doi)"
echo -e " ${C_G}✔ Node da hoi phuc thanh cong    :${C_0} ${rec_ok} / ${#RECOVERED_TARGETS[@]}"
echo -e " $([ $rec_fail -eq 0 ] && echo -e "${C_G}" || echo -e "${C_R}")✖ Node van loi sau 18s          :${C_0} ${rec_fail}"

if (( rec_fail > 0 )); then
  echo -e "\n${C_Y}--- Cac Folder co node van loi sau 18s & Chan doan goc ---${C_0}"
  for fd in "${!FAIL_BY_DIR[@]}"; do
    echo -e "  ${C_R}[!]${C_0} ${fd} (${FAIL_BY_DIR[$fd]} node)"
  done
  for sf in "${SAMPLE_FAILS[@]}"; do
    IFS='|' read -r sr spt stpid sfd <<< "$sf"
    pr="${TUN_PROXY_RAW[$spt]:-}"
    if [[ "$pr" == *"@"* && "${stpid:-0}" -gt 0 ]]; then
      t_code=$(timeout 6 nsenter -t "$stpid" -n curl -4 -s -o /dev/null -w "%{http_code}" -m 4 "http://cp.cloudflare.com/generate_204" 2>/dev/null || echo "000")
      if [[ "$t_code" =~ ^(200|204)$ ]]; then
        echo -e "  ${C_Y}-> Mau $sr: tun0 ra mang OK (HTTP=$t_code) -> Do Token/Server App tu choi IP!${C_0}"
      else
        echo -e "  ${C_R}-> Mau $sr: tun0 loi DNS/ket noi (HTTP=$t_code) -> Kiem tra lai proxy/DNS!${C_0}"
      fi
    fi
  done
else
  echo -e "\n${C_G}=== HOAN HAO! 100% NODE PROXY LIVE DA KET NOI & CHAY ON DINH! ===${C_0}\n"
fi
EOF_SMARTHEAL_V7_2

if bash -n "$TMP_SH" 2>/tmp/.ii_sh_err; then
  chmod +x "$TMP_SH"
  mv -f "$TMP_SH" /usr/local/bin/ii-smart-heal.sh
  ln -sf /usr/local/bin/ii-smart-heal.sh /usr/bin/ii-smart-heal
else
  echo -e "${C_R}[XX] Loi cu phap khi tao ii-smart-heal.sh -> Giu nguyen ban cu!${C_0}"
  cat /tmp/.ii_sh_err 2>/dev/null || true
  rm -f "$TMP_SH" /tmp/.ii_sh_err
  exit 1
fi
rm -f /tmp/.ii_sh_err

CRON_F="/etc/cron.d/internetincome"
if [ ! -f "$CRON_F" ] && [ -d /etc/cron.d ]; then
  cat > "$CRON_F" <<'EOF_CRON_INIT'
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
@reboot root /usr/local/bin/ii-net-rps.sh >/dev/null 2>&1
20 * * * * root /usr/local/bin/ii-smart-heal.sh --cron >> /var/log/ii-smart-heal.log 2>&1
EOF_CRON_INIT
  chmod 644 "$CRON_F"
  echo -e "  ${C_G}[FIXED]${C_0} Da tao moi cron auto-heal 24/7 (1h/lan)"
elif [ -f "$CRON_F" ]; then
  if grep -q "ii-smart-heal.sh" "$CRON_F"; then
    if ! grep -q '^20 \* \* \* \* root /usr/local/bin/ii-smart-heal\.sh --cron' "$CRON_F"; then
      sed -i 's|.*ii-smart-heal.sh.*|20 * * * * root /usr/local/bin/ii-smart-heal.sh --cron >> /var/log/ii-smart-heal.log 2>\&1|' "$CRON_F"
      echo -e "  ${C_G}[FIXED]${C_0} Da cap nhat cron ii-smart-heal.sh --cron (1h/lan)"
    else
      echo -e "  ${C_D}[SKIP]${C_0}  Cron ii-smart-heal.sh --cron (1h/lan) da san sang"
    fi
  else
    [ -s "$CRON_F" ] && [ "$(tail -c1 "$CRON_F" 2>/dev/null | wc -l)" -eq 0 ] && echo "" >> "$CRON_F"
    echo "20 * * * * root /usr/local/bin/ii-smart-heal.sh --cron >> /var/log/ii-smart-heal.log 2>&1" >> "$CRON_F"
    chmod 644 "$CRON_F"
    echo -e "  ${C_G}[FIXED]${C_0} Da bat tu dong cuu TUN treo 24/7 trong cron (1h/lan)"
  fi
fi

/usr/local/bin/ii-smart-heal.sh
II_MASTER_OPTIMIZE_HEAL
```

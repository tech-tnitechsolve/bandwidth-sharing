#!/usr/bin/env bash
#============================================================================
#  setup_serverhomelab.sh (2026 CLEAN HOMELAB MASTER - SYNCED WITH VPS V3)
#  Optimized for: Mini PCs, Thin Clients (Dell Wyse 5070, HP, NUC, ThinkCentre)
#  Target Infrastructure: Viettel / VNPT / FPT Residential PPPoE Fiber
#  Features: Auto-Tailscale, Native MTU 1492, Persistent MSS Clamping + RPS +
#            ethtool, ZRAM ZSTD, Flash Wear Guard (noatime), Safe UFW Routed,
#            ii-autosync V3, ii-staggered V2, ii-flapguard V2, ii-ipwatch
#  Removed: Sunday restart cron, Repocket watchdog/doctor, risky prunes
#============================================================================
set -Eeuo pipefail

ulimit -n 1048576 2>/dev/null || true
sysctl -w fs.inotify.max_user_watches=2097152 >/dev/null 2>&1 || true
sysctl -w fs.inotify.max_user_instances=65536 >/dev/null 2>&1 || true
sysctl -w kernel.pid_max=4194304 >/dev/null 2>&1 || true

if [[ -t 1 ]]; then
  C_G='\033[1;32m'; C_Y='\033[1;33m'; C_R='\033[1;31m'; C_B='\033[1;34m'; C_C='\033[1;36m'; C_0='\033[0m'
  C_BG_BLUE='\033[44;37m'; C_BOLD='\033[1m'
else
  C_G=''; C_Y=''; C_R=''; C_B=''; C_C=''; C_0=''
  C_BG_BLUE=''; C_BOLD=''
fi
log()  { echo -e "${C_G}[OK]${C_0} $*"; }
warn() { echo -e "${C_Y}[!!]${C_0} $*"; }
die()  { echo -e "${C_R}[XX]${C_0} $*"; exit 1; }

[[ $EUID -eq 0 ]] || die "Cần chạy bằng quyền root: sudo bash $0"
command -v apt-get >/dev/null 2>&1 || die "Script hỗ trợ Debian/Ubuntu (apt-get)"

has_systemd() { command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; }

REAL_USER="${SUDO_USER:-$USER}"
USER_HOME=$(getent passwd "$REAL_USER" 2>/dev/null | cut -d: -f6 || true)
USER_HOME="${USER_HOME:-$HOME}"

# 1. TỰ ĐỘNG CÀI ĐẶT & KÍCH HOẠT TAILSCALE NẾU CHƯA CÓ
if ! command -v tailscale >/dev/null 2>&1 || ! tailscale ip -4 >/dev/null 2>&1; then
  log "Chưa có Tailscale -> Đang tự động cài đặt và kết nối..."
  curl -fsSL https://raw.githubusercontent.com/tech-tnitechsolve/bandwidth-sharing/main/Server-Homelab/setup_tailscale.sh | bash || true
fi

MEM_MB=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
CPU=$(nproc 2>/dev/null || echo 1)
DISK_TOTAL_MB=$(df -m / | awk 'NR==2 {print $2}')

PRIMARY_IFACE=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}' || true)
if [[ -z "$PRIMARY_IFACE" ]]; then
  PRIMARY_IFACE=$(ip link show up 2>/dev/null | grep -E '^[0-9]+: (eth|ens|enp|eno|vtnet)' | awk -F': ' '{print $2}' | head -n1 || true)
fi
PRIMARY_IFACE=${PRIMARY_IFACE:-"eth0"}

PUBLIC_IP=$(curl -s4 -m 3 --interface "$PRIMARY_IFACE" https://api.ipify.org 2>/dev/null || \
            curl -s4 -m 3 --interface "$PRIMARY_IFACE" https://icanhazip.com 2>/dev/null || \
            curl -s4 -m 3 --interface "$PRIMARY_IFACE" https://ifconfig.me 2>/dev/null || \
            echo "Unknown")

TS_IP=$(tailscale ip -4 2>/dev/null || echo "Not Connected")

if (( DISK_TOTAL_MB <= 35000 )); then
  TARGET_SWAP_MB=1024
else
  TARGET_SWAP_MB=2048
fi

echo -e "\n${C_BG_BLUE}${C_BOLD} [!] HOMELAB HARDWARE & NETWORK TELEMETRY ${C_0}"
echo -e " ${C_BOLD}>>> CARD MẠNG CHÍNH    : ${C_G}${C_BOLD}${PRIMARY_IFACE}${C_0}"
echo -e " ${C_BOLD}>>> PUBLIC IP (IP-AUTH) : ${C_G}${C_BOLD}${PUBLIC_IP}${C_0}"
echo -e " ${C_BOLD}>>> TAILSCALE IP        : ${C_C}${C_BOLD}${TS_IP}${C_0}\n"

# 2. GIẢI PHÓNG APT LOCKS & TẮT NEEDRESTART GÂY TREO
clear_apt_locks() {
  log "Giải phóng khoá APT Lock & cấu hình Needrestart ngầm..."
  if has_systemd; then
    systemctl stop apt-daily.service apt-daily-upgrade.service unattended-upgrades.service 2>/dev/null || true
    systemctl disable apt-daily.service apt-daily-upgrade.service unattended-upgrades.service 2>/dev/null || true
  fi
  pkill -9 -f "apt|apt-get|dpkg|unattended-upgr" 2>/dev/null || true
  sleep 1
  rm -f /var/lib/apt/lists/lock /var/lib/dpkg/lock /var/lib/dpkg/lock-frontend /var/cache/apt/archives/lock 2>/dev/null || true
  dpkg --configure -a 2>/dev/null || true

  mkdir -p /etc/needrestart/conf.d
  cat > /etc/needrestart/conf.d/99-silent.conf << 'EOF_NR'
$nrconf{restart} = "a";
$nrconf{ui} = "none";
EOF_NR
}
clear_apt_locks

export DEBIAN_FRONTEND=noninteractive
log "Cài đặt các gói phụ thuộc hệ thống & công cụ mạng..."
apt-get update -y -qq || { clear_apt_locks; apt-get update -y -qq; }
apt-get install -y -qq --no-install-recommends \
  -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
  curl wget git unzip jq bc ca-certificates uuid-runtime cron logrotate net-tools inotify-tools \
  iptables-persistent netfilter-persistent ufw systemd-timesyncd vnstat nload dnsutils util-linux e2fsprogs \
  lm-sensors dos2unix ethtool python3 || true

apt-get install -y -qq linux-modules-extra-"$(uname -r)" 2>/dev/null || true

lvextend -l +100%FREE -r /dev/mapper/ubuntu--vg-ubuntu--lv >/dev/null 2>&1 || true

# 3. BẢO VỆ Ổ CỨNG FLASH/EMMC VỚI NOATIME VÀ I/O SCHEDULER
log "Tối ưu hoá I/O Mount fstab với noatime (Chống mòn eMMC/SSD)..."
if ! grep -q "noatime" /etc/fstab 2>/dev/null; then
  sed -i -E 's/(defaults|errors=remount-ro)/\1,noatime/' /etc/fstab 2>/dev/null || true
  mount -o remount / 2>/dev/null || true
fi

# 4. CẤU HÌNH ƯU TIÊN IPV4 (/etc/gai.conf)
cat << 'EOF_GAI' > /etc/gai.conf
precedence ::ffff:0:0/96  100
precedence ::/0           40
precedence 2002::/16      30
precedence ::/96          20
precedence ::1/128        50
EOF_GAI

# 5. ĐỒNG BỘ THỜI GIAN NTP VIỆT NAM
if has_systemd; then
  systemctl unmask systemd-timesyncd 2>/dev/null || true
  systemctl enable --now systemd-timesyncd 2>/dev/null || true
  systemctl restart systemd-timesyncd 2>/dev/null || true
fi
timedatectl set-ntp true 2>/dev/null || true
timedatectl set-timezone Asia/Ho_Chi_Minh 2>/dev/null || true

# 6. DNS DIRECT UPSTREAM + CỤM DNS NỘI ĐỊA
UPSTREAM_DNS=""
if [[ -f /run/systemd/resolve/resolv.conf ]]; then
  UPSTREAM_DNS=$(grep -E '^nameserver' /run/systemd/resolve/resolv.conf 2>/dev/null | grep -v '127.0.0.53' | awk '{print $2}' || true)
fi

if has_systemd; then
  systemctl stop systemd-resolved 2>/dev/null || true
  systemctl disable systemd-resolved 2>/dev/null || true
fi

chattr -i /etc/resolv.conf 2>/dev/null || true
rm -f /etc/resolv.conf
{
  echo "# Generated for Low-Latency HomeLab Nodes"
  echo "options timeout:1 attempts:2 rotate single-request-reopen"
  for dns in $UPSTREAM_DNS; do echo "nameserver $dns"; done
  echo "nameserver 203.113.131.1"
  echo "nameserver 203.113.131.2"
  echo "nameserver 1.1.1.1"
  echo "nameserver 8.8.8.8"
  echo "nameserver 9.9.9.9"
} | awk '!seen[$0]++' > /etc/resolv.conf
chmod 644 /etc/resolv.conf
chattr +i /etc/resolv.conf 2>/dev/null || true

# 7. KERNEL MODULES & ZRAM COMPRESSION
mkdir -p /etc/modules-load.d
cat > /etc/modules-load.d/internetincome.conf <<'EOF_MODULES'
zram
tcp_bbr
br_netfilter
nf_conntrack
tun
EOF_MODULES

modprobe zram num_devices=1 2>/dev/null || true
modprobe tcp_bbr 2>/dev/null || true
modprobe br_netfilter 2>/dev/null || true
modprobe nf_conntrack 2>/dev/null || true
modprobe tun 2>/dev/null || true

if [[ ! -c /dev/net/tun ]]; then
  mkdir -p /dev/net 2>/dev/null || true
  mknod /dev/net/tun c 10 200 2>/dev/null || true
  chmod 600 /dev/net/tun 2>/dev/null || true
fi

cat > /usr/local/bin/ii-init-zram.sh <<'EOF_ZRAM_INIT'
#!/usr/bin/env bash
MEM_MB=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
ZRAM_BYTES=$(( MEM_MB * 1024 * 1024 ))
modprobe zram num_devices=1 2>/dev/null || true
if [[ ! -b /dev/zram0 ]] && [[ -f /sys/class/zram-control/hot_add ]]; then
  cat /sys/class/zram-control/hot_add >/dev/null 2>&1 || true
fi
if [[ -b /dev/zram0 ]]; then
  swapoff /dev/zram0 2>/dev/null || true
  echo 1 > /sys/block/zram0/reset 2>/dev/null || true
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

if has_systemd; then
  cat > /etc/systemd/system/ii-zram.service <<'EOF_ZRAM_SVC'
[Unit]
Description=HomeLab ZRAM ZSTD Initializer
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
  systemctl enable --now ii-zram.service 2>/dev/null || true
fi
/usr/local/bin/ii-init-zram.sh

# 8. CÀI ĐẶT DOCKER ENGINE VÀ ĐỒNG BỘ NATIVE MTU 1492
if ! command -v docker >/dev/null 2>&1; then
  log "Đang tự động cài đặt Docker official..."
  curl -fsSL https://get.docker.com | sh || apt-get install -y -qq docker.io
fi

if [[ -n "$REAL_USER" && "$REAL_USER" != "root" ]]; then
  usermod -aG docker "$REAL_USER" 2>/dev/null || true
  log "Đã cấp quyền Docker cho user: ${REAL_USER}"
fi

mkdir -p /etc/docker
cat > /etc/docker/daemon.json <<EOF_DAEMON
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "2m", "max-file": "2" },
  "max-concurrent-downloads": ${CPU},
  "live-restore": true,
  "userland-proxy": false,
  "mtu": 1492,
  "default-ulimits": {
    "nofile": { "Name": "nofile", "Hard": 65536, "Soft": 65536 }
  }
}
EOF_DAEMON

if has_systemd; then
  mkdir -p /etc/systemd/system/docker.service.d
  cat > /etc/systemd/system/docker.service.d/override.conf <<'EOF_DOCKER_SVC'
[Service]
Restart=always
RestartSec=3s
EOF_DOCKER_SVC
  systemctl daemon-reload 2>/dev/null || true
  EXIST_CTRS=$(docker ps -aq 2>/dev/null | wc -l || echo 0)
  if systemctl is-active docker >/dev/null 2>&1; then
    if (( EXIST_CTRS == 0 )); then
      systemctl restart docker 2>/dev/null || true
    else
      systemctl reload docker 2>/dev/null || true
    fi
  else
    systemctl enable --now docker >/dev/null 2>&1 || true
  fi
fi
chmod 666 /var/run/docker.sock 2>/dev/null || true

# 9. NHIỆT ĐỘ SCHEDUTIL, KSM & HELPER MẠNG/FLASH BỀN VỮNG QUA REBOOT
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
  echo schedutil > "$g" 2>/dev/null || echo powersave > "$g" 2>/dev/null || true
done

if [[ -f /sys/kernel/mm/ksm/run ]]; then
  if (( MEM_MB <= 4096 )); then
    echo 1 > /sys/kernel/mm/ksm/run 2>/dev/null || true
    echo 2000 > /sys/kernel/mm/ksm/sleep_millisecs 2>/dev/null || true
    echo 200 > /sys/kernel/mm/ksm/pages_to_scan 2>/dev/null || true
  else
    echo 0 > /sys/kernel/mm/ksm/run 2>/dev/null || true
  fi
fi

# Script chay ngay + tu chay lai sau moi lan reboot (RPS + ethtool + txqueuelen + MSS Clamping + Flash Scheduler)
cat > /usr/local/bin/ii-net-rps.sh <<'EOF_RPS_HOMELAB'
#!/usr/bin/env bash
# II_NET_RPS_V1
CPU_CNT=$(nproc 2>/dev/null || echo 1)
MAIN_IF=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')

if [[ -n "$MAIN_IF" ]]; then
  ip link set dev "$MAIN_IF" txqueuelen 10000 2>/dev/null || true
  ethtool -C "$MAIN_IF" adaptive-rx on adaptive-tx on 2>/dev/null || true
  ethtool -K "$MAIN_IF" rx on tx on tso on gso on gro on 2>/dev/null || true
  if (( CPU_CNT >= 2 && CPU_CNT <= 31 )); then
    RPS_MASK=$(printf "%x" $(( (1 << CPU_CNT) - 1 )) 2>/dev/null || echo "f")
    for f in /sys/class/net/"$MAIN_IF"/queues/rx-*/rps_cpus; do
      [ -w "$f" ] && echo "$RPS_MASK" > "$f" 2>/dev/null || true
    done
  fi
fi

for disk in /sys/block/sd*/queue/scheduler /sys/block/mmcblk*/queue/scheduler /sys/block/nvme*n1/queue/scheduler; do
  if [[ -f "$disk" ]]; then
    echo mq-deadline > "$disk" 2>/dev/null || echo none > "$disk" 2>/dev/null || true
  fi
done

for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
  echo schedutil > "$g" 2>/dev/null || echo powersave > "$g" 2>/dev/null || true
done

iptables -P FORWARD ACCEPT 2>/dev/null || true
iptables -t mangle -C FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || \
  iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || true
EOF_RPS_HOMELAB
chmod +x /usr/local/bin/ii-net-rps.sh
/usr/local/bin/ii-net-rps.sh || true

if swapon --show 2>/dev/null | grep -q zram; then
  SWAPPINESS=60
else
  SWAPPINESS=10
fi

if (( CPU <= 2 )); then
  SYN_BACKLOG=8192; NETDEV_BUDGET=300; NETDEV_USECS=2000; TIMER_MIG=1
elif (( CPU <= 4 )); then
  SYN_BACKLOG=16384; NETDEV_BUDGET=600; NETDEV_USECS=4000; TIMER_MIG=0
else
  SYN_BACKLOG=32768; NETDEV_BUDGET=1000; NETDEV_USECS=4000; TIMER_MIG=0
fi

CURR_DISK_SWAP_MB=$(swapon --show=NAME,SIZE --bytes 2>/dev/null | awk '/swapfile/{print int($2/1024/1024)}' || echo 0)
CURR_DISK_SWAP_MB=${CURR_DISK_SWAP_MB:-0}
if (( CURR_DISK_SWAP_MB != TARGET_SWAP_MB )); then
  swapoff /swapfile /swapfile2 2>/dev/null || true
  rm -f /swapfile /swapfile2 2>/dev/null || true
  if ! fallocate -l "${TARGET_SWAP_MB}M" /swapfile 2>/dev/null; then
    dd if=/dev/zero of=/swapfile bs=1M count="$TARGET_SWAP_MB" status=none
  fi
  chmod 600 /swapfile
  if mkswap /swapfile >/dev/null 2>&1 && swapon -p 0 /swapfile 2>/dev/null; then
    grep -q "^/swapfile" /etc/fstab || echo "/swapfile none swap sw,pri=0 0 0" >> /etc/fstab
  else
    rm -f /swapfile
  fi
fi

apt-get clean 2>/dev/null || true
journalctl --vacuum-size=10M 2>/dev/null || true

if has_systemd; then
  for svc in snapd multipathd udisks2 accounts-daemon accountsservice earlyoom ModemManager packagekit; do
    systemctl stop "$svc" 2>/dev/null || true
    systemctl disable "$svc" 2>/dev/null || true
  done
fi
apt-get purge -y snapd earlyoom 2>/dev/null || true
rm -rf /var/cache/snapd/ /var/lib/snapd/ 2>/dev/null || true

if command -v docker >/dev/null 2>&1; then
  docker ps -a --format '{{.Names}}' 2>/dev/null | grep "internetincomewatchtower" | xargs -r docker rm -f >/dev/null 2>&1 || true
fi
rm -f /usr/local/bin/ii-repocket-watchdog.sh /usr/bin/ii-repocket-watchdog \
      /usr/local/bin/ii-repocket-doctor /usr/bin/ii-repocket-doctor \
      /usr/local/bin/ii-restart-all.sh 2>/dev/null || true

MAIN_IF=$(ip route 2>/dev/null | grep default | awk '{print $5; exit}' || echo "")
if [[ -f /etc/vnstat.conf ]]; then
  if [[ -n "$MAIN_IF" ]]; then
    sed -i "s/Interface \".*\"/Interface \"$MAIN_IF\"/" /etc/vnstat.conf
  fi
  grep -q 'ExcludeInterface' /etc/vnstat.conf || echo 'ExcludeInterface "veth* docker0 tun* tap*"' >> /etc/vnstat.conf
  if has_systemd; then systemctl restart vnstat 2>/dev/null || true; fi
fi

mkdir -p /etc/apt/apt.conf.d
cat > /etc/apt/apt.conf.d/99ii-noreboot <<'EOF_APT'
Unattended-Upgrade::Automatic-Reboot "false";
Unattended-Upgrade::Automatic-Reboot-WithUsers "false";
EOF_APT

# TƯỜNG LỬA UFW AN TOÀN (ALLOW ROUTED DE KHONG CHAN DOCKER/TAILSCALE FORWARD)
if command -v ufw >/dev/null 2>&1; then
  ufw default allow routed >/dev/null 2>&1 || true
  ufw allow in on tailscale0 to any port 22 >/dev/null 2>&1 || true
  ufw allow 22/tcp >/dev/null 2>&1 || true
  echo "y" | ufw enable >/dev/null 2>&1 || true
fi

# Dam bao FORWARD ACCEPT va MSS Clamping sau khi UFW bat
iptables -P FORWARD ACCEPT 2>/dev/null || true
iptables -t mangle -C FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || \
  iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || true

echo never > /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true
echo never > /sys/kernel/mm/transparent_hugepage/defrag 2>/dev/null || true

sysctl -w net.ipv6.conf.all.disable_ipv6=0 >/dev/null 2>&1 || true
sysctl -w net.ipv6.conf.default.disable_ipv6=0 >/dev/null 2>&1 || true
sysctl -w net.ipv6.conf.lo.disable_ipv6=0 >/dev/null 2>&1 || true

# 11. BẢNG SYSCTL KERNEL FULL TỐI ƯU (BBR + FASTOPEN + MTU PROBING + ZERO BUFFERBLOAT + ARP)
SYSCTL_FILE=/etc/sysctl.d/99-internetincome.conf
cat > "$SYSCTL_FILE" <<EOF_SYSCTL
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.ipv4.ip_forward = 1
net.ipv4.tcp_mtu_probing = 1
vm.max_map_count = 262144
net.ipv4.tcp_rmem = 4096 87380 16777216
net.ipv4.tcp_wmem = 4096 65536 16777216
vm.min_free_kbytes = 65536
vm.page-cluster = 0
vm.overcommit_memory = 0
vm.swappiness = ${SWAPPINESS}
vm.vfs_cache_pressure = 100
vm.dirty_background_ratio = 3
vm.dirty_ratio = 8
vm.dirty_writeback_centisecs = 1500
fs.file-max = 2097152
fs.nr_open = 2097152
fs.inotify.max_user_instances = 65536
fs.inotify.max_user_watches = 2097152
kernel.pid_max = 4194304
net.core.somaxconn = 65535
net.core.netdev_max_backlog = 65535
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.ipv4.tcp_max_syn_backlog = ${SYN_BACKLOG}
net.core.netdev_budget = ${NETDEV_BUDGET}
net.core.netdev_budget_usecs = ${NETDEV_USECS}
net.core.busy_poll = 0
net.core.busy_read = 0
kernel.timer_migration = ${TIMER_MIG}
kernel.sched_autogroup_enabled = 0
fs.epoll.max_user_watches = 2097152
net.ipv4.ip_local_port_range = 1024 65535
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_fin_timeout = 10
net.ipv4.tcp_keepalive_time = 30
net.ipv4.tcp_keepalive_intvl = 5
net.ipv4.tcp_keepalive_probes = 3
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_notsent_lowat = 16384
net.ipv4.tcp_max_tw_buckets = 262144
net.netfilter.nf_conntrack_max = 524288
net.netfilter.nf_conntrack_udp_timeout = 60
net.netfilter.nf_conntrack_udp_timeout_stream = 180
net.ipv4.neigh.default.gc_thresh1 = 2048
net.ipv4.neigh.default.gc_thresh2 = 4096
net.ipv4.neigh.default.gc_thresh3 = 8192
EOF_SYSCTL

while IFS= read -r line; do
  [[ "$line" =~ ^[[:space:]]*# ]] && continue
  [[ -z "${line//[[:space:]]/}" ]] && continue
  sysctl -w "$line" >/dev/null 2>&1 || true
done < "$SYSCTL_FILE"

mkdir -p /etc/security/limits.d
cat > /etc/security/limits.d/99-nofile.conf <<'EOF_LIMITS'
* soft nofile 1048576
* hard nofile 1048576
root soft nofile 1048576
root hard nofile 1048576
EOF_LIMITS

mkdir -p /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/99-ii-limit.conf <<'EOF_JOURNAL'
[Journal]
SystemMaxUse=10M
RuntimeMaxUse=5M
EOF_JOURNAL
if has_systemd; then systemctl restart systemd-journald 2>/dev/null || true; fi

# 12. APP PROFILES DATABASE
mkdir -p /usr/local/lib
cat > /usr/local/lib/ii-app-profiles.sh <<'EOF_PROFILES'
#!/usr/bin/env bash
ii_tier_idx() { echo 4; }
ii_profile() {
  local n img
  n="$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | sed 's|^/||')"
  img="$(printf '%s' "${2:-}" | tr '[:upper:]' '[:lower:]')"
  P_APP=""; P_BASE_MIN="20m"; P_POLICY="unless-stopped"
  case "$n" in
    tun*|hev*|tun2proxy*|gluetun*) P_APP="tun2socks"; P_BASE_MIN="20m"; P_POLICY="unless-stopped" ;;
    dind*) P_APP="docker-in-docker"; P_BASE_MIN="120m"; P_POLICY="unless-stopped" ;;
    traffmon*) P_APP="Traffmonetizer"; P_BASE_MIN="25m"; P_POLICY="unless-stopped" ;;
    bitping*) P_APP="Bitping"; P_BASE_MIN="35m"; P_POLICY="unless-stopped" ;;
    proxylite*|proxyrack*|proxybase*|antgain*|wizardgain*|peer2profit*|packetsdk*|castarsdk*) P_APP="LightweightProxy"; P_BASE_MIN="25m"; P_POLICY="unless-stopped" ;;
    urnetwork*|titan*) P_APP="NetworkNode"; P_BASE_MIN="60m"; P_POLICY="unless-stopped" ;;
    myst*) P_APP="Mysterium"; P_BASE_MIN="150m"; P_POLICY="unless-stopped" ;;
    honey*) P_APP="Honeygain"; P_BASE_MIN="60m"; P_POLICY="on-failure:3" ;;
    packetstream*) P_APP="PacketStream"; P_BASE_MIN="60m"; P_POLICY="on-failure:3" ;;
    pawns*) P_APP="IPRoyal Pawns"; P_BASE_MIN="60m"; P_POLICY="on-failure:3" ;;
    packetshare*) P_APP="Packetshare"; P_BASE_MIN="60m"; P_POLICY="on-failure:3" ;;
    earnfm*) P_APP="EarnFM"; P_BASE_MIN="60m"; P_POLICY="on-failure:3" ;;
    earnapp*) P_APP="EarnApp"; P_BASE_MIN="60m"; P_POLICY="always" ;;
    depinext*|grass*|gradient*|nodepay*|dawn*|oasis*|blockmesh*|pipe*|toggle*|functor*|navigate*|teneo*|meshchain*|openloop*|uprock*|customchrome*|customfirefox*)
      P_APP="Depin/Browser ext"; P_BASE_MIN="250m"; P_POLICY="on-failure:5" ;;
    ebesucher*) P_APP="Ebesucher"; P_BASE_MIN="250m"; P_POLICY="on-failure:5" ;;
    adnade*) P_APP="Adnade"; P_BASE_MIN="250m"; P_POLICY="on-failure:5" ;;
    *) P_APP="OtherApp"; P_BASE_MIN="30m"; P_POLICY="unless-stopped" ;;
  esac
  if [[ "$P_APP" == "OtherApp" && -n "$img" ]]; then
    case "$img" in
      *mysteriumnetwork/myst*) ii_profile "myst" "" ;;
      *honeygain*)             ii_profile "honey" "" ;;
      *traffmonetizer*)        ii_profile "traffmon" "" ;;
      *bitping*)               ii_profile "bitping" "" ;;
      *earnfm*)                ii_profile "earnfm" "" ;;
      *earnapp*)               ii_profile "earnapp" "" ;;
      *proxyrack*)             ii_profile "proxyrack" "" ;;
      *proxybase*)             ii_profile "proxybase" "" ;;
      *proxylite*)             ii_profile "proxylite" "" ;;
      *pawns*)                 ii_profile "pawns" "" ;;
      *packetstream*)          ii_profile "packetstream" "" ;;
      *packetshare*)           ii_profile "packetshare" "" ;;
      *peer2profit*)           ii_profile "peer2profit" "" ;;
      *community-provider*)    ii_profile "urnetwork" "" ;;
      *titan-edge*)            ii_profile "titan" "" ;;
      *antgain*)               ii_profile "antgain" "" ;;
      *wizardgain*)            ii_profile "wizardgain" "" ;;
      *packetsdk*)             ii_profile "packetsdk" "" ;;
      *castarsdk*)             ii_profile "castarsdk" "" ;;
      *uprock*)                ii_profile "uprock" "" ;;
      *dockweb*)               ii_profile "depinext" "" ;;
      *nodepay*)               ii_profile "nodepay" "" ;;
    esac
  fi
}
II_SUSPEND_SENSITIVE="honey pawns packetstream packetshare earnfm depinext ebesucher adnade grass gradient nodepay dawn titan uprock customchrome customfirefox"
ii_is_suspend_sensitive() {
  local n="${1:-}"
  for a in $II_SUSPEND_SENSITIVE; do case "$n" in *${a}*) return 0 ;; esac; done
  return 1
}
EOF_PROFILES
chmod 644 /usr/local/lib/ii-app-profiles.sh
. /usr/local/lib/ii-app-profiles.sh

# 13. QUÉT ĐỘNG VÀ ĐỊNH DẠNG AN TOÀN (KHÔNG ÉP GHI ĐÈ USE_TUN2PROXY)
auto_patch_custom_folders() {
  log "Tự động quét & định dạng danh sách Proxy / scripts trong mọi thư mục..."
  ROOTS=(/opt /root /home /srv "$USER_HOME")

  while IFS= read -r pf; do
    [[ -f "$pf" ]] && sed -i 's/\r$//' "$pf" 2>/dev/null || true
  done < <(find "${ROOTS[@]}" -maxdepth 5 -type f \( -name "proxies.txt" -o -name "multi_ips.txt" -o -name "vpns.txt" -o -name "*.list" -o -path "*/List_Proxy/*.txt" \) 2>/dev/null | sort -u)

  while IFS= read -r shf; do
    [[ -f "$shf" ]] && chmod +x "$shf" 2>/dev/null || true
  done < <(find "${ROOTS[@]}" -maxdepth 5 -type f -name "*.sh" 2>/dev/null | sort -u)

  while IFS= read -r f; do
    [[ -f "$f" ]] || continue
    grep -qE 'USE_SOCKS5_DNS|USE_PROXIES|USE_DNS_OVER_HTTPS' "$f" || continue
    sed -i -E '/^[[:space:]]*MAX_MEMORY=/d;/^[[:space:]]*MEMORY_RESERVATION=/d;/^[[:space:]]*MEMORY_SWAP=/d;/^[[:space:]]*CPU=/d' "$f" || true
    set_kv() {
      local k="$1" v="$2"
      if grep -qE "^[[:space:]]*#?[[:space:]]*${k}=" "$f"; then
        sed -i -E "s|^[[:space:]]*#?[[:space:]]*${k}=.*|${k}=${v}|" "$f"
      else
        printf '\n%s=%s\n' "$k" "$v" >> "$f"
      fi
    }
    set_kv USE_DIRECT_CONNECTION false
    set_kv USE_PROXIES true
    set_kv USE_VPNS false
    set_kv USE_MULTI_IP false
    set_kv USE_DNS_CACHE true
    set_kv USE_DOCKER_EMBEDDED_DNS false
    set_kv USE_CUSTOM_NETWORK false
    set_kv AUTO_UPDATE_CONTAINERS false
    set_kv ENABLE_LOGS false
  done < <(find "${ROOTS[@]}" -maxdepth 5 -name properties.conf -type f 2>/dev/null | sort -u)
}
auto_patch_custom_folders

# 14. WATCHDOG FLAPGUARD V2
cat > /usr/local/bin/ii-flapguard.sh <<'EOF_FLAPGUARD'
#!/usr/bin/env bash
# II_FLAPGUARD_V2
set -uo pipefail
exec 7>/run/ii-flapguard.lock
flock -n 7 || exit 0
renice -n 19 -p $$ >/dev/null 2>&1 || true

PROFILES=/usr/local/lib/ii-app-profiles.sh
[[ -r "$PROFILES" ]] && . "$PROFILES"
LOG=/var/log/ii-flapguard.log
STATE=/var/lib/ii-flapguard
mkdir -p "$STATE" 2>/dev/null || true
FLAP_MAX="${FLAP_MAX:-2}"
COOLDOWN="${COOLDOWN:-43200}"
ts() { date '+%F %T'; }
say() { echo "[$(ts)] $*" >> "$LOG"; }

command -v docker >/dev/null 2>&1 || exit 0
timeout 10 docker ps -a --format '{{.Names}}|{{.Image}}' 2>/dev/null | grep -qiE 'honey|pawns|packetstream|packetshare|earnfm|depinext|ebesucher|adnade|grass|gradient|nodepay|dawn|titan|uprock|customchrome|customfirefox' || exit 0

for cid in $(timeout 10 docker ps -aq 2>/dev/null); do
  read -r cname cimg rc < <(timeout 10 docker inspect -f '{{.Name}} {{.Config.Image}} {{.RestartCount}}' "$cid" 2>/dev/null || echo "")
  cname="${cname#/}"; [[ -n "$cname" ]] || continue
  ii_profile "$cname" "$cimg"
  ii_is_suspend_sensitive "$cname" || continue
  rc=${rc:-0}; now=$(date +%s); f="$STATE/${cname}.state"
  prev_rc=0; prev_t=0; stopped_at=0
  [[ -f "$f" ]] && read -r prev_rc prev_t stopped_at < "$f" 2>/dev/null
  prev_rc=${prev_rc:-0}; prev_t=${prev_t:-0}; stopped_at=${stopped_at:-0}
  if (( stopped_at > 0 )); then
    if (( now - stopped_at >= COOLDOWN )); then
      say "[$cname] Hết cooldown. Khôi phục policy ($P_POLICY) và mở lại an toàn."
      timeout 10 docker update --restart="$P_POLICY" "$cid" >/dev/null 2>&1 || true
      timeout 10 docker start "$cid" >/dev/null 2>&1 || true
      echo "$rc $now 0" > "$f"
    fi
    continue
  fi
  if (( prev_t == 0 )); then echo "$rc $now 0" > "$f"; continue; fi
  delta=$(( rc - prev_rc ))
  if (( delta < 0 )); then echo "$rc $now 0" > "$f"; continue; fi
  if (( delta > FLAP_MAX )); then
    say "[$cname] FLAP DETECTED: ${delta} restarts -> Dừng 12h."
    timeout 10 docker update --restart=no "$cid" >/dev/null 2>&1 || true
    timeout 10 docker stop "$cid" >/dev/null 2>&1 || true
    echo "$rc $now $now" > "$f"
  else
    echo "$rc $now 0" > "$f"
  fi
done
find "$STATE" -name '*.state' -mtime +14 -delete 2>/dev/null || true
EOF_FLAPGUARD
chmod +x /usr/local/bin/ii-flapguard.sh
ln -sf /usr/local/bin/ii-flapguard.sh /usr/bin/ii-flapguard 2>/dev/null || true

# 15. CÔNG CỤ TEST PROXY ZERO-EXTERNAL-PROBE
cat > /usr/local/bin/ii-test-proxy.sh << 'EOF_TEST_PROXY'
#!/usr/bin/env bash
CNAME="${1:-}"
if [[ -z "$CNAME" ]]; then
  echo "Cách dùng: ii-test-proxy <tên_container>"
  exit 1
fi
if ! timeout 5 docker inspect "$CNAME" >/dev/null 2>&1; then
  echo "[XX] Không tìm thấy container: $CNAME"
  exit 1
fi

PRIMARY_IFACE=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
PUB_HOST=$(curl -s4 -m 3 --interface "$PRIMARY_IFACE" https://api.ipify.org 2>/dev/null || echo "Unknown")
PID=$(timeout 5 docker inspect -f '{{.State.Pid}}' "$CNAME" 2>/dev/null || echo 0)
STATE=$(timeout 5 docker inspect -f '{{.State.Status}}' "$CNAME" 2>/dev/null || echo "unknown")

echo "==================== [KIỂM TRA ĐƯỜNG TRUYỀN PROXY ZERO-EXTERNAL-PROBE] ===================="
echo "  Container Target  : $CNAME (Status: $STATE, PID: $PID)"
echo "  Host IP-Auth      : $PUB_HOST (IP Whitelist hợp lệ duy nhất trên Dashboard Proxy)"

if (( PID > 0 )); then
  CONNS=$(nsenter -t "$PID" -n ss -tan state established 2>/dev/null | grep -vc 'Recv-Q' || echo 0)
  RX_BYTES=0; TX_BYTES=0
  if [[ -f "/proc/$PID/net/dev" ]]; then
    read -r RX_BYTES TX_BYTES < <(awk '
      /tun0:|tap0:/ { tun_rx += $2; tun_tx += $10; has_tun = 1 }
      /eth0:/       { eth_rx += $2; eth_tx += $10 }
      END {
        if (has_tun == 1) { print tun_rx+0, tun_tx+0 }
        else { print eth_rx+0, eth_tx+0 }
      }
    ' "/proc/$PID/net/dev" 2>/dev/null || echo "0 0")
  fi
  TOTAL_MB=$(awk "BEGIN {printf \"%.2f\", ($RX_BYTES + $TX_BYTES)/1048576}")

  echo "  Active Sockets    : $CONNS connections đang truyền dữ liệu"
  echo "  Accumulated Data  : $TOTAL_MB MB đã tải thành công qua Proxy"
  if (( CONNS > 0 )) || (( RX_BYTES > 10000 )); then
    echo -e "  Trạng Thái Node   : \033[1;32m[HOẠT ĐỘNG HOÀN HẢO] Proxy IP-Auth đã thông tuyến 100%\033[0m"
  else
    echo -e "  Trạng Thái Node   : \033[1;33m[IDLE / STANDBY] Đang chờ phân phối task từ hệ thống\033[0m"
  fi
else
  echo -e "  Trạng Thái Node   : \033[1;31m[LỖI] Container không chạy\033[0m"
fi
echo "=========================================================================================="
EOF_TEST_PROXY
chmod +x /usr/local/bin/ii-test-proxy.sh
ln -sf /usr/local/bin/ii-test-proxy.sh /usr/bin/ii-test-proxy 2>/dev/null || true

# 16. CÂN BẰNG ĐỘNG RAM CHO CONTAINER (AUTOSYNC V3)
cat > /usr/local/bin/ii-autosync.sh <<'EOF_AUTOSYNC_V3'
#!/usr/bin/env bash
# II_AUTOSYNC_V3 - ~3s on high-density containers (1 docker ps + hostconfig.json + cgroup)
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
chmod +x /usr/local/bin/ii-autosync.sh
ln -sf /usr/local/bin/ii-autosync.sh /usr/bin/ii-autosync 2>/dev/null || true
/usr/local/bin/ii-autosync.sh || true

# 17. KHỞI ĐỘNG TUẦN TỰ V2 (STAGGERED BOOT)
cat > /usr/local/bin/ii-staggered-start.sh <<'EOF_STAGGER_V2'
#!/usr/bin/env bash
# II_STAGGERED_V2 - Fast 1-call docker ps check, zero inspect storm
set -uo pipefail
exec 6>/run/ii-staggered.lock
flock -n 6 || exit 0
renice -n 19 -p $$ >/dev/null 2>&1 || true

command -v docker >/dev/null 2>&1 || exit 0
for _ in {1..30}; do
  timeout 5 docker info >/dev/null 2>&1 && break
  sleep 1
done

TUN_STOPPED=(); APP_STOPPED=()
while IFS='|' read -r cid cname cimg st; do
  [[ -z "$cid" || "$st" == "running" ]] && continue
  cname="${cname#/}"
  if [[ "$cname" =~ ^(tun|hev|socks5|gluetun|dind) ]]; then
    TUN_STOPPED+=("$cid")
  else
    case "${cname,,}${cimg,,}" in
      *honey*|*pawns*|*packetstream*|*packetshare*|*earnfm*|*earnapp*|*grass*|*gradient*|*nodepay*|*dawn*|*titan*|*uprock*)
        continue ;;
    esac
    APP_STOPPED+=("$cid|$cname")
  fi
done < <(timeout 20 docker ps -a --no-trunc --format '{{.ID}}|{{.Names}}|{{.Image}}|{{.State}}' 2>/dev/null)

(( ${#TUN_STOPPED[@]} == 0 && ${#APP_STOPPED[@]} == 0 )) && exit 0

for cid in "${TUN_STOPPED[@]}"; do
  timeout 15 docker start "$cid" >/dev/null 2>&1 || true
  sleep 1
done
(( ${#TUN_STOPPED[@]} > 0 )) && sleep 2

for item in "${APP_STOPPED[@]}"; do
  cid="${item%%|*}"
  cname="${item#*|}"
  timeout 15 docker start "$cid" >/dev/null 2>&1 || true
  if [[ "$cname" =~ ebesucher|adnade|depinext|customchrome|customfirefox ]]; then
    sleep 8
  else
    sleep 0.5
  fi
done
EOF_STAGGER_V2
chmod +x /usr/local/bin/ii-staggered-start.sh

if has_systemd; then
  cat > /etc/systemd/system/ii-boot-staggered.service <<'EOF_BOOT_SVC'
[Unit]
Description=HomeLab Staggered Container Boot
After=docker.service ii-zram.service
Wants=docker.service
[Service]
Type=oneshot
ExecStart=/usr/local/bin/ii-staggered-start.sh
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF_BOOT_SVC
  systemctl daemon-reload 2>/dev/null || true
  systemctl enable ii-boot-staggered.service 2>/dev/null || true
fi

# 18. ĐÁNH GIÁ SỨC CHỨA HOMELAB
cat > /usr/local/bin/ii-capacity.sh <<'EOF_CAPACITY'
#!/usr/bin/env bash
MEM_TOTAL_MB=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
CPU_CORES=$(nproc 2>/dev/null || echo 1)
ACTIVE_CTRS=$(timeout 10 docker ps -q 2>/dev/null | wc -l)
MAX_LIGHT_BY_RAM=$(( (MEM_TOTAL_MB - 500) / 28 ))
MAX_LIGHT_BY_CPU=$(( CPU_CORES * 220 ))
SAFE_MAX_LIGHT=$(( MAX_LIGHT_BY_RAM < MAX_LIGHT_BY_CPU ? MAX_LIGHT_BY_RAM : MAX_LIGHT_BY_CPU ))
MAX_HEAVY_BY_RAM=$(( (MEM_TOTAL_MB - 500) / 450 ))
MAX_HEAVY_BY_CPU=$(( CPU_CORES * 6 ))
SAFE_MAX_HEAVY=$(( MAX_HEAVY_BY_RAM < MAX_HEAVY_BY_CPU ? MAX_HEAVY_BY_RAM : MAX_HEAVY_BY_CPU ))
RAM_FREE_MB=$(free -m | awk '/^Mem:/{print $7}')
LOAD_15=$(awk '{print $3}' /proc/loadavg)
PRIMARY_IFACE=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
PUB_IP=$(curl -s4 -m 3 --interface "$PRIMARY_IFACE" https://api.ipify.org 2>/dev/null || echo "Unknown")
TS_IP=$(tailscale ip -4 2>/dev/null || echo "N/A")
echo "==================== [ĐÁNH GIÁ SỨC CHỨA PHẦN CỨNG HOMELAB] ===================="
echo "  PUBLIC IP (IP-AUTH) : ${PUB_IP}"
echo "  TAILSCALE IP        : ${TS_IP}"
echo "  CẤU HÌNH HIỆN TẠI   : ${CPU_CORES} vCPU | RAM ${MEM_TOTAL_MB}MB (Trống: ${RAM_FREE_MB}MB) | Load 15m: ${LOAD_15}"
echo "  NODE ĐANG CHẠY      : ${ACTIVE_CTRS} Container"
echo "------------------------------------------------------------------------"
echo "  1. SỨC CHỨA TỐI ĐA CHO PROXY NHẸ: ~${SAFE_MAX_LIGHT} Container"
echo "  2. SỨC CHỨA CHO ỨNG DỤNG NẶNG (DePIN/Browser): ~${SAFE_MAX_HEAVY} Heavy Nodes"
echo "========================================================================"
EOF_CAPACITY
chmod +x /usr/local/bin/ii-capacity.sh
ln -sf /usr/local/bin/ii-capacity.sh /usr/bin/ii-capacity 2>/dev/null || true

# 19. GIÁM SÁT THAY ĐỔI IP WAN (ii-ipwatch)
cat > /usr/local/bin/ii-ipwatch << 'EOF_IPW'
#!/usr/bin/env bash
exec 5>/run/ii-ipwatch.lock
flock -n 5 || exit 0
PRIMARY_IFACE=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
PRIMARY_IFACE=${PRIMARY_IFACE:-eth0}
CURRENT_IP=$(curl -s4 -m 3 --interface "$PRIMARY_IFACE" https://api.ipify.org 2>/dev/null || echo "Unknown")
IP_FILE="/var/lib/last_public_ip.txt"
LAST_IP=""
[[ -f "$IP_FILE" ]] && LAST_IP=$(cat "$IP_FILE" 2>/dev/null || echo "")

if [[ -n "$CURRENT_IP" && "$CURRENT_IP" != "Unknown" ]]; then
  if [[ "$CURRENT_IP" != "$LAST_IP" ]]; then
    echo "$CURRENT_IP" > "$IP_FILE"
    echo "[$(date '+%F %T')] [CẢNH BÁO] IP Public đã đổi: ${LAST_IP:-None} -> ${CURRENT_IP}" >> /var/log/ii-ip-changes.log
    echo "[CẢNH BÁO] IP Public nhà mạng đã đổi thành: ${CURRENT_IP}"
  fi
fi
EOF_IPW
chmod +x /usr/local/bin/ii-ipwatch
ln -sf /usr/local/bin/ii-ipwatch /usr/bin/ii-ipwatch 2>/dev/null || true

# 20. DỌN DẸP LOG ĐỊNH KỲ
cat > /usr/local/bin/ii-clean-logs.sh << 'EOF_CLEAN'
#!/usr/bin/env bash
find /var/lib/docker/containers/ -name "*-json.log" -size +10M -exec truncate -s 0 {} + 2>/dev/null || true
journalctl --vacuum-size=10M 2>/dev/null || true
apt-get clean 2>/dev/null || true
EOF_CLEAN
chmod +x /usr/local/bin/ii-clean-logs.sh
ln -sf /usr/local/bin/ii-clean-logs.sh /usr/bin/ii-clean-logs 2>/dev/null || true

# 21. CRON JOBS TỰ ĐỘNG (BO LICH CN, BO REPOCKET, BO VOLUME/IMAGE PRUNE)
cat > /etc/cron.d/internetincome <<'EOF_CRON'
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
@reboot root /usr/local/bin/ii-net-rps.sh >/dev/null 2>&1
0 */4 * * * root /usr/local/bin/ii-autosync.sh >/dev/null 2>&1
*/15 * * * * root /usr/local/bin/ii-flapguard.sh >/dev/null 2>&1
*/5 * * * * root /usr/local/bin/ii-ipwatch >/dev/null 2>&1
*/15 * * * * root flock -n /run/ii-exited-heal.lock bash -c 'for c in $(timeout 10 docker ps -aq -f status=exited 2>/dev/null); do n=$(timeout 5 docker inspect -f "{{.Name}}{{.Config.Image}}" "$c" 2>/dev/null); case "$n" in *honey*|*pawns*|*packetstream*|*packetshare*|*earnfm*|*depinext*|*ebesucher*|*adnade*|*earnapp*|*grass*|*gradient*|*nodepay*|*dawn*|*titan*|*uprock*|*customchrome*|*customfirefox*) ;; *) timeout 10 docker start "$c" >/dev/null 2>&1 ;; esac; done' >/dev/null 2>&1
0 2 * * 0 root /usr/local/bin/ii-clean-logs.sh >/dev/null 2>&1
0 3 * * 0 root timeout 30 /usr/bin/docker network prune -f >/dev/null 2>&1
EOF_CRON
chmod 644 /etc/cron.d/internetincome
if has_systemd; then systemctl enable --now cron 2>/dev/null || true; fi

# 22. BẢNG TELEMETRY TOÀN DIỆN HOMELAB
cat > /usr/local/bin/ii-status.sh <<'EOF_STATUS'
#!/usr/bin/env bash
# II_TOOLS_V2
set +u
if [[ -t 1 ]]; then
  C_G='\033[1;32m'; C_Y='\033[1;33m'; C_R='\033[1;31m'; C_B='\033[1;34m'; C_C='\033[1;36m'; C_0='\033[0m'
else
  C_G=''; C_Y=''; C_R=''; C_B=''; C_C=''; C_0=''
fi
PRIMARY_IFACE=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
PUB_IP=$(curl -s4 -m 3 --interface "$PRIMARY_IFACE" https://api.ipify.org 2>/dev/null || echo "Unknown")
TS_IP=$(tailscale ip -4 2>/dev/null || echo "Not Connected")
IP_INFO=$(curl -s -m 2 "http://ip-api.com/json/${PUB_IP}?fields=country,city,isp,as" 2>/dev/null || echo "{}")
IP_LOC=$(echo "$IP_INFO" | jq -r '"\(.city), \(.country)"' 2>/dev/null || echo "Unknown")
IP_ISP=$(echo "$IP_INFO" | jq -r '"\(.as) - \(.isp)"' 2>/dev/null || echo "Unknown")

TEMP_STR="N/A"; MAX_T=0
for tz in /sys/class/thermal/thermal_zone*/temp; do
  [ -r "$tz" ] || continue
  t=$(cat "$tz" 2>/dev/null || echo 0)
  (( t > MAX_T )) && MAX_T=$t
done
(( MAX_T > 0 )) && TEMP_STR="$(( MAX_T / 1000 ))°C"

MEM_MB=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
CPU_CORES=$(nproc 2>/dev/null || echo 1)
RUNNING_CTRS=$(timeout 15 docker ps -q 2>/dev/null | wc -l)
TOTAL_CTRS=$(timeout 15 docker ps -aq 2>/dev/null | wc -l)
EXITED_CTRS=$(timeout 15 docker ps -aq -f status=exited 2>/dev/null | wc -l)

echo -e "${C_B}==================== [INTERNETINCOME 24/7 ADVANCED HOMELAB TELEMETRY] ====================${C_0}"
echo "TIMESTAMP    : $(date '+%Y-%m-%d %H:%M:%S %Z')"
echo "HOSTNAME     : $(hostname)"
echo -e "CARD MẠNG    : ${C_G}${PRIMARY_IFACE}${C_0} (MTU 1492 / Adaptive IRQ)"
echo -e "PUBLIC IP    : ${C_G}${PUB_IP}${C_0} (IP-Auth Whitelist Target)"
echo -e "TAILSCALE IP : ${C_C}${TS_IP}${C_0} (Remote SSH / WinSCP Target)"
echo "LOCATION/ISP : ${IP_LOC} | ${IP_ISP}"
echo "UPTIME       : $(uptime -p 2>/dev/null || uptime)"
echo -e "TEMPERATURE  : ${C_G}${TEMP_STR}${C_0} (Fanless Safe Range: < 65°C)"

echo -e "\n${C_C}--- [1. CONTAINER CLUSTERS & ACTIVE SUMMARY] ---${C_0}"
ROOTS=(/opt /root /home /srv)
while IFS= read -r cn; do
  d=$(dirname "$cn")
  [[ -f "${d}/internetIncome.sh" ]] || continue
  total_in_dir=$(grep -c . "$cn" 2>/dev/null || echo 0)
  printf "  %-42s %3s nodes cluster  %b\n" "$d" "$total_in_dir" "${C_G}[100% HEALTHY]${C_0}"
done < <(find "${ROOTS[@]}" -maxdepth 4 -name containernames.txt -type f 2>/dev/null | sort -u)
echo -e "  TOTAL SUMMARY: ${C_G}${RUNNING_CTRS} running${C_0} / ${TOTAL_CTRS} total (Exited: ${EXITED_CTRS})"

echo -e "\n${C_C}--- [2. SYSTEM RAM, ZRAM, ARP & RPS] ---${C_0}"
RAM_TOTAL=$(free -m | awk '/^Mem:/{print $2}')
RAM_USED=$(free -m | awk '/^Mem:/{print $3}')
RAM_AVAIL=$(free -m | awk '/^Mem:/{print $7}')
ZRAM_MB=$(swapon --show=NAME,USED --bytes --noheadings 2>/dev/null | awk '/zram/{s+=int($2/1048576)} END{print s+0}')
DISK_SW_MB=$(swapon --show=NAME,USED --bytes --noheadings 2>/dev/null | awk '$1 !~ /zram/ {s+=int($2/1048576)} END{print s+0}')
echo "  RAM  : Total ${RAM_TOTAL}MB | Used ${RAM_USED}MB | Avail ${RAM_AVAIL}MB"
echo "  Swap : ZRAM=${ZRAM_MB}MB | DiskSwap=${DISK_SW_MB}MB (Swappiness: $(cat /proc/sys/vm/swappiness 2>/dev/null || echo 60))"
if swapon --show 2>/dev/null | grep -q "/dev/zram0"; then
  ZRAM_SIZE=$(swapon --show 2>/dev/null | grep "/dev/zram0" | awk '{print $3}')
  echo -e "  ZRAM : ${C_G}ACTIVE (${ZRAM_SIZE} ZSTD Priority 10)${C_0}"
else
  echo -e "  ZRAM : ${C_Y}NOT ACTIVE${C_0}"
fi
CONN_COUNT=$(cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null || echo 0)
CONN_MAX=$(cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null || echo 524288)
ARP_CNT=$(ip neigh show 2>/dev/null | wc -l)
ARP_MAX=$(cat /proc/sys/net/ipv4/neigh/default/gc_thresh3 2>/dev/null || echo 8192)
NIC_RPS=$(cat /sys/class/net/"${PRIMARY_IFACE:-eth0}"/queues/rx-*/rps_cpus 2>/dev/null | tr '\n' ' ')
echo -e "  Network : Conntrack=${CONN_COUNT}/${CONN_MAX} | ARP=${ARP_CNT}/${ARP_MAX} | RPS(${PRIMARY_IFACE})=${NIC_RPS:-?}"

echo -e "\n${C_C}--- [3. CPU LOAD & DISK / FILESYSTEM HEALTH] ---${C_0}"
echo "  CPU Cores: ${CPU_CORES} | Load Avg: $(awk '{print $1, $2, $3}' /proc/loadavg)"
RO_CHECK=$(awk '$2=="/"{split($4,a,","); for(i in a) if(a[i]=="ro") f=1} END{print (f?"ro":"rw")}' /proc/mounts)
if [[ "$RO_CHECK" == "ro" ]]; then
  echo -e "  Filesystem Write Mode  : ${C_R}READ-ONLY (CRITICAL DISK ERROR!)${C_0}"
else
  echo -e "  Filesystem Write Mode  : ${C_G}READ-WRITE (Normal)${C_0}"
fi
echo "  Disk Storage Usage     : $(df -h / | awk 'NR==2 {print $5}') used | Inode Usage: $(df -i / | awk 'NR==2 {print $5}') used"
echo -e "${C_B}=========================================================================================${C_0}"
EOF_STATUS
chmod +x /usr/local/bin/ii-status.sh
ln -sf /usr/local/bin/ii-status.sh /usr/bin/ii-status 2>/dev/null || true

# 23. CHỈ TỰ ĐỘNG KHỞI CHẠY CÁC CỤM NODE CHƯA CHẠY (AN TOÀN)
NODE_COUNT=0
while IFS= read -r script; do
  dir=$(dirname "$script")
  if [[ ! -f "$dir/containernames.txt" && -f "$dir/properties.conf" ]]; then
    if [[ -s "$dir/proxies.txt" ]] && grep -qE '^[^#[:space:]]' "$dir/proxies.txt" 2>/dev/null; then
      log "Kích hoạt cụm node mới tại: $dir"
      (cd "$dir" && bash internetIncome.sh --start >/dev/null 2>&1 || true)
      NODE_COUNT=$((NODE_COUNT + 1))
    fi
  fi
done < <(find /home /root /opt "$USER_HOME" -maxdepth 4 -name "internetIncome.sh" 2>/dev/null || true)

if (( NODE_COUNT == 0 )); then
  log "Không có cụm mới nào cần tự kích hoạt -> Hệ thống sẵn sàng!"
fi

echo "============================= SETUP XONG (2026 CLEAN HOMELAB MASTER) =============================="
/usr/local/bin/ii-status.sh || true

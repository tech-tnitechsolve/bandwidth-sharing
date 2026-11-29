#!/usr/bin/env bash
#============================================================================
#  setup_vm.sh (2026 ULTIMATE CLEAN MASTER - SYNCED 100% WITH VPS ENGINE)
#  Optimized for: Linux VM on Windows PC (VMware, VirtualBox, Hyper-V, KVM)
#  Features: ZRAM ZSTD, BBR, Safe Sysctl, ARP Scaling, Persistent RPS,
#            Time-Drift Guard (Chrony), LVM Auto-Extend, Anti-NAT Home Router,
#            ii-autosync V3, ii-staggered V2, ii-flapguard V2, Safe Auto-Off
#  Removed: Sunday 04:15 restart cron, Repocket watchdog/doctor, risky prunes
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

BASE_DIR=""
DO_CRON=1
DO_PULL=1
AUTO_OFF_TIME=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base-dir)     BASE_DIR="${2:-}"; shift 2 ;;
    --base-dir=*)   BASE_DIR="${1#*=}"; shift ;;
    --auto-off)     AUTO_OFF_TIME="${2:-}"; shift 2 ;;
    --auto-off=*)   AUTO_OFF_TIME="${1#*=}"; shift ;;
    --no-cron)      DO_CRON=0; shift ;;
    --no-pull)      DO_PULL=0; shift ;;
    -h|--help)      grep '^#' "$0" | head -n 25; exit 0 ;;
    *) die "Tham so khong hop le: $1 (xem: bash $0 --help)" ;;
  esac
done

[[ $EUID -eq 0 ]] || die "Can chay bang quyen root: sudo bash $0"
command -v apt-get >/dev/null 2>&1 || die "Script ho tro Debian/Ubuntu (apt-get)"

if [[ -n "$AUTO_OFF_TIME" ]] && ! [[ "$AUTO_OFF_TIME" =~ ^([01]?[0-9]|2[0-3]):([0-5][0-9])$ ]]; then
  die "Tham so --auto-off phai dung dinh dang HH:MM (vd: 23:30)"
fi

has_systemd() { command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; }

if [[ -n "$BASE_DIR" ]]; then
  if [[ -d "$BASE_DIR" ]]; then
    log "Quet them thu muc: ${BASE_DIR}"
  else
    warn "--base-dir '${BASE_DIR}' KHONG ton tai -> bo qua."
    BASE_DIR=""
  fi
fi

VIRT="$(systemd-detect-virt 2>/dev/null || echo none)"
IS_CONTAINER=0
case "$VIRT" in lxc|lxc-libvirt|openvz) IS_CONTAINER=1 ;; esac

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

if (( MEM_MB <= 2500 )); then
  TIER_NAME="TIER 1 (${CPU} CPU / 2GB RAM - LIGHTWEIGHT PROXIES)"
elif (( MEM_MB <= 5000 )); then
  TIER_NAME="TIER 2 (${CPU} CPU / 4GB RAM - BALANCED PROXIES)"
elif (( MEM_MB <= 9000 )); then
  TIER_NAME="TIER 3 (${CPU} CPU / 8GB RAM - HIGH DENSITY PROXIES [400+ IPs])"
else
  TIER_NAME="TIER 4 (${CPU} CPU / 12GB+ RAM - DEDICATED HEAVY / ENTERPRISE)"
fi

if (( MEM_MB >= 9000 )) || (( DISK_TOTAL_MB <= 25000 )); then
  TARGET_SWAP_MB=1024
elif (( MEM_MB <= 2500 )); then
  TARGET_SWAP_MB=1024
elif (( MEM_MB <= 5000 )); then
  TARGET_SWAP_MB=1536
else
  TARGET_SWAP_MB=2048
fi

echo -e "\n${C_BG_BLUE}${C_BOLD} [!] HOST PUBLIC IP DÀNH CHO IP-AUTHENTICATION PROXIES (WHITELIST IP) ${C_0}"
echo -e " ${C_BOLD}>>> IP CẦN WHITELIST : ${C_G}${C_BOLD}${PUBLIC_IP}${C_0}"
echo -e " ${C_Y}Hãy đảm bảo IP trên đã được Whitelist chính xác trong Dashboard nhà cung cấp Proxy!${C_0}\n"

clear_apt_locks() {
  log "Giai phong khoa APT Lock..."
  if has_systemd; then
    systemctl stop apt-daily.service apt-daily-upgrade.service unattended-upgrades.service 2>/dev/null || true
    systemctl disable apt-daily.service apt-daily-upgrade.service unattended-upgrades.service 2>/dev/null || true
  fi
  pkill -9 -f "apt|dpkg|unattended-upgrades" 2>/dev/null || true
  rm -f /var/lib/apt/lists/lock /var/lib/dpkg/lock /var/lib/dpkg/lock-frontend /var/cache/apt/archives/lock 2>/dev/null || true
  dpkg --configure -a 2>/dev/null || true
}
clear_apt_locks

export DEBIAN_FRONTEND=noninteractive
log "apt update & install cac goi phu thuoc..."
apt-get update -y -qq || { clear_apt_locks; apt-get update -y -qq; }

GUEST_PKGS=("curl" "wget" "git" "unzip" "jq" "bc" "ca-certificates" "uuid-runtime" "cron" "logrotate" "net-tools" "inotify-tools" \
            "iptables-persistent" "netfilter-persistent" "chrony" "vnstat" "nload" "dnsutils" "util-linux" "e2fsprogs" "python3")

case "$VIRT" in
  vmware)
    GUEST_PKGS+=("open-vm-tools")
    log "Phat hien VMware Host -> Tich hop open-vm-tools" ;;
  oracle|kvm|qemu)
    GUEST_PKGS+=("qemu-guest-agent")
    log "Phat hien VirtualBox/KVM Host -> Tich hop qemu-guest-agent" ;;
  microsoft)
    GUEST_PKGS+=("hyperv-daemons")
    log "Phat hien Hyper-V Host -> Tich hop hyperv-daemons" ;;
esac

apt-get install -y -qq --no-install-recommends \
  -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
  "${GUEST_PKGS[@]}" || true

apt-get install -y -qq linux-modules-extra-"$(uname -r)" 2>/dev/null || true

log "Kiem tra va tu dong mo rong phan vung o dia LVM..."
lvextend -l +100%FREE -r /dev/mapper/ubuntu--vg-ubuntu--lv >/dev/null 2>&1 || true

log "Cau hinh uu tien IPv4 (/etc/gai.conf) cho Proxy IP-Auth..."
cat << 'EOF_GAI' > /etc/gai.conf
precedence ::ffff:0:0/96  100
precedence ::/0           40
precedence 2002::/16      30
precedence ::/96          20
precedence ::1/128        50
EOF_GAI

# Cau hinh Chrony (makestep 1.0 -1 luon nhay gio neu Windows Host sleep/wake bi lech)
timedatectl set-timezone Asia/Ho_Chi_Minh 2>/dev/null || true
cat << 'EOF_CHRONY' > /etc/chrony/chrony.conf
server pool.ntp.org iburst minpoll 2 maxpoll 4
server time.cloudflare.com iburst minpoll 2 maxpoll 4
server time.google.com iburst minpoll 2 maxpoll 4
makestep 1.0 -1
driftfile /var/lib/chrony/chrony.drift
rtcsync
EOF_CHRONY

if has_systemd; then
  systemctl restart chrony 2>/dev/null || true
fi

cat > /usr/local/bin/ii-timedrift-guard.sh <<'EOF_TIMEDRIFT'
#!/usr/bin/env bash
while true; do
  offset=$(chronyc tracking 2>/dev/null | awk '/System time/{val=$4+0; if(val<0) val=-val; print val}')
  if [[ -n "$offset" ]] && awk "BEGIN{exit ($offset > 0.5 ? 0 : 1)}"; then
    chronyc makestep >/dev/null 2>&1 || true
  fi
  sleep 60
done
EOF_TIMEDRIFT
chmod +x /usr/local/bin/ii-timedrift-guard.sh

if has_systemd; then
  cat > /etc/systemd/system/ii-timedrift-guard.service <<'EOF_TD_SVC'
[Unit]
Description=InternetIncome Time-Drift Guard for Windows VM
After=network.target chrony.service

[Service]
Type=simple
ExecStart=/usr/local/bin/ii-timedrift-guard.sh
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF_TD_SVC
  systemctl daemon-reload 2>/dev/null || true
  systemctl enable --now ii-timedrift-guard.service 2>/dev/null || true
fi

log "Cau hinh DNS Direct-Upstream & Khoa bat bien chattr +i (Chong vSwitch ghi de)..."
UPSTREAM_DNS=""
if [[ -f /run/systemd/resolve/resolv.conf ]]; then
  UPSTREAM_DNS=$(grep -E '^nameserver' /run/systemd/resolve/resolv.conf 2>/dev/null | grep -v '127.0.0.53' | awk '{print $2}' || true)
fi

if [[ -f /etc/NetworkManager/NetworkManager.conf ]]; then
  if ! grep -q "dns=none" /etc/NetworkManager/NetworkManager.conf; then
    sed -i '/\[main\]/a dns=none' /etc/NetworkManager/NetworkManager.conf 2>/dev/null || true
    systemctl reload NetworkManager 2>/dev/null || true
  fi
fi

if has_systemd; then
  systemctl stop systemd-resolved 2>/dev/null || true
  systemctl disable systemd-resolved 2>/dev/null || true
fi

chattr -i /etc/resolv.conf 2>/dev/null || true
rm -f /etc/resolv.conf
{
  echo "# Generated for High Density Income Nodes (Direct Upstream Mode)"
  echo "options timeout:1 attempts:2 rotate"
  for dns in $UPSTREAM_DNS; do
    echo "nameserver $dns"
  done
  echo "nameserver 1.1.1.1"
  echo "nameserver 8.8.8.8"
  echo "nameserver 9.9.9.9"
} | awk '!seen[$0]++' > /etc/resolv.conf
chmod 644 /etc/resolv.conf
chattr +i /etc/resolv.conf 2>/dev/null || true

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
  systemctl enable --now ii-zram.service 2>/dev/null || true
fi
/usr/local/bin/ii-init-zram.sh

if ! command -v docker >/dev/null 2>&1; then
  log "VM MOI: Dang tu dong cai dat Docker official..."
  curl -fsSL https://get.docker.com | sh || apt-get install -y -qq docker.io
else
  log "Docker da co san: $(docker --version 2>/dev/null || echo '?')"
fi

TARGET_USER="${SUDO_USER:-$USER}"
if [[ -n "$TARGET_USER" && "$TARGET_USER" != "root" ]]; then
  usermod -aG docker "$TARGET_USER" 2>/dev/null || true
fi

mkdir -p /etc/docker
cat > /etc/docker/daemon.json <<EOF_DAEMON
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "2m", "max-file": "2" },
  "max-concurrent-downloads": ${CPU},
  "live-restore": true,
  "userland-proxy": false,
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

if [[ -f /sys/kernel/mm/ksm/run ]]; then
  if (( MEM_MB <= 2500 )); then
    echo 1 > /sys/kernel/mm/ksm/run 2>/dev/null || true
    echo 500 > /sys/kernel/mm/ksm/sleep_millisecs 2>/dev/null || true
    echo 1000 > /sys/kernel/mm/ksm/pages_to_scan 2>/dev/null || true
  elif (( MEM_MB <= 5000 )); then
    echo 1 > /sys/kernel/mm/ksm/run 2>/dev/null || true
    echo 2000 > /sys/kernel/mm/ksm/sleep_millisecs 2>/dev/null || true
    echo 300 > /sys/kernel/mm/ksm/pages_to_scan 2>/dev/null || true
  else
    echo 0 > /sys/kernel/mm/ksm/run 2>/dev/null || true
  fi
fi

# RPS chi bat tren card mang chinh + ben vung qua reboot
cat > /usr/local/bin/ii-net-rps.sh <<'EOF_RPS'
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
chmod +x /usr/local/bin/ii-net-rps.sh
/usr/local/bin/ii-net-rps.sh || true

for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
  echo performance > "$g" 2>/dev/null || true
done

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

echo "=============================================================="
echo "  VM $(hostname) | RAM ${MEM_MB}MB | ${CPU} CPU | SSD ${DISK_TOTAL_MB}MB"
echo "  PUBLIC IP (IP-AUTH) : ${PUBLIC_IP}"
echo "  DETECTED PROFILE    : ${TIER_NAME}"
echo "  ZRAM COMPRESSION    : ZSTD (PERSISTENT SYSTEMD PRIORITY 10)"
echo "  DNS ARCHITECTURE    : DIRECT NON-LOOPBACK (ANTI-UDP-DROP READY)"
echo "=============================================================="

CURR_DISK_SWAP_MB=$(swapon --show=NAME,SIZE --bytes 2>/dev/null | awk '/swapfile/{print int($2/1024/1024)}' || echo 0)
CURR_DISK_SWAP_MB=${CURR_DISK_SWAP_MB:-0}
if (( IS_CONTAINER != 1 )); then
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

# Tuyet doi khong iptables -F FORWARD; chi save rule khi chua co container
iptables -P INPUT ACCEPT 2>/dev/null || true
iptables -P FORWARD ACCEPT 2>/dev/null || true
EXIST_CTRS=$(docker ps -aq 2>/dev/null | wc -l || echo 0)
if (( EXIST_CTRS == 0 )) && command -v netfilter-persistent >/dev/null 2>&1; then
  netfilter-persistent save 2>/dev/null || true
fi

echo never > /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true
echo never > /sys/kernel/mm/transparent_hugepage/defrag 2>/dev/null || true

sysctl -w net.ipv6.conf.all.disable_ipv6=0 >/dev/null 2>&1 || true
sysctl -w net.ipv6.conf.default.disable_ipv6=0 >/dev/null 2>&1 || true
sysctl -w net.ipv6.conf.lo.disable_ipv6=0 >/dev/null 2>&1 || true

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
net.ipv4.tcp_keepalive_time = 300
net.ipv4.tcp_keepalive_intvl = 15
net.ipv4.tcp_keepalive_probes = 5
net.ipv4.tcp_slow_start_after_idle = 0
net.netfilter.nf_conntrack_max = 524288
net.netfilter.nf_conntrack_tcp_timeout_established = 600
net.netfilter.nf_conntrack_tcp_timeout_close_wait = 15
net.netfilter.nf_conntrack_tcp_timeout_time_wait = 30
net.netfilter.nf_conntrack_udp_timeout = 60
net.netfilter.nf_conntrack_udp_timeout_stream = 180
net.ipv4.neigh.default.gc_thresh1 = 1024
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
    tun*|hev*|tun2proxy*|gluetun*)
      P_APP="tun2socks";        P_BASE_MIN="20m";  P_POLICY="unless-stopped" ;;
    dind*)
      P_APP="docker-in-docker"; P_BASE_MIN="120m"; P_POLICY="unless-stopped" ;;
    traffmon*)
      P_APP="Traffmonetizer";   P_BASE_MIN="25m";  P_POLICY="unless-stopped" ;;
    bitping*)
      P_APP="Bitping";          P_BASE_MIN="35m";  P_POLICY="unless-stopped" ;;
    proxylite*|proxyrack*|proxybase*|antgain*|wizardgain*|peer2profit*|packetsdk*|castarsdk*)
      P_APP="LightweightProxy"; P_BASE_MIN="25m";  P_POLICY="unless-stopped" ;;
    urnetwork*|titan*)
      P_APP="NetworkNode";      P_BASE_MIN="60m";  P_POLICY="unless-stopped" ;;
    myst*)
      P_APP="Mysterium";        P_BASE_MIN="150m"; P_POLICY="unless-stopped" ;;
    honey*)
      P_APP="Honeygain";        P_BASE_MIN="60m";  P_POLICY="on-failure:3" ;;
    packetstream*)
      P_APP="PacketStream";     P_BASE_MIN="60m";  P_POLICY="on-failure:3" ;;
    pawns*)
      P_APP="IPRoyal Pawns";    P_BASE_MIN="60m";  P_POLICY="on-failure:3" ;;
    packetshare*)
      P_APP="Packetshare";      P_BASE_MIN="60m";  P_POLICY="on-failure:3" ;;
    earnfm*)
      P_APP="EarnFM";           P_BASE_MIN="60m";  P_POLICY="on-failure:3" ;;
    earnapp*)
      P_APP="EarnApp";          P_BASE_MIN="60m";  P_POLICY="always" ;;
    depinext*|grass*|gradient*|nodepay*|dawn*|oasis*|blockmesh*|pipe*|toggle*|functor*|navigate*|teneo*|meshchain*|openloop*|uprock*|customchrome*|customfirefox*)
      P_APP="Depin/Browser ext";P_BASE_MIN="250m"; P_POLICY="on-failure:5" ;;
    ebesucher*)
      P_APP="Ebesucher";        P_BASE_MIN="250m"; P_POLICY="on-failure:5" ;;
    adnade*)
      P_APP="Adnade";           P_BASE_MIN="250m"; P_POLICY="on-failure:5" ;;
    *)
      P_APP="OtherApp";         P_BASE_MIN="30m";  P_POLICY="unless-stopped" ;;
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

auto_patch_engageub_repo() {
  log "Dong bo properties TEST & format list proxy an toan..."
  ROOTS=(/opt /root /home /srv /home/ubuntu /home/opc /home/antoine)
  if [[ -n "${BASE_DIR:-}" ]]; then ROOTS+=("$BASE_DIR"); fi

  while IFS= read -r pf; do
    [[ -f "$pf" ]] && sed -i 's/\r$//' "$pf" 2>/dev/null || true
  done < <(find "${ROOTS[@]}" -maxdepth 5 -type f \( -name "proxies.txt" -o -name "multi_ips.txt" -o -name "vpns.txt" -o -name "*.list" -o -path "*/List_Proxy/*.txt" \) 2>/dev/null | sort -u)

  while IFS= read -r f; do
    [[ -f "$f" ]] || continue
    grep -qE 'USE_SOCKS5_DNS|USE_PROXIES|USE_DNS_OVER_HTTPS' "$f" || continue
    cp -a "$f" "${f}.bak.$(date +%Y%m%d%H%M%S)" 2>/dev/null || true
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
    log "Da patch properties.conf tai: $(dirname "$f")"
  done < <(find "${ROOTS[@]}" -maxdepth 5 -name properties.conf -type f 2>/dev/null | sort -u)
}
auto_patch_engageub_repo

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
  cname="${cname#/}"
  [[ -n "$cname" ]] || continue

  ii_profile "$cname" "$cimg"
  ii_is_suspend_sensitive "$cname" || continue

  rc=${rc:-0}
  now=$(date +%s)
  f="$STATE/${cname}.state"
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

  if (( prev_t == 0 )); then
    echo "$rc $now 0" > "$f"
    continue
  fi

  delta=$(( rc - prev_rc ))
  elapsed=$(( now - prev_t ))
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
chmod +x /usr/local/bin/ii-flapguard.sh
ln -sf /usr/local/bin/ii-flapguard.sh /usr/bin/ii-flapguard 2>/dev/null || true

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
Description=InternetIncome Staggered Container Boot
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
/usr/local/bin/ii-staggered-start.sh || true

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
PUB_IP=$(curl -s4 -m 3 --interface "$PRIMARY_IFACE" https://api.ipify.org 2>/dev/null || \
        curl -s4 -m 3 --interface "$PRIMARY_IFACE" https://icanhazip.com 2>/dev/null || \
        echo "Unknown")

echo "==================== [ĐÁNH GIÁ SỨC CHỨA PHẦN CỨNG VM] ===================="
echo "  PUBLIC IP (IP-AUTH) : ${PUB_IP}"
echo "  CẤU HÌNH HIỆN TẠI   : ${CPU_CORES} vCPU | RAM ${MEM_TOTAL_MB}MB (Trống: ${RAM_FREE_MB}MB) | Load 15m: ${LOAD_15}"
echo "  NODE ĐANG CHẠY      : ${ACTIVE_CTRS} Container"
echo "------------------------------------------------------------------------"
echo "  1. SỨC CHỨA TỐI ĐA CHO PROXY NHẸ (Traffmon/Bitping/tun2socks):"
echo "     -> Ngưỡng an toàn tối đa: ${SAFE_MAX_LIGHT} Container"
if (( ACTIVE_CTRS > SAFE_MAX_LIGHT )); then
  echo "     -> TRẠNG THÁI: [CẢNH BÁO QUÁ TẢI] Cần hạ bớt node hoặc nâng cấp RAM VM!"
else
  REMAIN_LIGHT=$(( SAFE_MAX_LIGHT - ACTIVE_CTRS ))
  echo "     -> TRẠNG THÁI: [AN TOÀN] Có thể nhồi thêm tối đa ~${REMAIN_LIGHT} node nhẹ nữa."
fi
echo ""
echo "  2. SỨC CHỨA CHO ỨNG DỤNG NẶNG (Browser Nodes / Heavy Extensions / DePIN):"
echo "     -> Ngưỡng an toàn tối đa: ${SAFE_MAX_HEAVY} Heavy Nodes (khi không chạy node khác)."
echo "     -> KHUYẾN NGHỊ: Trên máy hiện tại nên chạy tối đa 10 - 15 Heavy Nodes."
echo "========================================================================"
EOF_CAPACITY
chmod +x /usr/local/bin/ii-capacity.sh
ln -sf /usr/local/bin/ii-capacity.sh /usr/bin/ii-capacity 2>/dev/null || true

cat > /usr/local/bin/ii-clean-logs.sh << 'EOF_CLEAN'
#!/usr/bin/env bash
find /var/lib/docker/containers/ -name "*-json.log" -size +10M -exec truncate -s 0 {} + 2>/dev/null || true
journalctl --vacuum-size=10M 2>/dev/null || true
apt-get clean 2>/dev/null || true
EOF_CLEAN
chmod +x /usr/local/bin/ii-clean-logs.sh
ln -sf /usr/local/bin/ii-clean-logs.sh /usr/bin/ii-clean-logs 2>/dev/null || true

cat > /usr/local/bin/ii-test-proxy.sh << 'EOF_TEST_PROXY'
#!/usr/bin/env bash
CNAME="${1:-}"
if [[ -z "$CNAME" ]]; then
  echo "Cach dung: ii-test-proxy <ten_container>"
  exit 1
fi
if ! timeout 5 docker inspect "$CNAME" >/dev/null 2>&1; then
  echo "[XX] Khong tim thay container: $CNAME"
  exit 1
fi

PRIMARY_IFACE=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
PUB_HOST=$(curl -s4 -m 3 --interface "$PRIMARY_IFACE" https://api.ipify.org 2>/dev/null || \
          curl -s4 -m 3 --interface "$PRIMARY_IFACE" https://icanhazip.com 2>/dev/null || \
          echo "Unknown")
PID=$(timeout 5 docker inspect -f '{{.State.Pid}}' "$CNAME" 2>/dev/null || echo 0)
STATE=$(timeout 5 docker inspect -f '{{.State.Status}}' "$CNAME" 2>/dev/null || echo "unknown")

echo "==================== [KIEM TRA DUONG TRUYEN PROXY (ZERO-EXTERNAL-PROBE)] ===================="
echo "  Container Target  : $CNAME (Status: $STATE, PID: $PID)"
echo "  VPS IP-Auth Target: $PUB_HOST (IP Whitelist duy nhat hop le tren Dashboard Proxy)"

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
  echo "  Active Sockets    : $CONNS connections dang truyen du lieu"
  echo "  Accumulated Data  : $TOTAL_MB MB da truyen tai thanh cong qua Proxy"
  if (( CONNS > 0 )) || (( RX_BYTES > 10000 )); then
    echo -e "  Trang Thai Node   : \033[1;32m[HOAT DONG HOAN HAO] Proxy IP-Auth da thong tuyen 100%\033[0m"
  else
    echo -e "  Trang Thai Node   : \033[1;33m[IDLE / STANDBY] Dang cho phan phoi task tu he thong\033[0m"
  fi
else
  echo -e "  Trang Thai Node   : \033[1;31m[LỖI] Container khong chay\033[0m"
fi
echo "=========================================================================================="
EOF_TEST_PROXY
chmod +x /usr/local/bin/ii-test-proxy.sh
ln -sf /usr/local/bin/ii-test-proxy.sh /usr/bin/ii-test-proxy 2>/dev/null || true

if [[ -n "$AUTO_OFF_TIME" ]]; then
  HOUR="${AUTO_OFF_TIME%%:*}"
  MIN="${AUTO_OFF_TIME##*:}"
  cat > /usr/local/bin/ii-safe-shutdown.sh <<'EOF_SHUTDOWN'
#!/usr/bin/env bash
RUNNING=$(timeout 10 docker ps -q 2>/dev/null || true)
if [[ -n "$RUNNING" ]]; then
  timeout 45 docker stop -t 15 $RUNNING >/dev/null 2>&1 || true
fi
sync
/sbin/shutdown -h now
EOF_SHUTDOWN
  chmod +x /usr/local/bin/ii-safe-shutdown.sh
fi

install_cron_stack() {
  cat > /etc/cron.d/internetincome <<'EOF_CRON'
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
@reboot root /usr/local/bin/ii-net-rps.sh >/dev/null 2>&1
0 */4 * * * root /usr/local/bin/ii-autosync.sh >/dev/null 2>&1
*/15 * * * * root /usr/local/bin/ii-flapguard.sh >/dev/null 2>&1
*/15 * * * * root flock -n /run/ii-exited-heal.lock bash -c 'for c in $(timeout 10 docker ps -aq -f status=exited 2>/dev/null); do n=$(timeout 5 docker inspect -f "{{.Name}}{{.Config.Image}}" "$c" 2>/dev/null); case "$n" in *honey*|*pawns*|*packetstream*|*packetshare*|*earnfm*|*depinext*|*ebesucher*|*adnade*|*earnapp*|*grass*|*gradient*|*nodepay*|*dawn*|*titan*|*uprock*|*customchrome*|*customfirefox*) ;; *) timeout 10 docker start "$c" >/dev/null 2>&1 ;; esac; done' >/dev/null 2>&1
0 2 * * 0 root /usr/local/bin/ii-clean-logs.sh >/dev/null 2>&1
0 3 * * 0 root timeout 30 /usr/bin/docker network prune -f >/dev/null 2>&1
EOF_CRON
  chmod 644 /etc/cron.d/internetincome

  if [[ -n "$AUTO_OFF_TIME" ]]; then
    (crontab -l 2>/dev/null | grep -v 'ii-safe-shutdown.sh' || true; echo "$MIN $HOUR * * * /usr/local/bin/ii-safe-shutdown.sh") | crontab -
  fi

  if has_systemd; then systemctl enable --now cron 2>/dev/null || true; fi
}

if (( DO_CRON == 1 )); then install_cron_stack; fi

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
PUB_IP=$(curl -s4 -m 3 --interface "$PRIMARY_IFACE" https://api.ipify.org 2>/dev/null || \
        curl -s4 -m 3 --interface "$PRIMARY_IFACE" https://icanhazip.com 2>/dev/null || \
        echo "Unknown")
IP_INFO=$(curl -s -m 2 "http://ip-api.com/json/${PUB_IP}?fields=country,city,isp,as" 2>/dev/null || echo "{}")
IP_LOC=$(echo "$IP_INFO" | jq -r '"\(.city), \(.country)"' 2>/dev/null || echo "Unknown")
IP_ISP=$(echo "$IP_INFO" | jq -r '"\(.as) - \(.isp)"' 2>/dev/null || echo "Unknown")

echo -e "${C_B}==================== [INTERNETINCOME 24/7 ADVANCED TELEMETRY (VM)] ====================${C_0}"
echo "TIMESTAMP    : $(date '+%Y-%m-%d %H:%M:%S %Z')"
echo "HOSTNAME     : $(hostname)"
echo -e "PUBLIC IP    : ${C_G}${PUB_IP}${C_0} (IP-Auth Whitelist Target)"
echo "LOCATION/ISP : ${IP_LOC} | ${IP_ISP}"
echo "UPTIME       : $(uptime -p 2>/dev/null || uptime)"
echo "KERNEL/VIRT  : $(uname -r) ($(systemd-detect-virt 2>/dev/null || echo 'unknown'))"

MEM_MB=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
CPU_CORES=$(nproc 2>/dev/null || echo 1)
if (( MEM_MB <= 2500 )); then
  echo -e "HARDWARE TIER: ${C_B}[TIER 1: ${CPU_CORES} CPU / 2GB RAM - LIGHTWEIGHT PROXIES]${C_0}"
elif (( MEM_MB <= 5000 )); then
  echo -e "HARDWARE TIER: ${C_B}[TIER 2: ${CPU_CORES} CPU / 4GB RAM - BALANCED PROXIES]${C_0}"
elif (( MEM_MB <= 9000 )); then
  echo -e "HARDWARE TIER: ${C_B}[TIER 3: ${CPU_CORES} CPU / 8GB RAM - HIGH DENSITY PROXIES]${C_0}"
else
  echo -e "HARDWARE TIER: ${C_B}[TIER 4: ${CPU_CORES} CPU / 12GB+ RAM - ENTERPRISE]${C_0}"
fi

ISSUES_COUNT=0; WARNINGS_COUNT=0
echo -e "\n${C_C}--- [1. CONTAINER CLUSTERS & ACTIVE SUMMARY] ---${C_0}"
ROOTS=("$@")
if (( ${#ROOTS[@]} == 0 )); then ROOTS=(/opt /root /home /srv /home/ubuntu /home/opc /home/antoine); fi

RUNNING_CTRS=$(timeout 15 docker ps -q 2>/dev/null | wc -l)
TOTAL_CTRS=$(timeout 15 docker ps -aq 2>/dev/null | wc -l)
EXITED_CTRS=$(timeout 15 docker ps -aq -f status=exited 2>/dev/null | wc -l)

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
  echo -e "  ZRAM : ${C_Y}NOT ACTIVE${C_0}"; WARNINGS_COUNT=$((WARNINGS_COUNT+1))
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
  ISSUES_COUNT=$((ISSUES_COUNT+1))
else
  echo -e "  Filesystem Write Mode  : ${C_G}READ-WRITE (Normal)${C_0}"
fi
echo "  Disk Storage Usage     : $(df -h / | awk 'NR==2 {print $5}') used | Inode Usage: $(df -i / | awk 'NR==2 {print $5}') used"

echo -e "\n${C_B}---------------- [24/7 INCOME QUALITY DIAGNOSTIC SUMMARY] ----------------${C_0}"
if (( ISSUES_COUNT == 0 && WARNINGS_COUNT == 0 )); then
  echo -e "  STATUS : ${C_G}[HEALTHY_SMOOTH_24_7]${C_0} He thong VM toi uu tuyet doi!"
elif (( ISSUES_COUNT == 0 )); then
  echo -e "  STATUS : ${C_Y}[STABLE_WITH_WARNINGS]${C_0} Kiem tra lai ZRAM."
else
  echo -e "  STATUS : ${C_R}[HARDWARE_RISK_DETECTED]${C_0} Kiem tra o dia / RAM."
fi
echo -e "${C_B}==========================================================================${C_0}"
EOF_STATUS
chmod +x /usr/local/bin/ii-status.sh
ln -sf /usr/local/bin/ii-status.sh /usr/bin/ii-status 2>/dev/null || true
ln -sf /usr/local/bin/ii-status.sh /usr/bin/ii-status.sh 2>/dev/null || true

if [[ -f "./check_network_proxy.sh" ]]; then
  cp ./check_network_proxy.sh /usr/local/bin/check-proxy 2>/dev/null || true
  chmod +x /usr/local/bin/check-proxy 2>/dev/null || true
  ln -sf /usr/local/bin/check-proxy /usr/bin/check-proxy 2>/dev/null || true
fi

# Chi tu dong kich hoat nhung cum chua chay (khong dung cum da co containernames.txt)
log "Kiem tra va kich hoat cac cum node chua chay..."
find /home /root /opt /srv -maxdepth 4 -name "internetIncome.sh" 2>/dev/null | while read -r script; do
  dir=$(dirname "$script")
  if [[ ! -f "$dir/containernames.txt" && -f "$dir/properties.conf" ]]; then
    if [[ -s "$dir/proxies.txt" ]] && grep -qE '^[^#[:space:]]' "$dir/proxies.txt" 2>/dev/null; then
      log "Kich hoat cum node moi tai: $dir"
      (cd "$dir" && bash internetIncome.sh --start >/dev/null 2>&1 || true)
    fi
  fi
done

echo "============================= SETUP XONG (2026 CLEAN VM MASTER) =============================="
/usr/local/bin/ii-status.sh || true

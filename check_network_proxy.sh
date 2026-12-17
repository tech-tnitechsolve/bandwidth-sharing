#!/usr/bin/env bash
# ==============================================================================
# Script: check_network_proxy.sh (FINAL - 14 HUBS + TRUE CAPACITY + ZERO LAG)
# - Tuong thich VM (Home NAT / Oracle / Proxmox) & VPS (KVM / LXC)
# - 100% Read-Only: Khong apt-get, khong sua file he thong, khong probe Proxy
# - Do chuan 1Gbps+: DL cap 10MB (max 2.5s) & UL 4MB tru handshake (khong nghen)
# ==============================================================================

if [ "$EUID" -ne 0 ]; then
    exec sudo bash "$0" "$@"
fi

renice -n 19 -p $$ >/dev/null 2>&1 || true
command -v ionice >/dev/null 2>&1 && ionice -c3 -p $$ >/dev/null 2>&1 || true

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'; BLUE='\033[0;34m'
PURPLE='\033[0;35m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

command -v curl >/dev/null 2>&1 || { echo -e "${RED}[XX] Thieu lenh curl!${NC}"; exit 1; }

echo -e "\n${CYAN}${BOLD}=========================================================================================================${NC}"
echo -e "${GREEN}${BOLD}       HE THONG DO LUONG DUONG TRUYEN & PROXY MASTER (14 HUBS | VM+VPS | LIVE CONGESTION AUDIT)         ${NC}"
echo -e "${YELLOW}          (Zero-Intervention - Cap 10MB/2.5s Tru Handshake - Do Live Drop/Retrans 2s)                  ${NC}"
echo -e "${CYAN}${BOLD}=========================================================================================================${NC}"

TMP_DIR="/tmp/bench_master_$$"
mkdir -p "$TMP_DIR"
trap 'rm -rf "$TMP_DIR"' EXIT

# 1. MANG GOC, TAI NGUYEN HE THONG & PHAT HIEN VM/VPS
PRIMARY_IFACE=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{print $5; exit}')
[ -z "$PRIMARY_IFACE" ] && PRIMARY_IFACE=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
LOCAL_SRC_IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{print $7; exit}')
[ -z "$LOCAL_SRC_IP" ] && LOCAL_SRC_IP=$(ip -4 addr show dev "$PRIMARY_IFACE" 2>/dev/null | awk '/inet / {print $2}' | cut -d/ -f1 | head -n 1)

PUBLIC_IPV4=$(curl -4 -s --interface "$PRIMARY_IFACE" --max-time 3 https://api.ipify.org 2>/dev/null || \
              curl -4 -s --interface "$PRIMARY_IFACE" --max-time 3 https://icanhazip.com 2>/dev/null | tr -d '\r\n')

IP_INFO=$(curl -4 -s --interface "$PRIMARY_IFACE" --max-time 3 "http://ip-api.com/json/${PUBLIC_IPV4}?fields=country,city,isp,org,countryCode" 2>/dev/null)
ISP_NAME=$(echo "$IP_INFO" | sed -n 's/.*"org":"\([^"]*\)".*/\1/p')
[ -z "$ISP_NAME" ] && ISP_NAME=$(echo "$IP_INFO" | sed -n 's/.*"isp":"\([^"]*\)".*/\1/p')
COUNTRY=$(echo "$IP_INFO" | sed -n 's/.*"country":"\([^"]*\)".*/\1/p')
COUNTRY_CODE=$(echo "$IP_INFO" | sed -n 's/.*"countryCode":"\([^"]*\)".*/\1/p')
CITY=$(echo "$IP_INFO" | sed -n 's/.*"city":"\([^"]*\)".*/\1/p')

VIRT_TYPE=$(systemd-detect-virt 2>/dev/null || echo "unknown")
if [[ -n "$LOCAL_SRC_IP" && -n "$PUBLIC_IPV4" && "$LOCAL_SRC_IP" != "$PUBLIC_IPV4" ]]; then
    NET_ENV="VM / Cloud NAT ($VIRT_TYPE)"
else
    NET_ENV="VPS Public Direct ($VIRT_TYPE)"
fi

BOOT_RETRANS_RATE=$(awk '
  /^Tcp:/ {
    if (!hdr) { for(i=1;i<=NF;i++) c[$i]=i; hdr=1 }
    else {
      out=$(c["OutSegs"])+0; ret=$(c["RetransSegs"])+0;
      if (out>0) printf "%.2f", (ret*100)/out; else print "0.00"
    }
  }' /proc/net/snmp 2>/dev/null)
[ -z "$BOOT_RETRANS_RATE" ] && BOOT_RETRANS_RATE="0.00"

IP_FW=$(sysctl -n net.ipv4.ip_forward 2>/dev/null || echo 0)
IP_FW_STATUS="${RED}Tat (Loi NAT)${NC}"
[ "$IP_FW" -eq 1 ] 2>/dev/null && IP_FW_STATUS="${GREEN}Bat (NAT OK)${NC}"

TCP_CC=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "?")
QDISC=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo "?")
CT_CUR=$(cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null || echo "0")
CT_MAX=$(cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null || echo "1")
CT_PCT=$(awk -v a="$CT_CUR" -v b="$CT_MAX" 'BEGIN{printf "%.1f", (b>0 ? (a*100)/b : 0)}')

read -r PORT_LO PORT_HI < /proc/sys/net/ipv4/ip_local_port_range 2>/dev/null || { PORT_LO=32768; PORT_HI=60999; }
PORT_RANGE=$(( PORT_HI - PORT_LO + 1 ))
TCP_HOST_OPEN=$(awk 'FNR>1 && $4!="0A"{c++} END{print c+0}' /proc/net/tcp /proc/net/tcp6 2>/dev/null)

NIC_SPEED_RAW=$(cat "/sys/class/net/${PRIMARY_IFACE}/speed" 2>/dev/null || echo "")
if [[ "$NIC_SPEED_RAW" =~ ^[0-9]+$ ]] && (( NIC_SPEED_RAW > 0 )); then NIC_SPEED="${NIC_SPEED_RAW} Mbps"; else NIC_SPEED="Virtual (VirtIO)"; fi

DNS_MS=$(curl -4 -s --interface "$PRIMARY_IFACE" -w "%{time_namelookup}" -o /dev/null --max-time 2 http://cloudflare.com/cdn-cgi/trace 2>/dev/null | awk '{printf "%.1f", $1*1000}')
CPU_STAT=$(vmstat 1 2 2>/dev/null | awk '
  NR==2 { for(i=1;i<=NF;i++) col[$i]=i }
  NR==3 { printf "%s %s %s", $(col["id"]), $(col["wa"]), $(col["st"]) }
')
read -r CPU_IDLE CPU_WAIT CPU_STEAL <<< "${CPU_STAT:-0 0 0}"
RAM_TOTAL=$(free -m | awk '/^Mem:/{print $2}')
RAM_USED=$(free -m | awk '/^Mem:/{print $3}')
RAM_AVAIL=$(free -m | awk '/^Mem:/{print $7}')
SWAP_STAT=$(swapon --show=NAME,USED,SIZE --noheadings 2>/dev/null | awk '{printf "%s:%s/%s ", $1, $2, $3}')
LOAD_AVG=$(awk '{print $1, $2, $3}' /proc/loadavg)
PSI_IO=$(awk -F'avg10=' '/^some/{split($2,a," "); print a[1]}' /proc/pressure/io 2>/dev/null || echo "0.00")
PSI_MEM=$(awk -F'avg10=' '/^some/{split($2,a," "); print a[1]}' /proc/pressure/memory 2>/dev/null || echo "0.00")

echo -e "\n${PURPLE}${BOLD}--- [1] THONG TIN MANG GOC, SUC KHOE VM/VPS & KERNEL ---${NC}"
echo -e " ${BOLD}IP WHITELIST (Dashboard Proxy):${NC} ${GREEN}${BOLD}${PUBLIC_IPV4:-Unknown}${NC} | Moi truong: ${CYAN}${NET_ENV}${NC}"
printf "%-26s: %s (Local: %s) | Link: %s\n" "Card mang Outbound" "${PRIMARY_IFACE:-?}" "${LOCAL_SRC_IP:-?}" "$NIC_SPEED"
printf "%-26s: %s (%s, %s)\n" "Nha mang / DataCenter" "${ISP_NAME:-Unknown}" "${CITY:-?}" "${COUNTRY:-?}"
printf "%-26s: %b | TCP=%s/%s | Conntrack=%s/%s (%s%%)\n" "NAT & Congestion Ctrl" "$IP_FW_STATUS" "$TCP_CC" "$QDISC" "$CT_CUR" "$CT_MAX" "$CT_PCT"
printf "%-26s: BootRetrans=%s%% | DNS=%sms | HostPort=%s/%s\n" "Thong so nen tang" "$BOOT_RETRANS_RATE" "${DNS_MS:-?}" "$TCP_HOST_OPEN" "$PORT_RANGE"
printf "%-26s: Load=%s | Idle=%s%% | Wait=%s%% | Steal=%s%% | PSI(io=%s mem=%s)\n" "Tai CPU / IO / Steal" "$LOAD_AVG" "$CPU_IDLE" "$CPU_WAIT" "$CPU_STEAL" "$PSI_IO" "$PSI_MEM"
printf "%-26s: %s/%sMB (Avail %sMB) | Swap: %s\n" "RAM & Swap (ZRAM)" "$RAM_USED" "$RAM_TOTAL" "$RAM_AVAIL" "${SWAP_STAT:-None}"

# 2. DO DO TRE HYBRID 14 HUBS TOAN CAU (ICMP -c 3 + JITTER + TCP FALLBACK)
echo -e "\n${PURPLE}${BOLD}--- [2] DO DO TRE HYBRID 14 HUBS TOAN CAU (ICMP + JITTER + TCP FALLBACK) ---${NC}"
printf "${BOLD}%-28s | %-12s | %-10s | %-12s | %-16s${NC}\n" "Khu vuc Hub Proxy" "Do tre (RTT)" "Jitter" "Giao thuc" "Trang thai"
echo "-------------------------------------------------------------------------------------------"

do_single_hybrid_ping() {
    local idx="$1" region="$2" host="$3" http_target="$4"
    local ping_cmd loss raw_ping raw_mdev avg_ping jit_ping conn_t formatted_ping

    if command -v ping >/dev/null 2>&1; then
        ping_cmd=$(ping -4 -I "$PRIMARY_IFACE" -c 3 -W 1 "$host" 2>/dev/null)
        loss=$(echo "$ping_cmd" | grep -oE '[0-9]+% packet loss' | grep -oE '^[0-9]+')
        if [ -n "$loss" ] && [ "$loss" -lt 100 ]; then
            raw_ping=$(echo "$ping_cmd" | tail -1 | awk -F '/' '{print $5}')
            raw_mdev=$(echo "$ping_cmd" | tail -1 | awk -F '/' '{print $7}' | awk '{print $1}')
            avg_ping=$(awk -v p="$raw_ping" 'BEGIN {printf "%.1f", p+0}' 2>/dev/null)
            jit_ping=$(awk -v j="$raw_mdev" 'BEGIN {printf "%.1f", j+0}' 2>/dev/null)
            printf "%-28s | ${GREEN}%-9s ms${NC} | %-7s ms | %-12s | %b\n" "$region" "$avg_ping" "$jit_ping" "ICMP (${loss}%)" "${GREEN}Mo (Sach)${NC}" > "$TMP_DIR/ping_$idx.txt"
            echo "$avg_ping|$region" >> "$TMP_DIR/rtt_list.txt"
            return
        fi
    fi

    conn_t=$(curl -4 -s --interface "$PRIMARY_IFACE" -w "%{time_connect}" -o /dev/null --max-time 2 "$http_target" 2>/dev/null)
    if awk -v s="${conn_t:-0}" 'BEGIN{exit (s+0>0?0:1)}'; then
        formatted_ping=$(awk -v s="$conn_t" 'BEGIN {printf "%.1f", s * 1000}')
        printf "%-28s | ${CYAN}%-9s ms${NC} | %-10s | %-12s | %b\n" "$region" "$formatted_ping" "-" "TCP/HTTP" "${YELLOW}Vuot chan ICMP${NC}" > "$TMP_DIR/ping_$idx.txt"
        echo "$formatted_ping|$region" >> "$TMP_DIR/rtt_list.txt"
    else
        printf "%-28s | ${RED}%-9s ms${NC} | %-10s | %-12s | %b\n" "$region" "Timeout" "-" "Failed" "${RED}Mat ket noi${NC}" > "$TMP_DIR/ping_$idx.txt"
    fi
}

do_single_hybrid_ping  0 "00. VN (Noi dia - Viet Nam)"  "mirror.bizflycloud.vn"           "http://mirror.bizflycloud.vn/ubuntu/ls-lR.gz" &
do_single_hybrid_ping  1 "01. SG (Singapore)"            "speedtest.sin1.sg.leaseweb.net"  "http://speedtest.sin1.sg.leaseweb.net/10mb.bin" &
do_single_hybrid_ping  2 "02. JP (Japan - Tokyo)"        "speedtest.tyo11.jp.leaseweb.net" "http://speedtest.tyo11.jp.leaseweb.net/10mb.bin" &
do_single_hybrid_ping  3 "03. HK (Hong Kong)"            "speedtest.hkg12.hk.leaseweb.net" "http://speedtest.hkg12.hk.leaseweb.net/10mb.bin" &
do_single_hybrid_ping  4 "04. IN (India - Mumbai)"       "bom-in-ping.vultr.com"           "https://bom-in-ping.vultr.com/vultr.com.100MB.bin" &
do_single_hybrid_ping  5 "05. CN (China - Beijing/TUNA)" "mirrors.tuna.tsinghua.edu.cn"    "https://mirrors.tuna.tsinghua.edu.cn/ubuntu/ls-lR.gz" &
do_single_hybrid_ping  6 "06. US West (San Francisco)"   "speedtest.sfo12.us.leaseweb.net" "http://speedtest.sfo12.us.leaseweb.net/10mb.bin" &
do_single_hybrid_ping  7 "07. US East (New York)"        "speedtest.nyc1.us.leaseweb.net"  "http://speedtest.nyc1.us.leaseweb.net/10mb.bin" &
do_single_hybrid_ping  8 "08. CA (Canada - BHS)"         "bhs.proof.ovh.ca"                "http://bhs.proof.ovh.ca/files/10Mio.dat" &
do_single_hybrid_ping  9 "09. UK (London)"               "speedtest.lon1.uk.leaseweb.net"  "http://speedtest.lon1.uk.leaseweb.net/10mb.bin" &
do_single_hybrid_ping 10 "10. DE (Germany - Frankfurt)"  "speedtest.fra1.de.leaseweb.net"  "http://speedtest.fra1.de.leaseweb.net/10mb.bin" &
do_single_hybrid_ping 11 "11. NL (Netherlands - AMS)"    "speedtest.ams1.nl.leaseweb.net"  "http://speedtest.ams1.nl.leaseweb.net/10mb.bin" &
do_single_hybrid_ping 12 "12. FR (France - Paris/OVH)"   "gra.proof.ovh.net"               "http://gra.proof.ovh.net/files/10Mio.dat" &
do_single_hybrid_ping 13 "13. AU (Australia - Sydney)"   "speedtest.syd12.au.leaseweb.net" "http://speedtest.syd12.au.leaseweb.net/10mb.bin" &
wait

for i in {0..13}; do
    [ -f "$TMP_DIR/ping_$i.txt" ] && cat "$TMP_DIR/ping_$i.txt"
done

# 3. DO BANG THONG CHUAN (CAP 10MB / MAX 2.5s + TRU HANDSHAKE + UPLOAD 4MB)
echo -e "\n${PURPLE}${BOLD}--- [3] DO BANG THONG THUC TE CHUAN (CAP 10MB/2.5s TRU HANDSHAKE + UPLOAD 4MB) ---${NC}"
printf "${BOLD}%-28s | %-16s | %-20s | %-12s${NC}\n" "Vi tri may chu Test" "Toc do" "Ha tang Server" "Trang thai"
echo "--------------------------------------------------------------------------------------"

calc_payload_mbps() {
    local sz="$1" t_tot="$2" t_pre="$3" spd="$4"
    awk -v sz="$sz" -v tt="$t_tot" -v tp="$t_pre" -v sp="$spd" '
      BEGIN {
        dt = tt - tp;
        if (sz > 0 && dt > 0.02) printf "%.2f", (sz * 8) / (dt * 1000000);
        else printf "%.2f", (sp * 8) / 1000000;
      }'
}

run_direct_speedtest() {
    local target_name="$1" primary_url="$2" backup_url="$3" dc_name="$4" tag="$5"
    local raw sz code tt tst spd dl_mbps

    raw=$(curl -4 -sL --interface "$PRIMARY_IFACE" -r 0-10485759 -w "%{size_download} %{http_code} %{time_total} %{time_starttransfer} %{speed_download}" -o /dev/null --max-time 2.5 "$primary_url" 2>/dev/null)
    read -r sz code tt tst spd <<< "$raw"

    if [[ "$code" != "200" && "$code" != "206" ]] || ! awk -v b="${sz:-0}" 'BEGIN{exit (b+0>0?0:1)}'; then
        raw=$(curl -4 -sL --interface "$PRIMARY_IFACE" -r 0-10485759 -w "%{size_download} %{http_code} %{time_total} %{time_starttransfer} %{speed_download}" -o /dev/null --max-time 2.5 "$backup_url" 2>/dev/null)
        read -r sz code tt tst spd <<< "$raw"
    fi

    if [[ "$code" == "200" || "$code" == "206" ]] && awk -v b="${sz:-0}" 'BEGIN{exit (b+0>0?0:1)}'; then
        dl_mbps=$(calc_payload_mbps "${sz:-0}" "${tt:-0}" "${tst:-0}" "${spd:-0}")
        printf "%-28s | ${GREEN}%-11s Mbps${NC} | %-20s | ${GREEN}%s${NC}\n" "$target_name" "$dl_mbps" "$dc_name" "OK ($code)"
        echo "$dl_mbps|$target_name" >> "$TMP_DIR/dl_list.txt"
        [ "$tag" == "vn" ] && echo "$dl_mbps" > "$TMP_DIR/dl_vn.txt"
    else
        printf "%-28s | ${RED}%-11s Mbps${NC} | %-20s | ${RED}%s${NC}\n" "$target_name" "0.00" "$dc_name" "Loi HTTP ${code:-000}"
    fi
    sleep 0.35
}

run_direct_speedtest "00. VN (Noi dia - Viet Nam)"  "http://mirror.bizflycloud.vn/ubuntu/ls-lR.gz"           "http://mirrors.viettelidc.com.vn/ubuntu/ls-lR.gz"      "BizFly / Viettel"     "vn"
run_direct_speedtest "01. SG (Singapore)"            "http://speedtest.sin1.sg.leaseweb.net/10mb.bin"         "http://sin-speed.hetzner.com/100MB.bin"                "Leaseweb SG / Hetzner" "intl"
run_direct_speedtest "02. JP (Japan - Tokyo)"        "http://speedtest.tyo11.jp.leaseweb.net/10mb.bin"        "https://hnd-jp-ping.vultr.com/vultr.com.100MB.bin"     "Leaseweb TYO / Vultr"  "intl"
run_direct_speedtest "03. HK (Hong Kong)"            "http://speedtest.hkg12.hk.leaseweb.net/10mb.bin"        "http://hkg.download.datapacket.com/100mb.bin"          "Leaseweb HKG / CDN77"  "intl"
run_direct_speedtest "04. IN (India - Mumbai)"       "https://bom-in-ping.vultr.com/vultr.com.100MB.bin"     "https://del-in-ping.vultr.com/vultr.com.100MB.bin"     "Vultr Mumbai / Delhi"  "intl"
run_direct_speedtest "05. CN (China - Beijing/TUNA)" "https://mirrors.tuna.tsinghua.edu.cn/ubuntu/ls-lR.gz"  "https://mirrors.aliyun.com/ubuntu/ls-lR.gz"            "TUNA Beijing / Aliyun" "intl"
run_direct_speedtest "06. US West (San Francisco)"   "http://speedtest.sfo12.us.leaseweb.net/10mb.bin"        "http://speedtest.lax12.us.leaseweb.net/10mb.bin"       "Leaseweb SFO / LAX"    "intl"
run_direct_speedtest "07. US East (New York)"        "http://speedtest.nyc1.us.leaseweb.net/10mb.bin"        "http://speedtest.wdc2.us.leaseweb.net/10mb.bin"        "Leaseweb NYC / WDC"    "intl"
run_direct_speedtest "08. CA (Canada - BHS)"         "http://bhs.proof.ovh.ca/files/10Mio.dat"               "http://speedtest.chi11.us.leaseweb.net/10mb.bin"       "OVH CA / Leaseweb"     "intl"
run_direct_speedtest "09. UK (London)"               "http://speedtest.lon1.uk.leaseweb.net/10mb.bin"         "http://speedtest.lon12.uk.leaseweb.net/10mb.bin"       "Leaseweb London"       "intl"
run_direct_speedtest "10. DE (Germany - Frankfurt)"  "http://speedtest.fra1.de.leaseweb.net/10mb.bin"         "https://fsn1-speed.hetzner.com/100MB.bin"              "Leaseweb DE / Hetzner" "intl"
run_direct_speedtest "11. NL (Netherlands - AMS)"    "http://speedtest.ams1.nl.leaseweb.net/10mb.bin"         "http://speedtest.ams2.nl.leaseweb.net/10mb.bin"        "Leaseweb NL"           "intl"
run_direct_speedtest "12. FR (France - Paris/OVH)"   "http://gra.proof.ovh.net/files/10Mio.dat"              "http://fr.archive.ubuntu.com/ubuntu/ls-lR.gz"          "OVH FR / Ubuntu FR"    "intl"
run_direct_speedtest "13. AU (Australia - Sydney)"   "http://speedtest.syd12.au.leaseweb.net/10mb.bin"        "https://speed.cloudflare.com/__down?bytes=10000000"    "Leaseweb AU / CF"      "intl"

UP_MBPS="0.00"
UP_RAW=$(dd if=/dev/zero bs=65536 count=64 status=none 2>/dev/null | curl -4 -s --interface "$PRIMARY_IFACE" --data-binary @- -w "%{size_upload} %{http_code} %{time_total} %{time_pretransfer} %{speed_upload}" -o /dev/null --max-time 3 https://speed.cloudflare.com/__up 2>/dev/null)
read -r u_sz u_code u_tt u_tp u_spd <<< "$UP_RAW"
if [[ "$u_code" == "200" ]] && awk -v b="${u_sz:-0}" 'BEGIN{exit (b+0>0?0:1)}'; then
    UP_MBPS=$(calc_payload_mbps "${u_sz:-0}" "${u_tt:-0}" "${u_tp:-0}" "${u_spd:-0}")
    printf "%-28s | ${CYAN}%-11s Mbps${NC} | %-20s | ${GREEN}%s${NC}\n" "UPLOAD (Cloudflare PoP)" "$UP_MBPS" "Anycast Edge (4MB)" "OK ($u_code)"
else
    printf "%-28s | ${YELLOW}%-11s Mbps${NC} | %-20s | ${YELLOW}%s${NC}\n" "UPLOAD (Cloudflare PoP)" "0.00" "Anycast Edge (4MB)" "HTTP ${u_code:-000}"
fi

# 4. DO LUU LUONG CONTAINER & LIVE DELTA KERNEL TRONG 2 GIAY (100% PASSIVE)
echo -e "\n${PURPLE}${BOLD}--- [4] DO DU LIEU CONTAINER, TUNNEL KERNEL & LIVE CONGESTION DELTA (2s) ---${NC}"

declare -A CTR_TO_FOLDER CTR_APP_ORD FOLDER_PROXIES_COUNT FOLDER_PROXY_BY_IDX
while IFS= read -r cn_file; do
    f_dir="$(dirname "$cn_file")"; f_name="$(basename "$f_dir")"; app_idx=0
    while IFS= read -r cname || [ -n "$cname" ]; do
        cname_clean=$(echo "$cname" | tr -d '\r[:space:]')
        [ -n "$cname_clean" ] || continue
        CTR_TO_FOLDER["$cname_clean"]="$f_name"
        if [[ ! "$cname_clean" =~ ^(tun|gluetun|dind) ]]; then
            CTR_APP_ORD["$cname_clean"]="$app_idx"; ((app_idx++))
        fi
    done < "$cn_file"

    for pfile in "$f_dir/proxies.txt" "$f_dir/proxy.txt" "$f_dir/socks5.txt" "$f_dir/http.txt" "$f_dir/vpns.txt"; do
        if [ -f "$pfile" ]; then
            p_idx=0
            while IFS= read -r p_line || [ -n "$p_line" ]; do
                p_line_clean=$(echo "$p_line" | sed 's/\r$//;s/^[[:space:]]*//;s/[[:space:]]*$//')
                [[ -z "$p_line_clean" || "$p_line_clean" == \#* ]] && continue
                FOLDER_PROXY_BY_IDX["$f_name,$p_idx"]="$p_line_clean"; ((p_idx++))
            done < "$pfile"
            FOLDER_PROXIES_COUNT["$f_name"]="$p_idx"; break
        fi
    done
done < <(find /root /home /opt /srv -maxdepth 4 -name containernames.txt -type f 2>/dev/null)

read_proc_net_dev() {
    local pid="$1" has_tun=0 eth_rx=0 eth_tx=0 fb_rx=0 fb_tx=0 ifname rest r_b t_b
    RET_RX=0; RET_TX=0
    [ -z "$pid" ] || [ ! -r "/proc/$pid/net/dev" ] && return
    while IFS=": " read -r ifname rest; do
        [[ "$ifname" == "lo" || "$ifname" == Inter* || "$ifname" == face* ]] && continue
        if [[ "$ifname" =~ ^(tun0|tap0)$ ]]; then
            read -r r_b _ _ _ _ _ _ _ t_b _ <<< "$rest"
            RET_RX=$(( RET_RX + r_b )); RET_TX=$(( RET_TX + t_b )); has_tun=1
        elif [ "$ifname" == "eth0" ]; then
            read -r r_b _ _ _ _ _ _ _ t_b _ <<< "$rest"
            eth_rx=$r_b; eth_tx=$t_b
        else
            read -r r_b _ _ _ _ _ _ _ t_b _ <<< "$rest"
            fb_rx=$(( fb_rx + r_b )); fb_tx=$(( fb_tx + t_b ))
        fi
    done < "/proc/$pid/net/dev" 2>/dev/null
    if [ "$has_tun" -eq 0 ]; then
        if (( eth_rx > 0 || eth_tx > 0 )); then RET_RX=$eth_rx; RET_TX=$eth_tx; else RET_RX=$fb_rx; RET_TX=$fb_tx; fi
    fi
}

count_estab_non_loopback() {
    local pid="$1"
    RET_CONNS=0
    [ -z "$pid" ] && return
    RET_CONNS=$(awk 'FNR>1 && $4=="01" && $3 !~ /^(0100007F|00000000000000000000000001000000|0000000000000000FFFF00000100007F):/ {c++} END{print c+0}' "/proc/$pid/net/tcp" "/proc/$pid/net/tcp6" 2>/dev/null)
}

format_bytes() {
    local sum_b="$1"
    local mb_int=$(( sum_b / 1048576 )) mb_dec=$(( (sum_b % 1048576) * 10 / 1048576 ))
    if [ "$sum_b" -ge 1073741824 ]; then
        RET_FORMAT_STR="$(( sum_b / 1073741824 )).$(( (sum_b % 1073741824) * 10 / 1073741824 )) GB"
    else
        RET_FORMAT_STR="${mb_int}.${mb_dec} MB"
    fi
}

format_speed_kbs() {
    local diff_b="$1"
    RET_SPEED_STR="$(( (diff_b / 2) / 1024 )).$(( ((diff_b / 2) % 1024) * 10 / 1024 ))"
}

get_fast_proxy() {
    local cname="$1" fname="$2" cpid="$3" parent_cpid="$4" p_res="" target_p raw_cmd total_p idx
    for target_p in "$parent_cpid" "$cpid"; do
        if [ -n "$target_p" ] && [ -r "/proc/$target_p/cmdline" ]; then
            raw_cmd=$(tr '\0' ' ' < "/proc/$target_p/cmdline" 2>/dev/null)
            if [[ "$raw_cmd" =~ (socks5|socks4|http|https)://[^[:space:]\"\']+ ]]; then
                p_res="${BASH_REMATCH[0]}"; break
            fi
        fi
    done
    total_p="${FOLDER_PROXIES_COUNT["$fname"]:-0}"
    if [ "$total_p" -eq 1 ]; then
        p_res="${FOLDER_PROXY_BY_IDX["$fname,0"]:-$p_res}"
    elif [ "$total_p" -gt 1 ]; then
        if [ -n "$p_res" ]; then
            for (( idx=0; idx<total_p; idx++ )); do
                local cand="${FOLDER_PROXY_BY_IDX["$fname,$idx"]:-}"
                local cand_hp="${cand#*://}"; cand_hp="${cand_hp#*@}"; cand_hp="${cand_hp%%/*}"
                if [ -n "$cand_hp" ] && [[ "$p_res" == *"$cand_hp"* ]]; then p_res="$cand"; break; fi
            done
        elif [ -n "${CTR_APP_ORD[$cname]:-}" ]; then
            idx=$(( CTR_APP_ORD["$cname"] % total_p ))
            p_res="${FOLDER_PROXY_BY_IDX["$fname,$idx"]:-}"
        fi
    fi
    [ -z "$p_res" ] && p_res="Direct / Unknown"
    echo "$p_res"
}

sample_kernel_counters() {
    local rx tx rxd txd tout tret snd sns
    read -r rx tx rxd txd < <(awk -v dev="${PRIMARY_IFACE}:" '$1==dev {print $2+0, $10+0, $5+0, $13+0}' /proc/net/dev 2>/dev/null || echo "0 0 0 0")
    read -r tout tret < <(awk '
      /^Tcp:/ {
        if (!hdr) { for(i=1;i<=NF;i++) c[$i]=i; hdr=1 }
        else { print $(c["OutSegs"])+0, $(c["RetransSegs"])+0 }
      }' /proc/net/snmp 2>/dev/null || echo "0 0")
    read -r snd sns < <(awk '
      function h2d(s, i,c,v,k) { s=tolower(s); v=0; for(i=1;i<=length(s);i++){k=index("0123456789abcdef",substr(s,i,1))-1; if(k>=0)v=v*16+k}; return v }
      { d+=h2d($2); q+=h2d($3) } END{ printf "%.0f %.0f", d, q }' /proc/net/softnet_stat 2>/dev/null || echo "0 0")
    echo "$rx $tx $rxd $txd $tout $tret $snd $sns"
}

ACTIVE_CNT=0; IDLE_CNT=0; DEAD_NODES_LIST=()
read -r K1_RX K1_TX K1_RXD K1_TXD K1_OUT K1_RET K1_SND K1_SNS < <(sample_kernel_counters)

if ! command -v docker &>/dev/null || ! systemctl is-active --quiet docker 2>/dev/null; then
    sleep 2
    echo -e "${YELLOW}[!] Docker chua duoc cai dat hoac chua chay.${NC}"
else
    CONTAINERS=$(timeout 10 docker ps -q --no-trunc 2>/dev/null || true)
    if [ -z "$CONTAINERS" ]; then
        sleep 2
        echo -e "${YELLOW}[!] Khong co Container Docker nao dang chay.${NC}"
    else
        echo -e "${YELLOW}[*] Dang do dong loat trong 2 giay (Passive /proc)...${NC}\n"
        printf "${BOLD}%-22s | %-24s | %-12s | %-12s | %-11s | %-10s${NC}\n" \
            "Container" "Thu Muc / Cluster" "Live RX" "Live TX" "Tong Data" "ESTAB"
        echo "------------------------------------------------------------------------------------------------------------"

        declare -A C_PIDS C_NAMES C_RX1 C_TX1 C_TOTAL_FORMAT C_FOLDERS C_IS_TUN_GATEWAY C_PARENT_REF NAME_TO_PID ID_TO_PID
        while IFS="|" read -r c_id c_pid c_name c_netmode; do
            [ -z "$c_id" ] && continue
            c_name="${c_name#/}"
            if [ -n "$c_pid" ] && [ "$c_pid" -gt 0 ] 2>/dev/null && [ -d "/proc/$c_pid/net" ]; then
                C_PIDS["$c_id"]="$c_pid"; C_NAMES["$c_id"]="$c_name"
                NAME_TO_PID["$c_name"]="$c_pid"; ID_TO_PID["$c_id"]="$c_pid"
                C_FOLDERS["$c_id"]="${CTR_TO_FOLDER[$c_name]:-Unknown}"
                if [[ "$c_netmode" == container:* ]]; then
                    p_ref="${c_netmode#container:}"
                    C_IS_TUN_GATEWAY["$p_ref"]=1; C_PARENT_REF["$c_id"]="$p_ref"
                fi
                read_proc_net_dev "$c_pid"
                C_RX1["$c_id"]=$RET_RX; C_TX1["$c_id"]=$RET_TX
                format_bytes $(( RET_RX + RET_TX ))
                C_TOTAL_FORMAT["$c_id"]="$RET_FORMAT_STR"
            fi
        done < <(echo "$CONTAINERS" | xargs -r -n 100 timeout 15 docker inspect --format '{{.Id}}|{{.State.Pid}}|{{.Name}}|{{.HostConfig.NetworkMode}}' 2>/dev/null)

        sleep 2
        for CID in "${!C_PIDS[@]}"; do
            cname="${C_NAMES[$CID]}"
            if [ -n "${C_IS_TUN_GATEWAY[$cname]:-}" ] || [ -n "${C_IS_TUN_GATEWAY[$CID]:-}" ]; then continue; fi
            CPID="${C_PIDS[$CID]}"
            read_proc_net_dev "$CPID"
            DIFF_RX=$(( RET_RX - C_RX1["$CID"] )); [ "$DIFF_RX" -lt 0 ] && DIFF_RX=0
            DIFF_TX=$(( RET_TX - C_TX1["$CID"] )); [ "$DIFF_TX" -lt 0 ] && DIFF_TX=0
            format_speed_kbs "$DIFF_RX"; RX_KBS="$RET_SPEED_STR"
            format_speed_kbs "$DIFF_TX"; TX_KBS="$RET_SPEED_STR"
            count_estab_non_loopback "$CPID"; CONNS=$RET_CONNS
            TOTAL_STR="${C_TOTAL_FORMAT[$CID]}"; FOLDER_STR="${C_FOLDERS[$CID]}"

            printf "%-22s | %-24s | ${CYAN}%-8s KB/s${NC} | ${GREEN}%-8s KB/s${NC} | ${YELLOW}%-10s${NC} | %s conns\n" \
                "${cname:0:21}" "${FOLDER_STR:0:23}" "$RX_KBS" "$TX_KBS" "$TOTAL_STR" "$CONNS"

            if [ "$CONNS" -eq 0 ] && [ "$DIFF_RX" -le 204 ] && [ "$DIFF_TX" -le 614 ]; then
                p_ref="${C_PARENT_REF[$CID]:-}"
                PARENT_PID=""
                [ -n "$p_ref" ] && PARENT_PID="${NAME_TO_PID[$p_ref]:-${ID_TO_PID[$p_ref]:-}}"
                CTR_PROXY=$(get_fast_proxy "$cname" "$FOLDER_STR" "$CPID" "$PARENT_PID")
                if [[ "$cname" =~ ^(tun|gluetun) ]]; then
                    DEAD_NODES_LIST+=("${cname} (NoApp)|$FOLDER_STR|$CTR_PROXY|$TOTAL_STR")
                else
                    DEAD_NODES_LIST+=("$cname|$FOLDER_STR|$CTR_PROXY|$TOTAL_STR")
                fi
            elif [ "$DIFF_RX" -gt 204 ] || [ "$DIFF_TX" -gt 614 ]; then
                ((ACTIVE_CNT++))
            else
                ((IDLE_CNT++))
            fi
        done
    fi
fi

read -r K2_RX K2_TX K2_RXD K2_TXD K2_OUT K2_RET K2_SND K2_SNS < <(sample_kernel_counters)
LIVE_IF_RX=$(awk -v a="$K1_RX" -v b="$K2_RX" 'BEGIN{printf "%.2f", (b>a ? (b-a)*8/2000000 : 0)}')
LIVE_IF_TX=$(awk -v a="$K1_TX" -v b="$K2_TX" 'BEGIN{printf "%.2f", (b>a ? (b-a)*8/2000000 : 0)}')
LIVE_RXD_S=$(awk -v a="$K1_RXD" -v b="$K2_RXD" 'BEGIN{printf "%.1f", (b>=a ? (b-a)/2 : 0)}')
LIVE_TXD_S=$(awk -v a="$K1_TXD" -v b="$K2_TXD" 'BEGIN{printf "%.1f", (b>=a ? (b-a)/2 : 0)}')
LIVE_SND_S=$(awk -v a="$K1_SND" -v b="$K2_SND" 'BEGIN{printf "%.1f", (b>=a ? (b-a)/2 : 0)}')
LIVE_SNS_S=$(awk -v a="$K1_SNS" -v b="$K2_SNS" 'BEGIN{printf "%.1f", (b>=a ? (b-a)/2 : 0)}')
LIVE_RET_PCT=$(awk -v o1="$K1_OUT" -v o2="$K2_OUT" -v r1="$K1_RET" -v r2="$K2_RET" 'BEGIN{do_=o2-o1; dr=r2-r1; if(do_>0 && dr>=0) printf "%.2f", (dr*100)/do_; else print "0.00"}')

# 5. TONG KET & CHAM DIEM SUC KHOE DUONG TRUYEN CHUAN XAC
echo -e "\n${PURPLE}${BOLD}--- [5] CHI SO LIVE TRONG 2 GIAY & TRANG THAI NODE ---${NC}"
echo -e " ${BOLD}Luu luong Live (${PRIMARY_IFACE}):${NC} ${CYAN}IN = ${LIVE_IF_RX} Mbps${NC} | ${GREEN}OUT = ${LIVE_IF_TX} Mbps${NC} | Live TCP Retrans = ${LIVE_RET_PCT}%"
echo -e " ${BOLD}Live Kernel Drop/s  :${NC} NIC(rx_drop=${LIVE_RXD_S}/s tx_drop=${LIVE_TXD_S}/s) | Softnet(drop=${LIVE_SND_S}/s squeeze=${LIVE_SNS_S}/s)"
echo -e " ${GREEN}Dang truyen (Active):${NC} $ACTIVE_CNT | ${CYAN}Cho task (Idle ESTAB > 0):${NC} $IDLE_CNT | ${RED}Mat ket noi (0_ESTAB):${NC} ${#DEAD_NODES_LIST[@]}"

if [ ${#DEAD_NODES_LIST[@]} -gt 0 ]; then
    echo -e "\n 🔴 ${RED}${BOLD}CAC NODE BI 0_ESTAB (HOAC TUN CHAY LE KHONG CO APP CON):${NC}"
    printf "${BOLD}%-26s | %-24s | %-54s | %-10s${NC}\n" "Container" "Thu Muc Cluster" "Dong Proxy" "Da Cay"
    echo "----------------------------------------------------------------------------------------------------------------------------"
    for item in "${DEAD_NODES_LIST[@]}"; do
        IFS="|" read -r d_name d_folder d_proxy d_total <<< "$item"
        printf "%-26s | ${CYAN}%-24s${NC} | ${YELLOW}%-54s${NC} | ${RED}%-10s${NC}\n" "${d_name:0:25}" "${d_folder:0:23}" "$d_proxy" "$d_total"
    done
fi

echo -e "\n${PURPLE}${BOLD}--- [6] DANH GIA CHUAN XAC KHA NANG CHAY PROXY & KHUYEN NGHI HUB ---${NC}"
ISSUES=0
if awk -v w="$CPU_WAIT" -v s="$CPU_STEAL" -v r="$RAM_AVAIL" 'BEGIN{exit (w+0>10 || s+0>15 || r+0<300 ? 0 : 1)}'; then
    echo -e "  ${YELLOW}[CANH BAO]${NC} Tai nguyen Host cang: Wait=${CPU_WAIT}% Steal=${CPU_STEAL}% AvailRAM=${RAM_AVAIL}MB"
    ((ISSUES++))
else
    echo -e "  ${GREEN}[OK]${NC}       Host khoe (Idle=${CPU_IDLE}%, Wait=${CPU_WAIT}%, Steal=${CPU_STEAL}%, AvailRAM=${RAM_AVAIL}MB)"
fi

if awk -v rt="$LIVE_RET_PCT" -v td="$LIVE_TXD_S" -v sd="$LIVE_SND_S" 'BEGIN{exit (rt+0>3.0 || td+0>5 || sd+0>5 ? 0 : 1)}'; then
    echo -e "  ${RED}[NGHEN]${NC}    Dang rot goi / gui lai cao: LiveRetrans=${LIVE_RET_PCT}%, tx_drop=${LIVE_TXD_S}/s, softnet_drop=${LIVE_SND_S}/s"
    ((ISSUES++))
else
    echo -e "  ${GREEN}[OK]${NC}       Duong truyen Live muot (LiveRetrans=${LIVE_RET_PCT}%, tx_drop=${LIVE_TXD_S}/s, softnet_drop=${LIVE_SND_S}/s, squeeze=${LIVE_SNS_S}/s)"
fi

if awk -v u="$UP_MBPS" -v cur="$LIVE_IF_TX" 'BEGIN{exit (u+0>0 && cur+0 > u*0.75 ? 0 : 1)}'; then
    echo -e "  ${YELLOW}[CANH BAO]${NC} Bang thong Upload sap bao hoa: Dang dung ${LIVE_IF_TX} / ${UP_MBPS} Mbps (>75%)"
    ((ISSUES++))
else
    echo -e "  ${GREEN}[OK]${NC}       Bang thong con du rong: Dang chay OUT ${LIVE_IF_TX} Mbps / Upload Edge ${UP_MBPS} Mbps"
fi

if [ "$IP_FW" -ne 1 ] 2>/dev/null || awk -v c="$CT_PCT" -v d="${DNS_MS:-0}" 'BEGIN{exit (c+0>75 || d+0>200 ? 0 : 1)}'; then
    echo -e "  ${YELLOW}[CANH BAO]${NC} Kiem tra Kernel NAT/DNS: ip_forward=${IP_FW}, Conntrack=${CT_PCT}%, DNS=${DNS_MS}ms"
    ((ISSUES++))
else
    echo -e "  ${GREEN}[OK]${NC}       Kernel NAT/DNS chuan (ip_forward=1, Conntrack=${CT_PCT}%, DNS=${DNS_MS}ms, BBR=${TCP_CC}/${QDISC})"
fi

if (( ${#DEAD_NODES_LIST[@]} > 0 )); then
    echo -e "  ${YELLOW}[CANH BAO]${NC} Co ${#DEAD_NODES_LIST[@]} node bi 0_ESTAB (hoac TUN khong co App con - xem muc [5])"
else
    echo -e "  ${GREEN}[OK]${NC}       100% Container dang thong ket noi ESTAB ($ACTIVE_CNT Active + $IDLE_CNT Idle)"
fi

if [ -s "$TMP_DIR/rtt_list.txt" ]; then
    TOP_PING=$(sort -t'|' -k1,1n "$TMP_DIR/rtt_list.txt" | head -n 3 | awk -F'|' '{printf "%s (%sms) | ", $2, $1}')
    echo -e "  ${CYAN}[TOP PING]${NC} ${TOP_PING% | }"
fi
if [ -s "$TMP_DIR/dl_list.txt" ]; then
    TOP_DL=$(sort -t'|' -k1,1nr "$TMP_DIR/dl_list.txt" | head -n 3 | awk -F'|' '{printf "%s (%s Mbps) | ", $2, $1}')
    echo -e "  ${CYAN}[TOP SPEED]${NC} ${TOP_DL% | }"
fi

if (( ISSUES == 0 && ${#DEAD_NODES_LIST[@]} == 0 )); then
    echo -e "\n  >>> ${GREEN}${BOLD}KET LUAN: [DAT CHUAN 100%] VM/VPS THONG SUOT, KHONG NGHEN, SAN SANG CHAY INCOME TOI DA!${NC}"
else
    echo -e "\n  >>> ${YELLOW}${BOLD}KET LUAN: [CAN CHU Y] Xem cac dong [CANH BAO] / [NGHEN] o tren de xu ly dung diem.${NC}"
fi

echo -e "\n${CYAN}=========================================================================================================${NC}\n"

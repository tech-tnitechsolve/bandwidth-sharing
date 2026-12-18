#!/usr/bin/env bash
################################################################################
# Tên file   : fix_bandwidth.sh (V2.1 - Hardened Single-Folder Edition)
# Mục đích   : Tự kiểm tra & đánh thức chuẩn xác node lỗi trong ĐÚNG 1 folder
# Đặc tính   :
#   - Cô lập 100% trong thư mục hiện tại (containernames.txt)
#   - Tự cứu cả TUN bị treo DNS / mất tun0 / lệch netns (TUN -> sleep 3 -> APP)
#   - Bảo vệ Trust Account: Mặc định KHÔNG tự restart nhóm app nhạy cảm
#   - Check Proxy song song trước khi cứu (IP-Auth chỉ check TCP port)
#   - Chạy nhẹ (renice 19, đọc /proc trực tiếp), mọi lệnh Docker đều có timeout
################################################################################
set -o pipefail

if [ "$EUID" -ne 0 ]; then
  exec sudo bash "$0" "$@"
fi

renice -n 19 -p $$ >/dev/null 2>&1 || true
command -v ionice >/dev/null 2>&1 && ionice -c3 -p $$ >/dev/null 2>&1 || true

C_G='\033[0;32m'; C_Y='\033[0;33m'; C_B='\033[0;34m'; C_R='\033[0;31m'; C_C='\033[0;36m'; C_0='\033[0m'

FORCE_RESTART=0
FIX_SENSITIVE=0
COOLDOWN_SEC=300
WAIT_VERIFY_SEC=20

for arg in "$@"; do
  case "$arg" in
    --force)         FORCE_RESTART=1 ;;
    --fix-sensitive) FIX_SENSITIVE=1 ;;
    -h|--help)
      echo "Cach dung: sudo bash $0 [--force] [--fix-sensitive]"
      echo "  --force          Bo qua cooldown 300s chong spam restart"
      echo "  --fix-sensitive  Cho phep tac dong ca app nhay cam (mac dinh BO QUA de giu Trust)"
      exit 0 ;;
  esac
done

if [ ! -f "containernames.txt" ]; then
  echo -e "${C_R}[LỖI] Không tìm thấy file containernames.txt trong thư mục này!${C_0}"
  echo -e "${C_Y}Hãy đặt fix_bandwidth.sh cùng thư mục với internetIncome.sh.${C_0}"
  exit 1
fi

if ! timeout 10 docker info >/dev/null 2>&1; then
  echo -e "${C_R}[LỖI] Không thể kết nối Docker daemon.${C_0}"
  exit 1
fi

if [ -f "process.pid" ]; then
  II_PID=$(cat "process.pid" 2>/dev/null || true)
  if [[ -n "$II_PID" ]] && kill -0 "$II_PID" 2>/dev/null; then
    echo -e "${C_Y}[BỎ QUA] internetIncome.sh (PID $II_PID) đang thao tác trong thư mục này. Thoát an toàn.${C_0}"
    exit 0
  fi
fi

LOCK_HASH=$(printf '%s' "$PWD" | md5sum 2>/dev/null | awk '{print $1}' || echo "default")
exec 9>"/tmp/ii-fix-bandwidth-${LOCK_HASH}.lock"
if ! flock -n 9; then
  echo -e "${C_Y}[BỎ QUA] Đang có một phiên fix_bandwidth.sh khác chạy tại thư mục này.${C_0}"
  exit 0
fi

STATE_DIR="/var/lib/ii-fix-bandwidth"
mkdir -p "$STATE_DIR" 2>/dev/null || true
find "$STATE_DIR" -name '*.last' -mtime +2 -delete 2>/dev/null || true

is_infra_container() {
  local name="$1" img="$2"
  case "${name,,}" in
    tun*|gluetun*|hev*|tun2proxy*|dind*|adnadedind*|internetincomewatchtower*) return 0 ;;
  esac
  case "${img,,}" in
    *tun2proxy*|*tun2socks*|*hev-socks5-tunnel*|*gluetun*|*docker:cli*|*watchtower*) return 0 ;;
  esac
  return 1
}

is_sensitive_app() {
  local name="$1" img="${2:-}"
  case "${name,,}${img,,}" in
    *honey*|*pawns*|*packetstream*|*packetshare*|*earnfm*|*earnapp*|*depinext*|*ebesucher*|*adnade*|*grass*|*gradient*|*nodepay*|*dawn*|*titan*|*uprock*|*customchrome*|*customfirefox*|*repocket*|*wipter*)
      return 0 ;;
  esac
  return 1
}

is_heavy_app() {
  case "${1,,}" in
    ebesucher*|adnade*|depinext*|uprock*|customchrome*|customfirefox*) return 0 ;;
  esac
  return 1
}

is_udp_app() {
  case "${1,,}" in
    myst*|urnetwork*) return 0 ;;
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

in_flapguard_cooldown() {
  local f="/var/lib/ii-flapguard/${1}.state"
  [ -f "$f" ] || return 1
  local _rc _t stopped_at
  read -r _rc _t stopped_at < "$f" 2>/dev/null || return 1
  [ "${stopped_at:-0}" -gt 0 ] 2>/dev/null
}

in_recent_fix_cooldown() {
  [ "$FORCE_RESTART" -eq 1 ] && return 1
  local f="$STATE_DIR/${1}.last"
  [ -f "$f" ] || return 1
  local last_ts elapsed
  last_ts=$(cat "$f" 2>/dev/null || echo 0)
  elapsed=$(( NOW - last_ts ))
  [ "$elapsed" -ge 0 ] && [ "$elapsed" -lt "$COOLDOWN_SEC" ]
}

count_netns_estab() {
  local pid="${1:-0}" files=()
  (( pid > 0 )) || { echo 0; return; }
  [ -r "/proc/${pid}/net/tcp" ] && files+=("/proc/${pid}/net/tcp")
  [ -r "/proc/${pid}/net/tcp6" ] && files+=("/proc/${pid}/net/tcp6")
  (( ${#files[@]} == 0 )) && { echo 0; return; }
  awk 'FNR>1 && $4=="01" && $3 !~ /^(0100007F|00000000000000000000000001000000|0000000000000000FFFF00000100007F):/ {c++} END{print c+0}' "${files[@]}" 2>/dev/null || echo 0
}

count_worker_estab() {
  local w="$1" pid="$2" pt="${3:-}"
  local ns_cnt
  ns_cnt=$(count_netns_estab "$pid")
  if (( ns_cnt == 0 )) || [[ -z "$pt" ]] || (( ${TUN_APP_CNT[$pt]:-1} <= 1 )); then
    echo "$ns_cnt"
    return
  fi
  if ! command -v ss >/dev/null 2>&1 || ! command -v nsenter >/dev/null 2>&1; then
    echo "$ns_cnt"; return
  fi
  local c_pids pid_group ss_out cnt
  c_pids=$(timeout 5 docker top "$w" -eo pid 2>/dev/null | awk 'NR>1 && $1 ~ /^[0-9]+$/ {print $1}' || true)
  [ -z "$c_pids" ] && { echo "$ns_cnt"; return; }
  pid_group=$(printf '%s\n' "$c_pids" | paste -sd'|' -)
  ss_out=$(timeout 5 nsenter -t "$pid" -n ss -tunap 2>/dev/null | awk '$2 == "ESTAB"' || true)
  [ -z "$ss_out" ] && { echo 0; return; }
  cnt=$(printf '%s\n' "$ss_out" | grep -cE "pid=(${pid_group})([^0-9]|$)" || true)
  cnt=${cnt//[^0-9]/}
  echo "${cnt:-0}"
}

smart_restart_one() {
  local mode="$1" name="$2" cid="${C_ID[$2]:-}" pid="${C_PID[$2]:-0}"
  if [[ "$mode" == "start" ]]; then
    if ! timeout 15 docker start "$name" >/dev/null 2>&1; then
      [[ ${#cid} -eq 64 ]] && pkill -9 -f "containerd-shim.*${cid}" 2>/dev/null || true
      sleep 2
      timeout 15 docker start "$name" >/dev/null 2>&1 || true
    fi
    return 0
  fi
  if (( pid > 0 )) && is_pid_wedged "$pid"; then
    [[ ${#cid} -eq 64 ]] && pkill -9 -f "containerd-shim.*${cid}" 2>/dev/null || true
    sleep 2
    timeout 15 docker start "$name" >/dev/null 2>&1 || timeout 15 docker restart -t 2 "$name" >/dev/null 2>&1 || true
    return 0
  fi
  if ! timeout 15 docker restart -t 2 "$name" >/dev/null 2>&1; then
    [[ ${#cid} -eq 64 ]] && pkill -9 -f "containerd-shim.*${cid}" 2>/dev/null || true
    sleep 2
    timeout 15 docker start "$name" >/dev/null 2>&1 || true
  fi
}

echo -e "\n${C_B}======================================================================${C_0}"
echo -e "${C_B}>>> [GIAI ĐOẠN 1/3] QUÉT THÔNG MINH TRONG THƯ MỤC HIỆN TẠI (V2.1) <<<${C_0}"
echo -e "${C_C}    Thư mục: $PWD${C_0}"
echo -e "${C_B}======================================================================${C_0}"

mapfile -t RAW_NAMES < <(sed 's/\r$//' containernames.txt | awk 'NF && $1 !~ /^#/{if(!seen[$1]++) print $1}')
if (( ${#RAW_NAMES[@]} == 0 )); then
  echo -e "${C_Y}containernames.txt đang trống.${C_0}"
  exit 0
fi

declare -A C_ID=() C_IMG=() C_ST=() C_PID=() C_START=() C_NET=() C_RPOL=() ID_TO_NAME=() TUN_APP_CNT=() TUN_APPS_LIST=()
WORKERS=()
INFRA_NAMES=()
INFRA_KEPT=0
MISSING_CNT=0

while IFS='|' read -r cid cname cimg cst cpid cstart cnet crpol; do
  [[ -z "$cid" ]] && continue
  cname="${cname#/}"
  C_ID["$cname"]="$cid"; ID_TO_NAME["$cid"]="$cname"
  C_IMG["$cname"]="$cimg"; C_ST["$cname"]="$cst"; C_PID["$cname"]="${cpid:-0}"
  C_START["$cname"]="$cstart"; C_NET["$cname"]="$cnet"; C_RPOL["$cname"]="$crpol"
done < <(printf '%s\n' "${RAW_NAMES[@]}" | xargs -r -n 50 timeout 15 docker inspect --type container \
  --format '{{.Id}}|{{.Name}}|{{.Config.Image}}|{{.State.Status}}|{{.State.Pid}}|{{.State.StartedAt}}|{{.HostConfig.NetworkMode}}|{{.HostConfig.RestartPolicy.Name}}' 2>/dev/null || true)

EXTRA_PARENTS=()
for cn in "${RAW_NAMES[@]}"; do
  if [[ -z "${C_ID[$cn]:-}" ]]; then
    echo -e "-> [${cn}] ${C_Y}Không tồn tại trong Docker (bỏ qua)${C_0}"
    MISSING_CNT=$((MISSING_CNT + 1))
    continue
  fi
  if is_infra_container "$cn" "${C_IMG[$cn]}"; then
    INFRA_KEPT=$((INFRA_KEPT + 1))
    INFRA_NAMES+=("$cn")
  else
    WORKERS+=("$cn")
    netm="${C_NET[$cn]:-}"
    if [[ "$netm" == container:* ]]; then
      pref="${netm#container:}"
      [[ -z "${C_ID[$pref]:-}" && -z "${ID_TO_NAME[$pref]:-}" ]] && EXTRA_PARENTS+=("$pref")
    fi
  fi
done

if (( ${#EXTRA_PARENTS[@]} > 0 )); then
  while IFS='|' read -r cid cname cimg cst cpid cstart cnet crpol; do
    [[ -z "$cid" ]] && continue
    cname="${cname#/}"
    C_ID["$cname"]="$cid"; ID_TO_NAME["$cid"]="$cname"
    C_IMG["$cname"]="$cimg"; C_ST["$cname"]="$cst"; C_PID["$cname"]="${cpid:-0}"
    C_START["$cname"]="$cstart"; C_NET["$cname"]="$cnet"; C_RPOL["$cname"]="$crpol"
    INFRA_NAMES+=("$cname")
  done < <(printf '%s\n' "${EXTRA_PARENTS[@]}" | sort -u | xargs -r -n 20 timeout 15 docker inspect --type container \
    --format '{{.Id}}|{{.Name}}|{{.Config.Image}}|{{.State.Status}}|{{.State.Pid}}|{{.State.StartedAt}}|{{.HostConfig.NetworkMode}}|{{.HostConfig.RestartPolicy.Name}}' 2>/dev/null || true)
fi

declare -A WORKER_PARENT_TUN=()
for w in "${WORKERS[@]}"; do
  netm="${C_NET[$w]:-}"
  if [[ "$netm" == container:* ]]; then
    pref="${netm#container:}"
    pt="${ID_TO_NAME[$pref]:-$pref}"
    WORKER_PARENT_TUN["$w"]="$pt"
    if [[ "${C_ST[$w]:-}" == "running" ]]; then
      TUN_APP_CNT["$pt"]=$(( ${TUN_APP_CNT[$pt]:-0} + 1 ))
    fi
    TUN_APPS_LIST["$pt"]="${TUN_APPS_LIST[$pt]:+${TUN_APPS_LIST[$pt]} }${w}"
  fi
done

echo -e "-> Theo dõi ${C_G}${INFRA_KEPT}${C_0} container hạ tầng (chỉ động tới nếu TUN chết/treo DNS) & ${C_G}${#WORKERS[@]}${C_0} node App."
(( ${#WORKERS[@]} == 0 )) && { echo -e "${C_Y}Không có container App nào trong containernames.txt.${C_0}"; exit 0; }

NOW=$(date +%s)
declare -A SKIP_REASON=() WORKER_ACTION=() DID_RESTART_MAP=() TUN_HAS_HEALTHY=() TUN_HAS_SENSITIVE=() PROXY_STATUS=() PROXY_REASON=() TUN_PROXY_RAW=() NEED_PROXY_SET=()
FIRST_PASS_ZERO=()
CANDIDATES=()
NEED_PROXY_CHK=()

for w in "${WORKERS[@]}"; do
  st="${C_ST[$w]}"
  pid="${C_PID[$w]}"
  img="${C_IMG[$w]}"
  rpol="${C_RPOL[$w]}"
  pt="${WORKER_PARENT_TUN[$w]:-}"

  if (( FIX_SENSITIVE == 0 )) && in_flapguard_cooldown "$w"; then
    echo -e "-> [$w] ${C_Y}[BỎ QUA AN TOÀN] Đang khóa FlapGuard 12h${C_0}"
    SKIP_REASON["$w"]="Đang cooldown FlapGuard 12h"
    continue
  fi

  if (( FIX_SENSITIVE == 0 )) && is_sensitive_app "$w" "$img"; then
    if [[ "$st" == "running" && -n "$pt" ]]; then
      TUN_HAS_SENSITIVE["$pt"]=1
      if tun_has_interface "$pt" && (( $(count_netns_estab "${C_PID[$pt]:-0}") > 0 )); then
        TUN_HAS_HEALTHY["$pt"]=1
      fi
    fi
    if [[ "$st" != "running" ]]; then
      echo -e "-> [$w] ${C_Y}[BẢO VỆ TRUST] App nhạy cảm đang ${st} (thêm --fix-sensitive nếu muốn bật)${C_0}"
      SKIP_REASON["$w"]="Bảo vệ Trust (đang ${st})"
    else
      conns=$(count_worker_estab "$w" "$pid" "$pt")
      if (( conns > 0 )) || is_udp_app "$w"; then
        echo -e "-> [$w] ${C_G}[GIỮ NGUYÊN] App nhạy cảm đang có [${conns}] kết nối sống -> Cắn data tốt${C_0}"
      else
        echo -e "-> [$w] ${C_Y}[CẢNH BÁO TRUST] App nhạy cảm đang 0 ESTAB (KHÔNG tự restart để tránh ban)${C_0}"
        SKIP_REASON["$w"]="Bảo vệ Trust (0 ESTAB - kiểm tra tay)"
      fi
    fi
    continue
  fi

  if [[ "$rpol" == "no" && "$FORCE_RESTART" -eq 0 && "$FIX_SENSITIVE" -eq 0 ]]; then
    echo -e "-> [$w] ${C_Y}[BỎ QUA AN TOÀN] RestartPolicy=no${C_0}"
    SKIP_REASON["$w"]="RestartPolicy=no"
    continue
  fi

  if in_recent_fix_cooldown "$w"; then
    if [[ "$st" == "running" ]] && ! is_pid_wedged "$pid"; then
      conns=$(count_worker_estab "$w" "$pid" "$pt")
      if (( conns > 0 )); then
        rm -f "$STATE_DIR/${w}.last" 2>/dev/null || true
        [[ -n "$pt" ]] && TUN_HAS_HEALTHY["$pt"]=1
        echo -e "-> [$w] Đang có [${C_G}${conns}${C_0}] kết nối sống -> ${C_G}Cắn data tốt (GIỮ NGUYÊN)${C_0}"
        continue
      fi
    fi
    echo -e "-> [$w] ${C_Y}[BỎ QUA] Vừa đánh thức < ${COOLDOWN_SEC}s (chống spam restart)${C_0}"
    SKIP_REASON["$w"]="Cooldown < ${COOLDOWN_SEC}s"
    continue
  fi

  if [[ "$st" != "running" ]] || is_pid_wedged "$pid"; then
    CANDIDATES+=("$w")
    if [[ -n "$pt" && -z "${NEED_PROXY_SET[$pt]:-}" ]]; then
      NEED_PROXY_SET["$pt"]=1; NEED_PROXY_CHK+=("$pt")
    fi
    continue
  fi

  started_epoch=$(date -d "${C_START[$w]:-}" +%s 2>/dev/null || echo 0)
  uptime_sec=$(( NOW - started_epoch ))
  if (( started_epoch > 0 && uptime_sec < 60 )); then
    echo -e "-> [$w] Mới chạy ${uptime_sec}s (đang khởi tạo) -> ${C_G}GIỮ NGUYÊN${C_0}"
    [[ -n "$pt" ]] && TUN_HAS_HEALTHY["$pt"]=1
    continue
  fi

  if [[ -n "$pt" ]]; then
    if [[ -z "${C_ID[$pt]:-}" ]]; then
      echo -e "-> [$w] ${C_R}[BỎ QUA] Thiếu Tunnel cha $pt${C_0}"
      SKIP_REASON["$w"]="Thiếu Tunnel cha $pt"
      continue
    fi
    if ! tun_has_interface "$pt"; then
      CANDIDATES+=("$w")
      [[ -z "${NEED_PROXY_SET[$pt]:-}" ]] && { NEED_PROXY_SET["$pt"]=1; NEED_PROXY_CHK+=("$pt"); }
      continue
    fi
    t_ep=$(date -d "${C_START[$pt]:-}" +%s 2>/dev/null || echo 0)
    if (( t_ep > 0 && started_epoch > 0 && t_ep > started_epoch + 5 )); then
      CANDIDATES+=("$w")
      [[ -z "${NEED_PROXY_SET[$pt]:-}" ]] && { NEED_PROXY_SET["$pt"]=1; NEED_PROXY_CHK+=("$pt"); }
      continue
    fi
  fi

  if is_udp_app "$w"; then
    [[ -n "$pt" ]] && TUN_HAS_HEALTHY["$pt"]=1
    echo -e "-> [$w] App UDP đang chạy + tun0 khỏe -> ${C_G}GIỮ NGUYÊN${C_0}"
    continue
  fi

  conns=$(count_worker_estab "$w" "$pid" "$pt")
  if (( conns > 0 )); then
    rm -f "$STATE_DIR/${w}.last" 2>/dev/null || true
    [[ -n "$pt" ]] && TUN_HAS_HEALTHY["$pt"]=1
    echo -e "-> [$w] Đang có [${C_G}${conns}${C_0}] kết nối sống -> ${C_G}Cắn data tốt (GIỮ NGUYÊN)${C_0}"
  else
    FIRST_PASS_ZERO+=("$w")
  fi
done

if (( ${#FIRST_PASS_ZERO[@]} > 0 )); then
  sleep 4
  for w in "${FIRST_PASS_ZERO[@]}"; do
    pt="${WORKER_PARENT_TUN[$w]:-}"
    conns=$(count_worker_estab "$w" "${C_PID[$w]}" "$pt")
    if (( conns > 0 )); then
      rm -f "$STATE_DIR/${w}.last" 2>/dev/null || true
      [[ -n "$pt" ]] && TUN_HAS_HEALTHY["$pt"]=1
      echo -e "-> [$w] Đang có [${C_G}${conns}${C_0}] kết nối sống -> ${C_G}Cắn data tốt (GIỮ NGUYÊN)${C_0}"
    else
      CANDIDATES+=("$w")
      if [[ -n "$pt" && -z "${NEED_PROXY_SET[$pt]:-}" ]]; then
        NEED_PROXY_SET["$pt"]=1; NEED_PROXY_CHK+=("$pt")
      fi
    fi
  done
fi

if (( ${#NEED_PROXY_CHK[@]} > 0 )); then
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
  done < <(printf '%s\n' "${NEED_PROXY_CHK[@]}" | xargs -r -n 20 timeout 15 docker inspect --type container --format '===TUN===:{{.Name}}
{{range .Args}}ARG:{{.}}
{{end}}{{range .Config.Env}}ENV:{{.}}
{{end}}' 2>/dev/null || true)
  flush_proxy_rec "$cur_tun" "$p_raw" "$s5_a" "$s5_p" "$s5_u" "$s5_pw"

  PCHK_DIR=$(mktemp -d)
  UNIQ_PRXS=(); declare -A SEEN_PRX=()
  for tn in "${NEED_PROXY_CHK[@]}"; do
    pr="${TUN_PROXY_RAW[$tn]:-}"
    [[ -z "$pr" || -n "${SEEN_PRX[$pr]+_}" ]] && continue
    SEEN_PRX["$pr"]=1; UNIQ_PRXS+=("$pr")
  done

  check_one_proxy() {
    local idx="$1" pr="$2" out_f="$3"
    local hp p h pr_test http_code rc st="0" rsn=""
    hp="${pr#*://}"; hp="${hp##*@}"; hp="${hp%%/*}"
    p="${hp##*:}"; h="${hp%:*}"; h="${h#[}"; h="${h%]}"

    if [[ -z "$h" || ! "$p" =~ ^[0-9]+$ ]] || ! timeout 1.5 bash -c "cat < /dev/null > /dev/tcp/$h/$p" 2>/dev/null; then
      printf '%s\t%s\t%s\n' "$pr" "0" "Port Proxy ĐÓNG/Timeout ($h:$p)" > "$out_f"
      return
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
          97) rsn="Proxy từ chối Auth/Hết Data (rc=97)" ;;
          56) rsn="Proxy lỗi HTTP/407 (rc=56)" ;;
          28) rsn="Port MỞ nhưng Proxy treo/timeout ($h:$p)" ;;
          7)  rsn="Proxy từ chối kết nối ($h:$p)" ;;
          *)  [[ "$http_code" == "407" ]] && rsn="Sai Auth/Hết hạn (HTTP 407)" || rsn="Proxy lỗi (rc=${rc}, http=${http_code})" ;;
        esac
      fi
    else
      st="1"; rsn="PORT_OPEN"
    fi
    printf '%s\t%s\t%s\n' "$pr" "$st" "$rsn" > "$out_f"
  }

  pids=()
  for idx in "${!UNIQ_PRXS[@]}"; do
    check_one_proxy "$idx" "${UNIQ_PRXS[$idx]}" "$PCHK_DIR/$idx" &
    pids+=($!)
    if (( ${#pids[@]} >= 8 )); then wait "${pids[@]}" 2>/dev/null || true; pids=(); fi
  done
  (( ${#pids[@]} > 0 )) && wait "${pids[@]}" 2>/dev/null || true

  for f in "$PCHK_DIR"/*; do
    [ -f "$f" ] || continue
    IFS=$'\t' read -r k_pr k_st k_rsn < "$f"
    PROXY_STATUS["$k_pr"]="$k_st"; PROXY_REASON["$k_pr"]="$k_rsn"
  done
  rm -rf "$PCHK_DIR"
fi

TUNS_TO_FIX=(); APPS_AFTER_TUN=(); APPS_ONLY=()
declare -A TUN_FIX_SET=() APP_FIX_SET=()
NEED_WAIT=0
ACTION_COUNT=0
EARNAPP_LOG_CLEANED=0

for w in "${CANDIDATES[@]}"; do
  pt="${WORKER_PARENT_TUN[$w]:-}"
  if [[ -n "$pt" ]]; then
    pr="${TUN_PROXY_RAW[$pt]:-}"
    if [[ -n "$pr" && "${PROXY_STATUS[$pr]:-1}" == "0" ]]; then
      echo -e "-> [$w] ${C_R}[BỎ QUA] ${PROXY_REASON[$pr]} — không restart vô ích${C_0}"
      SKIP_REASON["$w"]="${PROXY_REASON[$pr]}"
      continue
    fi

    if [[ -n "${TUN_HAS_SENSITIVE[$pt]:-}" ]]; then
      if tun_has_interface "$pt"; then
        [[ -z "${APP_FIX_SET[$w]:-}" ]] && { APP_FIX_SET["$w"]=1; APPS_ONLY+=("$w"); }
      else
        echo -e "-> [$w] ${C_Y}[BẢO VỆ TRUST] $pt dùng chung app nhạy cảm nên không restart TUN${C_0}"
        SKIP_REASON["$w"]="Bảo vệ Trust (shared TUN)"
      fi
      continue
    fi

    if ! tun_has_interface "$pt" || [[ -z "${TUN_HAS_HEALTHY[$pt]:-}" ]]; then
      if [[ -z "${TUN_FIX_SET[$pt]:-}" ]]; then
        TUN_FIX_SET["$pt"]=1
        TUNS_TO_FIX+=("$pt")
      fi
      if [[ -z "${APP_FIX_SET[$w]:-}" ]]; then
        APP_FIX_SET["$w"]=1
        APPS_AFTER_TUN+=("$w")
      fi
    else
      if [[ -z "${APP_FIX_SET[$w]:-}" ]]; then
        APP_FIX_SET["$w"]=1
        APPS_ONLY+=("$w")
      fi
    fi
  else
    if [[ -z "${APP_FIX_SET[$w]:-}" ]]; then
      APP_FIX_SET["$w"]=1
      APPS_ONLY+=("$w")
    fi
  fi
done

if (( ${#TUNS_TO_FIX[@]} > 0 )); then
  for t in "${TUNS_TO_FIX[@]}"; do
    if [[ "${C_ST[$t]:-}" != "running" ]] || is_pid_wedged "${C_PID[$t]:-0}"; then
      echo -e "-> Tunnel $t bị [${C_ST[$t]:-?} / kẹt] -> ${C_Y}Khởi động lại Tunnel...${C_0}"
      smart_restart_one "start" "$t"
    else
      echo -e "-> Tunnel $t kẹt DNS / mất tun0 -> ${C_Y}Restart lại Tunnel...${C_0}"
      smart_restart_one "restart" "$t"
    fi
    sleep 0.5
  done
  sleep 3
fi

for w in "${APPS_AFTER_TUN[@]}" "${APPS_ONLY[@]}"; do
  if [[ "$w" == earnapp* && "$EARNAPP_LOG_CLEANED" -eq 0 && -d "earnappdata" ]]; then
    find earnappdata -type f -name "*.log" -exec truncate -s 0 {} + 2>/dev/null || true
    EARNAPP_LOG_CLEANED=1
  fi
  if [[ "${C_ST[$w]:-}" != "running" ]]; then
    echo -e "-> [$w] Đang [${C_ST[$w]^^}] -> ${C_Y}Khởi động lại 1 lần...${C_0}"
    smart_restart_one "start" "$w"
  else
    echo -e "-> [$w] Kẹt socket [0 ESTAB] -> ${C_Y}Đánh thức đồng bộ 1 lần...${C_0}"
    smart_restart_one "restart" "$w"
  fi
  echo "$NOW" > "$STATE_DIR/${w}.last"
  DID_RESTART_MAP["$w"]=1
  NEED_WAIT=1
  ACTION_COUNT=$((ACTION_COUNT + 1))
  if is_heavy_app "$w"; then sleep 5; else sleep 0.5; fi
done

echo -e "\n${C_B}======================================================================${C_0}"
echo -e "${C_B}>>> [GIAI ĐOẠN 2/3] CHỜ ${WAIT_VERIFY_SEC} GIÂY ĐỂ NODE BẮT TAY & ỔN ĐỊNH <<<${C_0}"
echo -e "${C_B}======================================================================${C_0}"

if [ "$NEED_WAIT" -eq 1 ]; then
  if [ -t 1 ]; then
    for ((i=WAIT_VERIFY_SEC; i>=1; i--)); do
      echo -ne "  Đang chờ đường truyền ổn định & bắt tay với Proxy: ${i}s...  \r"
      sleep 1
    done
    echo -e "\n  -> Đã hết thời gian chờ ổn định!"
  else
    echo "  -> Đang chờ ${WAIT_VERIFY_SEC}s để các node mới đánh thức ổn định..."
    sleep "$WAIT_VERIFY_SEC"
  fi
else
  echo "  -> Toàn bộ node đủ điều kiện đều đang khỏe, bỏ qua thời gian chờ!"
fi

echo -e "\n${C_B}======================================================================${C_0}"
echo -e "${C_B}>>> [GIAI ĐOẠN 3/3] NGHIỆM THU KẾT QUẢ CUỐI CÙNG QUA KERNEL SOCKET <<<${C_0}"
echo -e "${C_B}======================================================================${C_0}"

while IFS='|' read -r cid cname cimg cst cpid cstart cnet crpol; do
  [[ -z "$cid" ]] && continue
  cname="${cname#/}"
  C_ST["$cname"]="$cst"; C_PID["$cname"]="${cpid:-0}"
done < <(printf '%s\n' "${WORKERS[@]}" "${TUNS_TO_FIX[@]}" | sort -u | xargs -r -n 50 timeout 15 docker inspect --type container \
  --format '{{.Id}}|{{.Name}}|{{.Config.Image}}|{{.State.Status}}|{{.State.Pid}}|{{.State.StartedAt}}|{{.HostConfig.NetworkMode}}|{{.HostConfig.RestartPolicy.Name}}' 2>/dev/null || true)

SUCCESS=0; ACTIVE_TOTAL=0; SKIP_COUNT=0
for w in "${WORKERS[@]}"; do
  if [ -n "${SKIP_REASON[$w]:-}" ]; then
    SKIP_COUNT=$((SKIP_COUNT + 1))
    echo -e "-> Node $w: ${C_Y}[BỎ QUA AN TOÀN]${C_0} (${SKIP_REASON[$w]})"
    continue
  fi

  ACTIVE_TOTAL=$((ACTIVE_TOTAL + 1))
  status="${C_ST[$w]:-unknown}"
  pid="${C_PID[$w]:-0}"
  pt="${WORKER_PARENT_TUN[$w]:-}"
  conns=0
  if [[ "$status" == "running" && "$pid" -gt 0 ]] && ! is_pid_wedged "$pid"; then
    if is_udp_app "$w"; then
      if [[ -z "$pt" ]] || tun_has_interface "$pt"; then conns=1; fi
    else
      conns=$(count_worker_estab "$w" "$pid" "$pt")
    fi
  fi

  if (( conns > 0 )); then
    rm -f "$STATE_DIR/${w}.last" 2>/dev/null || true
    echo -e "-> Node $w: Có [${C_G}${conns}${C_0}] kết nối sống -> ${C_G}[HOẠT ĐỘNG ỔN ĐỊNH]${C_0}"
    SUCCESS=$((SUCCESS + 1))
  else
    extra_diag=""
    if [[ -n "$pt" && -n "${TUN_PROXY_RAW[$pt]:-}" && "${TUN_PROXY_RAW[$pt]}" == *"@"* && "${C_PID[$pt]:-0}" -gt 0 ]]; then
      t_code=$(timeout 5 nsenter -t "${C_PID[$pt]}" -n curl -4 -s -o /dev/null -w "%{http_code}" -m 4 "http://cp.cloudflare.com/generate_204" 2>/dev/null || echo "000")
      if [[ "$t_code" =~ ^(200|204)$ ]]; then
        extra_diag=" — tun0 ra mạng OK (HTTP=$t_code), lỗi do Token/Server App"
      else
        extra_diag=" — tun0 kẹt DNS/mạng (HTTP=$t_code), kiểm tra lại Proxy/DNS"
      fi
    fi
    if [ -n "${DID_RESTART_MAP[$w]:-}" ]; then
      echo -e "-> Node $w: Vẫn [0] kết nối sau khi đánh thức -> ${C_R}[CHƯA THÔNG]${C_0}${extra_diag}"
    else
      echo -e "-> Node $w: Có [${C_R}0${C_0}] kết nối -> ${C_R}[CHƯA THÔNG]${C_0}${extra_diag}"
    fi
  fi
done

echo -e "\n${C_G}>>> KẾT QUẢ: ${SUCCESS}/${ACTIVE_TOTAL} NODE ĐANG KẾT NỐI TỐT | ĐÃ ĐÁNH THỨC: ${ACTION_COUNT} | BỎ QUA AN TOÀN: ${SKIP_COUNT} <<<${C_0}\n"
exit 0

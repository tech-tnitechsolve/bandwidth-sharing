#!/usr/bin/env bash
#============================================================================
#  del_proxy.sh — MASTER PROXY DELETER V2 (ANTI-HANG + SMART EMPTY CLEANUP)
#  - Quet toan bo folder InternetIncome -> xoa dung TUN + App theo proxy
#  - Con proxy khac trong folder -> CHI XOA PROXY (giu nguyen folder)
#  - Het sach proxy trong folder -> XOA HET CONTAINER CON SOT + XOA LUON FOLDER
#  - Timeout + batch xargs chong treo dockerd tren VPS >900 containers
#============================================================================
set -uo pipefail
renice -n 19 -p $$ >/dev/null 2>&1 || true
command -v ionice >/dev/null 2>&1 && ionice -c3 -p $$ >/dev/null 2>&1 || true

if [[ -t 1 ]]; then
  C_G='\033[1;32m'; C_Y='\033[1;33m'; C_R='\033[1;31m'
  C_B='\033[1;34m'; C_C='\033[1;36m'; C_0='\033[0m'
else
  C_G=''; C_Y=''; C_R=''; C_B=''; C_C=''; C_0=''
fi

log()  { echo -e "${C_G}[OK]${C_0} $*"; }
warn() { echo -e "${C_Y}[!!]${C_0} $*"; }
err()  { echo -e "${C_R}[XX]${C_0} $*" >&2; }

LIST_FILE=""
ONLY_DIR=""
AUTO_YES=0
DRY_RUN=0
PURGE_DATA=0
ALLOW_MULTI_FOLDER=0
CLEAN_EMPTY_FOLDER=1

STATE_ROOT="/var/lib/ii-del-proxy"
BACKUP_ROOT="${STATE_ROOT}/backups"
HISTORY_ROOT="${STATE_ROOT}/history"
LOCK_FILE="/run/ii-del-proxy.lock"

usage() {
  cat <<'USAGE'
Cach dung:
  1. Dan proxy can xoa vao file delete_proxies.txt (cung thu muc voi del_proxy.sh)
  2. Chay xem truoc (an toan 100%, chua xoa gi):
       sudo bash del_proxy.sh --dry-run
  3. Chay xoa that:
       sudo bash del_proxy.sh

Che do xu ly folder:
  - Mac dinh: Neu folder CON proxy khac -> chi xoa proxy & giu folder.
              Neu folder HET SACH proxy -> xoa het container con sot & xoa luon folder.
  --keep-folder          Chi xoa proxy, GIU LAI folder ke ca khi het sach proxy

Tuy chon khac:
  -f, --file <path>      Chi dinh file list proxy khac
  -d, --dir <path>       Chi gioi han tim trong 1 folder InternetIncome cu the
      --multi-folder     Cho phep xoa neu 1 proxy trung o nhieu folder/TUN
      --purge-data       Xoa them thu muc data<idx>/node<idx> cua RIENG proxy bi xoa
      --dry-run          Chi kiem tra & in ra ke hoach xoa, KHONG xoa that
  -y, --yes              Bo qua buoc hoi xac nhan (y/N)
  -h, --help             Hien thi huong dan
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -f|--file)       LIST_FILE="${2:-}"; shift 2 ;;
    --file=*)        LIST_FILE="${1#*=}"; shift ;;
    -d|--dir)        ONLY_DIR="${2:-}"; shift 2 ;;
    --dir=*)         ONLY_DIR="${1#*=}"; shift ;;
    --multi-folder)  ALLOW_MULTI_FOLDER=1; shift ;;
    --purge-data)    PURGE_DATA=1; shift ;;
    --keep-folder)   CLEAN_EMPTY_FOLDER=0; shift ;;
    --clean-empty)   CLEAN_EMPTY_FOLDER=1; shift ;;
    --dry-run)       DRY_RUN=1; shift ;;
    -y|--yes)        AUTO_YES=1; shift ;;
    -h|--help)       usage; exit 0 ;;
    *)               err "Tham so khong hop le: $1"; usage; exit 1 ;;
  esac
done

#----------------------------------------------------------------------------
# 0. Kiem tra Docker & khoa chong chay song song
#----------------------------------------------------------------------------
if ! timeout 10 docker info >/dev/null 2>&1; then
  err "Khong the ket noi Docker (hoac dockerd bi treo). Hay chay voi sudo: sudo bash $0"
  exit 1
fi

mkdir -p "$BACKUP_ROOT" "$HISTORY_ROOT" 2>/dev/null || true
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  err "Dang co mot tien trinh xoa proxy khac dang chay! Vui long cho hoan tat."
  exit 1
fi

#----------------------------------------------------------------------------
# 1. Tu dong tim file delete_proxies.txt
#----------------------------------------------------------------------------
resolve_list_file() {
  if [[ -n "$LIST_FILE" ]]; then
    [[ -f "$LIST_FILE" ]] || { err "Khong tim thay file chi dinh: $LIST_FILE"; exit 1; }
    return
  fi

  local script_dir
  script_dir="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
  local candidates=("${script_dir}/delete_proxies.txt" "$PWD/delete_proxies.txt")

  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    local sudo_home
    sudo_home="$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6 || true)"
    [[ -n "$sudo_home" ]] && candidates+=("${sudo_home}/delete_proxies.txt")
  fi
  candidates+=("/root/delete_proxies.txt")

  for c in "${candidates[@]}"; do
    if [[ -f "$c" ]]; then LIST_FILE="$c"; return; fi
  done

  err "Khong tim thay file 'delete_proxies.txt' trong ${script_dir} hoac ${PWD}!"
  exit 1
}

resolve_list_file
log "Dang doc danh sach tu file: ${C_C}${LIST_FILE}${C_0}"

#----------------------------------------------------------------------------
# 2. Kiem tra cu phap tung dong trong delete_proxies.txt
#----------------------------------------------------------------------------
validate_entry_syntax() {
  local s="$1"
  if [[ "$s" =~ ^(http|https|socks4|socks4a|socks5|socks5h|ss)://.+:([0-9]{1,5})$ ]]; then
    (( BASH_REMATCH[2] >= 1 && BASH_REMATCH[2] <= 65535 )) && return 0
  fi
  if [[ "$s" =~ ^[a-zA-Z0-9._-]+:([0-9]{1,5})$ ]]; then
    (( BASH_REMATCH[1] >= 1 && BASH_REMATCH[1] <= 65535 )) && return 0
  fi
  if [[ "$s" =~ ^\[[0-9a-fA-F:]+\]:([0-9]{1,5})$ ]]; then
    (( BASH_REMATCH[1] >= 1 && BASH_REMATCH[1] <= 65535 )) && return 0
  fi
  if [[ "$s" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]]; then
    (( ${BASH_REMATCH[1]} <= 255 && ${BASH_REMATCH[2]} <= 255 && ${BASH_REMATCH[3]} <= 255 && ${BASH_REMATCH[4]} <= 255 )) && return 0
  fi
  if [[ "$s" =~ ^([0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4}$ ]]; then
    return 0
  fi
  if [[ "$s" =~ ^tun[a-f0-9]{32}[0-9]+$ ]]; then
    return 0
  fi
  return 1
}

RAW_ENTRIES=()
line_no=0
while IFS= read -r line || [[ -n "$line" ]]; do
  line_no=$((line_no + 1))
  (( line_no == 1 )) && line="${line#$'\xEF\xBB\xBF'}"
  line="${line//$'\r'/}"
  line="$(echo "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  [[ -z "$line" || "$line" == \#* ]] && continue

  if ! validate_entry_syntax "$line"; then
    err "Dong ${line_no} khong hop le trong ${LIST_FILE}: '${line}'"
    err "Script TU CHOI chay khi co dong sai dinh dang."
    exit 1
  fi
  RAW_ENTRIES+=("$line")
done < "$LIST_FILE"

if (( ${#RAW_ENTRIES[@]} == 0 )); then
  warn "File ${LIST_FILE} hien dang trong (chua co proxy nao de xoa)."
  exit 0
fi

TARGETS=()
declare -A SEEN_TARGET
for e in "${RAW_ENTRIES[@]}"; do
  if [[ -z "${SEEN_TARGET[$e]:-}" ]]; then
    SEEN_TARGET["$e"]=1; TARGETS+=("$e")
  fi
done

#----------------------------------------------------------------------------
# 3. Quet folder InternetIncome (prune profile nang cho nhanh)
#----------------------------------------------------------------------------
SCAN_DIRS=()
if [[ -n "$ONLY_DIR" ]]; then
  ONLY_DIR="$(cd "$ONLY_DIR" 2>/dev/null && pwd || true)"
  if [[ -z "$ONLY_DIR" || ! -f "$ONLY_DIR/containernames.txt" ]]; then
    err "Thu muc '$ONLY_DIR' khong ton tai hoac khong co containernames.txt"
    exit 1
  fi
  SCAN_DIRS=("$ONLY_DIR")
else
  mapfile -t SCAN_DIRS < <(
    find /root /home /opt /srv /mnt /data -maxdepth 6 \
      \( -name chromedata -o -name firefoxdata -o -name custom-chrome-data -o -name custom-firefox-data -o -name bitping-data -o -name mysterium-data -o -name .git \) -prune \
      -o -name "containernames.txt" -type f -exec dirname {} \; 2>/dev/null | sort -u
  )
fi

if (( ${#SCAN_DIRS[@]} == 0 )); then
  err "Khong tim thay folder InternetIncome nao (co containernames.txt) tren VPS."
  exit 1
fi

#----------------------------------------------------------------------------
# 4. Inspect container theo batch + timeout (khong treo tren VPS lon)
#----------------------------------------------------------------------------
declare -A CTR_ID CTR_STATUS CTR_NETMODE CTR_IMAGE
mapfile -t ALL_CIDS < <(timeout 20 docker ps -aq --no-trunc 2>/dev/null || true)
if (( ${#ALL_CIDS[@]} > 0 )); then
  while IFS='|' read -r cid cname cstatus cnet cimg; do
    [[ -z "$cid" ]] && continue
    cname="${cname#/}"
    CTR_ID["$cname"]="$cid"
    CTR_STATUS["$cname"]="$cstatus"
    CTR_NETMODE["$cname"]="$cnet"
    CTR_IMAGE["$cname"]="$cimg"
  done < <(printf '%s\n' "${ALL_CIDS[@]}" | xargs -r -n 50 timeout 15 docker inspect --type container --format '{{.Id}}|{{.Name}}|{{.State.Status}}|{{.HostConfig.NetworkMode}}|{{.Config.Image}}' 2>/dev/null || true)
fi

declare -A TUN_DIR TUN_INDEX TUN_PROXY_RAW TUN_HOST TUN_PORT TUN_HOSTPORT TUN_MASKED TUN_APPS
declare -A DIR_TOTAL_PROXIES
ALL_EXISTING_TUNS=()

for dir in "${SCAN_DIRS[@]}"; do
  cfile="${dir}/containernames.txt"
  sfile="${dir}/connection_state.txt"
  pfile="${dir}/proxies.txt"
  uid=""
  [[ -f "$sfile" ]] && uid=$(head -n1 "$sfile" | tr -d '\r\n[:space:]')

  if [[ -f "$pfile" ]]; then
    DIR_TOTAL_PROXIES["$dir"]=$(sed 's/\r$//' "$pfile" | awk '{gsub(/^[ \t]+|[ \t]+$/,""); if($0!="" && $0!~/^#/) c++} END{print c+0}')
  else
    DIR_TOTAL_PROXIES["$dir"]=0
  fi

  while IFS= read -r t; do
    [[ -z "$t" ]] && continue
    TUN_DIR["$t"]="$dir"
    TUN_APPS["$t"]=""
    if [[ -n "$uid" && "$t" == "tun${uid}"* ]]; then
      TUN_INDEX["$t"]="${t#tun${uid}}"
    elif [[ "$t" =~ ^tun[a-f0-9]{32}([0-9]+)$ ]]; then
      TUN_INDEX["$t"]="${BASH_REMATCH[1]}"
    else
      TUN_INDEX["$t"]=""
    fi
    if [[ -n "${CTR_ID[$t]:-}" ]]; then
      ALL_EXISTING_TUNS+=("$t")
    fi
  done < <(grep -E '^tun' "$cfile" 2>/dev/null | sed 's/\r$//' | awk 'NF && !seen[$0]++' || true)
done

if (( ${#ALL_EXISTING_TUNS[@]} == 0 )); then
  warn "Khong co TUN container nao dang ton tai trong Docker."
  exit 0
fi

parse_proxy_fields() {
  local tname="$1" raw="$2"
  TUN_PROXY_RAW["$tname"]="$raw"
  if [[ -z "$raw" ]]; then
    TUN_HOST["$tname"]=""; TUN_PORT["$tname"]=""; TUN_HOSTPORT["$tname"]=""
    TUN_MASKED["$tname"]="(khong doc duoc)"
    return
  fi
  local proto="" rest="$raw" hostport="" creds=""
  if [[ "$raw" == *"://"* ]]; then
    proto="${raw%%://*}://"
    rest="${raw#*://}"
  fi
  if [[ "$rest" == *"@"* ]]; then
    creds="${rest%@*}"
    hostport="${rest##*@}"
    local user="${creds%%:*}"
    TUN_MASKED["$tname"]="${proto}${user}:***@${hostport}"
  else
    hostport="$rest"
    TUN_MASKED["$tname"]="${proto}${hostport}"
  fi
  hostport="${hostport%%/*}"
  TUN_HOSTPORT["$tname"]="$hostport"
  TUN_HOST["$tname"]="${hostport%:*}"
  TUN_PORT["$tname"]="${hostport##*:}"
}

flush_tun_record() {
  local tname="$1" p_raw="$2" s5_addr="$3" s5_port="$4" s5_user="$5" s5_pass="$6"
  [[ -z "$tname" ]] && return
  if [[ -z "$p_raw" && -n "$s5_addr" && -n "$s5_port" ]]; then
    if [[ -n "$s5_user" && -n "$s5_pass" ]]; then
      p_raw="socks5://${s5_user}:${s5_pass}@${s5_addr}:${s5_port}"
    else
      p_raw="socks5://${s5_addr}:${s5_port}"
    fi
  fi
  if [[ "${CTR_IMAGE[$tname]:-}" == xjasonlyu/tun2socks* && "${CTR_STATUS[$tname]:-}" == "running" ]]; then
    local ep_proxy
    ep_proxy=$(timeout 8 docker exec "$tname" sh -c "grep -m1 -- '--proxy ' entrypoint.sh 2>/dev/null | sed 's/.*--proxy[[:space:]]*//;s/[[:space:]\\\\]*$//'" 2>/dev/null || true)
    [[ -n "$ep_proxy" ]] && p_raw="$ep_proxy"
  fi
  parse_proxy_fields "$tname" "$p_raw"
}

cur_tun=""; saw_proxy_flag=0
p_raw=""; s5_addr=""; s5_port=""; s5_user=""; s5_pass=""

while IFS= read -r line; do
  if [[ "$line" == ===TUN_RECORD_START===:* ]]; then
    flush_tun_record "$cur_tun" "$p_raw" "$s5_addr" "$s5_port" "$s5_user" "$s5_pass"
    cur_tun="${line#===TUN_RECORD_START===:}"; cur_tun="${cur_tun#/}"
    saw_proxy_flag=0; p_raw=""; s5_addr=""; s5_port=""; s5_user=""; s5_pass=""
  elif [[ "$line" == ARG:* ]]; then
    val="${line#ARG:}"
    if (( saw_proxy_flag == 1 )); then p_raw="$val"; saw_proxy_flag=0
    elif [[ "$val" == "--proxy" ]]; then saw_proxy_flag=1
    elif [[ "$val" == --proxy=* ]]; then p_raw="${val#--proxy=}"
    fi
  elif [[ "$line" == ENV:* ]]; then
    val="${line#ENV:}"
    case "$val" in
      PROXY=*)           p_raw="${val#PROXY=}" ;;
      SOCKS5_ADDR=*)     s5_addr="${val#SOCKS5_ADDR=}" ;;
      SOCKS5_PORT=*)     s5_port="${val#SOCKS5_PORT=}" ;;
      SOCKS5_USERNAME=*) s5_user="${val#SOCKS5_USERNAME=}" ;;
      SOCKS5_PASSWORD=*) s5_pass="${val#SOCKS5_PASSWORD=}" ;;
    esac
  fi
done < <(printf '%s\n' "${ALL_EXISTING_TUNS[@]}" | xargs -r -n 50 timeout 15 docker inspect --type container --format '===TUN_RECORD_START===:{{.Name}}
{{range .Args}}ARG:{{.}}
{{end}}{{range .Config.Env}}ENV:{{.}}
{{end}}' 2>/dev/null || true)
flush_tun_record "$cur_tun" "$p_raw" "$s5_addr" "$s5_port" "$s5_user" "$s5_pass"

declare -A TUN_BY_ID
for t in "${ALL_EXISTING_TUNS[@]}"; do TUN_BY_ID["${CTR_ID[$t]}"]="$t"; done

for cname in "${!CTR_NETMODE[@]}"; do
  case "$cname" in tun*|dind*|adnadedind*|internetincomewatchtower*|gluetun*) continue ;; esac
  netm="${CTR_NETMODE[$cname]}"
  [[ "$netm" == container:* ]] || continue
  parent="${netm#container:}"
  matched_tun=""
  if [[ -n "${TUN_APPS[$parent]+_}" ]]; then matched_tun="$parent"
  elif [[ -n "${TUN_BY_ID[$parent]:-}" ]]; then matched_tun="${TUN_BY_ID[$parent]}"
  fi
  if [[ -n "$matched_tun" ]]; then
    TUN_APPS["$matched_tun"]="${TUN_APPS[$matched_tun]:+${TUN_APPS[$matched_tun]} }${cname}"
  fi
done

#----------------------------------------------------------------------------
# 5. Doi chieu tung dong trong list voi TUN thuc te
#----------------------------------------------------------------------------
SELECTED_TUNS=()
declare -A SELECTED_SET TARGET_TO_TUNS DIR_SEL_COUNT
UNMATCHED_TARGETS=()
AMBIGUOUS_ERRORS=0

for target in "${TARGETS[@]}"; do
  matched=()
  for t in "${ALL_EXISTING_TUNS[@]}"; do [[ "$target" == "$t" ]] && matched+=("$t"); done
  if (( ${#matched[@]} == 0 )); then
    for t in "${ALL_EXISTING_TUNS[@]}"; do [[ -n "${TUN_PROXY_RAW[$t]:-}" && "$target" == "${TUN_PROXY_RAW[$t]}" ]] && matched+=("$t"); done
  fi
  if (( ${#matched[@]} == 0 )); then
    for t in "${ALL_EXISTING_TUNS[@]}"; do [[ -n "${TUN_HOSTPORT[$t]:-}" && "$target" == "${TUN_HOSTPORT[$t]}" ]] && matched+=("$t"); done
  fi
  if (( ${#matched[@]} == 0 )); then
    for t in "${ALL_EXISTING_TUNS[@]}"; do [[ -n "${TUN_HOST[$t]:-}" && "$target" == "${TUN_HOST[$t]}" ]] && matched+=("$t"); done
    if (( ${#matched[@]} > 1 )); then
      declare -A _uniq_hp=()
      for m in "${matched[@]}"; do _uniq_hp["${TUN_HOSTPORT[$m]}"]=1; done
      if (( ${#_uniq_hp[@]} > 1 )); then
        err "NGUY HIEM: IP '${target}' khop voi ${#matched[@]} proxy KHAC PORT:"
        for m in "${matched[@]}"; do echo "   - [${TUN_DIR[$m]}] $m -> ${TUN_MASKED[$m]}"; done
        err "Vui long ghi ro IP:PORT trong ${LIST_FILE}!"
        AMBIGUOUS_ERRORS=1; unset _uniq_hp; continue
      fi
      unset _uniq_hp
    fi
  fi

  if (( ${#matched[@]} > 1 && ALLOW_MULTI_FOLDER == 0 )); then
    err "CANH BAO: '${target}' xuat hien o ${#matched[@]} TUN khac nhau:"
    for m in "${matched[@]}"; do echo "   - [${TUN_DIR[$m]}] $m -> ${TUN_MASKED[$m]}"; done
    err "Ghi full proxy, hoac dung -d <folder>, hoac --multi-folder."
    AMBIGUOUS_ERRORS=1; continue
  fi

  if (( ${#matched[@]} == 0 )); then
    UNMATCHED_TARGETS+=("$target")
  else
    TARGET_TO_TUNS["$target"]="${matched[*]}"
    for m in "${matched[@]}"; do
      if [[ -z "${SELECTED_SET[$m]:-}" ]]; then
        SELECTED_SET["$m"]=1; SELECTED_TUNS+=("$m")
        d_m="${TUN_DIR[$m]}"
        DIR_SEL_COUNT["$d_m"]=$(( ${DIR_SEL_COUNT[$d_m]:-0} + 1 ))
      fi
    done
  fi
done

(( AMBIGUOUS_ERRORS == 1 )) && { err "Da dung lai vi co proxy mo ho/trung lap."; exit 1; }

if (( ${#UNMATCHED_TARGETS[@]} > 0 )); then
  warn "Cac dong sau KHONG tim thay container TUN nao tren VPS (giu lai trong ${LIST_FILE}):"
  for u in "${UNMATCHED_TARGETS[@]}"; do echo "   - $u"; done
  echo ""
fi

(( ${#SELECTED_TUNS[@]} == 0 )) && { warn "Khong co TUN container nao khop de xoa."; exit 0; }

#----------------------------------------------------------------------------
# 6. Hien thi ke hoach chi tiet (bao gom canh bao folder se bi XOA LUON)
#----------------------------------------------------------------------------
TOTAL_VPS_TUNS=${#ALL_EXISTING_TUNS[@]}
echo -e "${C_Y}==================== [KE HOACH XOA PROXY CHI DINH TOAN VPS] ====================${C_0}"
echo -e "  File list : ${C_C}${LIST_FILE}${C_0}"
echo -e "  Giu nguyen: ${C_G}$(( TOTAL_VPS_TUNS - ${#SELECTED_TUNS[@]} ))/${TOTAL_VPS_TUNS} TUN con lai tren VPS${C_0}"
echo -e "  Se xoa    : ${C_R}${#SELECTED_TUNS[@]} TUN${C_0} + App dinh kem:"
echo ""

for d_chk in "${!DIR_SEL_COUNT[@]}"; do
  tot_p="${DIR_TOTAL_PROXIES[$d_chk]:-0}"
  sel_c="${DIR_SEL_COUNT[$d_chk]:-0}"
  if (( CLEAN_EMPTY_FOLDER == 1 && tot_p > 0 && sel_c >= tot_p )); then
    echo -e "  ${C_R}[!] FOLDER HET SACH PROXY:${C_0} ${d_chk} (${sel_c}/${tot_p}) -> ${C_R}SE XOA HET CONTAINER SOT + XOA LUON FOLDER!${C_0}"
  else
    echo -e "  ${C_G}[*] CHI XOA PROXY (GIU FOLDER):${C_0} ${d_chk} (xoa ${sel_c}/${tot_p} proxy)"
  fi
done
echo ""

for t in "${SELECTED_TUNS[@]}"; do
  echo -e "  ${C_R}[-] Folder:${C_0} ${TUN_DIR[$t]}"
  echo -e "      ${C_R}TUN   :${C_0} $t (${CTR_STATUS[$t]:-?}) | ${C_Y}Proxy:${C_0} ${TUN_MASKED[$t]}"
  if [[ -n "${TUN_APPS[$t]:-}" ]]; then
    for a in ${TUN_APPS[$t]}; do echo -e "      └── App: $a (${CTR_STATUS[$a]:-?})"; done
  else
    echo "      └── (Khong co app container nao gan vao TUN nay)"
  fi
done
echo -e "${C_Y}================================================================================${C_0}"

if (( DRY_RUN == 1 )); then
  warn "[DRY-RUN] Che do xem truoc - Khong xoa container va khong sua file nao."
  exit 0
fi

if (( AUTO_YES != 1 )); then
  read -r -p "Xac nhan thuc thi ke hoach tren? (y/N): " confirm </dev/tty
  case "$confirm" in y|Y|yes|YES) ;; *) echo "Da huy thao tac."; exit 0 ;; esac
fi

#----------------------------------------------------------------------------
# 7. Thuc thi xoa an toan (App truoc -> TUN sau, moi lenh deu co timeout)
#----------------------------------------------------------------------------
TS=$(date +%Y%m%d_%H%M%S)
cp -a "$LIST_FILE" "${HISTORY_ROOT}/delete_proxies_${TS}.txt" 2>/dev/null || true

declare -A DELETED_TUN_OK DIR_DEL_CONTAINERS DIR_DEL_PROXIES DIR_DEL_INDICES TOUCHED_DIRS DIR_FAIL_CNT

for t in "${SELECTED_TUNS[@]}"; do
  d="${TUN_DIR[$t]}"
  app_fail=0; removed_apps=()

  if [[ -n "${TUN_APPS[$t]:-}" ]]; then
    for a in ${TUN_APPS[$t]}; do
      timeout 10 docker update --restart=no "$a" >/dev/null 2>&1 || true
      [[ "${CTR_STATUS[$a]:-}" == "running" ]] && timeout 10 docker stop -t 2 "$a" >/dev/null 2>&1 || true
      timeout 15 docker rm -f "$a" >/dev/null 2>&1 || true

      if timeout 8 docker inspect --type container "$a" >/dev/null 2>&1; then
        err "KHONG THE XOA App '$a' (timeout/treo) -> GIU LAI TUN '$t'!"
        app_fail=1
        DIR_FAIL_CNT["$d"]=$(( ${DIR_FAIL_CNT[$d]:-0} + 1 ))
      else
        rm -f "/var/lib/ii-flapguard/${a}.state" "/var/lib/ii-repocket-watchdog/${a}.state" 2>/dev/null || true
        removed_apps+=("$a")
        log "Da xoa App : $a"
      fi
    done
  fi

  (( app_fail == 1 )) && continue

  timeout 10 docker update --restart=no "$t" >/dev/null 2>&1 || true
  [[ "${CTR_STATUS[$t]:-}" == "running" ]] && timeout 10 docker stop -t 2 "$t" >/dev/null 2>&1 || true
  timeout 15 docker rm -f "$t" >/dev/null 2>&1 || true

  if timeout 8 docker inspect --type container "$t" >/dev/null 2>&1; then
    err "KHONG THE XOA TUN '$t' (timeout/treo)!"
    DIR_FAIL_CNT["$d"]=$(( ${DIR_FAIL_CNT[$d]:-0} + 1 ))
    continue
  fi

  log "Da xoa TUN : $t (${TUN_MASKED[$t]})"
  DELETED_TUN_OK["$t"]=1
  TOUCHED_DIRS["$d"]=1
  DIR_DEL_CONTAINERS["$d"]+="${t}"$'\n'
  for ra in "${removed_apps[@]}"; do DIR_DEL_CONTAINERS["$d"]+="${ra}"$'\n'; done
  [[ -n "${TUN_PROXY_RAW[$t]:-}" ]] && DIR_DEL_PROXIES["$d"]+="${TUN_PROXY_RAW[$t]}"$'\n'
  [[ -n "${TUN_INDEX[$t]:-}" ]] && DIR_DEL_INDICES["$d"]+=" ${TUN_INDEX[$t]}"
done

#----------------------------------------------------------------------------
# 8. Dong bo file & Xu ly folder het sach proxy (Option 1 vs Option 2)
#----------------------------------------------------------------------------
for d in "${!TOUCHED_DIRS[@]}"; do
  safe_d=$(echo "$d" | sed 's|^/||;s|/|__|g')
  bdir="${BACKUP_ROOT}/${TS}/${safe_d}"
  mkdir -p "$bdir" 2>/dev/null || true

  cfile="${d}/containernames.txt"
  pfile="${d}/proxies.txt"

  if [[ -f "$cfile" && -n "${DIR_DEL_CONTAINERS[$d]:-}" ]]; then
    cp -a "$cfile" "${bdir}/containernames.txt" 2>/dev/null || true
    del_c_tmp=$(mktemp); new_c_tmp=$(mktemp)
    printf '%s' "${DIR_DEL_CONTAINERS[$d]}" > "$del_c_tmp"
    LC_ALL=C awk 'NR==FNR { if ($0 != "") del[$0]=1; next } { line=$0; sub(/\r$/, "", line); if (!(line in del)) print $0 }' \
      "$del_c_tmp" "$cfile" > "$new_c_tmp"
    cat "$new_c_tmp" > "$cfile"
    rm -f "$del_c_tmp" "$new_c_tmp"
    log "Da dong bo $cfile"
  fi

  if [[ -f "$pfile" && -n "${DIR_DEL_PROXIES[$d]:-}" ]]; then
    cp -a "$pfile" "${bdir}/proxies.txt" 2>/dev/null || true
    del_p_tmp=$(mktemp); new_p_tmp=$(mktemp)
    printf '%s' "${DIR_DEL_PROXIES[$d]}" > "$del_p_tmp"
    LC_ALL=C awk '
      NR==FNR { p=$0; gsub(/\r$/, "", p); gsub(/^[ \t]+|[ \t]+$/, "", p); if (p != "") del[p]++; next }
      {
        orig=$0; line=$0; gsub(/\r$/, "", line); gsub(/^[ \t]+|[ \t]+$/, "", line);
        if (line == "" || line ~ /^#/) { print orig; next }
        if (del[line] > 0) { del[line]--; next }
        print orig
      }
    ' "$del_p_tmp" "$pfile" > "$new_p_tmp"
    cat "$new_p_tmp" > "$pfile"
    rm -f "$del_p_tmp" "$new_p_tmp"
    log "Da dong bo $pfile"
  fi

  rem_p=0; rem_t=0
  [[ -f "$pfile" ]] && rem_p=$(sed 's/\r$//' "$pfile" | awk '{gsub(/^[ \t]+|[ \t]+$/,""); if($0!="" && $0!~/^#/) c++} END{print c+0}')
  [[ -f "$cfile" ]] && rem_t=$(sed 's/\r$//' "$cfile" | awk '/^(tun|gluetun)/{c++} END{print c+0}')

  if (( CLEAN_EMPTY_FOLDER == 1 && rem_p == 0 && rem_t == 0 )); then
    if (( ${DIR_FAIL_CNT[$d]:-0} > 0 )); then
      warn "Folder $d het proxy nhung con ${DIR_FAIL_CNT[$d]} container bi treo -> GIU LAI FOLDER de xu ly tiep."
    else
      warn "Folder $d da het sach proxy -> Xoa het container con sot & xoa luon folder..."
      cp -a "${d}/properties.conf" "${bdir}/properties.conf" 2>/dev/null || true
      cp -a "${d}/connection_state.txt" "${bdir}/connection_state.txt" 2>/dev/null || true

      if [[ -f "$cfile" ]]; then
        mapfile -t rem_ctrs < <(sed 's/\r$//' "$cfile" | awk 'NF{print $1}')
        if (( ${#rem_ctrs[@]} > 0 )); then
          timeout 30 docker rm -f "${rem_ctrs[@]}" >/dev/null 2>&1 || {
            for rc_name in "${rem_ctrs[@]}"; do timeout 10 docker rm -f "$rc_name" >/dev/null 2>&1 || true; done
          }
          log "Da xoa ${#rem_ctrs[@]} container phu con sot (dind/watchtower/app)"
        fi
      fi

      if [[ -f "${d}/networks.txt" ]]; then
        while IFS= read -r net || [[ -n "$net" ]]; do
          net=$(echo "$net" | tr -d '\r[:space:]')
          [[ -n "$net" ]] && timeout 10 docker network rm "$net" >/dev/null 2>&1 || true
        done < "${d}/networks.txt"
      fi

      if [[ -f "${d}/subnets.txt" ]]; then
        while IFS= read -r sline || [[ -n "$sline" ]]; do
          [[ "$sline" =~ ^[^#] ]] || continue
          subnet=$(echo "$sline" | awk '{print $1}'); ip=$(echo "$sline" | awk '{print $2}')
          [[ -n "$subnet" && -n "$ip" ]] && iptables -t nat -D POSTROUTING -s "$subnet" -j SNAT --to-source "$ip" 2>/dev/null || true
        done < "${d}/subnets.txt"
      fi

      [[ "$PWD" == "$d"* ]] && cd / || true
      rm -rf "$d"
      log "Da xoa sach folder rong: $d (da backup config tai $bdir)"
      continue
    fi
  fi

  if (( PURGE_DATA == 1 )) && [[ -n "${DIR_DEL_INDICES[$d]:-}" ]]; then
    for idx in ${DIR_DEL_INDICES[$d]}; do
      [[ "$idx" =~ ^[0-9]+$ ]] || continue
      for dpath in \
        "${d}/mysterium-data/node${idx}" "${d}/traffmonetizerdata/data${idx}" \
        "${d}/bitping-data/data${idx}" "${d}/earnappdata/data${idx}" \
        "${d}/titan-data/data${idx}" "${d}/custom-chrome-data/data${idx}" \
        "${d}/custom-firefox-data/data${idx}" "${d}/chromedata/data${idx}" \
        "${d}/firefoxdata/data${idx}" "${d}/adnadedata/data${idx}"; do
        [[ -d "$dpath" ]] && { rm -rf "$dpath"; log "Da xoa thu muc data: $dpath"; }
      done
    done
  fi
done

#----------------------------------------------------------------------------
# 9. Don sach cac proxy da xoa khoi delete_proxies.txt
#----------------------------------------------------------------------------
declare -A TARGET_FULLY_DONE
for target in "${!TARGET_TO_TUNS[@]}"; do
  all_ok=1
  for t in ${TARGET_TO_TUNS[$target]}; do
    [[ -z "${DELETED_TUN_OK[$t]:-}" ]] && { all_ok=0; break; }
  done
  (( all_ok == 1 )) && TARGET_FULLY_DONE["$target"]=1
done

if (( ${#TARGET_FULLY_DONE[@]} > 0 )); then
  done_tmp=$(mktemp); new_list_tmp=$(mktemp)
  for dt in "${!TARGET_FULLY_DONE[@]}"; do printf '%s\n' "$dt" >> "$done_tmp"; done
  LC_ALL=C sed '1s/^\xEF\xBB\xBF//' "$LIST_FILE" | LC_ALL=C awk '
    NR==FNR { k=$0; gsub(/\r$/, "", k); gsub(/^[ \t]+|[ \t]+$/, "", k); if (k != "") done[k]=1; next }
    {
      orig=$0; line=$0; gsub(/\r$/, "", line); gsub(/^[ \t]+|[ \t]+$/, "", line);
      if (line ~ /^#/) { print orig; next }
      if (line == "") next
      if (line in done) next
      print orig
    }
  ' "$done_tmp" - > "$new_list_tmp"
  cat "$new_list_tmp" > "$LIST_FILE"
  rm -f "$done_tmp" "$new_list_tmp"
  log "Da don sach ${#TARGET_FULLY_DONE[@]} proxy khoi ${LIST_FILE} (giu nguyen quyen WinSCP)."
fi

echo -e "\n${C_G}HOAN TAT! Lich su & backup duoc luu tai: ${STATE_ROOT}${C_0}"

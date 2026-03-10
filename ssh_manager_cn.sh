#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

# ===== 运行状态 =====
DEFAULT_SSH_DIR="${HOME}/.ssh"
SSH_DIR="${SSH_MANAGER_DIR:-$DEFAULT_SSH_DIR}"
CONFIG_FILE=""
BACKUP_DIR=""
RUNNING=true

if [[ -t 1 ]]; then
  C_RESET='\033[0m'; C_BOLD='\033[1m'; C_DIM='\033[2m'
  C_CYAN='\033[36m'; C_GREEN='\033[32m'; C_YELLOW='\033[33m'; C_RED='\033[31m'
else
  C_RESET=''; C_BOLD=''; C_DIM=''; C_CYAN=''; C_GREEN=''; C_YELLOW=''; C_RED=''
fi

log_info(){ echo -e "${C_CYAN}ℹ${C_RESET} $*"; }
log_ok(){ echo -e "${C_GREEN}✔${C_RESET} $*"; }
log_warn(){ echo -e "${C_YELLOW}⚠${C_RESET} $*"; }
log_err(){ echo -e "${C_RED}✖${C_RESET} $*" >&2; }

cleanup_ui() { [[ -t 1 ]] && tput cnorm 2>/dev/null || true; }

screen_clear() {
  if [[ -t 1 ]] && [[ -n "${TERM:-}" ]]; then
    clear
  else
    printf "\n"
  fi
}

safe_exit() {
  cleanup_ui
  echo
  log_info "已安全退出。"
  exit 0
}

on_int() {
  RUNNING=false
  echo
  log_warn "检测到 Ctrl+C，正在安全退出..."
  safe_exit
}

trap on_int INT
trap cleanup_ui EXIT

update_ssh_paths() {
  SSH_DIR="$1"
  CONFIG_FILE="${SSH_DIR}/config"
  BACKUP_DIR="${SSH_DIR}/backups"
}

ensure_env() {
  mkdir -p "$SSH_DIR" "$BACKUP_DIR"
  chmod 700 "$SSH_DIR" || true
  [[ -f "$CONFIG_FILE" ]] || touch "$CONFIG_FILE"
  chmod 600 "$CONFIG_FILE" || true
}

pause() {
  echo
  read -r -p "按回车返回菜单..." _
}

input_nonempty() {
  local prompt="$1" val=""
  while [[ -z "$val" ]]; do
    read -r -p "$prompt" val
  done
  printf '%s' "$val"
}

validate_alias() { [[ "$1" =~ ^[a-zA-Z0-9._-]+$ ]]; }

backup_config() {
  local ts file
  ts="$(date +%Y%m%d_%H%M%S)"
  file="$BACKUP_DIR/config.$ts.bak"
  cp "$CONFIG_FILE" "$file"
  log_ok "已备份：$file"
}

host_exists() {
  local alias="$1"
  awk -v h="$alias" '$1=="Host" && $2==h {f=1} END{exit f?0:1}' "$CONFIG_FILE"
}

list_hosts() {
  screen_clear
  echo -e "${C_BOLD}主机列表（目录：$SSH_DIR）${C_RESET}"
  awk '/^Host[[:space:]]+/ {printf "  - %s\n", $2}' "$CONFIG_FILE" || true
}

show_host() {
  screen_clear
  local alias
  alias="$(input_nonempty '请输入主机别名: ')"
  if ! validate_alias "$alias"; then
    log_err "别名格式非法。"
    return
  fi
  awk -v h="$alias" '
    BEGIN{inblock=0;found=0}
    $1=="Host" && $2==h {inblock=1;found=1;print;next}
    $1=="Host" && inblock {exit}
    inblock{print}
    END{if(!found) exit 7}
  ' "$CONFIG_FILE" || log_warn "未找到该主机：$alias"
}

add_host() {
  screen_clear
  local alias host user port key
  alias="$(input_nonempty '别名: ')"
  validate_alias "$alias" || { log_err "别名仅允许字母/数字/._-"; return; }
  host="$(input_nonempty 'HostName(IP/域名): ')"
  user="$(input_nonempty 'User: ')"
  read -r -p "Port[22]: " port
  read -r -p "IdentityFile[~/.ssh/id_ed25519]: " key
  port="${port:-22}"
  key="${key:-~/.ssh/id_ed25519}"

  if host_exists "$alias"; then
    log_warn "已存在同名主机：$alias"
    return
  fi

  backup_config
  {
    echo
    echo "Host $alias"
    echo "    HostName $host"
    echo "    User $user"
    echo "    Port $port"
    echo "    IdentityFile $key"
    echo "    IdentitiesOnly yes"
  } >> "$CONFIG_FILE"
  log_ok "新增成功：$alias"
}

remove_host() {
  screen_clear
  local alias
  alias="$(input_nonempty '要删除的别名: ')"
  validate_alias "$alias" || { log_err "别名格式非法"; return; }
  if ! host_exists "$alias"; then
    log_warn "未找到主机：$alias"
    return
  fi

  read -r -p "确认删除 $alias ? [y/N]: " yn
  [[ "$yn" =~ ^[Yy]$ ]] || { log_info "已取消。"; return; }

  backup_config
  awk -v h="$alias" '
    $1=="Host" && $2==h {skip=1;next}
    $1=="Host" && skip {skip=0}
    !skip {print}
  ' "$CONFIG_FILE" > "$CONFIG_FILE.tmp"
  mv "$CONFIG_FILE.tmp" "$CONFIG_FILE"
  log_ok "删除完成：$alias"
}

test_host() {
  screen_clear
  local alias
  alias="$(input_nonempty '测试别名: ')"
  validate_alias "$alias" || { log_err "别名格式非法"; return; }
  if ssh -F "$CONFIG_FILE" -o BatchMode=yes -o ConnectTimeout=5 "$alias" exit 2>/dev/null; then
    log_ok "连通正常：$alias"
  else
    log_warn "连接失败：$alias"
  fi
}

connect_host() {
  screen_clear
  local alias
  alias="$(input_nonempty '连接别名: ')"
  validate_alias "$alias" || { log_err "别名格式非法"; return; }
  log_info "开始连接：$alias"
  ssh -F "$CONFIG_FILE" "$alias"
}

security_check() {
  screen_clear
  local p1 p2 warn=0
  p1="$(stat -c '%a' "$SSH_DIR" 2>/dev/null || echo 'unknown')"
  p2="$(stat -c '%a' "$CONFIG_FILE" 2>/dev/null || echo 'unknown')"
  [[ "$p1" == "700" ]] || { log_warn "$SSH_DIR 权限建议 700（当前 $p1）"; warn=1; }
  [[ "$p2" == "600" ]] || { log_warn "$CONFIG_FILE 权限建议 600（当前 $p2）"; warn=1; }

  while IFS= read -r key; do
    [[ -z "$key" ]] && continue
    key="${key/#\~/$HOME}"
    [[ -f "$key" ]] || { log_warn "密钥文件不存在：$key"; warn=1; }
  done < <(awk '/^[[:space:]]*IdentityFile[[:space:]]+/ {print $2}' "$CONFIG_FILE")

  [[ "$warn" -eq 0 ]] && log_ok "安全检查通过。"
}

settings_set_ssh_dir() {
  while true; do
    screen_clear
    echo -e "${C_BOLD}设置 > SSH目录${C_RESET}"
    echo "  当前目录: $SSH_DIR"
    echo "  [1] 使用默认目录 (~/.ssh)"
    echo "  [2] 使用自定义目录"
    echo "  [3] 返回"
    read -r -p "请选择[1-3]: " ch
    case "$ch" in
      1)
        update_ssh_paths "$DEFAULT_SSH_DIR"
        ensure_env
        log_ok "已切换到默认目录：$SSH_DIR"
        pause
        ;;
      2)
        read -r -p "输入自定义SSH目录路径: " custom
        [[ -n "$custom" ]] || { log_warn "路径不能为空"; pause; continue; }
        custom="${custom/#\~/$HOME}"
        update_ssh_paths "$custom"
        ensure_env
        log_ok "已切换目录：$SSH_DIR"
        pause
        ;;
      3)
        return
        ;;
      *)
        log_warn "无效选项"
        sleep 1
        ;;
    esac
  done
}

settings_menu() {
  while true; do
    screen_clear
    echo -e "${C_BOLD}设置${C_RESET}"
    echo "  [1] SSH目录设置"
    echo "  [2] 返回主菜单"
    read -r -p "请选择[1-2]: " ch
    case "$ch" in
      1) settings_set_ssh_dir ;;
      2) return ;;
      *) log_warn "无效选项"; sleep 1 ;;
    esac
  done
}

render_menu() {
  local idx="$1" total="$2"
  screen_clear
  echo -e "${C_BOLD}SSH 管理器（中文交互版）${C_RESET} ${C_DIM}↑/↓选择, 数字直达, Enter确认, Ctrl+C安全退出${C_RESET}"
  echo -e "${C_DIM}当前目录: $SSH_DIR${C_RESET}"
  echo "────────────────────────────────────────"

  local i=0
  while [[ $i -lt $total ]]; do
    local n=$((i+1))
    if [[ $i -eq $idx ]]; then
      echo -e "${C_GREEN}➤ [$n] ${MENU_ITEMS[$i]}${C_RESET}"
    else
      echo "  [$n] ${MENU_ITEMS[$i]}"
    fi
    i=$((i+1))
  done
}

handle_action() {
  local index="$1"
  case "$index" in
    0) list_hosts; pause ;;
    1) show_host; pause ;;
    2) add_host; pause ;;
    3) remove_host; pause ;;
    4) test_host; pause ;;
    5) connect_host; pause ;;
    6) backup_config; pause ;;
    7) security_check; pause ;;
    8) settings_menu ;;
    9) safe_exit ;;
    *) log_warn "无效操作"; sleep 1 ;;
  esac
}

menu_loop() {
  MENU_ITEMS=(
    "查看主机列表"
    "查看主机详情"
    "新增主机配置"
    "删除主机配置"
    "测试主机连通"
    "连接到主机"
    "备份配置"
    "安全检查"
    "设置"
    "退出"
  )

  local selected=0 total="${#MENU_ITEMS[@]}" key rest
  [[ -t 1 ]] && tput civis 2>/dev/null || true

  while $RUNNING; do
    render_menu "$selected" "$total"
    IFS= read -rsn1 key || true

    case "$key" in
      $'\x1b')
        IFS= read -rsn2 rest || true
        case "$rest" in
          "[A") selected=$(( (selected - 1 + total) % total )) ;;
          "[B") selected=$(( (selected + 1) % total )) ;;
        esac
        ;;
      "")
        handle_action "$selected"
        ;;
      [0-9])
        local digits="$key" next=""
        while IFS= read -rsn1 -t 0.05 next; do
          [[ "$next" =~ [0-9] ]] || break
          digits+="$next"
        done
        local pick=$((digits - 1))
        if [[ "$pick" -ge 0 && "$pick" -lt "$total" ]]; then
          selected="$pick"
          handle_action "$selected"
        fi
        ;;
      q|Q)
        safe_exit
        ;;
    esac
  done
}

usage() {
  cat <<'TXT'
用法:
  ./ssh_manager_cn.sh [--ssh-dir <目录>]

说明:
  --ssh-dir   启动时指定SSH目录（默认 ~/.ssh）
TXT
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --ssh-dir)
        [[ $# -ge 2 ]] || { log_err "--ssh-dir 需要参数"; exit 1; }
        update_ssh_paths "${2/#\~/$HOME}"
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        log_err "未知参数: $1"
        usage
        exit 1
        ;;
    esac
  done
}

main() {
  update_ssh_paths "$SSH_DIR"
  parse_args "$@"
  ensure_env
  menu_loop
}

main "$@"

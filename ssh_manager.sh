#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

# ===== Theme =====
if [[ -t 1 ]]; then
  C_RESET='\033[0m'
  C_BOLD='\033[1m'
  C_DIM='\033[2m'
  C_BLUE='\033[34m'
  C_CYAN='\033[36m'
  C_GREEN='\033[32m'
  C_YELLOW='\033[33m'
  C_RED='\033[31m'
else
  C_RESET='' C_BOLD='' C_DIM='' C_BLUE='' C_CYAN='' C_GREEN='' C_YELLOW='' C_RED=''
fi

icon_info="ℹ"
icon_ok="✔"
icon_warn="⚠"
icon_err="✖"

# ===== Defaults =====
CONFIG_FILE="${HOME}/.ssh/config"
SSH_DIR="${HOME}/.ssh"
BACKUP_DIR="${SSH_DIR}/backups"
DEFAULT_PORT=22
DEFAULT_KEY_TYPE="ed25519"
DRY_RUN=false
ASSUME_YES=false
VERBOSE=false

log_info() { echo -e "${C_CYAN}${icon_info}${C_RESET} $*"; }
log_ok() { echo -e "${C_GREEN}${icon_ok}${C_RESET} $*"; }
log_warn() { echo -e "${C_YELLOW}${icon_warn}${C_RESET} $*" >&2; }
log_err() { echo -e "${C_RED}${icon_err}${C_RESET} $*" >&2; }

die() {
  log_err "$*"
  exit 1
}

run_cmd() {
  if $DRY_RUN; then
    local rendered
    printf -v rendered "%q " "$@"
    echo "[dry-run] ${rendered% }"
    return 0
  fi
  "$@"
}

print_header() {
  printf "\n${C_BOLD}${C_BLUE}╔════════════════════════════════════╗${C_RESET}\n"
  printf "${C_BOLD}${C_BLUE}║          SSH Manager (Bash)        ║${C_RESET}\n"
  printf "${C_BOLD}${C_BLUE}╚════════════════════════════════════╝${C_RESET}\n"
}

usage() {
  cat <<'USAGE'
ssh_manager.sh - Manage SSH config and keys.

Usage:
  ssh_manager.sh [global options] <command> [command options]
  ssh_manager.sh interactive

Global options:
  --config <file>    SSH config file path (default: ~/.ssh/config)
  --dry-run          Print actions without applying changes
  --yes              Skip interactive confirmations
  --verbose          Print extra logs
  -h, --help         Show help

Commands:
  list
  show      --host <name>
  add       --host <name> --hostname <addr> --user <name> [--port <n>] [--identity <file>]
  remove    --host <name>
  test      --host <name>
  connect   --host <name>
  keygen    --name <file> [--type ed25519|rsa] [--comment <text>]
  backup
  restore   --file <backup_file>
  check
  interactive
USAGE
}

verbose() { $VERBOSE && echo -e "${C_DIM}[debug] $*${C_RESET}"; }

ensure_ssh_layout() {
  run_cmd mkdir -p "$SSH_DIR" "$BACKUP_DIR"
  run_cmd chmod 700 "$SSH_DIR"
  if [[ ! -f "$CONFIG_FILE" ]]; then
    run_cmd touch "$CONFIG_FILE"
  fi
  run_cmd chmod 600 "$CONFIG_FILE"
}

confirm() {
  local message="$1"
  if $ASSUME_YES; then
    return 0
  fi
  read -r -p "$message [y/N]: " ans
  [[ "$ans" =~ ^[Yy]$ ]]
}

validate_host_alias() {
  local h="$1"
  [[ "$h" =~ ^[a-zA-Z0-9._-]+$ ]] || die "Invalid host alias: $h"
}

backup_config() {
  ensure_ssh_layout
  local ts dest
  ts="$(date +%Y%m%d_%H%M%S)"
  dest="$BACKUP_DIR/config.$ts.bak"
  run_cmd cp "$CONFIG_FILE" "$dest"
  log_ok "Backup created: $dest"
}

list_hosts() {
  ensure_ssh_layout
  local hosts
  hosts="$(awk '/^Host[[:space:]]+/ {print $2}' "$CONFIG_FILE")"
  if [[ -z "$hosts" ]]; then
    log_info "No hosts found in $CONFIG_FILE"
    return 0
  fi
  echo -e "${C_BOLD}Configured hosts:${C_RESET}"
  awk '/^Host[[:space:]]+/ {printf "  • %s\n", $2}' "$CONFIG_FILE"
}

show_host() {
  local host="$1"
  validate_host_alias "$host"
  ensure_ssh_layout
  awk -v h="$host" '
    BEGIN {inblock=0; found=0}
    $1=="Host" && $2==h {inblock=1; found=1; print; next}
    $1=="Host" && inblock {exit}
    inblock {print}
    END {if (!found) exit 44}
  ' "$CONFIG_FILE" || {
    [[ $? -eq 44 ]] && die "Host not found: $host"
    die "Unable to read host block: $host"
  }
}

host_exists() {
  local host="$1"
  [[ -f "$CONFIG_FILE" ]] || return 1
  awk -v h="$host" '$1=="Host" && $2==h {found=1} END {exit(found?0:1)}' "$CONFIG_FILE"
}

add_host() {
  local host="$1" hostname="$2" user="$3" port="$4" identity="$5"
  validate_host_alias "$host"
  ensure_ssh_layout

  if host_exists "$host"; then
    die "Host already exists: $host"
  fi

  backup_config
  if ! $DRY_RUN; then
    {
      echo
      echo "Host $host"
      echo "    HostName $hostname"
      echo "    User $user"
      echo "    Port $port"
      echo "    IdentityFile $identity"
      echo "    IdentitiesOnly yes"
    } >> "$CONFIG_FILE"
  else
    echo "[dry-run] append Host block for $host to $CONFIG_FILE"
  fi
  log_ok "Host added: $host"
}

remove_host() {
  local host="$1"
  validate_host_alias "$host"
  ensure_ssh_layout

  if ! host_exists "$host"; then
    die "Host not found: $host"
  fi

  confirm "Remove host '$host'?" || {
    log_info "Cancelled."
    return 0
  }

  backup_config
  if ! $DRY_RUN; then
    awk -v h="$host" '
      $1=="Host" && $2==h {skip=1; next}
      $1=="Host" && skip {skip=0}
      !skip {print}
    ' "$CONFIG_FILE" > "$CONFIG_FILE.tmp"
    mv "$CONFIG_FILE.tmp" "$CONFIG_FILE"
  else
    echo "[dry-run] remove Host block for $host from $CONFIG_FILE"
  fi
  log_ok "Host removed: $host"
}

test_host() {
  local host="$1"
  validate_host_alias "$host"
  ssh -o BatchMode=yes -o ConnectTimeout=5 "$host" exit
  log_ok "Connectivity test passed: $host"
}

connect_host() {
  local host="$1"
  validate_host_alias "$host"
  log_info "Connecting to $host ..."
  ssh "$host"
}

keygen() {
  local name="$1" type="$2" comment="$3"
  ensure_ssh_layout
  local path="$SSH_DIR/$name"
  [[ -e "$path" ]] && die "File already exists: $path"
  run_cmd ssh-keygen -t "$type" -f "$path" -C "$comment"
  if ! $DRY_RUN; then
    run_cmd chmod 600 "$path"
    run_cmd chmod 644 "$path.pub"
  fi
  log_ok "Key created: $path"
}

restore_config() {
  local backup_file="$1"
  [[ -f "$backup_file" ]] || die "Backup file not found: $backup_file"
  ensure_ssh_layout
  confirm "Restore config from '$backup_file'?" || {
    log_info "Cancelled."
    return 0
  }
  if ! $DRY_RUN; then
    cp "$backup_file" "$CONFIG_FILE"
    chmod 600 "$CONFIG_FILE"
  else
    echo "[dry-run] cp '$backup_file' '$CONFIG_FILE'"
  fi
  log_ok "Config restored from backup."
}

check_security() {
  ensure_ssh_layout
  local failed=0

  local ssh_perm cfg_perm
  ssh_perm="$(stat -c '%a' "$SSH_DIR")"
  cfg_perm="$(stat -c '%a' "$CONFIG_FILE")"

  [[ "$ssh_perm" == "700" ]] || { log_warn "$SSH_DIR permission should be 700 (current: $ssh_perm)"; failed=1; }
  [[ "$cfg_perm" == "600" ]] || { log_warn "$CONFIG_FILE permission should be 600 (current: $cfg_perm)"; failed=1; }

  awk '/^[[:space:]]*IdentityFile[[:space:]]+/ {print $2}' "$CONFIG_FILE" | while read -r key_path; do
    expanded="${key_path/#\~/$HOME}"
    if [[ ! -f "$expanded" ]]; then
      log_warn "IdentityFile not found: $key_path"
      failed=1
    fi
  done

  if [[ "$failed" -eq 0 ]]; then
    log_ok "Security check passed."
  else
    log_warn "Security check completed with warnings."
  fi
}

interactive_menu() {
  ensure_ssh_layout
  while true; do
    print_header
    echo "1) List hosts"
    echo "2) Show host"
    echo "3) Add host"
    echo "4) Remove host"
    echo "5) Test host connectivity"
    echo "6) Backup config"
    echo "7) Security check"
    echo "8) Generate SSH key"
    echo "9) Exit"
    echo
    read -r -p "Select an action [1-9]: " choice

    case "$choice" in
      1) list_hosts ;;
      2)
        read -r -p "Host alias: " host
        show_host "$host"
        ;;
      3)
        read -r -p "Host alias: " host
        read -r -p "HostName (IP/domain): " hostname
        read -r -p "User: " user
        read -r -p "Port [22]: " port
        read -r -p "IdentityFile [~/.ssh/id_ed25519]: " identity
        port="${port:-22}"
        identity="${identity:-~/.ssh/id_ed25519}"
        add_host "$host" "$hostname" "$user" "$port" "$identity"
        ;;
      4)
        read -r -p "Host alias: " host
        remove_host "$host"
        ;;
      5)
        read -r -p "Host alias: " host
        test_host "$host"
        ;;
      6) backup_config ;;
      7) check_security ;;
      8)
        read -r -p "Key filename (under ~/.ssh): " key_name
        read -r -p "Type [ed25519]: " key_type
        read -r -p "Comment [generated-by-ssh_manager]: " key_comment
        key_type="${key_type:-ed25519}"
        key_comment="${key_comment:-generated-by-ssh_manager}"
        keygen "$key_name" "$key_type" "$key_comment"
        ;;
      9)
        log_info "Bye."
        break
        ;;
      *) log_warn "Invalid option." ;;
    esac

    echo
    read -r -p "Press Enter to continue..." _
  done
}

parse_globals() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --config)
        CONFIG_FILE="$2"
        SSH_DIR="$(dirname "$CONFIG_FILE")"
        BACKUP_DIR="$SSH_DIR/backups"
        shift 2
        ;;
      --dry-run) DRY_RUN=true; shift ;;
      --yes) ASSUME_YES=true; shift ;;
      --verbose) VERBOSE=true; shift ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        break
        ;;
    esac
  done
  REMAINING_ARGS=("$@")
}

main() {
  if [[ $# -eq 0 ]]; then
    usage
    exit 0
  fi

  parse_globals "$@"
  set -- "${REMAINING_ARGS[@]}"

  local cmd="${1:-}"
  [[ -n "$cmd" ]] || { usage; exit 1; }
  shift || true

  case "$cmd" in
    list)
      list_hosts
      ;;
    show)
      local host=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --host) host="$2"; shift 2 ;;
          *) die "Unknown option for show: $1" ;;
        esac
      done
      [[ -n "$host" ]] || die "show requires --host"
      show_host "$host"
      ;;
    add)
      local host="" hostname="" user="" port="$DEFAULT_PORT" identity="~/.ssh/id_ed25519"
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --host) host="$2"; shift 2 ;;
          --hostname) hostname="$2"; shift 2 ;;
          --user) user="$2"; shift 2 ;;
          --port) port="$2"; shift 2 ;;
          --identity) identity="$2"; shift 2 ;;
          *) die "Unknown option for add: $1" ;;
        esac
      done
      [[ -n "$host" && -n "$hostname" && -n "$user" ]] || die "add requires --host --hostname --user"
      add_host "$host" "$hostname" "$user" "$port" "$identity"
      ;;
    remove)
      local host=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --host) host="$2"; shift 2 ;;
          *) die "Unknown option for remove: $1" ;;
        esac
      done
      [[ -n "$host" ]] || die "remove requires --host"
      remove_host "$host"
      ;;
    test)
      local host=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --host) host="$2"; shift 2 ;;
          *) die "Unknown option for test: $1" ;;
        esac
      done
      [[ -n "$host" ]] || die "test requires --host"
      test_host "$host"
      ;;
    connect)
      local host=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --host) host="$2"; shift 2 ;;
          *) die "Unknown option for connect: $1" ;;
        esac
      done
      [[ -n "$host" ]] || die "connect requires --host"
      connect_host "$host"
      ;;
    keygen)
      local name="" type="$DEFAULT_KEY_TYPE" comment="generated-by-ssh_manager"
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --name) name="$2"; shift 2 ;;
          --type) type="$2"; shift 2 ;;
          --comment) comment="$2"; shift 2 ;;
          *) die "Unknown option for keygen: $1" ;;
        esac
      done
      [[ -n "$name" ]] || die "keygen requires --name"
      keygen "$name" "$type" "$comment"
      ;;
    backup)
      backup_config
      ;;
    restore)
      local file=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --file) file="$2"; shift 2 ;;
          *) die "Unknown option for restore: $1" ;;
        esac
      done
      [[ -n "$file" ]] || die "restore requires --file"
      restore_config "$file"
      ;;
    check)
      check_security
      ;;
    interactive)
      interactive_menu
      ;;
    -h|--help|help)
      usage
      ;;
    *)
      die "Unknown command: $cmd"
      ;;
  esac
}

main "$@"

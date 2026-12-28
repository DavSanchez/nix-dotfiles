#!/usr/bin/env bash
# Read-only inventory of unmanaged services/files and known indicators from the
# October 2026 user-level "nix-update"/"fwupd" backdoor (NixOS and macOS).
# Exits 0 when clean and 1 when any WARN finding is printed.
set -euo pipefail

if [[ -n "${JUST_TRACE:-}" ]]; then set -x; fi

findings=0

warn() {
  findings=$((findings + 1))
  printf 'WARN: %s\n' "$*"
}

info() { printf '%s\n' "$*"; }

section() { printf '\n== %s ==\n' "$*"; }

C2_IP="139.180.189.72"
IOC_SHA256="39757ff17030e983082ea45fe748092f6574774586e6f034d260dc37411b39c9"
IOC_RE='pytorch-models-cdn|139\.180\.189\.72|ligolo|sys1og'
HISTORY_RE='pytorch-models-cdn|139\.180\.189\.72|ligolo|sys1og|nix-update'

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

is_nixos() { [[ -e /etc/NIXOS ]]; }

check_ioc_paths() {
  section "Known IOC paths"
  local p
  for p in \
    "$HOME/.sys1og.conf" \
    "$HOME/.config/systemd/user/nix-update.service" \
    "$HOME/.config/systemd/user/nix-update.timer" \
    "$HOME/.config/systemd/user/fwupd.service"; do
    if [[ -e $p || -L $p ]]; then
      warn "present: $p"
    else
      info "absent: $p"
    fi
  done
}

check_home_nix() {
  section "$HOME/.local/share/nix"
  local dir="$HOME/.local/share/nix"
  local entry base digest
  if [[ ! -d $dir ]]; then
    info "absent"
    return
  fi
  while IFS= read -r -d '' entry; do
    base=${entry##*/}
    case "$base" in
      repl-history | trusted-settings.json) info "ok: $base" ;;
      nix-update)
        warn "suspicious file: $entry"
        digest=$(sha256_of "$entry" || true)
        if [[ -n $digest ]]; then
          info "  sha256: $digest"
          if printf '%s\n' "$digest" | grep -qxF "$IOC_SHA256"; then
            warn "  hash matches the known backdoor sample"
          fi
        fi
        ;;
      *) warn "unexpected entry: $entry" ;;
    esac
  done < <(find "$dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
}

check_linux_user_units() {
  [[ "$(uname -s)" == Linux ]] || return 0
  section "Home-managed systemd user units"
  local dir="$HOME/.config/systemd/user"
  local f name target
  if [[ ! -d $dir ]]; then
    info "absent: $dir"
    return
  fi
  while IFS= read -r -d '' f; do
    name=${f##*/}
    case "$name" in
      nix-update* | fwupd* | nix-auto*)
        warn "suspicious user unit: $f"; continue
        ;;
    esac
    if [[ -L $f ]]; then
      target=$(readlink -f "$f" 2>/dev/null || true)
      case "$target" in
        /nix/store/*) info "ok (store symlink): $f" ;;
        *) warn "symlink outside /nix/store: $f -> ${target:-(unresolved)}" ;;
      esac
    else
      warn "regular file (not Nix-managed): $f"
    fi
  done < <(find "$dir" -maxdepth 2 \( -type f -o -type l \) -print0 2>/dev/null)
}

check_linux_units_and_processes() {
  [[ "$(uname -s)" == Linux ]] || return 0
  section "systemd unit names matching incident names"
  local hits pat
  hits=$(systemctl list-unit-files --no-pager 2>/dev/null | grep -Ei 'nix-update|nix-auto|fwupd' || true)
  if [[ -n $hits ]]; then
    warn "unit files matching incident names:"
    printf '%s\n' "$hits"
  else
    info "none"
  fi

  section "Processes matching incident names"
  pat='nix-update|nix-auto-update|pytorch-models-cdn|ligolo|sys1og'
  if is_nixos; then pat="$pat|fwupd"; fi
  # shellcheck disable=SC2009 # need full argv, and pgrep -a is not portable to macOS
  hits=$(ps -axo pid=,user=,args= 2>/dev/null | grep -Ei "$pat" | grep -vEi 'grep|audit-unmanaged' || true)
  if [[ -n $hits ]]; then
    warn "matching processes:"
    printf '%s\n' "$hits"
  else
    info "none"
  fi
}

check_nixos_systemd_units() {
  is_nixos || return 0
  section "NixOS systemd units outside /nix/store"
  local before=$findings
  local unit path resolved f
  while IFS= read -r unit; do
    [[ -n $unit ]] || continue
    path=$(systemctl show -p FragmentPath --value "$unit" 2>/dev/null || true)
    [[ -n $path ]] || continue
    resolved=$(readlink -f "$path" 2>/dev/null || printf '%s' "$path")
    case "$resolved" in
      /nix/store/*) ;;
      *) warn "unit outside /nix/store: $unit -> $resolved" ;;
    esac
  done < <(systemctl list-units --all --type=service --type=timer --no-legend --no-pager 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i ~ /\.(service|timer)$/) { print $i; exit }}')
  while IFS= read -r -d '' f; do
    resolved=$(readlink -f "$f" 2>/dev/null || printf '%s' "$f")
    case "$resolved" in
      /nix/store/*) ;;
      *) warn "unit file outside /nix/store: $f -> $resolved" ;;
    esac
  done < <(find -L /etc/systemd/system /etc/systemd/user /run/systemd/system -maxdepth 4 -type f -print0 2>/dev/null)
  if [[ $findings -eq $before ]]; then
    info "all checked units resolve into /nix/store"
  fi
}

check_autostart() {
  [[ "$(uname -s)" == Linux ]] || return 0
  section "User XDG autostart entries"
  local dir="$HOME/.config/autostart"
  local f target
  if [[ ! -d $dir ]]; then
    info "absent"
    return
  fi
  while IFS= read -r -d '' f; do
    if [[ -L $f ]]; then
      target=$(readlink -f "$f" 2>/dev/null || true)
      case "$target" in
        /nix/store/*) info "ok (store symlink): $f" ;;
        *) warn "autostart symlink outside /nix/store: $f -> ${target:-(unresolved)}" ;;
      esac
    else
      warn "autostart entry not Nix-managed: $f"
    fi
  done < <(find "$dir" -maxdepth 1 \( -type f -o -type l \) -print0 2>/dev/null)
}

check_launchd() {
  [[ "$(uname -s)" == Darwin ]] || return 0
  section "launchd agents and daemons"
  local dir f name content before
  for dir in "$HOME/Library/LaunchAgents" /Library/LaunchAgents /Library/LaunchDaemons; do
    if [[ ! -d $dir ]]; then
      info "absent: $dir"
      continue
    fi
    before=$findings
    while IFS= read -r -d '' f; do
      name=${f##*/}
      case "$name" in
        *nix-update* | *fwupd* | *sys1og* | *ligolo*)
          warn "suspicious launchd plist: $f"; continue
          ;;
      esac
      content=$(plutil -p "$f" 2>/dev/null || cat "$f" 2>/dev/null || true)
      if printf '%s\n' "$content" | grep -Eiq "$IOC_RE"; then
        warn "launchd plist contains IOC string: $f"
        continue
      fi
      # Home Manager and nix-darwin write regular plists referencing /nix/store;
      # app agents reference /Applications or /Library. Anything else needs eyes.
      if printf '%s\n' "$content" | grep -Eq '/nix/store/|/Applications/|/Library/|/opt/|/usr/|/System/'; then
        info "ok: $f"
      else
        warn "launchd plist references no /nix/store, /Applications or system path: $f"
      fi
    done < <(find "$dir" -maxdepth 1 -type f -name '*.plist' -print0 2>/dev/null)
    if [[ $findings -eq $before ]]; then
      info "all plists in $dir look managed"
    fi
  done
  if command -v launchctl >/dev/null 2>&1; then
    section "Non-Apple launchd jobs"
    launchctl list 2>/dev/null | awk 'NR == 1 || $3 !~ /com\.apple\./' | head -n 80
  fi
}

check_cron() {
  section "Cron"
  local out hits
  if command -v crontab >/dev/null 2>&1; then
    out=$(crontab -l 2>&1 || true)
    case "$out" in
      "" | *"no crontab for"*) info "no user crontab" ;;
      *)
        warn "user crontab present:"
        printf '%s\n' "$out"
        ;;
    esac
  else
    info "crontab not installed"
  fi
  hits=$(grep -REi "$IOC_RE" /etc/crontab /etc/cron.d 2>/dev/null || true)
  if [[ -n $hits ]]; then
    warn "cron IOC match:"
    printf '%s\n' "$hits"
  else
    info "no IOC strings in system cron"
  fi
}

check_tmp_iocs() {
  section "Temporary directories for IOC names"
  local f
  local found=0
  while IFS= read -r -d '' f; do
    warn "suspicious temporary file: $f"
    found=1
  done < <(find /tmp /var/tmp /dev/shm -maxdepth 3 \( -name 'nix-update*' -o -name '.sys1og*' \) -print0 2>/dev/null)
  if [[ $found -eq 0 ]]; then
    info "none"
  fi
}

check_network() {
  section "Connections to known C2 ($C2_IP)"
  local hits=""
  if command -v ss >/dev/null 2>&1; then
    hits=$(ss -tunap 2>/dev/null | grep -F "$C2_IP" || true)
  fi
  if [[ -z $hits ]] && command -v lsof >/dev/null 2>&1; then
    hits=$(lsof -nP -i "@$C2_IP" 2>/dev/null || true)
  fi
  if [[ -z $hits ]] && command -v netstat >/dev/null 2>&1; then
    hits=$(netstat -an 2>/dev/null | grep -F "$C2_IP" || true)
  fi
  if [[ -n $hits ]]; then
    warn "connection/state to $C2_IP:"
    printf '%s\n' "$hits"
  else
    info "none observed (unprivileged scan; only sockets visible to this user are checked)"
  fi
}

check_history() {
  section "Shell history IOC matches"
  local f m found=0
  for f in "$HOME/.bash_history" "$HOME/.zsh_history" "$HOME/.local/share/fish/fish_history" "$HOME/.config/fish/fish_history"; do
    [[ -f $f ]] || continue
    m=$(grep -nEi "$HISTORY_RE" "$f" 2>/dev/null || true)
    if [[ -n $m ]]; then
      warn "history match in $f:"
      printf '%s\n' "$m"
      found=1
    fi
  done
  if [[ $found -eq 0 ]]; then
    info "none"
  fi
}

main() {
  info "read-only audit on $(hostname) as $(id -un) ($(uname -s))"
  check_ioc_paths
  check_home_nix
  check_linux_user_units
  check_linux_units_and_processes
  check_nixos_systemd_units
  check_autostart
  check_launchd
  check_cron
  check_tmp_iocs
  check_network
  check_history
  section "Summary"
  if [[ $findings -eq 0 ]]; then
    info "clean: no findings"
  else
    info "$findings finding(s) — review the WARN lines above"
    exit 1
  fi
}

main "$@"

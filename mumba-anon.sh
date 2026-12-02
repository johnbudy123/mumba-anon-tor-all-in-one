#!/usr/bin/env bash
# SurfAnon / Mumba-Anon Control Panel for Linux Mint / Ubuntu
# Controls local Tor/AnonSurf services, IP checks, hostname and MAC randomization.
# On OFF it restores the real working state of firewall, DNS and NetworkManager.
set -Eeuo pipefail

APP="Mumba-Anon Control Panel"
GREEN='\033[1;32m'; RED='\033[1;31m'; YELLOW='\033[1;33m'
CYAN='\033[1;36m'; BLUE='\033[1;34m'; MAGENTA='\033[1;35m'
WHITE='\033[1;37m'; RESET='\033[0m'

STATE_DIR="/var/lib/mumba-anon"
RESOLV_BAK="$STATE_DIR/resolv.conf"
RESOLV_MODE="$STATE_DIR/resolv.mode"
IPT_BAK="$STATE_DIR/iptables.rules"
IP6T_BAK="$STATE_DIR/ip6tables.rules"
NM_CONN="$STATE_DIR/nm.conn"
ANON_MARK="$STATE_DIR/anonsurf.active"

has() { command -v "$1" >/dev/null 2>&1; }
pause() { echo; read -r -p "Press Enter to continue..." _; }
line() { printf '%b\n' "${CYAN}────────────────────────────────────────────────────────${RESET}"; }
ok() { printf '%b\n' "${GREEN}[OK]${RESET} $*"; }
warn() { printf '%b\n' "${YELLOW}[!]${RESET} $*"; }
err() { printf '%b\n' "${RED}[ERROR]${RESET} $*"; }

need_root() {
  if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
    exec sudo -E bash "$0" "$@"
  fi
}

service_state() {
  local svc="$1"
  if ! systemctl list-unit-files "${svc}.service" --no-legend 2>/dev/null | grep -q "${svc}.service"; then
    printf '%b' "${YELLOW}not installed${RESET}"
  elif systemctl is-active --quiet "$svc"; then
    printf '%b' "${GREEN}RUNNING${RESET}"
  else
    printf '%b' "${RED}STOPPED${RESET}"
  fi
}

anon_state() {
  if [[ -f "$ANON_MARK" ]]; then
    if has anonsurf && anonsurf status >/dev/null 2>&1; then
      printf '%b' "${GREEN}ACTIVE${RESET}"
    else
      printf '%b' "${YELLOW}marker set (restore pending)${RESET}"
    fi
  else
    printf '%b' "${RED}OFF${RESET}"
  fi
}

anon_rules_present() {
  iptables -t nat -S 2>/dev/null | grep -qE '9040|9050' && return 0
  iptables -S 2>/dev/null | grep -qE '9040|9050' && return 0
  return 1
}

tor_pct() {
  local p
  p="$(journalctl -u tor@default --since "-4 min" --no-pager 2>/dev/null | grep -o 'Bootstrapped [0-9]*%' | tail -n1)"
  printf '%s' "${p:-no progress logged}"
}

tor_bootstrapped() {
  journalctl -u tor@default --since "-4 min" --no-pager 2>/dev/null | grep -q 'Bootstrapped 100%'
}

wait_tor_boot() {
  local secs="${1:-90}" i
  for ((i = 0; i < secs; i++)); do
    tor_bootstrapped && return 0
    sleep 1
  done
  return 1
}

socks_up() {
  timeout 3 bash -c 'cat < /dev/null > /dev/tcp/127.0.0.1/9050' 2>/dev/null
}

net_up() {
  timeout 4 getent hosts one.one.one.one >/dev/null 2>&1 && return 0
  timeout 4 ping -c1 -W2 1.1.1.1 >/dev/null 2>&1
}

current_iface() {
  ip -o route show default 2>/dev/null | awk 'NR==1 {print $5}'
}

show_header() {
  clear 2>/dev/null || true
  printf '%b\n' "${MAGENTA}╔════════════════════════════════════════════════════════╗"
  printf '%b\n' "║                 MUMBA-ANON CONTROL PANEL               ║"
  printf '%b\n' "║       MADE IN PAKISTAN 🇵🇰 • TOR & ANONSURF TOOLS        ║"
  printf '%b\n' "╚════════════════════════════════════════════════════════╝${RESET}"
  printf " Host: ${WHITE}%s${RESET}   Interface: ${WHITE}%s${RESET}\n" "$(hostname)" "${IFACE:-not detected}"
  printf " AnonSurf: %b   Tor(default): %b\n" "$(anon_state)" "$(service_state tor@default)"
  if anon_rules_present; then
    printf " NAT rules: ${YELLOW}present${RESET}\n"
  else
    printf " NAT rules: ${GREEN}clean${RESET}\n"
  fi
  if [[ -s "$IPT_BAK" ]]; then
    printf " Snapshot: ${GREEN}available${RESET} (%s)\n" "$(date -r "$IPT_BAK" '+%Y-%m-%d %H:%M' 2>/dev/null || echo '?')"
  else
    printf " Snapshot: ${YELLOW}none yet${RESET} (created automatically by ALL ON)\n"
  fi
  line
}

# ---------- snapshot / restore ----------

snapshot_net_state() {
  mkdir -p "$STATE_DIR"; chmod 700 "$STATE_DIR"
  if [[ -L /etc/resolv.conf ]]; then
    printf 'symlink:%s\n' "$(readlink /etc/resolv.conf)" > "$RESOLV_MODE"
    rm -f "$RESOLV_BAK"
  else
    printf 'file\n' > "$RESOLV_MODE"
    cat /etc/resolv.conf > "$RESOLV_BAK" 2>/dev/null || : > "$RESOLV_BAK"
  fi
  if has iptables-save; then iptables-save > "$IPT_BAK" 2>/dev/null || rm -f "$IPT_BAK"; fi
  if has ip6tables-save; then ip6tables-save > "$IP6T_BAK" 2>/dev/null || rm -f "$IP6T_BAK"; fi
  nmcli -t -f NAME connection show --active 2>/dev/null | head -n1 > "$NM_CONN" || : > "$NM_CONN"
  : > "$ANON_MARK"
  ok "Working network state snapshot saved to $STATE_DIR."
}

purge_anon_rules() {
  local t rule
  for t in nat filter mangle; do
    while IFS= read -r rule; do
      [[ -n "$rule" ]] || continue
      iptables -t "$t" ${rule/-A /-D } 2>/dev/null || true
    done < <(iptables -t "$t" -S 2>/dev/null | grep '^-A ' | grep -E '9040|9050|anonsurf|127\.0\.0\.1' || true)
    ip6tables -t "$t" -F 2>/dev/null || true
  done
  for p in INPUT OUTPUT FORWARD; do iptables -P "$p" ACCEPT 2>/dev/null || true; done
}

restore_dns() {
  local mode="file"
  [[ -r "$RESOLV_MODE" ]] && mode="$(cat "$RESOLV_MODE" 2>/dev/null || echo file)"

  if [[ "$mode" == symlink:* ]]; then
    local target="${mode#symlink:}"
    if [[ "$target" == *stub-resolv.conf ]] && ! systemctl is-active --quiet systemd-resolved; then
      printf 'nameserver 1.1.1.1\nnameserver 9.9.9.9\n' > /etc/resolv.conf
    else
      ln -sfn "$target" /etc/resolv.conf
    fi
  elif [[ -s "$RESOLV_BAK" ]]; then
    cp -f "$RESOLV_BAK" /etc/resolv.conf
  elif systemctl is-active --quiet systemd-resolved; then
    ln -sfn ../run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
  else
    printf 'nameserver 1.1.1.1\nnameserver 9.9.9.9\n' > /etc/resolv.conf
  fi
}

reconnect_network() {
  local conn
  conn="$(cat "$NM_CONN" 2>/dev/null || true)"
  systemctl restart systemd-resolved 2>/dev/null || true
  resolvectl flush-caches 2>/dev/null || true
  if [[ -n "$conn" ]] && has nmcli; then
    nmcli connection modify "$conn" ipv4.ignore-auto-dns no 2>/dev/null || true
    nmcli connection modify "$conn" ipv6.ignore-auto-dns no 2>/dev/null || true
    nmcli connection up "$conn" >/dev/null 2>&1 || true
  fi
  nmcli general reload 2>/dev/null || true
  systemctl restart NetworkManager 2>/dev/null || true
}

verify_net() {
  local i
  for i in $(seq 1 10); do
    net_up && return 0
    sleep 1
  done
  return 1
}

restore_net_state() {
  local restored=0
  echo "Stopping AnonSurf / Tor..."
  if has anonsurf; then timeout 60 anonsurf stop >/dev/null 2>&1 || true; fi
  systemctl stop tor@default tor >/dev/null 2>&1 || true

  if [[ -s "$IPT_BAK" ]] && has iptables-restore; then
    if iptables-restore < "$IPT_BAK" 2>/dev/null; then restored=1; fi
  fi
  if [[ "$restored" -eq 0 ]]; then
    warn "iptables snapshot restore failed; removing AnonSurf rules individually instead."
    purge_anon_rules
  fi
  if [[ -s "$IP6T_BAK" ]] && has ip6tables-restore; then
    ip6tables-restore < "$IP6T_BAK" 2>/dev/null || true
  fi

  restore_dns
  reconnect_network

  if verify_net; then
    ok "Internet and DNS are working again."
    rm -f "$ANON_MARK"
    return 0
  fi

  warn "No connectivity on first pass; reloading NetworkManager and retrying..."
  nmcli networking off >/dev/null 2>&1 || true
  sleep 2
  nmcli networking on >/dev/null 2>&1 || true
  sleep 3
  reconnect_network
  if verify_net; then
    ok "Internet restored on the second pass."
    rm -f "$ANON_MARK"
    return 0
  fi

  warn "Network still down. Run Diagnostics (option 14) or reconnect Wi-Fi via NetworkManager."
  return 1
}

# ---------- actions ----------

check_ip() {
  echo -e "${CYAN}Public IPv4 address:${RESET}"
  if has curl; then
    curl --connect-timeout 8 -4 -fsS https://api.ipify.org || warn "IP lookup failed (network/DNS may be unavailable)."
    echo
  else
    warn "curl is not installed. Use Install Manager."
  fi
  echo -e "${CYAN}Tor check through SOCKS proxy (127.0.0.1:9050):${RESET}"
  if has curl; then
    curl --connect-timeout 12 --socks5-hostname 127.0.0.1:9050 -fsS https://check.torproject.org/api/ip || warn "Tor SOCKS test failed; Tor may be stopped or not listening on port 9050."
    echo
  fi
}

tor_on() {
  systemctl start tor@default 2>/dev/null || systemctl start tor 2>/dev/null || true
  if wait_tor_boot 60; then
    ok "Tor is running and bootstrapped."
  else
    warn "Tor is running but not bootstrapped yet ($(tor_pct)). Check: journalctl -u tor@default -n 40"
  fi
}

tor_off() {
  systemctl stop tor@default 2>/dev/null || true
  systemctl stop tor 2>/dev/null || true
  ok "Tor service stop requested."
}

clean_slate() {
  if [[ -f "$ANON_MARK" ]] || anon_rules_present; then
    warn "Leftover AnonSurf state found; cleaning up first."
    restore_net_state >/dev/null 2>&1 || true
  fi
  rm -f "$ANON_MARK"
}

anon_on() {
  if ! has anonsurf; then err "AnonSurf command not found. Use Install Manager."; return 1; fi

  echo "Preflight..."
  if ! net_up; then
    err "No working internet right now. Fix connectivity first (option 8), then retry."
    return 1
  fi
  ok "Normal internet is up."
  clean_slate
  if ! net_up; then err "Cleanup left the network down; aborting."; return 1; fi

  snapshot_net_state

  echo "Pre-warming Tor while DNS is still normal (caches guards on disk)..."
  systemctl start tor@default 2>/dev/null || true
  if ! wait_tor_boot 90; then
    warn "Tor did not bootstrap in 90s ($(tor_pct)). Restarting Tor once..."
    systemctl restart tor@default 2>/dev/null || true
    if ! wait_tor_boot 90; then
      err "Tor still not bootstrapped. Rolling back."
      restore_net_state
      return 1
    fi
  fi
  ok "Tor has circuits (bootstrapped 100%)."

  echo "Applying AnonSurf redirect..."
  timeout 90 anonsurf start || warn "anonsurf start returned non-zero; verifying anyway."
  sleep 2

  if ! wait_tor_boot 45; then
    warn "Tor lost its circuit after the redirect ($(tor_pct)). Restarting Tor once..."
    systemctl restart tor@default 2>/dev/null || true
    wait_tor_boot 60 || true
  fi

  if ! socks_up; then
    warn "SOCKS port 9050 is not accepting connections; restarting Tor."
    systemctl restart tor@default 2>/dev/null || true
    sleep 5
  fi

  echo "Verifying routing..."
  local socks_ok=1 trans_ok=1
  if has curl; then
    curl --connect-timeout 15 --socks5-hostname 127.0.0.1:9050 -fsS https://check.torproject.org/api/ip >/dev/null 2>&1 && socks_ok=0
    curl --connect-timeout 15 -4 -fsS https://check.torproject.org/api/ip 2>/dev/null | grep -q '"IsTor":true' && trans_ok=0
  fi

  if [[ "$socks_ok" -ne 0 && "$trans_ok" -ne 0 ]]; then
    err "Verification failed on both paths. Rolling back to the normal network."
    restore_net_state
    return 1
  fi
  [[ "$socks_ok" -eq 0 ]] || warn "SOCKS path did not answer; transparent routing is up."
  [[ "$trans_ok" -eq 0 ]] || warn "Transparent path did not confirm Tor; SOCKS works."

  ok "AnonSurf is active and verified."
  echo
  check_ip
}

anon_off() {
  restore_net_state
}

all_on() {
  if ! has anonsurf; then err "AnonSurf not installed. Run option 13 first."; return 1; fi
  echo "ALL ON: Tor + AnonSurf + firewall redirect."
  echo
  anon_on
}

all_off() {
  echo "ALL OFF: stopping AnonSurf + Tor and restoring firewall + DNS."
  restore_net_state
  echo
  warn "If connectivity still fails, disconnect and reconnect Wi-Fi in NetworkManager, or reboot."
}

new_identity() {
  if has anonsurf; then
    anonsurf change
    ok "AnonSurf change command sent. Check the new exit IP."
  else
    warn "AnonSurf not installed. Requesting a new Tor circuit via the control port is not configured by default."
  fi
}

network_info() {
  echo -e "${CYAN}Network interfaces:${RESET}"
  ip -brief address
  echo
  echo -e "${CYAN}Default route:${RESET}"
  ip route show default
  echo
  echo -e "${CYAN}DNS configuration:${RESET}"
  resolvectl status 2>/dev/null | sed -n '1,35p' || cat /etc/resolv.conf
  echo
  echo -e "${CYAN}/etc/resolv.conf:${RESET}"
  ls -l /etc/resolv.conf; cat /etc/resolv.conf
}

mac_menu() {
  local iface choice
  iface="$(current_iface)"
  if [[ -z "$iface" ]]; then
    read -r -p "Enter your network interface (e.g. enp0s31f6): " iface
  fi
  if ! ip link show "$iface" >/dev/null 2>&1; then err "Interface '$iface' not found."; return; fi
  if ! has macchanger; then
    warn "macchanger is missing. Install it from Install Manager first."
    return
  fi
  echo -e "Interface: ${WHITE}$iface${RESET}"
  ip link show "$iface" | awk '/link\/ether/ {print "Current MAC: " $2}'
  echo "1) Randomize MAC address"
  echo "2) Restore permanent MAC address"
  echo "0) Back"
  read -r -p "Select: " choice
  case "$choice" in
    1)
      warn "This briefly disconnects the interface. Use only on a device or network you own or are authorized to administer."
      read -r -p "Continue? (y/N): " confirm
      [[ "$confirm" == [yY] ]] || return
      ip link set "$iface" down
      if macchanger -r "$iface"; then ok "Random MAC applied."; else err "macchanger failed."; fi
      ip link set "$iface" up
      ;;
    2)
      read -r -p "Restore hardware MAC? (y/N): " confirm
      [[ "$confirm" == [yY] ]] || return
      ip link set "$iface" down
      macchanger -p "$iface"
      ip link set "$iface" up
      ok "Permanent MAC restore requested."
      ;;
    0) return ;;
    *) warn "Invalid selection." ;;
  esac
  warn "NetworkManager may reconnect or change the address again. Check with: ip link show $iface"
}

hostname_menu() {
  local new
  echo "Current hostname: $(hostname)"
  read -r -p "Enter new PC hostname (letters, digits, hyphens): " new
  if [[ ! "$new" =~ ^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}$ ]]; then
    err "Invalid hostname. Use letters, digits and hyphens; do not start or end with a hyphen."
    return
  fi
  hostnamectl set-hostname "$new"
  ok "Hostname changed to $new. Some terminals may need reopening."
}

install_manager() {
  echo -e "${CYAN}Install / check required tools${RESET}"
  apt-get update
  apt-get install -y tor secure-delete curl macchanger iproute2 iptables
  if has anonsurf; then
    ok "AnonSurf is already installed."
  elif [[ -f /tmp/kali-anonsurf.deb ]]; then
    warn "Found /tmp/kali-anonsurf.deb. Installing the locally built package..."
    apt-get install -y /tmp/kali-anonsurf.deb || warn "Package installation failed; inspect apt output."
  elif [[ -f "$HOME/kali-anonsurf.deb" ]]; then
    apt-get install -y "$HOME/kali-anonsurf.deb" || warn "Package installation failed; inspect apt output."
  else
    warn "AnonSurf package not found. This script will NOT run an unknown upstream installer or add Kali/Debian repositories to Mint."
    echo "If you already cloned the repo, build its package after reviewing its source and dependencies."
    echo "Then place the resulting kali-anonsurf.deb at /tmp/kali-anonsurf.deb and run Install Manager again."
  fi
  echo
  ok "Tool check complete."
}

repair_hint() {
  echo -e "${CYAN}Safe diagnostics${RESET}"
  systemctl --no-pager --full status tor@default 2>/dev/null || true
  echo
  ss -lntp 2>/dev/null | grep -E ':(9050|9040|53)\b' || warn "No common Tor/DNS listener found."
  echo
  echo "Tor bootstrap: $(tor_pct)"
  echo
  echo "nat table:"; iptables -t nat -S 2>/dev/null | head -n 40
  echo
  echo "Recent Tor logs:"
  journalctl -u tor@default -n 25 --no-pager 2>/dev/null || true
  echo
  warn "If AnonSurf is off and the network is down, run option 8 (Restore)."
}

main_menu() {
  while true; do
    IFACE="$(current_iface)"
    show_header
    printf '%b\n' "${WHITE} [1]${RESET} ${GREEN}ALL ON${RESET}  (preflight + Tor warm-up + AnonSurf + verify)"
    printf '%b\n' "${WHITE} [2]${RESET} ${RED}ALL OFF${RESET} (stop everything + restore firewall/DNS)"
    printf '%b\n' "${WHITE} [3]${RESET} AnonSurf ON (guarded)"
    printf '%b\n' "${WHITE} [4]${RESET} AnonSurf OFF (with restore)"
    printf '%b\n' "${WHITE} [5]${RESET} Tor ON"
    printf '%b\n' "${WHITE} [6]${RESET} Tor OFF"
    printf '%b\n' "${WHITE} [7]${RESET} Status + public IP / Tor check"
    printf '%b\n' "${WHITE} [8]${RESET} Restore working network now (from snapshot)"
    printf '%b\n' "${WHITE} [9]${RESET} Change Tor identity (AnonSurf)"
    printf '%b\n' "${WHITE} [10]${RESET} MAC address manager"
    printf '%b\n' "${WHITE} [11]${RESET} Change PC hostname"
    printf '%b\n' "${WHITE} [12]${RESET} Network information"
    printf '%b\n' "${WHITE} [13]${RESET} Install / check Tor, AnonSurf dependencies"
    printf '%b\n' "${WHITE} [14]${RESET} Diagnostics / repair information"
    printf '%b\n' "${WHITE} [0]${RESET} Exit"
    line
    read -r -p "Select option: " choice
    case "$choice" in
      1) all_on; pause ;;
      2) all_off; pause ;;
      3) anon_on; pause ;;
      4) anon_off; pause ;;
      5) tor_on; pause ;;
      6) tor_off; pause ;;
      7) echo "AnonSurf: $(anon_state)"; echo "tor@default: $(service_state tor@default)"; echo "Tor bootstrap: $(tor_pct)"; check_ip; pause ;;
      8) restore_net_state; pause ;;
      9) new_identity; pause ;;
      10) mac_menu; pause ;;
      11) hostname_menu; pause ;;
      12) network_info; pause ;;
      13) install_manager; pause ;;
      14) repair_hint; pause ;;
      0) echo "Goodbye."; exit 0 ;;
      *) warn "Invalid option."; sleep 1 ;;
    esac
  done
}

need_root "$@"
for cmd in ip systemctl iptables; do
  if ! has "$cmd"; then err "Required command '$cmd' is missing."; exit 1; fi
done
main_menu "$@"

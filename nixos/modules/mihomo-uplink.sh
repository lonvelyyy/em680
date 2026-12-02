#!/usr/bin/env bash
set -euo pipefail

core=$1
state=$2
template=$3
child=
current=

find_interface() {
  local routes device connection method
  routes=$(ip -j -4 route show table main default | jq -r '
    sort_by(.metric // 0)[] | select((.flags // []) | index("linkdown") | not) |
    .dev // empty
  ')
  while IFS= read -r device; do
    [[ -n "$device" && -e "/sys/class/net/$device/device" ]] || continue
    connection=$(nmcli -g GENERAL.CON-UUID device show "$device" 2>/dev/null || true)
    if [[ -n "$connection" && "$connection" != "--" ]]; then
      method=$(nmcli -g ipv4.method connection show uuid "$connection")
      [[ "$method" != shared ]] || continue
    fi
    printf '%s\n' "$device"
    return
  done <<< "$routes"
}

stop_core() {
  if [[ -n "$child" ]]; then
    kill "$child" 2>/dev/null || true
    wait "$child" 2>/dev/null || true
    child=
  fi
}
trap 'exit 0' TERM INT
trap stop_core EXIT

while :; do
  device=$(find_interface)
  if [[ "$device" != "$current" ]]; then
    stop_core
    current=$device
    if [[ -n "$device" ]]; then
      jq -e --arg device "$device" '
        def bind_dns: map(split("#")[0] + "#" + $device);
        .["interface-name"] = $device
        | (.proxies[] | select(.type == "tailscale") | .["interface-name"]) = $device
        | .dns.nameserver |= bind_dns
        | .dns["proxy-server-nameserver"] |= bind_dns
      ' "$template" > "$RUNTIME_DIRECTORY/active.json"
      printf 'Mihomo uplink: %s\n' "$device"
      "$core" -d "$state" -f "$RUNTIME_DIRECTORY/active.json" &
      child=$!
    fi
  elif [[ -n "$child" ]] && ! kill -0 "$child" 2>/dev/null; then
    exit 1
  fi
  sleep 3
done

# oma-use-bg-hyprland.sh — headless Hyprland backend for `oma-use bg`.
#
# FORK PATCH: 3 — optional Hyprland backend (upstream only knew sway).
#
# This library is sourced by bin/oma-use-bg when the hidden display is started with
# `--compositor hyprland`. It boots a *second, isolated* Hyprland instance that:
#   * runs inside its own user+mount namespace (unshare --user --map-root-user --mount)
#     with /dev/input masked by a tmpfs, so it can never grab the user's keyboard/mouse;
#   * uses its OWN XDG_RUNTIME_DIR (own Wayland socket, own Hyprland IPC socket);
#   * uses its OWN private D-Bus session (dbus-run-session);
#   * reads NO user config (private XDG_CONFIG_HOME), so the live Hyprland keybinds
#     and rules never leak into the hidden instance;
#   * renders into a headless output created through Hyprland 0.57's
#     `hyprctl output create headless <NAME>` (aquamarine headless backend);
#   * disables every physical output, so nothing is ever shown on the user's screen.
#
# The user namespace keeps the compositor off the physical seat, but Hyprland 0.57.2
# still needs a DRM device for its GBM allocator (aquamarine has no software renderer),
# so the instance runs without DRM master: atomic commits against the real connectors
# fail with EPERM, i.e. the hidden display cannot change the user's screen.

HYPR_BG_LIB_VERSION="1"

# Default name of the hidden headless output.
HYPR_BG_DEFAULT_OUTPUT="OMA-1"

hypr_bg_log() { printf 'oma-use bg: %s\n' "$*" >&2; }

# --- small helpers -------------------------------------------------------------

hypr_bg_have() { command -v "$1" >/dev/null 2>&1; }

hypr_bg_require_tools() {
  local missing=()
  hypr_bg_have hyprctl || missing+=("hyprctl")
  hypr_bg_have Hyprland || missing+=("Hyprland")
  hypr_bg_have grim || missing+=("grim")
  hypr_bg_have wtype || missing+=("wtype")
  if (( ${#missing[@]} > 0 )); then
    hypr_bg_log "missing tools for the Hyprland backend: ${missing[*]}"
    hypr_bg_log "install them with: omarchy pkg add hyprland wtype grim"
    return 1
  fi
  return 0
}

# Run hyprctl against the isolated instance.
hypr_bg_hyprctl() {
  HYPRLAND_INSTANCE_SIGNATURE="${BG_HYPRLAND_SIGNATURE:-}" \
  XDG_RUNTIME_DIR="$BG_RT_DIR" \
    hyprctl "$@"
}

# Run a Lua dispatcher (Hyprland >= 0.50 uses the Lua config API for dispatchers).
# Example: hypr_bg_dispatch 'hl.dsp.window.close({ window = "address:0x1234" })'
hypr_bg_dispatch() {
  hypr_bg_hyprctl dispatch "$1"
}

# --- state ----------------------------------------------------------------------

hypr_bg_is_up() {
  [[ -n ${BG_HYPRLAND_SIGNATURE:-} ]] || return 1
  [[ -d "$BG_RT_DIR/hypr/$BG_HYPRLAND_SIGNATURE" ]] || return 1
  hypr_bg_hyprctl monitors >/dev/null 2>&1
}

hypr_bg_dims() {
  local d
  d=$(hypr_bg_hyprctl monitors -j 2>/dev/null | jq -r --arg o "${BG_OUTPUT_NAME:-$HYPR_BG_DEFAULT_OUTPUT}" \
        '.[] | select(.name == $o) | "\(.width) \(.height)"' | head -1)
  echo "${d:-1920 1080}"
}

# Same JSON shape as the sway window list, so every downstream command can stay shared.
hypr_bg_windows_json() {
  hypr_bg_hyprctl clients -j 2>/dev/null | jq '
    [ .[] | {
        id: .address,
        pid: (.pid // 0),
        app_id: (.class // ""),
        title: (.title // ""),
        focused: (.focused // false),
        floating: false,
        rect: [ (.at[0] // 0), (.at[1] // 0), (.size[0] // 0), (.size[1] // 0) ]
      } ]
  '
}

hypr_bg_focus_addr() {
  hypr_bg_dispatch "hl.dsp.focus({ window = \"address:$1\" })" >/dev/null 2>&1
}

hypr_bg_close_addr() {
  hypr_bg_dispatch "hl.dsp.window.close({ window = \"address:$1\" })" >/dev/null 2>&1
}

hypr_bg_float_addr() {
  local action="${1:-toggle}"
  hypr_bg_dispatch "hl.dsp.window.float({ window = \"address:$2\", action = \"$action\" })" >/dev/null 2>&1
}

hypr_bg_fullscreen_addr() {
  local action="${1:-toggle}"
  hypr_bg_dispatch "hl.dsp.window.fullscreen({ window = \"address:$2\", action = \"$action\" })" >/dev/null 2>&1
}

# Close every window of the hidden display.
hypr_bg_clean() {
  local addrs
  addrs=$(hypr_bg_hyprctl clients -j 2>/dev/null | jq -r '.[].address')
  local a
  for a in $addrs; do
    hypr_bg_close_addr "$a"
  done
}

# --- boot ----------------------------------------------------------------------

# Write the isolated instance's Lua config. Physical outputs are disabled by name;
# the headless output gets the requested mode, position and scale 1 (so pointer
# coordinates and screenshots stay 1:1 with the requested resolution).
hypr_bg_write_config() {
  local cfg="$1" width="$2" height="$3" output="$4" physicals="$5"
  {
    echo '-- FORK PATCH: 3 — isolated headless Hyprland config for oma-use bg.'
    echo 'hl.config({ debug = { disable_logs = false, enable_stdout_logs = true } })'
    local name
    for name in $physicals; do
      [[ -z $name ]] && continue
      [[ $name == "$output" ]] && continue
      printf 'hl.monitor({ output = "%s", disabled = true })\n' "$name"
    done
    printf 'hl.monitor({ output = "%s", mode = "%sx%s@60", position = "0x0,0x0", scale = 1 })\n' \
      "$output" "$width" "$height"
  } >"$cfg"
}

# Boot the isolated Hyprland instance. Writes the env file and returns 0 on success.
#   $1 width  $2 height  $3 output name  $4 portal (true|false)
hypr_bg_start() {
  local width="$1" height="$2" output="$3" portal="${4:-false}"
  hypr_bg_require_tools || return 1

  local state="$BG_STATE_DIR"
  # Hyprland's IPC socket lives at <XDG_RUNTIME_DIR>/hypr/<instance-signature>/.socket.sock.
  # The instance signature alone is 62 bytes, so the runtime dir must stay short
  # (sun_path is limited to 108 bytes). Use a dedicated short directory.
  local rt
  rt=$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/obg-XXXXXX" 2>/dev/null || mktemp -d /tmp/obg-XXXXXX)
  chmod 700 "$rt"
  if (( ${#rt} > 27 )); then
    rm -rf "$rt"
    rt=$(mktemp -d /tmp/obg-XXXXXX)
    chmod 700 "$rt"
  fi
  # All helper calls (hyprctl, the pointer, grim, …) must use this runtime dir.
  export BG_RT_DIR="$rt"
  local cfg="$state/hyprland.lua"
  local log="$state/hyprland.log"
  local boot="$state/hypr-boot.sh"

  mkdir -p "$state/logs" "$rt" "$state/hypr-config/hypr" "$state/hypr-data" "$state/portal-config/portals"
  chmod 700 "$rt"
  rm -f "$rt"/wayland-* "$rt"/sway-ipc.*.sock
  rm -rf "$rt"/hypr

  # Physical outputs of the *live* session are the ones the hidden instance must not
  # use. They are read from the running host compositor when available; every other
  # output that shows up later is disabled again right after the instance booted.
  local physicals=""
  if hypr_bg_have hyprctl && hyprctl monitors -j >/dev/null 2>&1; then
    physicals=$(hyprctl monitors -j 2>/dev/null | jq -r '.[].name' | grep -v '^FALLBACK$' | grep -v "^$output$" | tr '\n' ' ')
  fi

  hypr_bg_write_config "$cfg" "$width" "$height" "$output" "$physicals"

  # Private portal config: only the Hyprland portal backend is used inside the session.
  if [[ $portal == true ]]; then
    cat >"$state/portal-config/portals/portal.conf" <<'PORTALCONF'
[preferred]
default=hyprland
PORTALCONF
  fi

  cat >"$boot" <<BOOT
#!/bin/bash
# FORK PATCH: 3 — boot the isolated headless Hyprland instance.
set -euo pipefail
RT="\$1"; CFG="\$2"; STATE="\$3"; PORTAL="\$4"
unset SWAYSOCK I3SOCK WAYLAND_DISPLAY DISPLAY HYPRLAND_INSTANCE_SIGNATURE AT_SPI_BUS_ADDRESS
unset XDG_CURRENT_DESKTOP XDG_SESSION_TYPE XDG_SESSION_ID
export XDG_RUNTIME_DIR="\$RT"
export XDG_CONFIG_HOME="\$STATE/hypr-config"
export XDG_DATA_HOME="\$STATE/hypr-data"
export LIBSEAT_BACKEND=noop
export AQ_NO_KMS_REQUIRED=1
exec dbus-run-session -- unshare --user --map-root-user --mount --propagation private bash -c '
  RT="\$1"; CFG="\$2"; STATE="\$3"; PORTAL="\$4"
  # Never see the physical input devices of the user.
  mount -t tmpfs none /dev/input 2>/dev/null || true
  printf "BG_DBUS=%q\n" "\${DBUS_SESSION_BUS_ADDRESS:-}" >"\$STATE/dbus.env"
  # Hyprland first: the portal backend needs a live compositor to talk to.
  Hyprland --i-am-really-stupid --config "\$CFG" &
  hypr_pid=\$!
  for _ in \$(seq 1 200); do
    for s in "\$RT"/hypr/*/.socket.sock; do
      [[ -S \$s ]] || continue
      export HYPRLAND_INSTANCE_SIGNATURE="\$(basename "\$(dirname "\$s")")"
      break 2
    done
    kill -0 \$hypr_pid 2>/dev/null || break
    sleep 0.1
  done
  # The Wayland socket of the isolated instance (the portal backend needs it).
  for w in "\$RT"/wayland-*; do
    [[ -e \$w && \$w != *.lock ]] || continue
    export WAYLAND_DISPLAY="\$(basename "\$w")"
    break
  done
  if [[ "\${PORTAL:-false}" == "true" ]]; then
    export XDG_CONFIG_HOME="\$STATE/portal-config"
    mkdir -p "\$STATE/portal-config/portals"
    # xdg-desktop-portal picks its backend from the "UseIn=" list of the .portal
    # file and the current desktop, so the isolated session has to look like
    # a Hyprland session for the Hyprland backend to be used.
    export XDG_CURRENT_DESKTOP=Hyprland
    export XDG_SESSION_TYPE=wayland
    export GDK_BACKEND=wayland
    for p in /usr/lib/xdg-desktop-portal-hyprland /usr/libexec/xdg-desktop-portal-hyprland; do
      [[ -x \$p ]] && { "\$p" >>"\$STATE/portal.log" 2>&1 & break; }
    done
    for p in /usr/lib/xdg-desktop-portal /usr/libexec/xdg-desktop-portal; do
      [[ -x \$p ]] && { "\$p" >>"\$STATE/portal.log" 2>&1 & break; }
    done
  fi
  wait \$hypr_pid
' _ "\$RT" "\$CFG" "\$STATE" "\$PORTAL"
BOOT
  chmod +x "$boot"

  rm -f "$state/dbus.env" "$BG_ENV_FILE"
  : >"$log"

  systemctl --user stop "$BG_PEEK_UNIT" "$BG_REC_UNIT" "$BG_POINTER_UNIT" "$BG_UNIT" 2>/dev/null || true
  systemctl --user reset-failed "$BG_PEEK_UNIT" "$BG_REC_UNIT" "$BG_POINTER_UNIT" "$BG_UNIT" 2>/dev/null || true

  systemd-run --user --quiet --unit="$BG_UNIT" \
    --property=StandardOutput="file:$log" \
    --property=StandardError="file:$log" \
    -- "$boot" "$rt" "$cfg" "$state" "$portal"

  # Wait for the isolated instance's Hyprland IPC socket.
  local i sig=""
  for (( i=0; i<100; i++ )); do
    sig=$(ls "$rt/hypr" 2>/dev/null | head -1)
    if [[ -n $sig && -S "$rt/hypr/$sig/.socket.sock" ]]; then break; fi
    systemctl --user is-active --quiet "$BG_UNIT" 2>/dev/null || break
    sleep 0.1
  done
  if [[ -z $sig || ! -S "$rt/hypr/$sig/.socket.sock" ]]; then
    hypr_bg_log "failed to start the isolated Hyprland instance (see $log)"
    return 1
  fi

  export BG_HYPRLAND_SIGNATURE="$sig"
  export BG_OUTPUT_NAME="$output"

  # 1. Disable every physical output that showed up (they are never rendered to).
  local phys
  for phys in $(hypr_bg_hyprctl monitors -j 2>/dev/null | jq -r '.[].name' | grep -v '^FALLBACK$' | grep -v "^$output$"); do
    hypr_bg_hyprctl eval "hl.monitor({ output = \"\$phys\", disabled = true })" >/dev/null 2>&1 || true
  done

  # 2. Create the headless output and give it the requested mode/scale.
  if ! hypr_bg_hyprctl output create headless "$output" >/dev/null 2>&1; then
    hypr_bg_log "could not create the headless output '$output'"
    return 1
  fi
  hypr_bg_hyprctl eval "hl.monitor({ output = \"\$output\", mode = \"${width}x${height}@60\", position = \"0x0,0x0\", scale = 1 })" >/dev/null 2>&1 || true

  # 3. The Wayland socket of the isolated instance.
  local wdisp="" f
  for f in "$rt"/wayland-*; do
    [[ -e $f && $f != *.lock ]] && { wdisp=$(basename -- "$f"); break; }
  done
  if [[ -z $wdisp ]]; then
    hypr_bg_log "the isolated Hyprland instance did not expose a Wayland socket (see $log)"
    return 1
  fi

  # 4. Private D-Bus address of the isolated session (if any).
  local dbus_addr=""
  if [[ -r "$state/dbus.env" ]]; then
    # shellcheck disable=SC1091
    source "$state/dbus.env"
    dbus_addr="${BG_DBUS:-}"
  fi

  cat >"$BG_ENV_FILE" <<EOF
BG_RT_DIR=$(printf '%q' "$rt")
BG_WAYLAND_DISPLAY=$(printf '%q' "$wdisp")
BG_COMPOSITOR=hyprland
BG_HYPRLAND_SIGNATURE=$(printf '%q' "$sig")
BG_OUTPUT_NAME=$(printf '%q' "$output")
BG_SWAYSOCK=$(printf '%q' "")
BG_DISPLAY=$(printf '%q' "")
BG_DBUS_ADDRESS=$(printf '%q' "$dbus_addr")
BG_ATSPI_ADDRESS=$(printf '%q' "")
BG_RENDERER=gles2
EOF

  # 5. Keep one virtual pointer bound to the hidden display's own seat.
  systemd-run --user --quiet --unit="$BG_POINTER_UNIT" \
    --setenv=XDG_RUNTIME_DIR="$rt" \
    --setenv=WAYLAND_DISPLAY="$wdisp" \
    -- python3 "$POINTER_HELPER" keepalive

  return 0
}

# Is the isolated portal running inside the hidden session's private D-Bus?
# The name is listed instead of pinged, because the backend is D-Bus activatable
# and a ping would start it (which would report a false positive).
hypr_bg_portal_running() {
  [[ -n ${BG_DBUS_ADDRESS:-} ]] || return 1
  DBUS_SESSION_BUS_ADDRESS="$BG_DBUS_ADDRESS" \
    gdbus call --session --dest org.freedesktop.DBus \
      --object-path /org/freedesktop/DBus \
      --method org.freedesktop.DBus.ListNames 2>/dev/null |
    grep -q 'org.freedesktop.impl.portal.desktop.hyprland'
}

hypr_bg_env_exports() {
  printf 'export XDG_RUNTIME_DIR=%q\n' "$BG_RT_DIR"
  printf 'export WAYLAND_DISPLAY=%q\n' "$BG_WAYLAND_DISPLAY"
  printf 'export HYPRLAND_INSTANCE_SIGNATURE=%q\n' "${BG_HYPRLAND_SIGNATURE:-}"
  [[ -n ${BG_DBUS_ADDRESS:-} ]] && printf 'export DBUS_SESSION_BUS_ADDRESS=%q\n' "$BG_DBUS_ADDRESS"
  printf 'unset SWAYSOCK\n'
}

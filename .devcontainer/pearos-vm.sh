#!/usr/bin/env bash
set -euo pipefail

COMMAND="${1:-help}"
WORKSPACE="${CODESPACE_VSCODE_FOLDER:-$PWD}"
if [ ! -d "$WORKSPACE/.devcontainer" ] && [ -d "/workspaces/BrowserOS/.devcontainer" ]; then
  WORKSPACE="/workspaces/BrowserOS"
fi

STATE_DIR="$WORKSPACE/.browseros/pearos"
ISO_NAME="pearOS-NiceC0re-2026.11-x86_64.iso"
ISO="$STATE_DIR/$ISO_NAME"
DISK="$STATE_DIR/pearos-nicecore.qcow2"
PID_FILE="$STATE_DIR/qemu.pid"
PROXY_PID="$STATE_DIR/websockify.pid"
QEMU_LOG="$STATE_DIR/qemu.log"
PROXY_LOG="$STATE_DIR/websockify.log"
EXPECTED_SHA256="9f3cab6015c99cf013d4a0d62a04312809c6a2d21999a00463ebbb6ea125452c"
VNC_DISPLAY="127.0.0.1:2"
VNC_PORT="5902"
WEB_PORT="6081"

mkdir -p "$STATE_DIR"

usage() {
  cat <<'HELP'
pearOS NiceC0re for BrowserOS

Commands:
  pearos install   Boot the official ISO first so you can install pearOS to the VM disk
  pearos run       Boot the installed VM (falls back to the ISO if the disk is blank)
  pearos verify    Verify the downloaded ISO against the published SHA-256
  pearos status    Show VM and browser-stream status
  pearos stop      Stop the VM and its private VNC web proxy
  pearos help      Show this help

The ISO and virtual disk are stored in .browseros/pearos/ in the workspace.
HELP
}

require_iso() {
  if [ ! -f "$ISO" ]; then
    cat >&2 <<EOF
The official pearOS ISO is not in the expected location.

1. Open the official download page: https://pearos.xyz/download/
2. Download pearOS NiceC0re 2026.11 for x86_64.
3. Save or move it to:
   $ISO

Then run:
   pearos verify
   pearos install
EOF
    exit 1
  fi

  local actual
  actual="$(sha256sum "$ISO" | awk '{print $1}')"
  if [ "$actual" != "$EXPECTED_SHA256" ]; then
    echo "ISO checksum mismatch; refusing to boot it." >&2
    echo "Expected: $EXPECTED_SHA256" >&2
    echo "Actual:   $actual" >&2
    exit 1
  fi
}

ensure_disk() {
  if [ ! -f "$DISK" ]; then
    echo "Creating a 64 GiB sparse virtual disk at $DISK"
    qemu-img create -f qcow2 "$DISK" 64G
  fi
}

proxy_running() {
  [ -f "$PROXY_PID" ] && kill -0 "$(cat "$PROXY_PID")" 2>/dev/null
}

start_proxy() {
  if proxy_running; then
    return
  fi
  nohup websockify --web=/usr/share/novnc "0.0.0.0:$WEB_PORT" "127.0.0.1:$VNC_PORT" \
    >"$PROXY_LOG" 2>&1 &
  echo "$!" > "$PROXY_PID"
}

vm_running() {
  [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null
}

start_vm() {
  local boot_order="$1"
  require_iso
  ensure_disk

  if vm_running; then
    echo "pearOS is already running."
    echo "Open the forwarded port $WEB_PORT or run: pearos status"
    exit 0
  fi

  command -v qemu-system-x86_64 >/dev/null || {
    echo "QEMU is missing. Rebuild the BrowserOS Codespace container." >&2
    exit 1
  }
  command -v qemu-img >/dev/null || {
    echo "qemu-img is missing. Rebuild the BrowserOS Codespace container." >&2
    exit 1
  }

  start_proxy

  local accel_args=()
  if [ -c /dev/kvm ] && [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
    accel_args=(-machine q35,accel=kvm -cpu host)
    echo "Using KVM hardware virtualization."
  else
    accel_args=(-machine q35 -accel tcg,thread=multi -cpu max)
    echo "KVM is unavailable; using QEMU software emulation. Expect a slower desktop."
  fi

  local ram="${PEAROS_RAM:-6144}"
  local cpus="${PEAROS_CPUS:-4}"
  echo "Starting pearOS NiceC0re ($ram MiB RAM, $cpus virtual CPUs)..."

  qemu-system-x86_64 \
    -name "pearOS-NiceC0re" \
    -daemonize \
    -pidfile "$PID_FILE" \
    "${accel_args[@]}" \
    -smp "$cpus" \
    -m "$ram" \
    -drive "file=$DISK,if=virtio,format=qcow2,cache=writeback" \
    -cdrom "$ISO" \
    -boot "menu=on,order=$boot_order" \
    -vga std \
    -netdev user,id=net0 \
    -device e1000,netdev=net0 \
    -usb -device usb-tablet \
    -rtc base=utc \
    -vnc "$VNC_DISPLAY" \
    -monitor none \
    -serial none \
    -D "$QEMU_LOG"

  sleep 2
  if ! vm_running; then
    echo "QEMU did not start. Check $QEMU_LOG" >&2
    exit 1
  fi

  echo
  echo "pearOS VM is running."
  echo "Browser desktop: port $WEB_PORT (pearOS NiceC0re VM, keep Private)"
  echo "noVNC path: /vnc.html?autoconnect=true&resize=scale"
  if [ -n "${CODESPACE_NAME:-}" ] && [ -n "${GITHUB_CODESPACES_PORT_FORWARDING_DOMAIN:-}" ]; then
    echo "URL: https://${CODESPACE_NAME}-$WEB_PORT.${GITHUB_CODESPACES_PORT_FORWARDING_DOMAIN}/vnc.html?autoconnect=true&resize=scale"
  fi
}

case "$COMMAND" in
  install)
    start_vm "d,c"
    ;;
  run|start)
    start_vm "c,d"
    ;;
  verify)
    require_iso
    echo "pearOS NiceC0re ISO checksum verified."
    ;;
  status)
    if vm_running; then
      echo "pearOS VM is running (QEMU PID $(cat "$PID_FILE"))."
    else
      echo "pearOS VM is not running."
    fi
    if proxy_running; then
      echo "noVNC proxy is running on port $WEB_PORT."
    else
      echo "noVNC proxy is not running."
    fi
    ;;
  stop)
    if vm_running; then
      kill "$(cat "$PID_FILE")" || true
      echo "Stopped pearOS VM."
    else
      echo "pearOS VM was not running."
    fi
    if proxy_running; then
      kill "$(cat "$PROXY_PID")" || true
      echo "Stopped pearOS browser proxy."
    fi
    rm -f "$PID_FILE" "$PROXY_PID"
    ;;
  help|-h|--help)
    usage
    ;;
  *)
    echo "Unknown command: $COMMAND" >&2
    usage >&2
    exit 2
    ;;
esac

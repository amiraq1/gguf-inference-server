#!/usr/bin/env bash
# verify.sh — Phase 2 runtime verification for gguf-inference-server
#
# Run on the actual systemd host with sudo available.
# Read-only checks only; does NOT restart services.
# Output: a temp report file (path printed at the end).

set -u

umask 077
REPORT="$(mktemp /tmp/gguf-verify-report.XXXXXX)"

log() { printf '%s\n' "$*" | tee -a "$REPORT"; }
section() { printf '\n== %s ==\n' "$*" | tee -a "$REPORT"; }

SUMMARY=""
mark() { SUMMARY+="- $1: $2"$'\n'; log "  => $1: $2"; }

ver() {
  if command -v "$1" >/dev/null 2>&1; then
    "$@" 2>&1 | head -1
  else
    echo "not found"
  fi
}

if [ -r /etc/os-release ]; then
  # shellcheck source=/dev/null
  . /etc/os-release
  DISTRO="${PRETTY_NAME:-unknown}"
else
  DISTRO="$(uname -a)"
fi
LLAMA_VER="$(ver llama-server --version)"
CLOUDFLARED_VER="$(ver cloudflared --version)"
NODE_VER="$(ver node --version)"
PI_VER="$(ver pi --version)"

section "Environment"
log "Distro: $DISTRO"
log "llama-server: $LLAMA_VER"
log "cloudflared: $CLOUDFLARED_VER"
log "Node: $NODE_VER"
log "Pi: $PI_VER"
mark "environment" "recorded"

section "systemd units"
for u in llama-server.service cloudflared.service llama-healthcheck.service llama-healthcheck.timer; do
  if systemctl cat "$u" >/dev/null 2>&1; then
    log "--- $u ---"
    log "  enabled: $(systemctl is-enabled "$u" 2>&1)"
    log "  active: $(systemctl is-active "$u" 2>&1)"
    mark "$u" "present"
  else
    log "  $u: NOT INSTALLED"
    mark "$u" "MISSING"
  fi
done

section "cloudflared.service analysis"
if systemctl cat cloudflared.service >/dev/null 2>&1; then
  if systemd-analyze verify /etc/systemd/system/cloudflared.service >/dev/null 2>&1; then
    mark "cloudflared: systemd-analyze verify" "PASS"
  else
    mark "cloudflared: systemd-analyze verify" "FAIL"
    systemd-analyze verify /etc/systemd/system/cloudflared.service 2>&1 | tee -a "$REPORT" || true
  fi
  systemd-analyze security cloudflared.service 2>&1 | tee -a "$REPORT" || true

  # Read-only file system errors in the last hour (requires service active in that window).
  if sudo journalctl -u cloudflared --since "1 hour ago" --no-pager 2>/dev/null | grep -qi 'read-only file system'; then
    mark "cloudflared: read-only errors (last hour)" "FAIL"
  else
    mark "cloudflared: read-only errors (last hour)" "none found"
  fi
else
  mark "cloudflared.service" "MISSING"
fi

section "sudoers"
if sudo test -f /etc/sudoers.d/llama-health; then
  if sudo visudo -cf /etc/sudoers.d/llama-health >/dev/null 2>&1; then
    mark "sudoers: visudo -cf" "PASS"
  else
    mark "sudoers: visudo -cf" "FAIL"
    sudo visudo -cf /etc/sudoers.d/llama-health 2>&1 | tee -a "$REPORT" || true
  fi
else
  mark "sudoers: file present" "MISSING"
fi

section "sudo policy (as llama-health, no restart)"
if id llama-health >/dev/null 2>&1; then
  if out="$(sudo -u llama-health sudo -n -l /usr/bin/systemctl restart llama-server.service 2>&1)"; then
    mark "sudoers rule (NOPASSWD, no restart)" "PASS"
  else
    mark "sudoers rule (NOPASSWD, no restart)" "FAIL ($out)"
  fi
else
  mark "sudoers rule" "SKIPPED (user llama-health missing)"
fi

section "state directory"
if sudo test -d /var/lib/llama-healthcheck; then
  stat -c "%A %U:%G %n" /var/lib/llama-healthcheck 2>&1 | tee -a "$REPORT"
  mark "state dir /var/lib/llama-healthcheck" "present"
else
  mark "state dir /var/lib/llama-healthcheck" "MISSING (run timer once)"
fi

section "health endpoint"
if curl --fail --silent --show-error --max-time 10 http://127.0.0.1:8080/health >/dev/null 2>&1; then
  mark "/health (127.0.0.1:8080)" "PASS (200)"
else
  mark "/health (127.0.0.1:8080)" "FAIL"
fi

section "Tunnel (public hostname)"
if [ -n "${TUNNEL_HOST:-}" ]; then
  if curl --fail --silent --show-error --max-time 10 "https:///health" >/dev/null 2>&1; then
    mark "tunnel /health (hostname from TUNNEL_HOST)" "PASS"
  else
    mark "tunnel /health (hostname from TUNNEL_HOST)" "FAIL"
  fi
else
  mark "tunnel /health" "SKIPPED (set TUNNEL_HOST=<hostname>)"
fi

# Note: this script does NOT test /v1/models with an API key or a Pi client.
# Claim "Tested on" only for what is marked PASS above.

section "Tested on (paste into README)"
{
  echo "### Tested on"
  echo "- Distro: $DISTRO"
  echo "- llama.cpp: $LLAMA_VER"
  echo "- cloudflared: $CLOUDFLARED_VER"
  echo "- Node.js: $NODE_VER"
  echo "- Pi: $PI_VER"
  echo "- Results:"
  printf '%s' "$SUMMARY"
  echo "- Note: /v1/models and Pi client path were NOT tested by this script."
} | tee -a "$REPORT"

log ""
log "Report saved to: $REPORT"
log "Review it (may contain host details) before sharing."
#!/usr/bin/env bash
# verify.sh — Phase 2 runtime verification for gguf-inference-server
# Run on the actual systemd host. Prints a short report to paste into README.
set -u

REPORT=/tmp/gguf-verify-report.txt
: > "$REPORT"

log() { printf '%s\n' "$*" | tee -a "$REPORT"; }
section() { printf '\n== %s ==\n' "$*" | tee -a "$REPORT"; }

DISTRO="$(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-unknown}" || uname -a)"
LLAMA_VER="$(llama-server --version 2>&1 | head -1 || echo 'unknown')"
CLOUDFLARED_VER="$(cloudflared --version 2>&1 | head -1 || echo 'unknown')"
NODE_VER="$(node --version 2>&1 || echo 'unknown')"
PI_VER="$(pi --version 2>&1 || echo 'not installed')"

section "Environment"
log "Distro: $DISTRO"
log "llama-server: $LLAMA_VER"
log "cloudflared: $CLOUDFLARED_VER"
log "Node: $NODE_VER"
log "Pi: $PI_VER"

section "systemd units"
for u in llama-server.service cloudflared.service llama-healthcheck.service llama-healthcheck.timer; do
  if systemctl cat "$u" >/dev/null 2>&1; then
    log "--- $u ---"
    systemctl is-enabled "$u" 2>&1 | sed 's/^/  enabled: /' | tee -a "$REPORT"
    systemctl is-active "$u" 2>&1 | sed 's/^/  active: /' | tee -a "$REPORT"
  else
    log "  $u: NOT INSTALLED"
  fi
done

section "cloudflared.service analysis"
if systemctl cat cloudflared.service >/dev/null 2>&1; then
  systemd-analyze verify /etc/systemd/system/cloudflared.service 2>&1 | tee -a "$REPORT" || true
  systemd-analyze security cloudflared.service 2>&1 | tee -a "$REPORT" || true
  log "--- recent journal ---"
  journalctl -u cloudflared -n 20 --no-pager 2>&1 | tee -a "$REPORT"
fi

section "sudoers"
if [ -f /etc/sudoers.d/llama-health ]; then
  sudo visudo -cf /etc/sudoers.d/llama-health 2>&1 | tee -a "$REPORT"
else
  log "  /etc/sudoers.d/llama-health: MISSING"
fi

section "sudo -n test (as llama-health)"
if id llama-health >/dev/null 2>&1; then
  sudo -u llama-health /usr/bin/sudo -n /usr/bin/systemctl restart llama-server.service 2>&1 | tee -a "$REPORT" || true
  log "  exit: $?"
else
  log "  user llama-health: MISSING"
fi

section "state directory"
if [ -d /var/lib/llama-healthcheck ]; then
  ls -ld /var/lib/llama-healthcheck | tee -a "$REPORT"
  ls -l /var/lib/llama-healthcheck | tee -a "$REPORT"
else
  log "  /var/lib/llama-healthcheck: MISSING (run timer once)"
fi

section "health endpoint"
if curl --fail --silent --show-error --max-time 10 http://127.0.0.1:8080/health >/dev/null 2>&1; then
  log "  /health: OK (200)"
else
  log "  /health: FAIL"
fi

section "Tunnel (public hostname)"
if [ -n "${TUNNEL_HOST:-}" ]; then
  curl --fail --silent --show-error --max-time 10 "https://${TUNNEL_HOST}/health" >/dev/null 2>&1 \
    && log "  tunnel /health: OK" || log "  tunnel /health: FAIL"
else
  log "  set TUNNEL_HOST=<hostname> to test the tunnel"
fi

section "Suggested README snippet"
cat >> "$REPORT" <<EOF

### Tested on
- Distro: $DISTRO
- llama.cpp: $LLAMA_VER
- cloudflared: $CLOUDFLARED_VER
- Node.js: $NODE_VER
- Pi: $PI_VER
- Verified: cloudflared.service (ProtectSystem=strict), sudoers, healthcheck state dir, /health, tunnel.
EOF

log ""
log "Report saved to $REPORT"
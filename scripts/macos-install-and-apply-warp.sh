#!/usr/bin/env bash
# ==============================================================================
# S.Y. Charoensuk Network Fix - macOS Cloudflare WARP Installer & Tuner
# Installs Cloudflare WARP (via Homebrew if needed), enables Block Malware DNS,
# configures WireGuard + Bangkok (BKK) endpoint, connects, and verifies status.
#
# Usage:
#   chmod +x ./scripts/macos-install-and-apply-warp.sh
#   ./scripts/macos-install-and-apply-warp.sh                  # BKK-Primary (188.114.98.1:500)
#   ./scripts/macos-install-and-apply-warp.sh BKK-Backup       # 188.114.99.200:2408
#   ./scripts/macos-install-and-apply-warp.sh SIN-MASQUE       # Reset to MASQUE Auto
# ==============================================================================

set -euo pipefail

PROFILE="${1:-BKK-Primary}"
WARP_CLI="warp-cli"

echo "=== S.Y. Charoensuk Network Fix - macOS Cloudflare WARP Tuner ($PROFILE) ==="

# 1. Check / Install Cloudflare WARP
if ! command -v "$WARP_CLI" >/dev/null 2>&1; then
    if [ -x "/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli" ]; then
        WARP_CLI="/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli"
    else
        echo "[1/5] Cloudflare WARP not found. Installing via Homebrew..."
        if ! command -v brew >/dev/null 2>&1; then
            echo "ERROR: Homebrew is not installed."
            echo "Please install Cloudflare WARP manually from https://one.one.one.one/ and re-run this script."
            exit 1
        fi
        brew install --cask cloudflare-warp
        sleep 4
        if [ -x "/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli" ]; then
            WARP_CLI="/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli"
        fi
    fi
fi

echo "[1/5] Using: $("$WARP_CLI" --version)"

# 2. Ensure Registration
echo "[2/5] Checking WARP registration..."
if ! "$WARP_CLI" registration show >/dev/null 2>&1; then
    echo "      Registering new consumer WARP client..."
    "$WARP_CLI" --accept-tos registration new
    sleep 2
fi

# 3. Enable Block Malware DNS (1.1.1.2)
echo "[3/5] Enabling 1.1.1.1 for Families (Block Malware)..."
"$WARP_CLI" dns families malware || true

# 4. Apply Profile
echo "[4/5] Applying profile: $PROFILE..."
"$WARP_CLI" disconnect >/dev/null 2>&1 || true
sleep 1

case "$PROFILE" in
    BKK-Primary)
        "$WARP_CLI" tunnel protocol set WireGuard
        sleep 2
        "$WARP_CLI" tunnel endpoint set 188.114.98.1:500
        ;;
    BKK-Backup)
        "$WARP_CLI" tunnel protocol set WireGuard
        sleep 2
        "$WARP_CLI" tunnel endpoint set 188.114.99.200:2408
        ;;
    SIN-MASQUE)
        "$WARP_CLI" tunnel endpoint reset
        "$WARP_CLI" tunnel protocol reset
        sleep 2
        ;;
    *)
        echo "ERROR: Unknown profile '$PROFILE'. Use: BKK-Primary | BKK-Backup | SIN-MASQUE"
        exit 1
        ;;
esac

sleep 1
"$WARP_CLI" connect
echo "      Waiting 8 seconds for tunnel handshake..."
sleep 8

# 5. Verify
echo "[5/5] Verifying connection..."
STATUS_OUT="$("$WARP_CLI" status 2>&1 || true)"
echo "$STATUS_OUT"
"$WARP_CLI" tunnel stats | grep -E "Endpoints:|Estimated latency:|Estimated loss:" || true
curl -s --max-time 6 https://1.1.1.1/cdn-cgi/trace | grep -E "ip=|loc=|colo=|warp=" || true

if echo "$STATUS_OUT" | grep -q "Status update: Connected"; then
    echo ""
    echo "=== Quick Ping Test to 1.1.1.1 ==="
    ping -c 4 1.1.1.1 | tail -n 3 || true
    echo ""
    echo "Done! Connected via $PROFILE."
else
    echo ""
    echo "WARNING: WARP did not reach Connected state on $PROFILE."
    echo "Tip: On Multi-WAN dorms, your Mac's LAN IP may hash this endpoint onto a blocked WAN."
    echo "     Try: ./scripts/macos-install-and-apply-warp.sh BKK-Backup"
    exit 1
fi

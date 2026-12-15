#!/usr/bin/env bash
# Fast multi-threaded ClamAV (+ optional rkhunter) scanner for Arch Linux.
# Default: updates signatures and scans root + /home (excluding /mnt and virtual filesystems).
# Flags:
#   --all         Include mounted drives under /mnt/*
#   --home        Quick scan of /home, /etc, /usr/local, and /tmp only
#   --no-update   Skip freshclam database update before scanning
#   --rkhunter    Also run rkhunter rootkit check (warnings only)
#   --chkrootkit  Also run chkrootkit rootkit check (quiet / findings only)
#   --rootkits    Run both rkhunter and chkrootkit after ClamAV
#   [paths...]    Scan specific paths instead of the default system scan
set -euo pipefail

orig_args=("$@")
include_mnt=false
home_only=false
skip_update=false
run_rkhunter=false
run_chkrootkit=false
custom_paths=()

usage() {
    cat <<'EOF'
Usage: sudo virus-scan [options] [path...]

Options:
  --all         Scan root + /home AND all mounted drives under /mnt/*
  --home        Quick scan (/home, /etc, /usr/local, /tmp)
  --no-update   Skip freshclam signature update before scanning
  --rkhunter    Also run rkhunter rootkit check (warnings only)
  --chkrootkit  Also run chkrootkit rootkit check (findings only)
  --rootkits    Run both rkhunter and chkrootkit after ClamAV
  -h, --help    Show this help

Examples:
  sudo virus-scan                   # Full root + /home scan (excludes /mnt)
  sudo virus-scan --all --rootkits  # Full scan of all drives + rkhunter + chkrootkit
  sudo virus-scan --home            # Fast user & config scan
  sudo virus-scan ~/Downloads       # Scan a specific folder
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --all)        include_mnt=true; shift ;;
        --home)       home_only=true; shift ;;
        --no-update)  skip_update=true; shift ;;
        --rkhunter)   run_rkhunter=true; shift ;;
        --chkrootkit) run_chkrootkit=true; shift ;;
        --rootkits)   run_rkhunter=true; run_chkrootkit=true; shift ;;
        -h|--help)    usage; exit 0 ;;
        --)           shift; custom_paths+=("$@"); break ;;
        -*)           echo "Unknown option: $1" >&2; usage; exit 2 ;;
        *)            custom_paths+=("$1"); shift ;;
    esac
done

if [[ $EUID -ne 0 ]]; then
    echo "Re-running with sudo for full read access..."
    exec sudo --preserve-env=DISPLAY,WAYLAND_DISPLAY,DBUS_SESSION_BUS_ADDRESS,XDG_RUNTIME_DIR "$0" "${orig_args[@]}"
fi

stamp="$(date +%Y%m%d-%H%M%S)"
log_dir="/var/log/clamav"
mkdir -p "$log_dir"
log_file="${log_dir}/scan-${stamp}.log"

notify_user() {
    local title="$1" body="$2" urgency="${3:-normal}"
    if [[ -n "${SUDO_USER:-}" ]] && command -v notify-send >/dev/null 2>&1; then
        local uid
        uid="$(id -u "$SUDO_USER" 2>/dev/null || true)"
        [[ -n "$uid" ]] && sudo -u "$SUDO_USER" \
            DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=/run/user/${uid}/bus}" \
            XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/${uid}}" \
            notify-send -a "ClamAV" -u "$urgency" "$title" "$body" 2>/dev/null || true
    fi
}

# 1. Update ClamAV virus signatures first
clamd_was_active=false
clamd_started_by_script=false
if systemctl is-active --quiet clamav-daemon.service; then
    clamd_was_active=true
fi

cleanup_clamd() {
    if [[ "$clamd_started_by_script" == true ]]; then
        echo "==> Stopping on-demand clamav-daemon to free RAM..."
        systemctl stop clamav-daemon.service clamav-daemon.socket 2>/dev/null || true
    fi
}
trap cleanup_clamd EXIT

if [[ "$skip_update" == false ]] && command -v freshclam >/dev/null 2>&1; then
    echo "==> Updating ClamAV signatures (freshclam)..."
    freshclam || echo "Warning: freshclam failed (rate-limited or offline); continuing with existing DB."
    if [[ "$clamd_was_active" == true ]]; then
        echo "==> Reloading clamd with updated signatures..."
        clamdscan --reload >/dev/null 2>&1 || systemctl reload-or-restart clamav-daemon.service || true
    fi
fi

# Start clamd on demand for fast multi-threaded scanning if it wasn't running
if [[ "$clamd_was_active" == false ]] && command -v clamdscan >/dev/null 2>&1 \
    && systemctl list-unit-files --quiet clamav-daemon.service >/dev/null 2>&1; then
    echo "==> Starting clamav-daemon on demand (will stop when scan finishes)..."
    if systemctl start clamav-daemon.service; then
        clamd_started_by_script=true
        clamdscan --wait --ping 60:1 >/dev/null 2>&1 || true
    fi
fi

# 2. Build target path list (never touching /proc, /sys, /dev, /run, /tmp, /media, /lost+found)
targets=()
if [[ ${#custom_paths[@]} -gt 0 ]]; then
    targets=("${custom_paths[@]}")
elif [[ "$home_only" == true ]]; then
    for p in /home /etc /usr/local /tmp /var/tmp; do
        [[ -e "$p" ]] && targets+=("$p")
    done
else
    # Explicit top-level entries on / so clamdscan never traverses virtual filesystems or /mnt
    skip_regex='^/(proc|sys|dev|run|tmp|mnt|media|lost\+found)$'
    for entry in /*; do
        [[ -e "$entry" ]] || continue
        [[ -L "$entry" ]] && continue   # skip /bin -> /usr/bin, /lib -> /usr/lib, /sbin -> /usr/bin duplicates
        [[ "$entry" =~ $skip_regex ]] && continue
        targets+=("$entry")
    done

    if [[ "$include_mnt" == true && -d /mnt ]]; then
        for mp in /mnt/*; do
            if mountpoint -q "$mp" 2>/dev/null; then
                targets+=("$mp")
            fi
        done
    fi
fi

if [[ ${#targets[@]} -eq 0 ]]; then
    echo "No scan targets found." >&2
    exit 1
fi

echo "==> Scan targets: ${targets[*]}"
echo "==> Log file:     ${log_file}"
echo "==> Running low-priority multi-threaded scan (infected files printed below)..."

# 3. Prefer multi-threaded clamdscan (--multiscan --fdpass); fall back to clamscan
scan_rc=0
if systemctl is-active --quiet clamav-daemon.service && command -v clamdscan >/dev/null 2>&1; then
    nice -n 15 ionice -c 3 \
        clamdscan --multiscan --fdpass --infected --log="$log_file" "${targets[@]}" || scan_rc=$?
else
    echo "Note: clamav-daemon.service is not active; falling back to single-threaded clamscan."
    nice -n 15 ionice -c 3 \
        clamscan --recursive --infected --cross-fs=yes \
        --exclude-dir='^/(proc|sys|dev|run|media|lost\+found)(/|$)' \
        $( $include_mnt || echo "--exclude-dir=^/mnt(/|$)" ) \
        --log="$log_file" "${targets[@]}" || scan_rc=$?
fi

echo ""
echo "==> ClamAV finished (exit code: ${scan_rc}). Full log: ${log_file}"
case "$scan_rc" in
    0)
        echo "==> Result: CLEAN (no threats found)."
        notify_user "ClamAV Scan Clean" "No threats found. Log: ${log_file}" "normal"
        ;;
    1)
        echo "==> Result: THREATS DETECTED! Review ${log_file} before removing anything."
        notify_user "ClamAV: Threats Found!" "Check ${log_file} for infected files." "critical"
        ;;
    *)
        echo "==> Result: Scan completed with warnings/errors (code ${scan_rc}, often unreadable sockets/files). Check ${log_file}."
        notify_user "ClamAV Scan Finished (Warnings)" "Exit code ${scan_rc}. Check ${log_file}." "normal"
        ;;
esac

# 4. Optional rootkit checks (rkhunter & chkrootkit)
if [[ "$run_rkhunter" == true ]]; then
    if command -v rkhunter >/dev/null 2>&1; then
        rkh_log="${log_dir}/rkhunter-${stamp}.log"
        echo ""
        echo "==> Running rkhunter rootkit check (warnings only; log: ${rkh_log})..."
        rkhunter --check --skip-keypress --report-warnings-only --logfile "$rkh_log" || true
    else
        echo "rkhunter is not installed (install with: sudo pacman -S rkhunter)." >&2
    fi
fi

if [[ "$run_chkrootkit" == true ]]; then
    if command -v chkrootkit >/dev/null 2>&1; then
        chk_log="${log_dir}/chkrootkit-${stamp}.log"
        echo ""
        echo "==> Running chkrootkit check (findings only; log: ${chk_log})..."
        if [[ -d /usr/lib/chkrootkit && -x /usr/lib/chkrootkit/chkrootkit ]]; then
            (cd /usr/lib/chkrootkit && ./chkrootkit -q) | tee "$chk_log" || true
        else
            chkrootkit -q | tee "$chk_log" || true
        fi
    else
        echo "chkrootkit is not installed (install from AUR with: paru -S chkrootkit)." >&2
    fi
fi

exit "$scan_rc"

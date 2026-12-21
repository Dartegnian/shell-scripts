#!/usr/bin/env bash
# Generate a comprehensive, AI-ready Markdown hardware & system inventory.
# Default output: ~/Downloads/system-profile-YYYYMMDD.md
# Usage:
#   sys-profile                  # Full inventory + fast ISP speedtest
#   sys-profile --no-speedtest   # Skip ISP download/upload speedtest
#   sys-profile /path/to/out.md  # Custom output path
set -euo pipefail

run_speedtest=true
out_file=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-speedtest) run_speedtest=false; shift ;;
        --speedtest)    run_speedtest=true; shift ;;
        -h|--help)
            echo "Usage: sys-profile [--no-speedtest] [output.md]"
            exit 0
            ;;
        *) out_file="$1"; shift ;;
    esac
done

# Always save into the real user's Downloads even if invoked under sudo
real_user="${SUDO_USER:-$USER}"
real_home="$(getent passwd "$real_user" | cut -d: -f6)"
real_home="${real_home:-$HOME}"

if [[ -z "$out_file" ]]; then
    mkdir -p "${real_home}/Downloads"
    out_file="${real_home}/Downloads/system-profile-$(date +%Y%m%d).md"
fi

if [[ $EUID -ne 0 ]]; then
    echo "Requesting sudo for hardware/SMART/LUKS/firewall queries..."
    sudo -v
fi

run_root() {
    if [[ $EUID -eq 0 ]]; then
        "$@"
    else
        sudo "$@"
    fi
}

section() {
    printf '## %s\n```\n' "$1"
}

end_section() {
    printf '```\n\n'
}

echo "==> Collecting full system & hardware inventory..."

{
    printf '# Full System & Hardware Inventory (%s) — %s\n\n' "$(cat /etc/hostname 2>/dev/null || uname -n)" "$(date -Iseconds)"

    printf '## Non-Readable Hardware (Manual Notes)\n'
    printf -- '- **PSU:** Corsair RM850x 850W Cybenetics Gold ATX 3.1 PCIe 5.1 Fully Modular (`CP-9020270-NA`)\n\n'

    section "OS, Kernel, Boot Timings & Core Packages"
    uname -a
    echo "--- /proc/cmdline ---"
    cat /proc/cmdline
    echo "--- Boot Timings ---"
    systemd-analyze 2>/dev/null || true
    systemd-analyze --user 2>/dev/null || true
    echo "--- Core Packages ---"
    pacman -Q linux-zen mesa lib32-mesa vulkan-radeon lib32-vulkan-radeon hyprland waybar swaync pipewire wireplumber gamemode gamescope proton-ge-custom-bin steam discord mpv kitty lact scx-scheds openrgb ufw clamav rkhunter chkrootkit xdg-desktop-portal-hyprland xdg-desktop-portal-gtk libvirt qemu-full 2>/dev/null || true
    echo "--- Package Counts ---"
    printf 'Total installed: %s | Explicit: %s | Foreign/AUR: %s\n' \
        "$(pacman -Q | wc -l)" "$(pacman -Qe | wc -l)" "$(pacman -Qm | wc -l)"
    end_section

    section "Motherboard, BIOS & PCIe Topology"
    run_root dmidecode -t baseboard -t bios 2>/dev/null | grep -E 'Manufacturer:|Product Name:|Version:|Release Date:|BIOS Revision:' || true
    echo "--- PCIe Tree ---"
    lspci -tv 2>/dev/null || true
    echo "--- PCI Devices & Active Drivers ---"
    lspci -nnk 2>/dev/null | grep -E '^[0-9a-f]|Subsystem:|Kernel driver in use:' || true
    end_section

    section "CPU, P-State, Scheduler & GameMode"
    lscpu
    echo "--- cpupower frequency-info ---"
    cpupower frequency-info 2>/dev/null || true
    echo "Governor: $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo N/A)"
    echo "EPP:      $(cat /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference 2>/dev/null || echo N/A)"
    echo "Boost:    $(cat /sys/devices/system/cpu/cpufreq/boost 2>/dev/null || echo N/A)"
    echo "sched_ext: $(scxctl get 2>/dev/null || echo N/A)"
    echo "--- Configs ---"
    grep -vE '^[[:space:]]*(#|$)' /etc/default/cpupower-service.conf /etc/scx_loader.toml "${real_home}/.config/gamemode.ini" 2>/dev/null || true
    end_section

    section "RAM (DIMMs, Manufacturer, Speed, Rank, Voltage) & Swap"
    run_root dmidecode -t memory 2>/dev/null | awk '
        /^Memory Device/{if (block != "" && block !~ /Size: No Module Installed/) print block "\n"; block=""; in_dev=1; next}
        /^Handle /{if (in_dev && block != "" && block !~ /Size: No Module Installed/) print block "\n"; block=""; in_dev=0; next}
        in_dev && /(Locator|Bank Locator|Size|Form Factor|Type:|Type Detail|Speed|Configured Memory Speed|Configured Voltage|Minimum Voltage|Maximum Voltage|Rank|Data Width|Total Width|Manufacturer|Part Number):/{
            block = (block == "" ? $0 : block "\n" $0)
        }
        END{if (in_dev && block != "" && block !~ /Size: No Module Installed/) print block}
    ' || true
    echo "--- Memory & Swap ---"
    free -h
    swapon --show
    echo "zswap enabled: $(cat /sys/module/zswap/parameters/enabled 2>/dev/null || echo N/A)"
    end_section

    section "GPU (Hardware, VRAM Vendor, Clocks, Power Caps, Undervolt, LACT & Vulkan)"
    lact cli info 2>/dev/null || true
    for c in /sys/class/drm/card*/device; do
        if [[ -f "$c/vendor" ]] && grep -q 0x1002 "$c/vendor" 2>/dev/null; then
            echo "--- AMDGPU Sysfs ($c) ---"
            echo "VBIOS:             $(cat "$c/vbios_version" 2>/dev/null || echo N/A)"
            echo "VRAM Total Bytes:  $(cat "$c/mem_info_vram_total" 2>/dev/null || echo N/A)"
            echo "VRAM Vendor:       $(cat "$c/mem_info_vram_vendor" 2>/dev/null || echo N/A)"
            echo "Performance Level: $(cat "$c/power_dpm_force_performance_level" 2>/dev/null || echo N/A)"
            echo "Power Profile:     $(grep '\*' "$c/pp_power_profile_mode" 2>/dev/null || echo N/A)"
            echo "--- Power Caps (uW) ---"
            grep -H . "$c"/hwmon/hwmon*/power1_cap* 2>/dev/null || true
            echo "--- Overdrive / Undervolt ---"
            cat "$c/pp_od_clk_voltage" 2>/dev/null || true
            echo "--- DPM Clock Tables ---"
            for f in pp_dpm_sclk pp_dpm_mclk pp_dpm_fclk pp_dpm_socclk pp_dpm_pcie; do
                if [[ -r "$c/$f" ]]; then
                    echo "[$f]"
                    cat "$c/$f"
                fi
            done
        fi
    done
    echo "--- /etc/lact/config.yaml ---"
    cat /etc/lact/config.yaml 2>/dev/null || true
    echo "--- Vulkan Device Summary ---"
    vulkaninfo --summary 2>/dev/null | sed -n '/^Devices:/,$p' || true
    end_section

    section "Sensors (Temps, Voltages, Clocks, Power, Fans)"
    sensors 2>/dev/null || true
    end_section

    section "Display & Input Devices (Hyprland)"
    hyprctl monitors 2>/dev/null || true
    echo "--- Input Devices ---"
    hyprctl devices 2>/dev/null | head -n 80 || true
    end_section

    section "Storage, Partitioning, Mountpoints, LVM, LUKS, Btrfs & SMART"
    echo "--- Block Devices & Mountpoints ---"
    lsblk -o NAME,MODEL,SIZE,ROTA,TRAN,TYPE,FSTYPE,LABEL,PARTLABEL,UUID,MOUNTPOINT
    echo "--- Partition Tables (fdisk) ---"
    run_root fdisk -l 2>/dev/null | grep -E '^(Disk /dev/|Disklabel|Device|/dev/)' || true
    echo "--- Active Mounts & Runtime Options (findmnt) ---"
    findmnt --real -o TARGET,SOURCE,FSTYPE,OPTIONS
    echo "--- Disk Usage ---"
    df -hT -x tmpfs -x devtmpfs -x efivarfs
    echo "--- NVMe PCIe Link Speeds ---"
    while IFS= read -r slot; do
        [[ -n "$slot" ]] || continue
        echo "[$slot]"
        run_root lspci -vv -s "$slot" 2>/dev/null | grep -E 'LnkCap:|LnkSta:' || true
    done < <(lspci -D | awk '/Non-Volatile memory/{print $1}')
    echo "--- I/O Schedulers ---"
    head -n1 /sys/block/*/queue/scheduler 2>/dev/null || true
    echo "--- LVM (pvs / vgs / lvs) ---"
    run_root pvs 2>/dev/null || true
    run_root vgs 2>/dev/null || true
    run_root lvs -o +devices,segtype 2>/dev/null || true
    echo "--- /etc/crypttab ---"
    run_root grep -vE '^[[:space:]]*(#|$)' /etc/crypttab 2>/dev/null || true
    echo "--- LUKS Status & Keyslots ---"
    for m in cryptlvm triangulum andromeda; do
        echo "[$m]"
        run_root cryptsetup status "$m" 2>/dev/null || true
        dev="$(run_root cryptsetup status "$m" 2>/dev/null | awk '/device:/{print $2}' || true)"
        if [[ -n "$dev" ]]; then
            run_root cryptsetup luksDump "$dev" 2>/dev/null | grep -E 'Version:|Cipher|Hash spec:|Key Slot|Keyslots:|luks2|PBKDF|Iterations:' || true
        fi
    done
    echo "--- Btrfs Usage, Stats & Subvolumes ---"
    for m in /mnt/hdd1 /mnt/hdd2; do
        if mountpoint -q "$m" 2>/dev/null; then
            echo "[$m]"
            run_root btrfs filesystem usage -T "$m" 2>/dev/null || true
            run_root btrfs device stats "$m" 2>/dev/null || true
            run_root btrfs subvolume list "$m" 2>/dev/null || true
        fi
    done
    echo "--- /etc/fstab ---"
    grep -vE '^[[:space:]]*(#|$)' /etc/fstab
    echo "--- SMART Health (All Drives) ---"
    while IFS= read -r d; do
        [[ -n "$d" ]] || continue
        echo "=== /dev/$d ==="
        run_root smartctl -H -A "/dev/$d" 2>/dev/null | grep -E 'overall-health|Temperature|Percentage Used|Available Spare|Media and Data|Unsafe Shutdowns|Power On Hours|Data Units|Reallocated_Sector|Current_Pending|Offline_Uncorrectable|Wear_Leveling' || true
    done < <(lsblk -dn -o NAME | grep -E '^(nvme|sd)')
    end_section

    section "Network Capabilities, Link Speeds, ISP Speedtest, DNS & Firewall"
    echo "--- NIC Link Speed / Duplex / MTU ---"
    for n in /sys/class/net/*; do
        name="$(basename "$n")"
        [[ "$name" == "lo" ]] && continue
        printf '%-16s state=%-7s speed=%-10s duplex=%-8s mtu=%s\n' \
            "$name" \
            "$(cat "$n/operstate" 2>/dev/null || echo N/A)" \
            "$(cat "$n/speed" 2>/dev/null || echo N/A)Mb/s" \
            "$(cat "$n/duplex" 2>/dev/null || echo N/A)" \
            "$(cat "$n/mtu" 2>/dev/null || echo N/A)"
    done
    echo "--- NetworkManager Devices ---"
    nmcli -f GENERAL.DEVICE,GENERAL.TYPE,GENERAL.STATE,GENERAL.CONNECTION,CAPABILITIES.SPEED,IP4.DNS,IP6.DNS device show 2>/dev/null || true
    echo "--- Wi-Fi PHY Capabilities (iw) ---"
    iw list 2>/dev/null | grep -E 'Wiphy|Band [0-9]|HT20/HT40|VHT Capabilities|HE Iftypes|Supported interface modes|max_scan' | head -n 30 || true
    if [[ "$run_speedtest" == true ]] && command -v curl >/dev/null 2>&1; then
        echo "--- Live ISP Throughput Test (Cloudflare) ---"
        ping_ms="$(curl -s -o /dev/null -w '%{time_connect}' --max-time 5 https://speed.cloudflare.com/__down?bytes=0 2>/dev/null | awk '{printf "%.1f ms", $1*1000}' || echo N/A)"
        dl_mbps="$(curl -s -o /dev/null -w '%{speed_download}' --max-time 15 'https://speed.cloudflare.com/__down?bytes=50000000' 2>/dev/null | awk '{printf "%.1f Mbps", ($1*8)/1000000}' || echo N/A)"
        ul_mbps="$(dd if=/dev/zero bs=1M count=20 status=none | curl -s -o /dev/null -w '%{speed_upload}' --max-time 15 -X POST --data-binary @- 'https://speed.cloudflare.com/__up' 2>/dev/null | awk '{printf "%.1f Mbps", ($1*8)/1000000}' || echo N/A)"
        printf 'Connect Latency: %s | Download: %s | Upload: %s\n' "$ping_ms" "$dl_mbps" "$ul_mbps"
    fi
    echo "--- DNS ---"
    ls -l /etc/resolv.conf
    grep -vE '^[[:space:]]*(#|$)' /etc/systemd/resolved.conf.d/*.conf 2>/dev/null || true
    echo "--- Firewall (ufw) ---"
    run_root ufw status verbose 2>/dev/null || true
    end_section

    section "Audio (PipeWire / WirePlumber) & USB Peripherals"
    wpctl status 2>/dev/null | sed -n '/Audio/,/Video/p' || true
    echo "--- Active Audio Rates & Formats ---"
    pactl list short sinks 2>/dev/null || true
    pactl list short sources 2>/dev/null || true
    pw-metadata -n settings 2>/dev/null | grep -E 'clock\.|quantum' || true
    echo "--- Custom PipeWire/WirePlumber Drop-ins ---"
    ls -1 "${real_home}/.config/pipewire/pipewire-pulse.conf.d" "${real_home}/.config/pipewire/client.conf.d" "${real_home}/.config/wireplumber/wireplumber.conf.d" 2>/dev/null || true
    echo "--- USB Devices ---"
    lsusb
    end_section

    section "Virtualization, Enabled Services, Timers & Local Scripts"
    if command -v virsh >/dev/null 2>&1; then
        echo "--- libvirt VMs ---"
        run_root virsh list --all 2>/dev/null || true
    fi
    echo "--- System Enabled Units ---"
    systemctl list-unit-files --state=enabled --no-pager 2>/dev/null || true
    echo "--- User Enabled Units ---"
    systemctl --user list-unit-files --state=enabled --no-pager 2>/dev/null || true
    echo "--- ~/.local/bin Scripts ---"
    ls -1 "${real_home}/.local/bin" 2>/dev/null || true
    end_section

    section "Kernel, Sysctl, Initramfs, Build, App Flags & AUR Packages"
    echo "--- /etc/environment ---"
    grep -vE '^[[:space:]]*(#|$)' /etc/environment 2>/dev/null || true
    echo "--- /etc/sysctl.d ---"
    grep -vE '^[[:space:]]*(#|$)' /etc/sysctl.d/*.conf 2>/dev/null || true
    echo "--- /etc/mkinitcpio.conf ---"
    grep -vE '^[[:space:]]*(#|$)' /etc/mkinitcpio.conf 2>/dev/null || true
    echo "--- /etc/smartd.conf & coredump.conf.d ---"
    grep -vE '^[[:space:]]*(#|$)' /etc/smartd.conf /etc/systemd/coredump.conf.d/*.conf 2>/dev/null || true
    echo "--- makepkg flags ---"
    grep -E '^(CFLAGS|RUSTFLAGS|MAKEFLAGS|BUILDENV|COMPRESSZST)' /etc/makepkg.conf /etc/makepkg.conf.d/*.conf 2>/dev/null || true
    echo "--- Chrome & mpv Flags ---"
    head -n 60 "${real_home}/.config/chrome-flags.conf" "${real_home}/.config/mpv/mpv.conf" 2>/dev/null || true
    echo "--- ulimit ---"
    ulimit -Sn -Hn -Sl -Hl
    echo "--- GTK / Theme Settings ---"
    echo "darkman: $(darkman get 2>/dev/null || echo N/A)"
    echo "button-layout: $(gsettings get org.gnome.desktop.wm.preferences button-layout 2>/dev/null || echo N/A)"
    echo "--- Foreign / AUR Packages ---"
    pacman -Qqm 2>/dev/null || true
    end_section
} > "$out_file"

if [[ $EUID -eq 0 && -n "${SUDO_USER:-}" ]]; then
    chown "${real_user}:$(id -gn "$real_user")" "$out_file"
fi

echo "==> Saved full inventory to: ${out_file} ($(wc -l < "$out_file") lines, $(du -h "$out_file" | awk '{print $1}'))"

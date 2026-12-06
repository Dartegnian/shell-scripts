#!/usr/bin/env bash
set -u

git_directory="/home/${USER}/SYGtech/goteki-git/darts-dots"
device_category="pc"
distro_name=$(grep -m1 '^DISTRIB_ID=' /etc/*-release 2>/dev/null | cut -d= -f2 | tr -d '"' | tr '[:upper:]' '[:lower:]')
[[ -z "$distro_name" ]] && distro_name="arch"
computer_name="main-pc"

backup_folder_location="${git_directory}/${device_category}/${distro_name}-${computer_name}"
conf_folder_location="${backup_folder_location}/config"
etc_folder_location="${backup_folder_location}/etc"
misc_folder_location="${backup_folder_location}/misc"

safe_cp() {
    local src="$1"
    local dst="$2"
    if [[ -r "$src" ]]; then
        if [[ "$dst" == */ ]]; then
            mkdir -p "$dst"
        else
            mkdir -p "$(dirname "$dst")"
        fi
        cp -a "$src" "$dst"
    fi
}

safe_cp_dir_files() {
    local src_dir="$1"
    local dst_dir="$2"
    shift 2
    if [[ -d "$src_dir" ]]; then
        mkdir -p "$dst_dir"
        local f
        for f in "$src_dir"/*; do
            [[ -f "$f" && ! -L "$f" && -r "$f" ]] || continue
            cp -a "$f" "$dst_dir/"
        done
    fi
}

# ==============================================================================
# 1. User Configs (Non-symlinked directories & single files with large runtime data)
#    (Stow-symlinked packages in config/ are already live inside darts-dots:
#     alacritty, alsa, bspwm, btop, cava, chrome, ckb-next, darkman, discord,
#     environment.d, fontconfig, git, gtk, htop, hypr, matugen, mpDris2, neofetch,
#     nomacs, nvim, pano-scrobbler, picom, pipewire, polybar, sxhkd, systemd, wal,
#     waybar, waypaper, wireplumber, xdg-desktop-portal, zsh)
# ==============================================================================
[[ -d ~/.config/mpv && ! -L ~/.config/mpv ]] && cp -r ~/.config/mpv/ "${conf_folder_location}/"
[[ -d ~/.config/rofi && ! -L ~/.config/rofi ]] && rsync -a --exclude="rofi-metro" --exclude="*.bak" ~/.config/rofi/ "${conf_folder_location}/rofi/"
safe_cp ~/.config/tmux/tmux.conf "${conf_folder_location}/tmux/tmux.conf"
[[ -d ~/.config/ranger && ! -L ~/.config/ranger ]] && rsync -a --exclude="/plugins" ~/.config/ranger/ "${conf_folder_location}/ranger/"
[[ -d ~/.config/polybar && ! -L ~/.config/polybar ]] && rsync -a --exclude=".*" ~/.config/polybar/ "${conf_folder_location}/polybar/"
safe_cp ~/.config/mpd/mpd.conf "${conf_folder_location}/mpd/mpd.conf"
safe_cp ~/.config/ncmpcpp/config "${conf_folder_location}/ncmpcpp/config"

# Secret-free Pano Scrobbler preferences sync (keeps Last.fm authKey/cookies & panodb.db out of git)
if [[ -r ~/.config/pano-scrobbler/pano-sync-launch.py ]]; then
    python3 ~/.config/pano-scrobbler/pano-sync-launch.py --sync-only 2>/dev/null || true
fi

# ==============================================================================
# 2. System-Wide /etc & Boot/Hardware Rules (Plain copy: root-owned / boot-critical)
# ==============================================================================
safe_cp /etc/environment "${etc_folder_location}/environment/environment"
safe_cp /etc/fstab "${etc_folder_location}/fstab/fstab"
safe_cp /etc/default/grub "${etc_folder_location}/grub/grub"
safe_cp /etc/mkinitcpio.conf "${etc_folder_location}/mkinitcpio/mkinitcpio.conf"
safe_cp /etc/makepkg.conf "${etc_folder_location}/makepkg/makepkg.conf"
safe_cp /etc/pacman.conf "${etc_folder_location}/pacman/pacman.conf"
[[ -d /etc/pacman.d/hooks ]] && mkdir -p "${etc_folder_location}/pacman" && cp -R /etc/pacman.d/hooks "${etc_folder_location}/pacman/"
safe_cp /etc/xdg/reflector/reflector.conf "${etc_folder_location}/reflector/reflector.conf"
safe_cp /etc/hostname "${etc_folder_location}/hostname/hostname"
safe_cp /etc/vconsole.conf "${etc_folder_location}/vconsole/vconsole.conf"
safe_cp /etc/ntp.conf "${etc_folder_location}/ntp/ntp.conf"
safe_cp /etc/nginx/nginx.conf "${etc_folder_location}/nginx/nginx.conf"
safe_cp /etc/samba/smb.conf "${etc_folder_location}/samba/smb.conf"
safe_cp /etc/pulse/daemon.conf "${etc_folder_location}/pulse/daemon.conf"
safe_cp /etc/asound.conf "${etc_folder_location}/pulse/asound.conf"

# Kernel modules, udev, sysctl, limits, X11, and custom systemd system units
safe_cp_dir_files /etc/modprobe.d "${etc_folder_location}/modprobe.d"
safe_cp_dir_files /etc/modules-load.d "${etc_folder_location}/modules-load.d"
safe_cp_dir_files /etc/udev/rules.d "${etc_folder_location}/udev/rules.d"
safe_cp_dir_files /etc/sysctl.d "${etc_folder_location}/sysctl.d"
safe_cp_dir_files /etc/security/limits.d "${etc_folder_location}/security/limits.d"
safe_cp /etc/X11/xorg.conf "${etc_folder_location}/X.Org/xorg.conf"
safe_cp_dir_files /etc/X11/xorg.conf.d "${etc_folder_location}/X.Org/xorg.conf.d"
safe_cp_dir_files /etc/systemd/system "${etc_folder_location}/systemd/system"

# PAM & SDDM
safe_cp /etc/pam.d/login "${etc_folder_location}/pam.d/login"
safe_cp /etc/pam.d/sddm "${etc_folder_location}/pam.d/sddm"
safe_cp /etc/pam.d/hyprlock "${etc_folder_location}/pam.d/hyprlock"
safe_cp /etc/sddm.conf "${etc_folder_location}/sddm/sddm.conf"
safe_cp /usr/share/sddm/scripts/Xsetup "${etc_folder_location}/sddm/Xsetup"
safe_cp /usr/share/sddm/themes/chili/theme.conf.user "${etc_folder_location}/sddm/chili-theme.conf.user"

# ==============================================================================
# 3. Non-Secret Security, GPG, SSH & IDE Settings (Plain copy; NEVER private keys/tokens)
# ==============================================================================
safe_cp ~/.local/share/gnupg/gpg-agent.conf "${misc_folder_location}/gnupg/gpg-agent.conf"
safe_cp ~/.ssh/config "${misc_folder_location}/ssh/config"

safe_cp ~/.antigravity-ide/argv.json "${misc_folder_location}/antigravity/argv.json"
safe_cp ~/.config/"Antigravity IDE"/User/settings.json "${misc_folder_location}/antigravity/settings.json"
if command -v antigravity-ide >/dev/null 2>&1; then
    mkdir -p "${misc_folder_location}/antigravity"
    antigravity-ide --list-extensions 2>/dev/null | sort > "${misc_folder_location}/antigravity/extensions.txt" || true
fi

safe_cp ~/.vscode-oss/argv.json "${misc_folder_location}/vscodium/argv.json"
safe_cp ~/.config/VSCodium/User/settings.json "${misc_folder_location}/vscodium/settings.json"
if command -v codium >/dev/null 2>&1; then
    mkdir -p "${misc_folder_location}/vscodium"
    codium --list-extensions 2>/dev/null | sort > "${misc_folder_location}/vscodium/extensions.txt" || true
fi

# ==============================================================================
# 4. Systemd Services, Timers & Crontab Inventories
# ==============================================================================
mkdir -p "${misc_folder_location}/systemd"
systemctl list-unit-files --state=enabled --no-pager --no-legend | sort > "${misc_folder_location}/systemd/system-enabled.txt"
systemctl list-units --type=service --state=running --no-pager --no-legend | awk '{print $1}' | sort > "${misc_folder_location}/systemd/system-running.txt"
systemctl list-timers --all --no-pager --no-legend | awk '{print $(NF-1), $NF}' | sort > "${misc_folder_location}/systemd/system-timers.txt"

systemctl --user list-unit-files --state=enabled --no-pager --no-legend | sort > "${misc_folder_location}/systemd/user-enabled.txt"
systemctl --user list-units --type=service --state=running --no-pager --no-legend | awk '{print $1}' | sort > "${misc_folder_location}/systemd/user-running.txt"
systemctl --user list-timers --all --no-pager --no-legend | awk '{print $(NF-1), $NF}' | sort > "${misc_folder_location}/systemd/user-timers.txt"

if command -v crontab >/dev/null 2>&1; then
    user_cron="$(crontab -l 2>/dev/null || true)"
    if [[ -n "$user_cron" ]]; then
        mkdir -p "${misc_folder_location}/cron"
        printf '%s\n' "$user_cron" > "${misc_folder_location}/cron/user-crontab.txt"
    fi
fi

# ==============================================================================
# 5. Package Lists (Arch/AUR, NPM, Cargo, Flatpak, Libvirt)
# ==============================================================================
if command -v paru >/dev/null 2>&1; then
    paru -Qq > "${backup_folder_location}/gloriousArchPackages.txt"
    paru -Qqe > "${backup_folder_location}/gloriousUserPackages.txt"
    paru -Qqm > "${backup_folder_location}/gloriousForeignPackages.txt"
fi

if command -v npm >/dev/null 2>&1; then
    mkdir -p "${misc_folder_location}/npm"
    npm list --location=global --depth=0 --parseable=true 2>/dev/null | sed -n -e 's/^.*node_modules\///p' > "${misc_folder_location}/npm/globalPackages.txt"
fi

if command -v cargo >/dev/null 2>&1; then
    cargo_list="$(cargo install --list 2>/dev/null | grep -E '^[a-zA-Z0-9_-]+ v' || true)"
    if [[ -n "$cargo_list" ]]; then
        mkdir -p "${misc_folder_location}/cargo"
        printf '%s\n' "$cargo_list" > "${misc_folder_location}/cargo/installedCrates.txt"
    fi
fi

if command -v flatpak >/dev/null 2>&1; then
    fp_list="$(flatpak list --app --columns=application 2>/dev/null | sort || true)"
    if [[ -n "$fp_list" ]]; then
        mkdir -p "${misc_folder_location}/flatpak"
        printf '%s\n' "$fp_list" > "${misc_folder_location}/flatpak/apps.txt"
    fi
fi

if command -v virsh >/dev/null 2>&1; then
    vm_list="$(virsh -c qemu:///system list --all --name 2>/dev/null | sed '/^$/d' | sort || true)"
    if [[ -n "$vm_list" ]]; then
        mkdir -p "${misc_folder_location}/libvirt"
        printf '%s\n' "$vm_list" > "${misc_folder_location}/libvirt/vms.txt"
    fi
fi

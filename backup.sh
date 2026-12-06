#!/usr/bin/env bash
set -u

export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
export NPM_CONFIG_USERCONFIG="${XDG_CONFIG_HOME}/npm/npmrc"
export NPM_CONFIG_CACHE="${XDG_CACHE_HOME}/npm"
export CARGO_HOME="${XDG_DATA_HOME}/cargo"
export RUSTUP_HOME="${XDG_DATA_HOME}/rustup"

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
#     environment.d, fontconfig, gamemode, git, gtk, htop, hypr, kitty, local-bin, matugen,
#     maven, mpDris2, neofetch, nomacs, npm, nvim, pano-scrobbler, picom,
#     pipewire, polybar, qt5ct, qt6ct, swaync, sxhkd, systemd, vim, wal, waybar, waypaper, wget,
#     wireplumber, xdg-desktop-portal, yazi, zsh)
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
safe_cp /etc/hosts "${etc_folder_location}/hosts/hosts"
safe_cp /etc/locale.conf "${etc_folder_location}/locale/locale.conf"
safe_cp /etc/vconsole.conf "${etc_folder_location}/vconsole/vconsole.conf"
safe_cp /etc/ntp.conf "${etc_folder_location}/ntp/ntp.conf"
safe_cp /etc/nginx/nginx.conf "${etc_folder_location}/nginx/nginx.conf"
# Only record enabled vhost names (NEVER copy sites-available/, which may contain fastcgi_param DB/API secrets)
if [[ -d /etc/nginx/sites-enabled ]]; then
    mkdir -p "${etc_folder_location}/nginx"
    ls -1 /etc/nginx/sites-enabled | sort > "${etc_folder_location}/nginx/sites-enabled.txt"
fi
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
safe_cp /etc/systemd/zram-generator.conf "${etc_folder_location}/systemd/zram-generator.conf"
safe_cp_dir_files /etc/systemd/journald.conf.d "${etc_folder_location}/systemd/journald.conf.d"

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
safe_cp ~/.local/share/gnupg/gpg.conf "${misc_folder_location}/gnupg/gpg.conf"
safe_cp ~/.local/share/gnupg/gpg-agent.conf "${misc_folder_location}/gnupg/gpg-agent.conf"
safe_cp ~/.ssh/config "${misc_folder_location}/ssh/config"
safe_cp ~/.config/tigervnc/config "${misc_folder_location}/tigervnc/config"
safe_cp ~/.config/tigervnc/xstartup "${misc_folder_location}/tigervnc/xstartup"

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
        mkdir -p "${misc_folder_location}/libvirt/xml"
        printf '%s\n' "$vm_list" > "${misc_folder_location}/libvirt/vms.txt"
        while IFS= read -r vm; do
            [[ -n "$vm" ]] || continue
            virsh -c qemu:///system dumpxml --inactive "$vm" 2>/dev/null \
                | sed -E "s/passwd='[^']*'/passwd='REDACTED'/g" \
                > "${misc_folder_location}/libvirt/xml/${vm}.xml" || true
        done <<< "$vm_list"
    fi
fi

# ==============================================================================
# 6. Desktop Defaults, Thunar, OpenRGB, OBS (No Stream Keys), dconf & Avatar
#    (Plain copies because GUI apps atomically rewrite these files via rename())
# ==============================================================================
safe_cp ~/.config/mimeapps.list "${misc_folder_location}/desktop/mimeapps.list"
safe_cp ~/.config/user-dirs.dirs "${misc_folder_location}/desktop/user-dirs.dirs"
safe_cp ~/.config/gtk-2.0/gtkrc "${misc_folder_location}/desktop/gtk-2.0-gtkrc"

safe_cp ~/.config/Thunar/uca.xml "${misc_folder_location}/thunar/uca.xml"
safe_cp ~/.config/Thunar/accels.scm "${misc_folder_location}/thunar/accels.scm"
safe_cp ~/.config/Thunar/renamerrc "${misc_folder_location}/thunar/renamerrc"
safe_cp ~/.config/xfce4/xfconf/xfce-perchannel-xml/thunar.xml "${misc_folder_location}/thunar/thunar.xml"
safe_cp ~/.config/xfce4/xfconf/xfce-perchannel-xml/catfish.xml "${misc_folder_location}/thunar/catfish.xml"

safe_cp ~/.config/OpenRGB/OpenRGB.json "${misc_folder_location}/openrgb/OpenRGB.json"
safe_cp ~/.config/OpenRGB/Configuration.json "${misc_folder_location}/openrgb/Configuration.json"
if [[ -d ~/.config/OpenRGB/profiles ]]; then
    mkdir -p "${misc_folder_location}/openrgb/profiles"
    rsync -a --exclude="*.bak" ~/.config/OpenRGB/profiles/ "${misc_folder_location}/openrgb/profiles/"
fi

safe_cp ~/.config/obs-studio/global.ini "${misc_folder_location}/obs-studio/global.ini"
safe_cp ~/.config/obs-studio/user.ini "${misc_folder_location}/obs-studio/user.ini"
if [[ -d ~/.config/obs-studio/basic ]]; then
    mkdir -p "${misc_folder_location}/obs-studio/basic"
    rsync -a \
        --exclude="service.json" \
        --exclude="service.json.bak" \
        --exclude="*auth*" \
        --exclude="*token*" \
        --exclude="*cookie*" \
        --exclude="logs/" \
        --exclude="crashes/" \
        --exclude="*.bak" \
        ~/.config/obs-studio/basic/ "${misc_folder_location}/obs-studio/basic/"
fi

# Only dump desktop/GTK dconf subtrees (NEVER full `dconf dump /`, which includes app API keys like Lollypop)
if command -v dconf >/dev/null 2>&1; then
    mkdir -p "${misc_folder_location}/dconf"
    dconf dump /org/gnome/desktop/ > "${misc_folder_location}/dconf/gnome-desktop.ini" 2>/dev/null || true
    dconf dump /org/gtk/ > "${misc_folder_location}/dconf/gtk.ini" 2>/dev/null || true
fi

safe_cp /usr/share/sddm/faces/dartegnian.face.icon "${misc_folder_location}/avatar/dartegnian.face.icon"

# ==============================================================================
# 7. Automatic Secret Scan (if gitleaks is installed)
# ==============================================================================
if command -v gitleaks >/dev/null 2>&1; then
    gitleaks_args=(dir --redact --no-banner)
    [[ -r "${git_directory}/.gitleaks.toml" ]] && gitleaks_args+=(--config "${git_directory}/.gitleaks.toml")
    gitleaks "${gitleaks_args[@]}" "${backup_folder_location}" || {
        echo "WARNING: gitleaks flagged potential secrets in ${backup_folder_location} — DO NOT COMMIT before reviewing!" >&2
        exit 1
    }
fi

#!/usr/bin/env bash
# Unified OS keyring, Polkit, GCR SSH agent, GPG pinentry, and D-Bus/systemd
# environment initializer shared by both Hyprland (Wayland) and bspwm (X11).
set -u

runtime_dir="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

# Ensure valid expanded XDG & GNUPGHOME paths (overrides unexpanded pam_env /etc/environment)
export XDG_CONFIG_HOME="${HOME}/.config"
export XDG_DATA_HOME="${HOME}/.local/share"
export XDG_CACHE_HOME="${HOME}/.cache"
export GNUPGHOME="${HOME}/.local/share/gnupg"

# 1. Start user-space Polkit authentication agent (if not already running)
polkit_agent="/usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1"
if [[ -x "$polkit_agent" ]] && ! pgrep -f "$polkit_agent" >/dev/null 2>&1; then
    nohup "$polkit_agent" </dev/null >/dev/null 2>&1 &
fi

# 2. Start systemd-managed GNOME Keyring + GCR SSH agent sockets
systemctl --user start gnome-keyring-daemon.socket gcr-ssh-agent.socket 2>/dev/null || true

if systemctl --user is-active --quiet gnome-keyring-daemon.service 2>/dev/null \
    || pgrep -u "$(id -u)" -x gnome-keyring-daemon >/dev/null 2>&1; then
    export GNOME_KEYRING_CONTROL="${GNOME_KEYRING_CONTROL:-${runtime_dir}/keyring}"
elif command -v gnome-keyring-daemon >/dev/null 2>&1; then
    eval "$(gnome-keyring-daemon --start --components=pkcs11,secrets 2>/dev/null)" || true
    export GNOME_KEYRING_CONTROL="${GNOME_KEYRING_CONTROL:-${runtime_dir}/keyring}"
fi

# 3. Prefer GCR SSH agent (/run/user/$UID/gcr/ssh); fall back cleanly if absent
if [[ -S "${runtime_dir}/gcr/ssh" ]]; then
    export SSH_AUTH_SOCK="${runtime_dir}/gcr/ssh"
elif [[ -S "${runtime_dir}/ssh-agent.socket" ]]; then
    export SSH_AUTH_SOCK="${runtime_dir}/ssh-agent.socket"
elif [[ -z "${SSH_AUTH_SOCK:-}" || ! -S "${SSH_AUTH_SOCK:-}" ]] && command -v ssh-agent >/dev/null 2>&1; then
    eval "$(ssh-agent -s)" >/dev/null 2>&1 || true
    export SSH_AUTH_SOCK SSH_AGENT_PID
fi

# Use Seahorse GTK askpass so GUI apps / passphrase keys integrate with GNOME Keyring
if [[ -x "/usr/lib/seahorse/ssh-askpass" ]]; then
    export SSH_ASKPASS="/usr/lib/seahorse/ssh-askpass"
    export SSH_ASKPASS_REQUIRE="prefer"
fi

# 4. Prevent stale Wayland env when logging into X11 (bspwm) after a Hyprland session
if [[ -z "${WAYLAND_DISPLAY:-}" ]]; then
    systemctl --user unset-environment WAYLAND_DISPLAY 2>/dev/null || true
fi

# 5. Propagate graphical & keyring environment to D-Bus and systemd user services
env_vars=(
    DISPLAY
    XAUTHORITY
    WAYLAND_DISPLAY
    XDG_CONFIG_HOME
    XDG_DATA_HOME
    XDG_CACHE_HOME
    XDG_CURRENT_DESKTOP
    XDG_SESSION_TYPE
    XDG_SESSION_DESKTOP
    GNUPGHOME
    SSH_AUTH_SOCK
    SSH_ASKPASS
    SSH_ASKPASS_REQUIRE
    GNOME_KEYRING_CONTROL
)
had_live_wayland_env=false
if [[ -n "${WAYLAND_DISPLAY:-}" ]] && systemctl --user show-environment 2>/dev/null | grep -qx "WAYLAND_DISPLAY=${WAYLAND_DISPLAY}"; then
    had_live_wayland_env=true
fi
if command -v dbus-update-activation-environment >/dev/null 2>&1; then
    dbus-update-activation-environment --systemd "${env_vars[@]}" 2>/dev/null || true
fi
systemctl --user import-environment "${env_vars[@]}" 2>/dev/null || true

# 6. Keep persistent tmux sessions synced with live display & keyring sockets
if command -v tmux >/dev/null 2>&1 && tmux list-sessions >/dev/null 2>&1; then
    for var in GNUPGHOME XDG_DATA_HOME XDG_CONFIG_HOME XDG_CACHE_HOME SSH_AUTH_SOCK SSH_ASKPASS SSH_ASKPASS_REQUIRE GNOME_KEYRING_CONTROL DISPLAY XAUTHORITY WAYLAND_DISPLAY; do
        val="${!var-}"
        if [[ -n "$val" ]]; then
            tmux set-environment -g "$var" "$val" 2>/dev/null || true
            for sess in $(tmux list-sessions -F '#S' 2>/dev/null); do
                tmux set-environment -t "$sess" "$var" "$val" 2>/dev/null || true
            done
        elif [[ "$var" == "WAYLAND_DISPLAY" ]]; then
            tmux set-environment -gu WAYLAND_DISPLAY 2>/dev/null || true
        fi
    done
fi

# 7. Point gpg-agent at the active graphical session so pinentry-gnome3 works everywhere
if command -v gpg-connect-agent >/dev/null 2>&1; then
    gpg-connect-agent updatestartuptty /bye >/dev/null 2>&1 || true
fi

# 8. Idempotently load non-passphrase SSH keys into the active agent
if [[ -n "${SSH_AUTH_SOCK:-}" && -S "${SSH_AUTH_SOCK}" ]]; then
    for key in \
        "${HOME}/.ssh/id_ed25519" \
        "${HOME}/.ssh/id_rsa" \
        "${HOME}/SYGtech/icaras-interconnect/ssh/linux_archlinux"
    do
        if [[ -r "$key" ]] && ssh-keygen -y -P "" -f "$key" >/dev/null 2>&1; then
            fp="$(ssh-keygen -lf "$key" 2>/dev/null | awk '{print $2}')"
            if [[ -n "$fp" ]] && ! ssh-add -l 2>/dev/null | grep -qF "$fp"; then
                SSH_ASKPASS_REQUIRE=never ssh-add "$key" </dev/null >/dev/null 2>&1 || true
            fi
        fi
    done
fi

# 9. On Wayland, only restart xdg-desktop-portal if WAYLAND_DISPLAY wasn't already synced when portals started
if [[ -n "${WAYLAND_DISPLAY:-}" && "$had_live_wayland_env" == false ]]; then
    systemctl --user restart xdg-desktop-portal.service 2>/dev/null || true
fi

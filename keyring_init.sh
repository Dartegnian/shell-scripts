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

# 1. Start user-space Polkit authentication agent
#    Prefer Wayland-native hyprpolkitagent (systemd user service) on Wayland when installed;
#    keep polkit-gnome on X11 (bspwm) and as fallback if hyprpolkitagent is not yet installed.
polkit_gnome="/usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1"
use_hyprpolkit=false
if [[ -n "${WAYLAND_DISPLAY:-}" ]] && {
    [[ -x "/usr/lib/hyprpolkitagent" ]] || systemctl --user cat hyprpolkitagent.service >/dev/null 2>&1
}; then
    use_hyprpolkit=true
    pkill -f "$polkit_gnome" >/dev/null 2>&1 || true
elif [[ -x "$polkit_gnome" ]] && ! pgrep -f "$polkit_gnome" >/dev/null 2>&1; then
    nohup "$polkit_gnome" </dev/null >/dev/null 2>&1 &
fi

# 2. Start systemd-managed GNOME Keyring + GCR SSH agent sockets cleanly (strictly 1 daemon!)
#    Never spawn an unmanaged `gnome-keyring-daemon --start` when systemd user services are active,
#    otherwise two daemons collide on org.freedesktop.secrets ("The Secret Service was already initialized").
if systemctl --user start gnome-keyring-daemon.socket gnome-keyring-daemon.service gcr-ssh-agent.socket 2>/dev/null; then
    export GNOME_KEYRING_CONTROL="${GNOME_KEYRING_CONTROL:-${runtime_dir}/keyring}"
elif pgrep -u "$(id -u)" -x gnome-keyring-d >/dev/null 2>&1; then
    export GNOME_KEYRING_CONTROL="${GNOME_KEYRING_CONTROL:-${runtime_dir}/keyring}"
elif command -v gnome-keyring-daemon >/dev/null 2>&1; then
    eval "$(gnome-keyring-daemon --start --components=pkcs11,secrets 2>/dev/null)" || true
    export GNOME_KEYRING_CONTROL="${GNOME_KEYRING_CONTROL:-${runtime_dir}/keyring}"
fi

# 2b. Serially pre-unlock the default SecretService collection (`Default_keyring`) BEFORE apps and
#     gcr-ssh-agent launch in parallel. pam_gnome_keyring only unlocks `login.keyring`; if two apps
#     race on the first Unlock() of `Default_keyring`, gnome-keyring hits upstream SIGABRT
#     (gkd-secret-unlock.c:244: assertion failed: !self->current), wedging VSCode/Antigravity & gcr-prompter!
if command -v gdbus >/dev/null 2>&1; then
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        gdbus call --session --timeout 2 \
            --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
            --method org.freedesktop.DBus.NameHasOwner org.freedesktop.secrets 2>/dev/null | grep -q true && break
        sleep 0.05
    done
    locked="$(gdbus call --session --timeout 4 \
        --dest org.freedesktop.secrets \
        --object-path /org/freedesktop/secrets/aliases/default \
        --method org.freedesktop.DBus.Properties.Get \
        org.freedesktop.Secret.Collection Locked 2>/dev/null || true)"
    if [[ "$locked" == *"true"* ]]; then
        gdbus call --session --timeout 4 \
            --dest org.freedesktop.secrets \
            --object-path /org/freedesktop/secrets \
            --method org.freedesktop.Secret.Service.Unlock \
            "['/org/freedesktop/secrets/aliases/default']" >/dev/null 2>&1 || true
    fi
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

# Start Wayland-native hyprpolkitagent after graphical/Qt env is imported into systemd
if [[ "$use_hyprpolkit" == true ]]; then
    systemctl --user start hyprpolkitagent.service 2>/dev/null || true
fi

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
        "${HOME}/.ssh/id_rsa"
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

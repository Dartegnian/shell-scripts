#!/usr/bin/env bash
# Unified OS keyring, Polkit, GCR SSH agent, GPG pinentry, and D-Bus/systemd
# environment initializer shared by both Hyprland (Wayland) and bspwm (X11).
set -u

runtime_dir="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

# 1. Ensure valid expanded XDG & GNUPGHOME paths (overrides unexpanded pam_env /etc/environment)
export XDG_CONFIG_HOME="${HOME}/.config"
export XDG_DATA_HOME="${HOME}/.local/share"
export XDG_CACHE_HOME="${HOME}/.cache"
export XDG_STATE_HOME="${HOME}/.local/state"
export GNUPGHOME="${HOME}/.local/share/gnupg"

# 2. Prefer GCR SSH agent (/run/user/$UID/gcr/ssh); fall back cleanly if absent
if [[ -S "${runtime_dir}/gcr/ssh" ]]; then
    export SSH_AUTH_SOCK="${runtime_dir}/gcr/ssh"
elif [[ -S "${runtime_dir}/ssh-agent.socket" ]]; then
    export SSH_AUTH_SOCK="${runtime_dir}/ssh-agent.socket"
elif [[ -z "${SSH_AUTH_SOCK:-}" || ! -S "${SSH_AUTH_SOCK:-}" ]] && command -v ssh-agent >/dev/null 2>&1; then
    eval "$(ssh-agent -s)" >/dev/null 2>&1 || true
    export SSH_AUTH_SOCK SSH_AGENT_PID
fi

if [[ -x "/usr/lib/seahorse/ssh-askpass" ]]; then
    export SSH_ASKPASS="/usr/lib/seahorse/ssh-askpass"
    export SSH_ASKPASS_REQUIRE="prefer"
fi

export GNOME_KEYRING_CONTROL="${GNOME_KEYRING_CONTROL:-${runtime_dir}/keyring}"

# 3. Prevent stale Wayland/Hyprland env when logging into X11 (bspwm) after a Hyprland session
if [[ -z "${WAYLAND_DISPLAY:-}" ]]; then
    systemctl --user unset-environment WAYLAND_DISPLAY HYPRLAND_INSTANCE_SIGNATURE 2>/dev/null || true
fi

# 4. Propagate ALL graphical, Hyprland, toolkit & keyring env vars into D-Bus + systemd FIRST
#    (before starting portals/swaync/hyprpolkitagent so zero services race on missing WAYLAND_DISPLAY
#    or HYPRLAND_INSTANCE_SIGNATURE!). Note: `--systemd` updates both D-Bus and systemd in ONE IPC call.
env_vars=(
    DISPLAY
    XAUTHORITY
    WAYLAND_DISPLAY
    HYPRLAND_INSTANCE_SIGNATURE
    XDG_CONFIG_HOME
    XDG_DATA_HOME
    XDG_CACHE_HOME
    XDG_STATE_HOME
    XDG_CURRENT_DESKTOP
    XDG_SESSION_TYPE
    XDG_SESSION_DESKTOP
    GNUPGHOME
    SSH_AUTH_SOCK
    SSH_ASKPASS
    SSH_ASKPASS_REQUIRE
    GNOME_KEYRING_CONTROL
    GDK_BACKEND
    GDK_WAYLAND_DISABLE
    QT_QPA_PLATFORM
    QT_QPA_PLATFORMTHEME
    ELECTRON_OZONE_PLATFORM_HINT
    MOZ_ENABLE_WAYLAND
    XCURSOR_THEME
    XCURSOR_SIZE
    HYPRCURSOR_THEME
    HYPRCURSOR_SIZE
)
had_live_wayland_env=false
if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
    _sd_env="$(systemctl --user show-environment 2>/dev/null || true)"
    if [[ "$_sd_env" == *"WAYLAND_DISPLAY=${WAYLAND_DISPLAY}"* ]] && \
       [[ -z "${HYPRLAND_INSTANCE_SIGNATURE:-}" || "$_sd_env" == *"HYPRLAND_INSTANCE_SIGNATURE=${HYPRLAND_INSTANCE_SIGNATURE}"* ]]; then
        had_live_wayland_env=true
    fi
fi
if command -v dbus-update-activation-environment >/dev/null 2>&1; then
    dbus-update-activation-environment --systemd "${env_vars[@]}" 2>/dev/null || true
else
    systemctl --user import-environment "${env_vars[@]}" 2>/dev/null || true
fi

# 5. Start systemd-managed GNOME Keyring + GCR SSH agent + Polkit cleanly (strictly 1 daemon!)
#    Single batched systemctl check saves ~12ms of redundant systemd IPC forks on every login.
if ! systemctl --user is-active --quiet gnome-keyring-daemon.service gcr-ssh-agent.socket 2>/dev/null; then
    if ! systemctl --user start gnome-keyring-daemon.socket gnome-keyring-daemon.service gcr-ssh-agent.socket 2>/dev/null; then
        if ! pgrep -u "$(id -u)" -x gnome-keyring-d >/dev/null 2>&1 && command -v gnome-keyring-daemon >/dev/null 2>&1; then
            eval "$(gnome-keyring-daemon --start --components=pkcs11,secrets 2>/dev/null)" || true
        fi
    fi
fi

# 5b. Serially pre-unlock `Default_keyring` BEFORE apps and gcr-ssh-agent launch in parallel.
#     Prevents upstream SIGABRT (gkd-secret-unlock.c:244: assertion failed: !self->current) when
#     two apps race on the initial Unlock() of Default_keyring. Uses lightweight busctl (~3ms).
if command -v busctl >/dev/null 2>&1; then
    locked=""
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        locked="$(busctl --user --timeout=2 get-property \
            org.freedesktop.secrets \
            /org/freedesktop/secrets/aliases/default \
            org.freedesktop.Secret.Collection Locked 2>/dev/null || true)"
        [[ -n "$locked" ]] && break
        sleep 0.05
    done
    if [[ "$locked" == *"true"* ]]; then
        busctl --user --timeout=4 call \
            org.freedesktop.secrets \
            /org/freedesktop/secrets \
            org.freedesktop.Secret.Service Unlock ao 1 \
            /org/freedesktop/secrets/aliases/default >/dev/null 2>&1 || true
    fi
elif command -v gdbus >/dev/null 2>&1; then
    locked=""
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        locked="$(gdbus call --session --timeout 2 \
            --dest org.freedesktop.secrets \
            --object-path /org/freedesktop/secrets/aliases/default \
            --method org.freedesktop.DBus.Properties.Get \
            org.freedesktop.Secret.Collection Locked 2>/dev/null || true)"
        [[ -n "$locked" ]] && break
        sleep 0.05
    done
    if [[ "$locked" == *"true"* ]]; then
        gdbus call --session --timeout 4 \
            --dest org.freedesktop.secrets \
            --object-path /org/freedesktop/secrets \
            --method org.freedesktop.Secret.Service.Unlock \
            "['/org/freedesktop/secrets/aliases/default']" >/dev/null 2>&1 || true
    fi
fi

# 6. Start user-space Polkit authentication agent (hyprpolkitagent on Wayland, polkit-gnome on X11)
polkit_gnome="/usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1"
if [[ -n "${WAYLAND_DISPLAY:-}" ]] && [[ -x "/usr/lib/hyprpolkitagent/hyprpolkitagent" || -x "/usr/lib/hyprpolkitagent" ]]; then
    pgrep -f "$polkit_gnome" >/dev/null 2>&1 && pkill -f "$polkit_gnome" >/dev/null 2>&1 || true
    if ! systemctl --user is-active --quiet hyprpolkitagent.service 2>/dev/null; then
        systemctl --user start hyprpolkitagent.service 2>/dev/null || true
    fi
elif [[ -x "$polkit_gnome" ]] && ! pgrep -f "$polkit_gnome" >/dev/null 2>&1; then
    setsid -f "$polkit_gnome" </dev/null >/dev/null 2>&1
fi

# 7. Keep persistent tmux sessions synced with live display & keyring sockets (ONE single tmux IPC call!)
if command -v tmux >/dev/null 2>&1; then
    _tmux_sessions="$(tmux list-sessions -F '#S' 2>/dev/null || true)"
    if [[ -n "$_tmux_sessions" ]]; then
        _tmux_cmd=()
        for var in GNUPGHOME XDG_DATA_HOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_STATE_HOME SSH_AUTH_SOCK SSH_ASKPASS SSH_ASKPASS_REQUIRE GNOME_KEYRING_CONTROL DISPLAY XAUTHORITY WAYLAND_DISPLAY HYPRLAND_INSTANCE_SIGNATURE; do
            val="${!var-}"
            if [[ -n "$val" ]]; then
                (( ${#_tmux_cmd[@]} > 0 )) && _tmux_cmd+=(";")
                _tmux_cmd+=(set-environment -g "$var" "$val")
                while IFS= read -r sess; do
                    [[ -n "$sess" ]] && _tmux_cmd+=(";" set-environment -t "$sess" "$var" "$val")
                done <<< "$_tmux_sessions"
            elif [[ "$var" == "WAYLAND_DISPLAY" || "$var" == "HYPRLAND_INSTANCE_SIGNATURE" ]]; then
                (( ${#_tmux_cmd[@]} > 0 )) && _tmux_cmd+=(";")
                _tmux_cmd+=(set-environment -gu "$var")
            fi
        done
        (( ${#_tmux_cmd[@]} > 0 )) && tmux "${_tmux_cmd[@]}" 2>/dev/null || true
    fi
fi

# 8. Point gpg-agent at the active graphical session in background (never blocks login)
if command -v gpg-connect-agent >/dev/null 2>&1 && pgrep -u "$(id -u)" -x gpg-agent >/dev/null 2>&1; then
    gpg-connect-agent updatestartuptty /bye >/dev/null 2>&1 &
fi

# 9. Idempotently load non-passphrase SSH keys in background (never blocks Stage 1b/SwayNC
#    on bcrypt KDF for passphrase-protected keys managed by gcr-ssh-agent!)
if [[ -n "${SSH_AUTH_SOCK:-}" && -S "${SSH_AUTH_SOCK}" ]]; then
    (
        _loaded_keys="$(ssh-add -l 2>/dev/null || true)"
        for key in \
            "${HOME}/.ssh/id_ed25519" \
            "${HOME}/.ssh/id_rsa"
        do
            [[ -r "$key" ]] || continue
            if [[ -r "${key}.pub" ]]; then
                read -r _ fp _ < <(ssh-keygen -lf "${key}.pub" 2>/dev/null) || fp=""
                [[ -n "$fp" && "$_loaded_keys" == *"$fp"* ]] && continue
            fi
            if ssh-keygen -y -P "" -f "$key" >/dev/null 2>&1; then
                read -r _ fp _ < <(ssh-keygen -lf "$key" 2>/dev/null) || fp=""
                if [[ -n "$fp" && "$_loaded_keys" != *"$fp"* ]]; then
                    SSH_ASKPASS_REQUIRE=never ssh-add "$key" </dev/null >/dev/null 2>&1 || true
                fi
            fi
        done
    ) </dev/null >/dev/null 2>&1 &
fi

# 10. On Wayland, only restart xdg-desktop-portal if WAYLAND_DISPLAY/HYPRLAND_INSTANCE_SIGNATURE
#     wasn't already synced when portals started (avoids disrupting live portal clients).
if [[ -n "${WAYLAND_DISPLAY:-}" && "$had_live_wayland_env" == false ]]; then
    systemctl --user restart xdg-desktop-portal.service 2>/dev/null || true
fi

#!/usr/bin/env zsh

if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
    # --- WAYLAND (Hyprland + awww + Pywal + Oomox + SwayNC) ---
    exec "${HOME}/.config/hypr/wallpaper-sync.sh" --force --notify "$@"
fi

# Bail out cleanly if invoked before any graphical session (Wayland or X11) is up
if [[ -z "${DISPLAY:-}" ]] || ! xdpyinfo >/dev/null 2>&1; then
    exit 0
fi

# --- X11 FALLBACK (bspwm + nitrogen + pywal) ---
wallpaper=""
darkman_setting=$(darkman get 2>/dev/null || echo "dark")
printf "\n"

if [[ -n "${1:-}" ]]; then
    wallpaper="$(realpath -m "$1" 2>/dev/null || printf '%s' "$1")"
    nitrogen --set-zoom-fill --save "$wallpaper"
    mkdir -p "${HOME}/.cache"
    printf '%s\n' "$wallpaper" > "${HOME}/.cache/last-wallpaper"
else
    wallpaper=$(grep -P "^file=" "${HOME}/.config/nitrogen/bg-saved.cfg" -m 1 | sed 's/^file=//')
fi

local wal_flags="-tn"
[[ -n "${2:-}" ]] && wal_flags+="q"
local wal_img="${wallpaper/file=/}"
local wal_theme_tmp="/tmp/wal-theme-${UID}.json"
if [[ -r "${HOME}/.config/hypr/wal-extract.py" ]] \
    && python3 "${HOME}/.config/hypr/wal-extract.py" "$wal_img" --mode "$darkman_setting" -o "$wal_theme_tmp"; then
    wal "$wal_flags" --theme "$wal_theme_tmp"
    mkdir -p "${HOME}/.cache/wal"
    printf '%s' "$wal_img" > "${HOME}/.cache/wal/wal"
    rm -f "$wal_theme_tmp"
else
    rm -f "$wal_theme_tmp" "${HOME}/.cache/wal/schemes/"*current-wallpaper* 2>/dev/null || true
    [[ "$darkman_setting" == "light" ]] && wal_flags+="l"
    wal "$wal_flags" -i "$wal_img"
fi

xrdb -merge "${HOME}/.cache/wal/colors.Xresources"
source "${HOME}/.cache/wal/colors.sh"

transparency="90"
transparency_alt="00"
primary=$color0; secondary=$color6; tertiary=$color1
quaternary=$color4; quinary=$color3; senary=$color5; septenary=$color2

for rasi in "${HOME}/.cache/wal/colors-rofi-dark.rasi" "${HOME}/.cache/wal/colors-rofi-light.rasi"; do
    [[ -w "$rasi" ]] && sed -i "s/\(active-background: #\)[0-9A-Fa-f]\{6,8\};/\1${primary:1}${transparency};/" "$rasi"
done
if [[ "$darkman_setting" == "light" && -r "${HOME}/.cache/wal/colors-rofi-light.rasi" ]]; then
    cp -f "${HOME}/.cache/wal/colors-rofi-light.rasi" "${HOME}/.cache/wal/colors-rofi-dark.rasi"
fi

echo "#$transparency${primary/\#/}"       > "${HOME}/.cache/wal/colors-polybar-bg-1"
echo "#$transparency${secondary/\#/}"     > "${HOME}/.cache/wal/colors-polybar-bg-2"
echo "#$transparency_alt${secondary/\#/}" > "${HOME}/.cache/wal/colors-polybar-bg-2t"
echo "#$transparency${tertiary/\#/}"      > "${HOME}/.cache/wal/colors-polybar-bg-3"
echo "#$transparency${quaternary/\#/}"    > "${HOME}/.cache/wal/colors-polybar-bg-4"
echo "#$transparency${quinary/\#/}"       > "${HOME}/.cache/wal/colors-polybar-bg-5"
echo "#$transparency${senary/\#/}"        > "${HOME}/.cache/wal/colors-polybar-bg-6"
echo "#$transparency${septenary/\#/}"     > "${HOME}/.cache/wal/colors-polybar-bg-7"

bspc config presel_feedback_color "$secondary" 2>/dev/null || true

cat > "${HOME}/.cache/wal/oomox-reverse.colors" <<EOF
NAME="follow wal theme"
NOGUI=True
GTK3_GENERATE_DARK=False
ROUNDNESS=0
SPACING=3
GRADIENT=0.0
BG=${color0#\#}
FG=${color7#\#}
MENU_BG=${background#\#}
MENU_FG=${color7#\#}
TXT_BG=${background#\#}
TXT_FG=${color7#\#}
SEL_BG=${color6#\#}
SEL_FG=${background#\#}
HDR_BG=${background#\#}
HDR_FG=${color7#\#}
BTN_BG=${color12#\#}
BTN_FG=${color0#\#}
HDR_BTN_BG=${color12#\#}
HDR_BTN_FG=${color0#\#}
WM_BORDER_FOCUS=${color3#\#}
ICONS_LIGHT_FOLDER=${color13#\#}
ICONS_LIGHT=${color9#\#}
ICONS_MEDIUM=${color1#\#}
ICONS_DARK=${color5#\#}
EOF
mkdir -p "${HOME}/.local/share/themes"
rm -rf "${HOME}/.local/share/themes/oomox-xresources-reverse"
oomox-cli -t "${HOME}/.local/share/themes" -o oomox-xresources-reverse -m all "${HOME}/.cache/wal/oomox-reverse.colors" >/dev/null 2>&1 || true
rm -f "${HOME}/.local/share/themes/oomox-xresources-reverse/gtk-3.0/gtk-dark.css" \
      "${HOME}/.local/share/themes/oomox-xresources-reverse/gtk-3.20/gtk-dark.css"

if [[ "$darkman_setting" == "light" ]]; then
    gsettings set org.gnome.desktop.interface color-scheme 'prefer-light'
else
    gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark'
fi

if pgrep -x dunst >/dev/null 2>&1 && command -v dunstctl >/dev/null 2>&1; then
    dunstctl reload "${HOME}/.config/dunst/dunstrc" >/dev/null 2>&1 || {
        killall -q dunst 2>/dev/null || true
        (dunst -conf "${HOME}/.config/dunst/dunstrc" >/dev/null 2>&1 &)
    }
else
    (dunst -conf "${HOME}/.config/dunst/dunstrc" >/dev/null 2>&1 &)
fi

for _ in {1..20}; do
    dunstctl count >/dev/null 2>&1 && break
    sleep 0.1
done
notify-send "Your wallpaper has been set!" "${wallpaper/file=/}" -i "${wallpaper/file=/}" || true

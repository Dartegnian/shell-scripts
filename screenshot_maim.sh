#!/usr/bin/env bash

function print_usage() {
    cat << EOF
Usage:
 screenshot_maim.sh [option]

Options:
 -s, --screen           Take a full screen screenshot and save to disk
 -t, --screen-temp      Take a full screen screenshot and save to /tmp
 -a, --area             Take a screenshot of an area on the screen
 -h, --help             Print the program usage

All options (except help) copy the screenshot to your clipboard.
EOF
}

function set_global_variables() {
    timestamp=$(date +%Y-%m-%d--%H-%M-%S)
    kernel_name=$(uname -s | tr '[:upper:]' '[:lower:]')
    file_suffix=""
    mode=""
    params=""
    location=""

    os_name=$(grep -m1 '^PRETTY_NAME=' /etc/os-release | cut -d= -f2- | tr -d '"' | tr '[:upper:]' '[:lower:]')
    os_name=${os_name/ $kernel_name/}
}

function decipher_params() {
    case $1 in
        -s|--screen)
            mode="screen"
            params="-m 10 -f png"
            file_suffix="-screen.png"
            location="/home/$USER/Pictures/Saved Folders/Screenshots/Arch Linux"
            take_screenshot
            ;;
        -t|--screen-temp)
            mode="screen"
            params="-m 4 -f png"
            file_suffix="-screenshot.png"
            location="/tmp"
            take_screenshot
            ;;
        -a|--area)
            mode="area"
            params="-s -m 4 -f png"
            file_suffix="-screencap.png"
            location="/tmp"
            take_screenshot
            ;;
        -h|--help)
            print_usage
            ;;
        *)
            printf "Invalid option: %s\n\n" "$1"
            print_usage
            ;;
    esac
}

function take_screenshot() {
    mkdir -p "$location"
    local full_path="${location}/${timestamp}-${os_name}-${kernel_name}${file_suffix}"

    if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
        if [[ "$mode" == "area" ]]; then
            local geom
            geom=$(slurp) || exit 0
            grim -g "$geom" "$full_path"
        else
            grim "$full_path"
        fi
        wl-copy -t image/png < "$full_path"
    else
        maim $params "$full_path"
        sleep 0.5
        xclip -selection clipboard -t image/png "$full_path"
    fi
}

function main() {
    if [[ -n "${1:-}" ]]; then
        set_global_variables
        decipher_params "$1"
    else
        print_usage
    fi
}

main "$1"

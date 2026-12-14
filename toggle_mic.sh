#!/usr/bin/env bash
set -euo pipefail

toggle_mic_script_directory="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" &>/dev/null && pwd 2>/dev/null)"
export toggle_mic_script_directory

remove_systray_icon() {
	if [[ -f "/tmp/microphone-status-pid" ]]; then
		local pid
		pid="$(cat /tmp/microphone-status-pid 2>/dev/null || true)"
		[[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
		rm -f /tmp/microphone-status-pid
	fi
}

unmute_mic() {
	bash "$toggle_mic_script_directory/toggle_mic.sh"
}
export -f unmute_mic

set_systray_icon() {
	# On Wayland, Waybar's native wireplumber#source module tracks mic mute state directly
	if [[ -z "${WAYLAND_DISPLAY:-}" ]] && command -v yad >/dev/null 2>&1; then
		yad --notification --command='bash -c unmute_mic' --image="${toggle_mic_script_directory}/assets/fa-microphone-slash.png" --listen &
		echo $! > /tmp/microphone-status-pid
	fi
}

main() {
	local default_source
	default_source="$(pactl get-default-source 2>/dev/null || true)"

	if [[ -z "$default_source" || "$default_source" == "@DEFAULT_SOURCE@" ]]; then
		echo "No PulseAudio/PipeWire default source was found. Exiting."
		notify-send "No default microphone found" "Nothing was changed." 2>/dev/null || true
		exit 1
	fi

	local mic_description
	mic_description="$(
		pactl list sources 2>/dev/null | awk -v target="$default_source" '
			$0 ~ "^[[:space:]]*Name:[[:space:]]*" target "$" { found = 1; next }
			found && /^[[:space:]]*Description:[[:space:]]*/ {
				sub(/^[[:space:]]*Description:[[:space:]]*/, "")
				gsub(/Analog Stereo|Digital Stereo/, "")
				gsub(/^[[:space:]]+|[[:space:]]+$/, "")
				gsub(/[[:space:]]{2,}/, " ")
				print
				exit
			}
			found && /^Source #/ { exit }
		'
	)"
	[[ -z "$mic_description" ]] && mic_description="$default_source"

	local mute_line mute_state mute_action_type
	mute_line="$(pactl get-source-mute "$default_source" 2>/dev/null || true)"
	mute_state="${mute_line#Mute: }"

	remove_systray_icon

	if [[ "$mute_state" == "yes" ]]; then
		pactl set-source-mute "$default_source" 0
		mute_action_type="unmuted"
	else
		pactl set-source-mute "$default_source" 1
		mute_action_type="muted"
		set_systray_icon
	fi

	local header="Your microphone was ${mute_action_type}"
	local description="The device ${mic_description} was ${mute_action_type}"
	notify-send -h string:x-canonical-private-synchronous:mic-mute -t 2500 "$header" "$description" 2>/dev/null || true
	echo "$description"
}

main

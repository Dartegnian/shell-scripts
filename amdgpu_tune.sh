#!/usr/bin/env bash
set -euo pipefail

DEV="/sys/bus/pci/devices/0000:0c:00.0"

# # 250W power cap (250000000 uW)
# for cap in "$DEV"/hwmon/hwmon*/power1_cap; do
#   echo 250000000 > "$cap"
# done

# # Reset, apply -50mV undervolt, and commit
# echo "r" > "$DEV/pp_od_clk_voltage"
# echo "vo -50" > "$DEV/pp_od_clk_voltage"
# echo "c" > "$DEV/pp_od_clk_voltage"

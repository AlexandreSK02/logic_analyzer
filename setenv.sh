#!/usr/bin/env bash
# Настройка окружения Xilinx. Запускать через source, не через ./:
#   source ./setenv.sh
#
# Если инструменты установлены не в /tools/Xilinx, задай XILINX_ROOT:
#   XILINX_ROOT=/opt/Xilinx source ./setenv.sh

XILINX_ROOT="${XILINX_ROOT:-/tools/Xilinx}"
XILINX_VERSION="${XILINX_VERSION:-2023.2}"

VIVADO_SETTINGS="$XILINX_ROOT/Vivado/$XILINX_VERSION/settings64.sh"
VITIS_SETTINGS="$XILINX_ROOT/Vitis/$XILINX_VERSION/settings64.sh"

if [ ! -f "$VIVADO_SETTINGS" ]; then
    echo "ERROR: не найден $VIVADO_SETTINGS"
    echo "Задай путь установки: XILINX_ROOT=/путь source ./setenv.sh"
    echo "Найти можно так: find / -name settings64.sh -path '*Vivado*' 2>/dev/null"
    return 1
fi

source "$VIVADO_SETTINGS"

if [ -f "$VITIS_SETTINGS" ]; then
    source "$VITIS_SETTINGS"
else
    echo "WARNING: не найден $VITIS_SETTINGS - make sw работать не будет"
fi

echo "Vivado:  $(command -v vivado)"
echo "XSCT:    $(command -v xsct)"
echo "bootgen: $(command -v bootgen)"

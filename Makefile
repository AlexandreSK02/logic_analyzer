###############################################################################
# Сборка FPGA + SW образа для Zynq-7000 (xc7z020clg400-2).
#
#   source ./setenv.sh      # один раз в каждом новом терминале
#   make                    # всё: hw -> sw -> BOOT.BIN
#
# Подробности: make help
###############################################################################

TOP        := analyzer_wrapper
BUILD_DIR  := build
XSA        := $(BUILD_DIR)/$(TOP).xsa
BIT        := $(BUILD_DIR)/$(TOP).bit
BOOTBIN    := $(BUILD_DIR)/BOOT.BIN
WORKSPACE  := sw/workspace
ROOT       := $(shell pwd)

VIVADO_LOG := $(BUILD_DIR)/vivado_build.log
VITIS_LOG  := $(BUILD_DIR)/vitis_build.log

.PHONY: all hw sw flasher clean distclean help check-env check-src

all: sw

#--- справка ------------------------------------------------------------------
help:
	@echo "Цели:"
	@echo "  make hw        - Vivado: проект, синтез, имплементация, XSA + bit"
	@echo "  make sw        - Vitis: платформа, FSBL, приложение, BOOT.BIN"
	@echo "  make flasher   - SD-карта для прошивки QSPI (build/sd/)"
	@echo "  make           - hw + sw"
	@echo "  make clean     - удалить всё сгенерированное"
	@echo "  make distclean - clean + логи"
	@echo ""
	@echo "Перед сборкой: source ./setenv.sh"
	@echo "Результат:     $(BOOTBIN)"

#--- проверки -----------------------------------------------------------------
check-env:
	@command -v vivado  >/dev/null || { echo "ERROR: vivado не в PATH. Выполни: source ./setenv.sh"; exit 1; }
	@command -v xsct    >/dev/null || { echo "ERROR: xsct не в PATH. Выполни: source ./setenv.sh"; exit 1; }
	@command -v bootgen >/dev/null || { echo "ERROR: bootgen не в PATH. Выполни: source ./setenv.sh"; exit 1; }
	@vivado -version 2>/dev/null | head -1 | grep -q "v2023.2" \
	  || { echo "ERROR: требуется Vivado 2023.2"; exit 1; }

check-src:
	@test -f fpga/scripts/system_bd.tcl     || { echo "ERROR: нет fpga/scripts/system_bd.tcl"; exit 1; }
	@ls fpga/constraints/*.xdc >/dev/null 2>&1 || { echo "ERROR: нет XDC в fpga/constraints/"; exit 1; }
	@test -n "$$(find fpga/ip -name component.xml 2>/dev/null)" \
	  || { echo "ERROR: нет IP в fpga/ip/ - см. README, раздел 'Свои IP'"; exit 1; }
	@ls sw/src/*.c >/dev/null 2>&1 || { echo "ERROR: нет исходников в sw/src/"; exit 1; }

#--- hardware -----------------------------------------------------------------
hw: check-env check-src
	@mkdir -p $(BUILD_DIR)
	cd fpga/scripts && vivado -mode batch -notrace -source system_project.tcl 2>&1 | tee ../../$(VIVADO_LOG)
	@test -f $(XSA) || { echo "ERROR: XSA не создан, см. $(VIVADO_LOG)"; exit 1; }
	@echo "OK: $(XSA)"

$(XSA): hw

#--- software -----------------------------------------------------------------
sw: $(XSA)
	xsct sw/scripts/build_sw.tcl $(ROOT) 2>&1 | tee $(VITIS_LOG)
	@test -f $(BOOTBIN) || { echo "ERROR: BOOT.BIN не создан, см. $(VITIS_LOG)"; exit 1; }
	@echo ""
	@echo "======================================================"
	@echo " Готово: $(BOOTBIN)"
	@echo " Прошивка в QSPI:  make flasher"
	@echo "======================================================"

#--- карта прошивальщика ------------------------------------------------------
flasher:
	@test -f $(BOOTBIN) || $(MAKE) sw
	$(MAKE) -C flasher

#--- очистка ------------------------------------------------------------------
clean:
	rm -rf fpga/vivado $(WORKSPACE) $(BUILD_DIR)
	rm -rf .Xil fpga/scripts/.Xil sw/scripts/.Xil
	rm -f  *.jou *.log fpga/scripts/*.jou fpga/scripts/*.log
	rm -f  vivado_pid*.str webtalk*.jou webtalk*.log
	@echo "OK: очищено"

distclean: clean
	rm -f *.str fpga/scripts/*.str sw/scripts/*.str

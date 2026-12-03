# ---------------------------------------------------------------------------
# QSPI flasher: сборка SD-карты для прошивки образа в ПЗУ
#
#   make            собрать build/sd/  (BOOT.bin + image.bin + boot.scr)
#   make install DEV=/media/user/BOOT   скопировать на карту
#   make uboot      пересобрать u-boot.elf   (нужно редко)
#   make dtb        перегенерировать zynq-qmtech.dtb из XSA (нужно редко)
#   make clean      удалить build/sd
# ---------------------------------------------------------------------------

ROOT      := $(abspath $(CURDIR)/..)
BUILD     := $(ROOT)/build
SD        := $(BUILD)/sd
DT        := $(ROOT)/device_tree
UBOOT     := $(ROOT)/deps/u-boot-xlnx

# Входные артефакты. FSBL — из основной сборки (sw/scripts/build_sw.tcl),
# APP_IMAGE — готовый BOOT.BIN основного проекта (fsbl + bit + app),
# он же уезжает на карту под именем image.bin.
FSBL      ?= $(shell ls $(ROOT)/sw/workspace/zynq_fsbl/*/zynq_fsbl.elf 2>/dev/null | head -1)
APP_IMAGE ?= $(BUILD)/BOOT.BIN
UBOOT_ELF := $(DT)/u-boot.elf
DTB       := $(DT)/zynq-qmtech.dtb

# mkimage/dtc: системные, если есть; иначе из дерева U-Boot
MKIMAGE   := $(shell command -v mkimage 2>/dev/null || echo $(UBOOT)/tools/mkimage)
DTC       := $(shell command -v dtc     2>/dev/null || echo $(UBOOT)/scripts/dtc/dtc)

DEVICE_TREE ?= zynq-qmtech
CROSS_COMPILE ?= arm-linux-gnueabihf-
NPROC := $(shell nproc)

.PHONY: all sdcard install uboot dtb clean help

all: sdcard

# --- карта ------------------------------------------------------------------

sdcard: $(SD)/BOOT.bin $(SD)/image.bin $(SD)/boot.scr
	@echo ""
	@echo "  SD готова: $(SD)"
	@ls -la $(SD)
	@echo ""
	@echo "  make install DEV=/путь/к/точке/монтирования"

$(SD):
	mkdir -p $@

# FSBL + U-Boot. Имя BOOT.bin обязательно — его ищет BootROM.
$(SD)/BOOT.bin: sd.bif $(UBOOT_ELF) | $(SD)
	@test -n "$(FSBL)" || \
	  { echo "не найден ofdm_fsbl.elf — сначала make sw в корне"; exit 1; }
	@command -v bootgen >/dev/null || \
	  { echo "bootgen не в PATH — source ./setenv.sh"; exit 1; }
	sed -e 's|@FSBL@|$(FSBL)|' -e 's|@UBOOT@|$(UBOOT_ELF)|' sd.bif > $(BUILD)/sd.bif
	bootgen -image $(BUILD)/sd.bif -arch zynq -w -o $@

# Образ, который уедет в QSPI. Это BOOT.BIN основного проекта.
$(SD)/image.bin: $(APP_IMAGE) | $(SD)
	cp $< $@

# Скрипт прошивки
$(SD)/boot.scr: flash.cmd | $(SD)
	@test -x $(MKIMAGE) || \
	  { echo "mkimage не найден: apt install u-boot-tools, либо make uboot"; exit 1; }
	$(MKIMAGE) -A arm -O linux -T script -C none \
	           -n "QSPI flasher" -d $< $@

install: sdcard
	@test -n "$(DEV)" || { echo "укажите DEV=/путь/к/точке/монтирования"; exit 1; }
	@test -d "$(DEV)" || { echo "$(DEV) не смонтирован"; exit 1; }
	cp $(SD)/BOOT.bin $(SD)/image.bin $(SD)/boot.scr $(DEV)/
	sync
	@echo "готово, карту можно извлекать"

# --- редкие цели ------------------------------------------------------------

# Порядок важен: distclean стирает arch/arm/dts/*.dtb, поэтому копируем ПОСЛЕ.
uboot: $(DTB)
	$(MAKE) -C $(UBOOT) CROSS_COMPILE=$(CROSS_COMPILE) ARCH=arm distclean
	$(MAKE) -C $(UBOOT) CROSS_COMPILE=$(CROSS_COMPILE) ARCH=arm xilinx_zynq_virt_defconfig
	cp $(DTB) $(UBOOT)/arch/arm/dts/
	$(MAKE) -C $(UBOOT) CROSS_COMPILE=$(CROSS_COMPILE) ARCH=arm \
	        DEVICE_TREE=$(DEVICE_TREE) -j$(NPROC)
	cp $(UBOOT)/u-boot.elf $(UBOOT_ELF)
	@echo "u-boot.elf обновлён — не забудьте закоммитить"

# Перегенерация devicetree из XSA. Нужна только если менялся block design
# в части PS (UART, SD, QSPI, DDR). Изменения в PL на U-Boot не влияют.
dtb:
	@ls $(BUILD)/*.xsa >/dev/null 2>&1 || \
	  { echo "нет XSA — сначала make hw в корне"; exit 1; }
	xsct $(DT)/gendt.tcl
	cd $(BUILD)/dt && gcc -I . -E -nostdinc -undef -D__DTS__ \
	    -x assembler-with-cpp -o system.dts system-top.dts
	$(DTC) -I dts -O dtb -o $(DTB) $(BUILD)/dt/system.dts
	@echo "$(DTB) обновлён — нужен make uboot"

clean:
	rm -rf $(SD) $(BUILD)/sd.bif

help:
	@echo "make          — собрать build/sd (карта прошивальщика)"
	@echo "make install DEV=<точка монтирования>"
	@echo "make uboot    — пересобрать u-boot.elf"
	@echo "make dtb      — перегенерировать devicetree из XSA"
	@echo "make clean"

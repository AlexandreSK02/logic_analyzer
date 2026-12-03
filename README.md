# Сборка FPGA и загрузочного образа

Zynq-7000, `xc7z020clg400-2`. Vivado и Vitis **2021.1**.

Репозиторий содержит только исходники и скрипты. Проект Vivado, workspace
Vitis и все бинарники генерируются при сборке и в git не хранятся.

## Быстрый старт

```bash linux
git clone <repo> && cd <repo>
source ./setenv.sh - подтянет окружение
make clean
make (Vivado сборка)
xsct sw/scripts/build_sw.tcl $(pwd) 2>&1 | tee build/vitis_build.log (Сборка Vitis)
```

``` bat windows
call "C:\Xilinx\Vivado\2021.1\settings64.bat" - экспорт окружения
call "C:\Xilinx\Vitis\2021.1\settings64.bat"
build.bat - запуск батника(аналог makefile)
```
Результат — `build/BOOT.BIN`. Скопировать на SD-карту (FAT32) в корень
раздела, поставить перемычку загрузки в положение SD.


## Требования

- Vivado 2021.1 и Vitis 2021.1. Другая версия не подойдёт: IP в block design
  привязаны к версиям этого релиза, и скрипт остановится на проверке.
- Linux, около 30 ГБ свободного места на время сборки.

Если инструменты установлены не в `/tools/Xilinx`:

```bash
XILINX_ROOT=/opt/Xilinx source ./setenv.sh
```

`source` действует только в текущем терминале — в новом окне повторить.

## Команды

| Команда | Что делает |
|---|---|
| `make` | всё: hardware → software → `BOOT.BIN` |
| `make hw` | только Vivado: проект, синтез, имплементация, XSA и битстрим |
| `make sw` | только Vitis: платформа, FSBL, приложение, `BOOT.BIN` |
| `make clean` | удалить всё сгенерированное |
| `make help` | список целей |
| `make flasher` | SD-карта для прошивки QSPI → `build/sd/` |

`make sw` зависит от `make hw` — при отсутствии XSA hardware соберётся сам.

## Структура

```
.
├── Makefile                     # единая точка входа
├── setenv.sh                    # настройка окружения Xilinx
├── README.md
│
├── fpga/
│   ├── src/                     # рукописный HDL (если есть)
│   ├── constraints/             # XDC
│   ├── ip/                      # свои упакованные IP
│   ├── scripts/
│   │   ├── adi_env.tcl          # версия тула, пути, имена проекта и BD
│   │   ├── system_bd.tcl        # block design (вывод write_bd_tcl)
│   │   └── system_project.tcl   # создание проекта, synth, impl, экспорт XSA
│   └── vivado/                  # [generated] проект Vivado
│
├── sw/
│   ├── src/                     # исходники приложения (.c)
│   ├── scripts/
│   │   └── build_sw.tcl         # XSCT: платформа, FSBL, app, bootgen
│   └── workspace/               # [generated] workspace Vitis
│
└── build/                       # [generated] XSA, .bit, BOOT.BIN, логи
├── device_tree/                 # gendt.tcl, zynq-qmtech.dtb, u-boot.elf
│
├── flasher/                     # прошивка QSPI с SD-карты
│   ├── Makefile
│   ├── sd.bif                   # шаблон: FSBL + U-Boot
│   └── flash.cmd                # исходник boot.scr
│
├── deps/                        # субмодули: u-boot-xlnx, device-tree-xlnx
```

Каталоги, помеченные `[generated]`, пересоздаются с нуля при каждой сборке и
перечислены в `.gitignore`. Правки внутри них будут потеряны.

## Что происходит при сборке

**`make hw`** — `fpga/scripts/system_project.tcl`:

1. Проверяет версию Vivado, удаляет старый проект.
2. Создаёт проект под `xc7z020clg400-2`.
3. Подключает IP-репозитории — автоматически, по наличию `component.xml`
   в `fpga/ip/` и `deps/vivado-library/`.
4. Добавляет весь HDL из `fpga/src/` и все XDC из `fpga/constraints/`.
   Списки файлов не хардкодятся: добавил файл — он в сборке.
5. Создаёт block design из `system_bd.tcl`, генерирует продукты и wrapper.
6. Запускает синтез и имплементацию, проверяет, что обе дошли до 100%.
7. Пишет `build/*.xsa` и `build/*.bit`.

**`make sw`** — `sw/scripts/build_sw.tcl`:

1. Пересоздаёт workspace с нуля (поэтому повторный запуск не падает).
2. Создаёт платформу из XSA, домен для FSBL с библиотекой `xilffs`.
3. Собирает приложение из `sw/src/` и FSBL.
4. Генерирует BIF и вызывает `bootgen` → `build/BOOT.BIN`.

## Чтобы развернуть исходники для Vitis:
1. Выбираем нужную директорию ../ofdm_git/sw/workspace 
2. File --> Import -- > Eclipse workspace or zip file --> Select root directory (/ofdm_git/sw/workspace)
3. Finish

## Внесение изменений

**Логика в block design.** Открыть проект в GUI, поправить, затем
переэкспортировать — иначе изменение потеряется при следующем `make hw`:

```tcl
open_bd_design [get_files OFDM_L2XF.bd]
write_bd_tcl -force -include_layout <repo>/fpga/scripts/system_bd.tcl
```

**HDL, констрейнты, исходники приложения.** Просто положить файл в
`fpga/src/`, `fpga/constraints/` или `sw/src/` — подхватится автоматически.

**Имена проекта, top-модуля, block design.** `fpga/scripts/adi_env.tcl`.
При смене имени BD поменять и `TOP` в `Makefile`.

## Прошивка в QSPI

`build/BOOT.BIN` можно грузить прямо с SD-карты, но для постоянной работы
образ пишется в QSPI. Прошивальщик — это отдельная SD-карта с U-Boot,
который читает образ и пишет его во флеш.

```bash
make flasher                              # собрать build/sd/
make -C flasher install DEV=/media/$USER/BOOT   # скопировать на карту
```

На карте оказываются три файла:

| Файл | Что это |
|---|---|
| `BOOT.bin` | FSBL + U-Boot, его ищет BootROM |
| `image.bin` | копия `build/BOOT.BIN` — то, что уедет в ПЗУ |
| `boot.scr` | скрипт: load → erase → write → verify |

Перемычку в положение SD, подать питание, дождаться в консоли (115200)
рамки `DONE - VERIFIED OK` — примерно полторы минуты. Затем снять питание
и переставить перемычку в QSPI.

При `VERIFY FAILED` скрипт останавливается и ничего не перезаписывает.

### Пересборка U-Boot

Нужна редко — только при смене PS-части block design (UART, SD, QSPI, DDR).
Изменения в PL на U-Boot не влияют.

```bash
make -C flasher dtb      # перегенерировать devicetree из XSA
make -C flasher uboot    # пересобрать u-boot.elf
```

Результат — `device_tree/u-boot.elf` и `device_tree/zynq-qmtech.dtb`,
оба коммитятся в репозиторий, чтобы обычная сборка не требовала
компиляции U-Boot.

Требуется `gcc-arm-linux-gnueabihf` и `u-boot-tools`.

# Памятка: как привести новый проект Vivado/Vitis к структуре

Шпаргалка по Tcl-командам и порядку действий. Опорный проект — Zynq-7000,
Vivado/Vitis 2021.1, сборка `make hw` → `make sw` → `BOOT.BIN`.

---

## 1. Порядок переноса

1. Открыть существующий GUI-проект в Vivado, снять параметры (раздел 2).
2. Экспортировать block design в `system_bd.tcl` (раздел 3).
3. Скопировать в репозиторий рукописный HDL, XDC, свои IP (раздел 4).
4. Заполнить `fpga/scripts/adi_env.tcl` и шапку `sw/scripts/build_sw.tcl` (раздел 8).
5. `make clean && make` — с нуля, в чистом каталоге. Если собралось — коммитить.

Правило: проект Vivado и workspace Vitis **никогда** не хранятся в git.
Единственный источник истины — `system_bd.tcl` + `src/` + `constraints/` + `ip/`.

---

## 2. Снять параметры с существующего проекта

Выполнять в Tcl Console открытого проекта. Всё, что вернут эти команды,
переезжает в `adi_env.tcl`.

```tcl
version -short                                  ;# → REQUIRED_VIVADO_VERSION
get_property PART        [current_project]       ;# → fpga_part
get_property BOARD_PART  [current_project]       ;# → board_part (может быть пустым)
get_property TOP         [current_fileset]       ;# → top_module
current_bd_design                                ;# → bd_name
get_bd_designs                                   ;# если BD несколько
```

---

## 3. Экспорт block design → `system_bd.tcl`

```tcl
open_bd_design [get_files <bd_name>.bd]
write_bd_tcl -force -include_layout /path/to/repo/fpga/scripts/system_bd.tcl
```

Полезные флаги (проверить наличие в своей версии: `write_bd_tcl -help`):

| Флаг | Зачем |
|---|---|
| `-force` | перезаписать существующий файл |
| `-include_layout` | сохранить расположение блоков — диффы читаемее, GUI не разъезжается |
| `-no_mig_contents` | не тащить конфиг MIG внутрь (актуально для 7-series с DDR в PL) |
| `-check_ips` | вставить в скрипт проверку наличия IP в каталоге |
| `-bd_folder` | если BD лежит вне проекта |

**Что проверить в получившемся файле** — это генерат, но пара мест ломается
при переносе:

- `set design_name <...>` в начале — должно совпадать с `bd_name` в `adi_env.tcl`.
- Блок проверки версии (`set scripts_vivado_version 2021.1`) — оставить,
  он ловит сборку не тем релизом.
- Блок со списком VLNV — именно он даёт `ERROR: [BD::TCL 103-2012] ... not
  found in the IP Catalog`, если IP не подложены. Не удалять, ошибка тут
  честнее, чем чёрный ящик на имплементации.
- Абсолютные пути. Иногда просачиваются в `CONFIG.*` (файлы coefficients,
  .mem, board preset). Найти и заменить на относительные от `$ad_hdl_dir`.

**После каждой правки BD в GUI — переэкспортировать.** Иначе изменение
умрёт при следующем `make hw`, который удаляет `fpga/vivado/` целиком.

---

## 4. Свои IP

Каждое IP — отдельный каталог с `component.xml`. Автоподхват в
`system_project.tcl` ищет `*/component.xml` и `*/*/component.xml`, так что
достаточно положить каталог в `fpga/ip/`.

Если IP ещё не упаковано, из проекта-исходника:

```tcl
ipx::package_project -root_dir $ip_dir -vendor user -library ip \
                     -taxonomy /UserIP -import_files
ipx::save_core [ipx::current_core]
```

Версия в BD прибита (`axi_ad9364:4.0`). Другая версия либо не найдётся,
либо потребует `upgrade_ip [get_ips]` и даст иной результат. Если IP взяты
из внешнего репозитория — фиксировать его как git submodule в `deps/`.

---


Имя процессора зависит от семейства:

| Устройство | `-proc` | `bootgen -arch` | Шаблон загрузчика |
|---|---|---|---|
| Zynq-7000 | `ps7_cortexa9_0` | `zynq` | `{Zynq FSBL}` |
| ZynqMP | `psu_cortexa53_0` | `zynqmp` | `{Zynq MP FSBL}` |
| MicroBlaze | `microblaze_0` | — | SREC/ELF в битстрим |

BIF и bootgen (порядок в BIF важен: загрузчик → битстрим → приложение):

```tcl
set fh [open $bif w]
puts $fh "the_ROM_image:"
puts $fh "\{"
puts $fh "    \[bootloader\] $fsbl_elf"
puts $fh "    $bit"
puts $fh "    $app_elf"
puts $fh "\}"
close $fh

if {[catch {exec bootgen -arch zynq -image $bif -w -o $bootbin} result]} {
  puts "ERROR: bootgen failed:\n$result"; exit 1
}
```

**Два подвоха XSCT:**

1. Он не возвращает ненулевой код при ошибке в скрипте. Каждую проверку
   заканчивать явным `exit 1`, а успешный путь — `exit 0`. Иначе Makefile
   посчитает провальную сборку успешной.
2. `.elf` лежит в `Debug/` или `Release/` в зависимости от конфигурации —
   искать `glob`-ом, не хардкодить путь (см. `find_elf` в `build_sw.tcl`).

Запуск:

```bash
xsct sw/scripts/build_sw.tcl $(pwd) 2>&1 | tee build/vitis_build.log
```

---

## 5. Что менять под новый проект

| Файл | Что править |
|---|---|
| `fpga/scripts/adi_env.tcl` | `REQUIRED_VIVADO_VERSION`, `project_name`, `top_module`, `bd_name`, `fpga_part`, `board_part`, `num_jobs` |
| `fpga/scripts/system_bd.tcl` | целиком перегенерировать из нового BD |
| `sw/scripts/build_sw.tcl` | `platform_name`, `app_name`, `fsbl_name`, `proc_name`, `-arch` у bootgen, шаблон FSBL |
| `Makefile` | `TOP` — должен совпадать с `top_module` (`<bd_name>_wrapper`) |
| `setenv.sh` | `XILINX_VERSION`, если релиз другой |
| `.gitignore` | `fpga/vivado/`, `sw/workspace/`, `build/` |

`system_project.tcl` в переносе обычно не трогается — он параметризован
через `adi_env.tcl`. Если тронул — значит, что-то захардкожено, вынести
в `adi_env.tcl`.

Раскладка по каталогам: HDL → `fpga/src/`, XDC → `fpga/constraints/`,
IP → `fpga/ip/<name>/component.xml`, C → `sw/src/`. Больше нигде списки
файлов не прописываются.

---

## 6. Частые ошибки

| Симптом | Причина |
|---|---|
| `vivado: command not found` | не выполнен `source ./setenv.sh` |
| `[BD::TCL 103-2012] IPs are not found` | нет IP в `fpga/ip/`, или версия не та |
| `[DRC INBB-3] ... black box` | следствие предыдущего, BD собрался пустым |
| `project with given name already exists` | не снесён старый workspace/проект |
| `'set_property' expects at least one object` | XDC ссылается на несуществующие порты |
| `can't read "design_name": no such variable` | `system_bd.tcl` обрезан при копировании |
| Vitis не видит PL | XSA собран без `-include_bit`, либо битстрим не попал в BIF |
| BOOT.BIN собрался, плата молчит | перепутан порядок в BIF или `-arch` не тот |

Причина падения имплементации почти всегда видна в
`fpga/vivado/<project>.runs/synth_1/runme.log`, а не в `impl_1/runme.log`.

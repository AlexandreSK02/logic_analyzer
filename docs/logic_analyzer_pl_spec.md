# Логический анализатор на Zynq-7020 — ТЗ на PL-часть (v2, актуализировано)

---

## 0. Окружение

| Параметр | Значение |
|---|---|
| Плата | **MicroPhase Z7-Lite**, `xc7z020clg400-2` |
| Vivado | 2023.2, проект уже создан (путь к `.xpr` уточнить у пользователя) |
| Constraints | `constraints/z7lite.xdc` — уже есть: `clk_50m` (50 МГц осциллятор PL), `rst_btn_n`, `probe_in[7:0]`, `led_heartbeat_n`, `led_valid_n` |
| Связь с ПК | Linux, ttyUSB (UART) + JTAG |
| Язык | Verilog-2001 / SystemVerilog (см. конвенции в §8) |
| Структура | `rtl/`, `tb/`, `constraints/`, `scripts/` (в `logic_analyzer/`) + `sw/` (Vitis platform+app, в корне репозитория, рядом с `logic_analyzer/`) |

---

## 1. Статус модулей

| Модуль | Файл | Статус | Комментарий |
|---|---|---|---|
| Sampler | `rtl/sampler.v` | ✅ доработан (Этап 2) | 2-FF sync, делитель, упаковка, AXIS master, `test_pattern_en`, `m_axis_tlast`/`flush`. Backpressure: **full holdoff, zero data loss** (см. §4.1, п.1 изменён по решению пользователя) |
| HW-обвязка sampler | `rtl/sampler_hw_test_top.v` | ✅ написан | Автономный тест на 50 МГц с ILA, **не входит** в финальный top. Порты `sampler` изменились (§4.1) — при следующей прошивке проверить/обновить инстанс |
| Async FIFO (CDC) | `rtl/fifo_wrapper.sv` | ✅ доработан (Этап 2) | Обёртка над `xpm_fifo_async`, AXIS in/out + TLAST через CDC, `wr_rst_busy`/`rd_rst_busy` учтены (§4.2) |
| TLAST generator | `rtl/axis_tlast_gen.sv` | ✅ доработан (Этап 2) | Passthrough + счётчик пакета + `s_axis_tlast`(конец захвата)/`clear` (§4.3) |
| Constraints | `constraints/z7lite.xdc` | ✅ есть | Под тест-обвязку; для BD-топа адаптировать (§6.3) |
| Testbenches | `tb/` | ✅ есть, зелёные | `tb_sampler.sv`, `tb_datapath.sv` (sampler→fifo_wrapper→axis_tlast_gen), `tb_capture_ctrl.sv` (capture_ctrl+sampler) — все PASS в xsim (Этап 2) |
| Capture control | `rtl/capture_ctrl.sv` | ✅ написан (Этап 2) | Single-shot/continuous, NUM_SAMPLES (округление вверх), TLAST, SAMPLE_CNT/OVERFLOW_CNT/STATUS. Testbench `tb_capture_ctrl.sv` (integration с реальным `sampler`) — PASS |
| Control Registers | `rtl/ctrl_regs.sv` | ✅ написан (Этап 3) | AXI4-Lite slave, ручная реализация, карта регистров §5.2. Testbench `tb_ctrl_regs.sv` — PASS |
| Выход к PS | Xilinx **AXI4-Stream FIFO** (`axi_fifo_mm_s`) | ⬜ не начат | Решение принято — см. §2 |
| Core-обёртка | `rtl/la_core.v` | ✅ написан (Этап 4) | ctrl_regs+capture_ctrl+sampler+fifo_wrapper+axis_tlast_gen в одном модуле (§6.1). Testbench `tb_la_core.sv` (сквозной, через реальный AXI4-Lite) — PASS |
| Block Design | `scripts/create_bd.tcl` | ✅ написан, собран (Этап 4) | §6.2. PS7+proc_sys_reset+la_core+axi_fifo_mm_s+smartconnect+xlconcat, `validate_bd_design` — без ошибок. DDR/MIO PS7 сознательно не настроены (решение пользователя) |
| Триггер | — | ⬜ отложен | Этап после рабочего тракта (§5.4) |
| AXI DMA | — | ⬜ отложен (v2) | §2.2 |

---

## 2. Архитектурное решение: FIFO для процессора (v1), DMA — позже (v2)

### 2.1. v1 — AXI4-Stream FIFO, PS читает данные через GP0

```
probe_in ─▶ sampler ─▶ fifo_wrapper ─▶ axis_tlast_gen ─▶ AXI4-Stream FIFO ─▶ GP0 ─▶ PS (CPU читает RDFD)
             (clk_sample)   (CDC)         (aclk)          (axi_fifo_mm_s, RX only)
                 ▲
             ctrl_regs ◀── GP0 (AXI4-Lite)
```

Принцип работы v1 — **"захват в буфер, потом чтение"**:

- Поток при `divider=0`, `aclk=100 МГц`, 8 каналов = 100 MSa/s = **100 МБ/с**. PIO-чтение CPU через GP0 значительно медленнее, поэтому на высоких частотах дискретизации CPU не успевает, и **длина захвата ограничена глубиной FIFO в BRAM**.
- На низких частотах дискретизации (большой `divider`) CPU успевает вычитывать на лету, и захват может быть длиннее буфера.
- Бюджет BRAM: у xc7z020 140 блоков BRAM36. RX FIFO IP поддерживает глубину 512…128K слов (степень двойки). Рекомендуемое значение по умолчанию: **32K слов** (≈32 BRAM36, 128K сэмплов при 8 каналах), подтверждено пользователем. 64K — допустимо, 128K — только без ILA и с запасом по остальному.
- **2026-09-24, решение пользователя:** backpressure-политика сэмплера — full holdoff / нулевая потеря сэмплов (см. §4.1), а не skid+overrun. Пользователь явно попросил компенсировать ограничение длины continuous-захвата **увеличением глубины буферов**, раз ресурсы позволяют — при конфигурации `create_bd.tcl` на Этапе 4 стоит рассматривать верхнюю часть рекомендованного диапазона (64K), финальное число подтвердить с пользователем на месте.

Почему FIFO сейчас, а не DMA:
- Не нужен драйвер DMA, выделение физически непрерывного буфера, работа с кэшем (flush/invalidate) — основные источники проблем при первом запуске.
- Легко проверить с PS без какого-либо ПО: `devmem`/XSCT-чтением регистров `RDFO`/`RLR`/`RDFD`.
- Есть готовые драйверы: bare-metal `XLlFifo` (Vitis) и Linux staging-драйвер `axis-fifo` (символьное устройство; поддерживает только store-and-forward и интерфейс AXI4-Lite 32 бит).

### 2.2. v2 — AXI DMA S2MM → DDR через HP0 (на будущее)

Нужен для длинных захватов (мегабайты–сотни мегабайт) и потоковой записи на полной скорости. **Требование к v1:** выход `axis_tlast_gen` остаётся стандартным AXI4-Stream с TLAST, чтобы переход на DMA был заменой одного IP в Block Design без правки RTL.

### 2.3. Конфигурация AXI4-Stream FIFO IP (v1)

| Параметр | Значение |
|---|---|
| Interface Type | AXI4-Lite (для совместимости с Linux-драйвером) |
| Transmit FIFO | **выключен** (только RX) |
| Receive FIFO | включён, depth = 32768 (параметр) |
| Режим | **Store-and-forward** (cut-through Linux-драйвером не поддерживается) |
| AXI4-Stream data width | 32 бит |
| Interrupt | `interrupt` → `IRQ_F2P[0]` PS |

Ключевые ограничения store-and-forward (учесть в RTL и ПО):
- Пакет становится видимым для PS (`RLR`) **только после TLAST**. Значит, последний пакет захвата обязан закончиться TLAST — иначе хвост данных "зависнет" в FIFO (см. §4.3, §5.1).
- Максимальный пакет = `(RX_DEPTH − 4) × 4` байт → **`PKT_LEN ≤ RX_DEPTH − 4` слов**.
- В ПО: сначала читать `RDFO`, потом `RLR`, потом ровно `RLR/4` слов из `RDFD`. Чтение `RLR` до `RDFO` сбрасывает `RDFO`.
- Сброс RX FIFO со стороны PS: запись `0xA5` в `RDFR` (выполнять вместе с `CTRL.soft_reset`).

---

## 3. Тактирование и сброс

- `aclk` = `FCLK_CLK0` PS, **100 МГц**. Все AXI-интерфейсы, `ctrl_regs`, `axis_tlast_gen`, AXI4-Stream FIFO — в `aclk`.
- `clk_sample` в v1 = **тот же `aclk`** (частота дискретизации задаётся делителем). `fifo_wrapper` остаётся асинхронным — это задел на отдельный клок (MMCM) в будущем.
- Пока `clk_sample == aclk`, управляющие сигналы из `ctrl_regs` в sampler идут без CDC. **Если клоки когда-нибудь разделятся** — все сигналы управления и счётчики статуса должны пересекать домен через `xpm_cdc_*` (single / gray / handshake), не вручную.
- `clk_50m` платы используется только в `sampler_hw_test_top`. В BD-дизайне он не нужен.
- Сброс: синхронный, активный низкий (`rst_n`), от `proc_sys_reset` (`peripheral_aresetn`), объединённый с `CTRL.soft_reset` из `ctrl_regs`.

---

## 4. Реализованные модули: фактические интерфейсы и доработки

### 4.1. `sampler.v`

**Порты (после доработок Этапа 2):**
```verilog
module sampler #(
    parameter NUM_CHANNELS = 8,   // ширина probe и одного сэмпла, 1..32
    parameter WORD_WIDTH   = 32,  // ширина TDATA
    parameter DIV_WIDTH    = 16
)(
    input  wire                    clk, rst_n,          // rst_n синхронный
    input  wire                    enable,
    input  wire [DIV_WIDTH-1:0]    clk_div,             // сэмпл каждые (clk_div+1) тактов
    input  wire                    test_pattern_en,     // 1 = пакуется внутренний счётчик вместо probe_in
    input  wire [NUM_CHANNELS-1:0] probe_in,            // асинхронные входы
    output wire                    sample_tick,          // пульс на каждый реально взятый сэмпл (для capture_ctrl)
    input  wire                    capture_last_sample,  // валиден в такт последнего sample_tick single-shot захвата
    input  wire                    flush,                // 1-такт импульс: досрочно выдать неполное слово с TLAST (только при m_axis_tvalid==0)
    output wire [WORD_WIDTH-1:0]   m_axis_tdata,
    output wire                    m_axis_tvalid,
    input  wire                    m_axis_tready,
    output wire                    m_axis_tlast
);
```

**Поведение:** 2-FF синхронизатор → делитель → упаковка `SAMPLES_PER_WORD = WORD_WIDTH / NUM_CHANNELS` сэмплов в слово. **Порядок упаковки: сэмпл 0 (самый ранний) в младших битах** `[NUM_CHANNELS-1:0]`. Это контракт для ПО на PS — не менять без обновления документа.

Отличия от исходного ТЗ: имена портов другие (`clk`/`clk_div`/`m_axis_*` вместо `clk_sample`/`divider`/`sample_*`).

**Backpressure policy — решение пользователя (2026-09-24), отменяет п.1 из исходной версии этого раздела:** приоритет — **нулевая потеря сэмплов**, а не сохранение точной временной базы. Конвейер (включая делитель) при `tvalid && !tready` **по-прежнему полностью останавливается** (full holdoff) — сэмплы не берутся и не теряются, а не отбрасываются через skid+overrun, как предлагалось изначально. Практическое следствие: на высоких частотах дискретизации длина continuous-захвата ограничена не глубиной буфера (сэмплы не идут по кругу с потерями), а тем, что сэмплирование **полностью останавливается**, если PS/буфер не успевают — компенсируется заведомо большой глубиной буферов (см. §2.1, RX_DEPTH). `overrun`/`OVERFLOW_CNT` в этой модели не нужны на уровне sampler; `OVERFLOW_CNT` (§5.2, 0x1C) остаётся в карте регистров как чисто диагностический sticky-бит (не должен взводиться при исправной работе — см. §4.2 п.1).

**Реализовано в Этапе 2:**

1. ~~Skid + overrun~~ — не делается, см. решение по backpressure policy выше.
2. **`samp_idx`/`pack_reg` сбрасываются.** Сброс происходит, когда `!enable && !m_axis_tvalid` (то есть после того, как предыдущий захват действительно "стёк" — не портит слово, ещё ожидающее `tready`). Этого достаточно и для "при `!enable`", и для "на старте захвата" из исходной формулировки: к моменту следующего пуска состояние уже чистое.
3. **`m_axis_tlast` добавлен.** Источник — два входа от будущего `capture_ctrl` (пока не подключены, безопасно плавают): `capture_last_sample` (single-shot, ровно на такте последнего сэмпла) и `flush` (continuous-стоп, довыдаёт неполное слово, недописанные сэмплы читаются как 0 — маскирование через внутренний `word_len`). `NUM_SAMPLES` округляется вверх до целого слова аппаратно, как и рекомендовало ТЗ.
4. **`test_pattern_en` добавлен**, как и предлагалось.
5. **Проверки параметров добавлены** (`initial`-блок): `NUM_CHANNELS > WORD_WIDTH` — `$display`+`$stop`; `WORD_WIDTH % NUM_CHANNELS != 0` — предупреждение `$display`. **Важно:** используются только конструкции чистого Verilog-2001/1364 (`$display`/`$stop`), не `$error`/`$fatal` — это SystemVerilog-only таски, а `sampler.v` остаётся `.v`-файлом (совместимость с iverilog, §8 правило 2).

**Важное для интеграции:** `capture_last_sample` и `flush` — управляющие входы, а не просто данные; при отсутствии драйвера (сейчас, до `capture_ctrl.sv`) они обязаны безопасно деградировать в "неактивно", а не давать X. В RTL это сделано через `=== 1'b1` сравнение вместо прямого использования в тернарном/логическом выражении — то же самое нужно помнить при добавлении новых floating-safe control-портов в будущем.

Все доработки прошли регрессию `tb_sampler.sv` (без изменений в тесте, PASS) и `tb_datapath.sv` (потребовал доработки самого теста — см. §7).

### 4.2. `fifo_wrapper.sv`

**Порты (после доработок Этапа 2):**
```verilog
module fifo_wrapper #(
    parameter DATA_WIDTH = 32,
    parameter FIFO_DEPTH = 1024      // степень двойки, >= 16
)(
    input  wire wr_clk, wr_rst_n,
    input  wire [DATA_WIDTH-1:0] s_axis_tdata,  input wire s_axis_tlast,  input wire s_axis_tvalid, output wire s_axis_tready,
    input  wire rd_clk,
    output wire [DATA_WIDTH-1:0] m_axis_tdata,  output wire m_axis_tlast, output wire m_axis_tvalid, input wire m_axis_tready,
    output wire overflow,
    output wire [$clog2(FIFO_DEPTH):0] wr_data_count, rd_data_count
);
```
`xpm_fifo_async`, `READ_MODE="fwft"`, `CDC_SYNC_STAGES=2`, `rst` синхронен `wr_clk`. Данные + TLAST идут через CDC вместе: `WRITE_DATA_WIDTH`/`READ_DATA_WIDTH` = `DATA_WIDTH+1`, `din = {s_axis_tlast, s_axis_tdata}`, `dout = {m_axis_tlast, m_axis_tdata}`.

**Доработки Этапа 2:**

1. **`overflow` остаётся подключённым к XPM, но семантика изменена.** Из-за backpressure policy сэмплера (§4.1 — full holdoff, zero data loss) `wr_en` теперь никогда не взводится при `full` в корректной работе, значит `overflow` в норме **всегда 0**. Порт оставлен как чисто диагностический (protocol-violation) сигнал, не как ожидаемый счётчик потерь. `STATUS.fifo_overflow`/`OVERFLOW_CNT` (§5.2) соответственно тоже становятся "должно быть 0" диагностикой, а не штатной метрикой.
2. **`wr_rst_busy` / `rd_rst_busy` учтены.** `s_axis_tready = !full && !wr_rst_busy`, `m_axis_tvalid = !empty && !rd_rst_busy`. Это оказалось критично: без этой доработки `tb_datapath.sv` ловил рассинхронизацию данных сразу после сброса (XPM ещё не готов, а wrapper уже разрешал запись/чтение).
3. **TLAST проброшен через CDC** (см. описание портов выше).
4. В этой роли FIFO — только CDC-прослойка; основной буфер — AXI4-Stream FIFO IP. Глубину по умолчанию оставить 512–1024 (конкретное значение для `la_core.v` — на Этапе 4).

### 4.3. `axis_tlast_gen.sv`

**Порты (после доработок Этапа 2):**
```verilog
module axis_tlast_gen #(parameter DATA_WIDTH = 32, parameter LEN_WIDTH = 32)(
    input  wire clk, rst_n,
    input  wire [LEN_WIDTH-1:0] pkt_len,      // слов в пакете; 0 = TLAST не генерируется
    input  wire clear,                        // 1-такт импульс: ресинхронизировать word_cnt на границу пакета
    input  wire [DATA_WIDTH-1:0] s_axis_tdata, input wire s_axis_tlast, input wire s_axis_tvalid, output wire s_axis_tready,
    output wire [DATA_WIDTH-1:0] m_axis_tdata, output wire m_axis_tvalid, input wire m_axis_tready,
    output wire m_axis_tlast
);
```
Комбинационный passthrough, `m_axis_tlast` на каждом `pkt_len`-м принятом слове **или** когда входной `s_axis_tlast` отмечает конец захвата.

**Реализовано в Этапе 2:**

1. **Входной `s_axis_tlast` подключён.** `m_axis_tlast = s_axis_tvalid && (last_word || s_axis_tlast)`; при `s_axis_tlast` счётчик слов сбрасывается тем же тактом. Хвост захвата теперь всегда попадает в store-and-forward FIFO как отдельный пакет, даже при `pkt_len=0`.
2. **`clear` добавлен**, синхронный сброс `word_cnt`, приоритетнее обычного счёта.
3. **Сравнение `>=` вместо `==`.** `last_word = (pkt_len != 0) && (word_cnt >= pkt_len - 1)` — защита от "зависшего" счётчика при смене `pkt_len` на меньшее значение на ходу (`pkt_len` всё равно предполагается менять только в простое, это доп. подстраховка).
4. Ограничение для v1 не изменилось: `pkt_len ≤ RX_DEPTH − 4` (store-and-forward, §2.3). `pkt_len = 0` → TLAST только в конце захвата.

**Важное для интеграции:** `s_axis_tlast`/`clear` — управляющие входы; без подключённого источника (сейчас) они должны безопасно деградировать в "неактивно". В RTL это сделано через `=== 1'b1` (см. ту же оговорку в §4.1) — floating `s_axis_tlast`, использованный напрямую в `&&`/`||`, давал X на `word_cnt`/`m_axis_tlast` и ломал регрессию, пока не была добавлена эта защита.

### 4.4. `sampler_hw_test_top.v`

Автономная проверка sampler на железе: `clk_50m` → IBUF/BUFG, синхронизатор сброса от кнопки, `enable=1`, `clk_div=99`, `tready=1`, `ila_0` (probe0 = `probe_in[7:0]`, probe1 = `tdata[31:0]`, probe2 = `tvalid`, probe3 = `tready`), два LED (heartbeat и stretched valid). Требует IP `ila_0` в проекте.

Оставить как есть для отдельных тестов sampler. После доработок sampler (§4.1) — обновить инстанс (новые порты: `test_pattern_en=0`, `m_axis_tlast` → ILA при желании). В финальный дизайн не включать (отдельный top / отдельный run или `set_property top`).

---

## 5. Модули, которые нужно сделать

### 5.1. Управление захватом (capture control) — ✅ реализовано, `rtl/capture_ctrl.sv`

Сделан отдельным модулем (не встроен в `sampler`), в домене `clk_sample`. Сидит между `ctrl_regs` (пока не существует — на вход подаются сырые `enable`/`single_shot`/`num_samples`) и `sampler` (управляет его `enable`, получает `sample_tick`, выставляет `capture_last_sample`/`flush`), плюс даёт `clear` в `axis_tlast_gen`.

```verilog
module capture_ctrl #(
    parameter NUM_SAMPLES_WIDTH = 32,
    parameter CNT_WIDTH         = 32
)(
    input  wire clk, rst_n,
    input  wire enable, single_shot,
    input  wire [NUM_SAMPLES_WIDTH-1:0] num_samples,
    input  wire sample_tick,                    // от sampler
    output wire sampler_enable,                 // -> sampler.enable
    output wire capture_last_sample, flush,      // -> sampler
    output wire clear,                           // -> axis_tlast_gen.clear
    input  wire fifo_overflow,                   // от fifo_wrapper (wr_clk-домен = clk здесь)
    output wire running, done, fifo_overflow_sticky,
    output wire [CNT_WIDTH-1:0] sample_cnt, overflow_cnt
);
```

Реализовано:
- Старт по **переднему фронту** `enable`: сброс `SAMPLE_CNT`, `OVERFLOW_CNT`, `STATUS.fifo_overflow`, импульс `clear` в `axis_tlast_gen`. (`samp_idx`/`pack_reg` сбрасывает сам `sampler` — §4.1 п.2.)
- `single_shot = 1`: захватывает ровно `NUM_SAMPLES` сэмплов; если `NUM_SAMPLES` не кратно `SAMPLES_PER_WORD` — последнее слово **дополняется нулями и выдаётся через `flush`** (аппаратное округление вверх, как и предпочитало ТЗ). `STATUS.done = 1` на такте после последнего сэмпла, `running` (=`sampler_enable`) падает в 0 в тот же момент. `done` держится, пока `enable` не снят (`ctrl_regs`/софт должен явно опустить `enable` после того, как увидел `done`).
- `single_shot = 0`: работает, пока `enable = 1`; при снятии `enable` — `flush` довыдаёт неполное слово (если оно есть) с `TLAST`, `done` в этом режиме никогда не взводится.
- `sampler_enable` и `flush` могут упасть/подняться в один такт — это осознанно (`stop_now` = `!enable || (последний сэмпл single-shot)`) и безопасно благодаря приоритету веток в `sampler.v` (`flush` проверяется раньше idle-сброса, см. §4.1).
- `fifo_overflow` (от `fifo_wrapper.overflow`, §4.2) — **чисто диагностический** вход: инкрементирует `OVERFLOW_CNT`, взводит sticky `STATUS.fifo_overflow`; при исправной работе (full-holdoff, zero data loss — см. §4.1) не должен срабатывать вообще. И то, и другое сбрасывается на следующем старте захвата.
- **Отличие от исходной формулировки ТЗ:** пункт про "переполнение → захват прекращается досрочно" убран — при zero-loss backpressure policy сэмплера переполнения в штатной работе не бывает, поэтому его как условие остановки captures не используется.

Testbench `tb_capture_ctrl.sv` — интеграционный (реальный `capture_ctrl` + реальный `sampler`, не моки): single-shot с выровненным и невыровненным по словам `NUM_SAMPLES`, continuous со остановкой посреди слова, проверка `clear` (ровно один импульс на захват), проверка диагностики `fifo_overflow`/`OVERFLOW_CNT`. PASS.

### 5.2. `ctrl_regs.sv` — AXI4-Lite slave — ✅ реализовано

32-битный AXI4-Lite, 64 байта адресного пространства, неиспользуемые адреса читаются как 0, запись в RO игнорируется, `BRESP/RRESP = OKAY`. AW/W обрабатываются независимо (одна незавершённая запись за раз).

```verilog
module ctrl_regs #(
    parameter C_S_AXI_ADDR_WIDTH = 6, C_S_AXI_DATA_WIDTH = 32,
    parameter NUM_CHANNELS = 8, SAMPLES_PER_WORD = 4, RX_DEPTH_LOG2 = 15,
    parameter FIFO_LEVEL_WIDTH = 16, SOFT_RESET_CYCLES = 16
)(
    input  wire clk, rst_n,
    // AXI4-Lite: s_axi_awaddr/awprot/awvalid/awready, s_axi_wdata/wstrb/wvalid/wready,
    //            s_axi_bresp/bvalid/bready, s_axi_araddr/arprot/arvalid/arready,
    //            s_axi_rdata/rresp/rvalid/rready
    output wire ctrl_enable, ctrl_single_shot, ctrl_test_pattern_en, soft_reset,
    output wire [15:0] sample_div,
    output wire [31:0] num_samples,
    output wire [1:0]  trigger_mode,
    output wire [5:0]  trigger_channel,
    output wire [31:0] trigger_value, trigger_mask, pkt_len,
    input  wire status_running, status_done, status_fifo_overflow, status_triggered,
    input  wire [31:0] sample_cnt, overflow_cnt,
    input  wire [FIFO_LEVEL_WIDTH-1:0] fifo_level
);
```

`soft_reset` — активно-высокий уровень на время растяжки (`SOFT_RESET_CYCLES` тактов после W1-записи в `CTRL[1]`); `la_core.v` должен объединить его с `aresetn` в общий внутренний `rst_n` (§3): `internal_rst_n = aresetn & ~soft_reset`. Сами регистровые значения (`CTRL.enable` и т.д.) при `soft_reset` не сбрасываются — сбрасывается только датапайп через объединённый `rst_n`.

| Offset | Имя | R/W | Описание |
|---|---|---|---|
| 0x00 | CTRL | RW | [0] enable (уровень, старт по фронту), [1] soft_reset (W1, самосбрасывается, читается 0; держит сброс ≥16 тактов), [2] single_shot, [3] test_pattern_en |
| 0x04 | STATUS | RO | [0] running, [1] fifo_overflow (sticky, сброс при старте; **диагностический** — при исправной работе не должен взводиться, см. §4.1/§4.2), [2] triggered, [3] done |
| 0x08 | SAMPLE_DIV | RW | [15:0] делитель: f_s = f_clk / (DIV + 1) |
| 0x0C | NUM_SAMPLES | RW | Сэмплов в single-shot (32 бит) |
| 0x10 | TRIGGER_CFG | RW | [1:0] mode (0 disabled, 1 rising, 2 falling, 3 pattern), [7:2] channel. Пока триггер не реализован — регистр есть, логика игнорирует |
| 0x14 | TRIGGER_VALUE | RW | Значение паттерна |
| 0x18 | TRIGGER_MASK | RW | Какие каналы сравнивать |
| 0x1C | OVERFLOW_CNT | RO | **Диагностический** счётчик protocol-violation переполнений FIFO (см. §4.2 п.1); при исправной работе всегда 0, т.к. sampler гарантирует нулевую потерю сэмплов (full holdoff, §4.1) |
| 0x20 | SAMPLE_CNT | RO | Реально захваченные сэмплы |
| 0x24 | FIFO_LEVEL | RO | `wr_data_count` CDC-FIFO (уровень основного буфера ПО читает из `RDFO` AXI4-Stream FIFO) |
| 0x28 | PKT_LEN | RW | Слов в TLAST-пакете; 0 = только конец захвата. ≤ RX_DEPTH − 4 |
| 0x2C | HW_CONFIG | RO | [7:0] NUM_CHANNELS, [15:8] SAMPLES_PER_WORD, [20:16] log2(RX_DEPTH) — для ПО |
| 0x3C | ID | RO | `0x4C41_0001` ("LA", версия 1) — проверка, что ПО видит нужный bitstream |

Опционально: выход `irq_done` (фронт `STATUS.done`) → `IRQ_F2P[1]`.

### 5.3. AXI4-Stream FIFO IP

Инстанцируется в Block Design TCL-скриптом (§6.2), конфигурация — §2.3.

### 5.4. Триггер (после рабочего тракта)

Режимы `DISABLED / RISING / FALLING / PATTERN` по `TRIGGER_CFG`. До срабатывания данные не передаются. Pre-trigger буфер — отдельная задача: варианты (кольцевой буфер в BRAM перед FIFO либо удержание уровня CDC-FIFO) обсудить с пользователем перед реализацией.

---

## 6. Интеграция

### 6.1. `la_core.v` — RTL-обёртка для Block Design — ✅ реализовано

Один модуль, содержащий `ctrl_regs` + `sampler` (+ capture control) + `fifo_wrapper` + `axis_tlast_gen`. Наружу:

- `s_axi_*` — AXI4-Lite slave (ctrl_regs);
- `m_axis_tdata/tvalid/tready/tlast` — к AXI4-Stream FIFO;
- `probe_in[NUM_CHANNELS-1:0]` — внешний порт;
- `aclk`, `aresetn`, (позже `clk_sample`); опционально `irq_done`.

Требования — подтверждены на 2023.2:
- Файл верхнего уровня module reference — **`.v` (Verilog)** (вложенные `.sv` — можно, работает без проблем).
- `X_INTERFACE_INFO` / `X_INTERFACE_PARAMETER` на портах (`ACLK`/`ARESETN`/`S_AXI`/`M_AXIS`) — BD корректно инферит интерфейсы прямо из атрибутов module reference (без пакетирования в IP): `create_bd_cell -type module -reference la_core` в `create_bd.tcl` подхватил `S_AXI` (aximm), `M_AXIS` (axis), `ACLK`/`ARESETN` автоматически (лог: `Inferred bus interface ...`).
- **Внутренний reset:** `ctrl_regs` работает на чистом `aresetn` (не на объединённом), остальные модули (`capture_ctrl`/`sampler`/`fifo_wrapper`/`axis_tlast_gen`) — на `internal_rst_n = aresetn & ~soft_reset`. Иначе `CTRL.soft_reset` сбрасывал бы сам себя мгновенно (свой же счётчик растяжки лежит в `ctrl_regs`).
- `clk_sample == aclk` (v1, §3): `fifo_wrapper`'s `wr_clk`/`rd_clk` оба заведены на `aclk` — реальный `xpm_fifo_async`, задел на будущий отдельный `clk_sample` не тронут.
- `irq_done` — импульс на фронт `STATUS.done`, генерируется прямо в `la_core.v`.
- Testbench `tb_la_core.sv`: реальные AXI4-Lite транзакции (не моки) — читает `ID`, программирует `SAMPLE_DIV`/`NUM_SAMPLES`/`PKT_LEN`, запускает single-shot с `test_pattern_en`, проверяет данные+TLAST на выходе `m_axis_*`, `SAMPLE_CNT`, `irq_done`, снятие `done` после сброса `enable`. PASS.

### 6.2. `scripts/create_bd.tcl` — ✅ выполнено

Переиспользован и расширен уже существовавший `analyzer.bd` (был пустым PS7-скелетом), по решению пользователя — не пересоздавался с нуля.

1. **DDR/MIO PS7 — сознательно не настроены** (решение пользователя, 2026-09-24: нет board-файла MicroPhase Z7-Lite и готового preset'а под рукой, гадать DDR-тайминги по схеме — риск не завестись в железе). Настроено только: `FCLK_CLK0 = 100 МГц`, `PCW_USE_M_AXI_GP0=1`, `PCW_USE_FABRIC_INTERRUPT=1`, `PCW_IRQ_F2P_INTR=1`. **Важно для реальной прошивки:** PS7 в таком виде не готов к имплементации/биту — DDR нужно донастроить, прежде чем переходить к Этапу 5 на этом топе. HP0 в v1 не нужен, не трогали.
   - Отдельная ловушка, на которую наткнулись: помимо `FCLK_CLK0` (выход PS7) нужно ещё явно завести `M_AXI_GP0_ACLK` (вход PS7 для тактирования самого master-интерфейса) от того же `FCLK_CLK0` — иначе `validate_bd_design` ругается на неподключённый clock pin.
2. `proc_sys_reset` на `FCLK_CLK0`/`FCLK_RESET0_N` → `peripheral_aresetn`.
3. `axi_smartconnect` (`NUM_SI=1, NUM_MI=2`): GP0 → `la_core_0/S_AXI` + `axi_fifo_mm_s_0/S_AXI`. (Замечание Vivado: SmartConnect в Low-Area Mode не поддерживает WRAP burst — не проблема, весь трафик здесь AXI4-Lite без burst.)
4. `la_core_0/M_AXIS` → `axi_fifo_mm_s_0/AXI_STR_RXD`. `axi_fifo_mm_s` сконфигурирован по §2.3: `C_S_AXI_PROTOCOL=AXI4LITE`, `C_USE_TX_DATA=0`, `C_USE_TX_CTRL=0`, `C_USE_RX_CUT_THROUGH=false` (уже default), **`C_RX_FIFO_DEPTH=65536`** (64K слов, подтверждено пользователем — "ресурсы позволяют" — вместо 32K из исходного дефолта ТЗ).
5. `probe_in[7:0]` → внешний порт `create_bd_port`. Прерывания: `{axi_fifo_mm_s.interrupt, la_core.irq_done}` → `xlconcat` (2 входа) → `IRQ_F2P`.
6. Адреса назначены `assign_bd_address`, выведены в `scripts/address_map.txt`:
   - `la_core_0` (ctrl_regs, AXI4-Lite): **0x4000_0000**, диапазон 4K (реально используется 64 байта, округлено до минимальной гранулярности адресного пространства).
   - `axi_fifo_mm_s_0`: **0x43C0_0000**, диапазон 64K.
7. System ILA — не добавлен (опция скрипта, по умолчанию выключена; можно добавить отдельным флагом позже при отладке в железе).
8. `validate_bd_design` — **без ошибок**. `make_wrapper -top`, `save_bd_design` — сделано, `analyzer_wrapper.v` пересобран под новый BD.

### 6.3. Constraints — ✅ сделано

- `constraints/analyzer_bd.xdc` — новый файл для BD-топа (`analyzer_wrapper`): только `probe_in[7:0]` (те же LOC/IOSTANDARD, что и в `z7lite.xdc`) + `set_false_path -from [get_ports {probe_in[*]}]`.
- `constraints/z7lite.xdc` остался как есть — используется только `sampler_hw_test_top` (там же `clk_50m`/`rst_btn_n`/LED). У `analyzer_wrapper` таких портов нет, поэтому пины `clk_50m`/`rst_btn_n`/LED сознательно не попали в `analyzer_bd.xdc`, чтобы не триггерить critical warning "port does not exist".
- CDC-констрейны для `xpm_fifo_async` — не добавляли, генерирует сам XPM, как и предписано.
- `probe_sync_ff1` в `sampler.v` помечен `(* ASYNC_REG = "TRUE" *)` прямо в RTL (не через XDC path-match — надёжнее относительно иерархии инстанцирования внутри BD). Чисто synthesis/implementation атрибут, поведение в симуляции не меняет — регрессия перепрогнана, все 5 testbench зелёные.
- **Ещё не сделано:** `constrs_1` в проекте всё ещё содержит только `z7lite.xdc`, и активный `TOP` — `sampler_hw_test_top` (по договорённости для симуляции на Этапах 2-3). Переключение на `analyzer_wrapper` + добавление `analyzer_bd.xdc` в constrs_1 — при переходе к Этапу 5.

---

## 7. План работ

### Этап 1: Sampler — ✅ сделан
- [x] `sampler.v` (sync + divider + packer + AXIS)
- [x] `sampler_hw_test_top.v` + ILA
- [ ] Проверить наличие `tb/tb_sampler`; если нет — написать

### Этап 2: FIFO, TLAST, capture control — ✅ завершён
- [x] `fifo_wrapper.sv`
- [x] `axis_tlast_gen.sv`
- [x] Доработки по §4.1–4.3 (сброс `samp_idx`, test pattern, TLAST через CDC, `wr_rst_busy`, `clear`). **Skid/overrun из исходного §4.1 п.1 не делали** — по решению пользователя (2026-09-24) приоритет отдан нулевой потере сэмплов (full holdoff), см. §4.1.
- [x] Capture control (§5.1) — `rtl/capture_ctrl.sv`, отдельный модуль. Заодно пришлось поменять приоритет веток в `sampler.v` (`flush` теперь проверяется раньше idle-сброса) — иначе одновременное снятие `enable`+`flush` от `capture_ctrl` стирало недописанное слово до того, как оно успевало выйти.
- [x] Testbench цепочки sampler → fifo_wrapper → axis_tlast_gen (xsim, т.к. XPM) — `tb_datapath.sv`, уже существовал на диске, был доработан по ходу: (a) между фазами теста добавлен явный `enable<=0`/`enable<=1` — без него, при постоянно поднятом `enable` и `clk_div=0`, sampler в full-holdoff режиме сэмплирует бесконечно и golden-очередь никогда не пустеет (`wait(...==0)` висел до таймаута); (b) добавлена `discard_partial_word()` в golden-модели — sampler отбрасывает недописанное слово при остановке захвата без `capture_ctrl` в петле (§4.1 п.2), golden-модель должна делать то же самое, иначе съезжает выравнивание упаковки на следующем захвате.
- [x] Testbench `capture_ctrl` + `sampler` (интеграционный, реальные модули) — `tb_capture_ctrl.sv`: single-shot (выровненный/невыровненный по словам `NUM_SAMPLES`), continuous со stop посреди слова, `clear`, диагностика `fifo_overflow`.
- Все три testbench (`tb_sampler`, `tb_datapath`, `tb_capture_ctrl`) зелёные в одном прогоне: `scripts/logs/sim_regression_final.log`.

### Этап 3: Control Registers — ✅ завершён
- [x] `rtl/ctrl_regs.sv` — написан вручную (не IP), AXI4-Lite, 32-бит, адресное пространство 0x00–0x3C. AW/W принимаются независимо (одна незавершённая запись за раз: `AWREADY` только когда нет ни висящего `WREADY`, ни неподтверждённого `BVALID`); `BRESP`/`RRESP` всегда OKAY; неотображённые адреса читаются как 0, запись туда/в RO игнорируется; частичная запись учитывает `WSTRB` по байтам.
- [x] Testbench `tb_ctrl_regs.sv`: AW/W в разных тактах (в обоих порядках очерёдности), round-trip всех RW-регистров, `WSTRB`-частичная запись, `CTRL.soft_reset` (W1, самосбрасывается, растягивает `soft_reset` ровно на `SOFT_RESET_CYCLES` тактов — измерено напрямую по сигналу, не по количеству тактов внутри testbench-задачи записи, иначе накладные расходы B-хэндшейка тестовой задачи искажают счёт), `STATUS` RO (запись игнорируется), `HW_CONFIG`/`ID` константы. PASS.
- Итоговая регрессия по всем четырём testbench (`tb_sampler`, `tb_datapath`, `tb_capture_ctrl`, `tb_ctrl_regs`) в одном прогоне зелёная: `scripts/logs/sim_regression_ctrl_regs2.log`.

### Этап 4: Core + Block Design — ✅ завершён
- [x] `rtl/la_core.v` + `tb_la_core.sv` (сквозной интеграционный тест через реальный AXI4-Lite) — PASS
- [x] `scripts/create_bd.tcl` (PS7 + proc_sys_reset + la_core + axi_fifo_mm_s + smartconnect + xlconcat) — `validate_bd_design` без ошибок, wrapper пересобран, адреса в `scripts/address_map.txt`
- [x] Constraints для BD-топа — `constraints/analyzer_bd.xdc` (`probe_in` + `set_false_path`)
- **Открыто:** PS7 DDR/MIO не настроены (решение пользователя) — топ проекта всё ещё `sampler_hw_test_top`, `analyzer_wrapper` не переключён и не готов к реальной имплементации/прошивке, пока не будет решён вопрос DDR.

### Этап 5: Синтез и имплементация — ✅ завершён
- [x] Top переключён на `analyzer_wrapper`, `constraints/analyzer_bd.xdc` включён (`z7lite.xdc` отключён на время). `scripts/stage5_switch_top_synth.tcl`, `scripts/stage5_impl.tcl`.
- [x] Синтез (`synth_1`): 0 errors, 0 critical warnings во всех ячейках (сам wrapper + `la_core`, `axi_fifo_mm_s`, `axi_smartconnect`, `proc_sys_reset`, `processing_system7`, каждая — в своём OOC-прогоне). `la_core` сам по себе: 527 LUT / 693 рег. / 1 BRAM36 — совсем немного.
- [x] Имплементация (`impl_1`): `route_design Complete!`, 0 unrouted/partially routed цепей. **Timing signoff: WNS=0.380нс, TNS=0, WHS=0.064нс, THS=0 — "All user specified timing constraints are met"**. DRC: 1 warning (RTSTAT-10, "no routable loads" на внутренних неиспользуемых reset-pipe цепях `axi_smartconnect` — стандартный безобидный артефакт этого IP).
- **Итоговая utilization (после place, `xc7z020`):** LUT 10186/53200 (19.15%, из них 7170 — LUT-as-Distributed-RAM), регистры 6836/106400 (6.42%), **BRAM36 67/140 (47.86%)** — заметно лучше, чем показывала пред-оптимизационная оценка на этапе синтеза отдельных ячеек (там `axi_fifo_mm_s` в одиночку показывал ~106 BRAM36 — после `opt_design`/place итоговая цифra намного компактнее). IOB 8/125 (ровно `probe_in[7:0]`), IOPAD 130/130 (100% — это фиксированные PS7-пэды DDR/FIXED_IO/MIO, не конкурентный с PL ресурс).
- [x] `write_bitstream` — успешно (`logic_analyzer.runs/impl_1/analyzer_wrapper.bit`, 0 errors, 1 warning — тот же RTSTAT-10). Экспортирован `.xsa` (`write_hw_platform -fixed -include_bit`) в `logic_analyzer.runs/analyzer.xsa` — для Vitis bare-metal (§0, подтверждено пользователем).

### Этап 6: Проверка в железе — минимальный тест ✅ пройден
- [x] Прошивка через JTAG — MicroPhase Z7-Lite, обнаружена как `Digilent`-совместимый JTAG (`arm_dap_0` + `xc7z020_1`), `program_hw_devices` — успешно.
- [x] Инициализация PS без FSBL: XSCT, `ps7_init`/`ps7_post_config` (сгенерированы из актуального BD с DDR-конфигурацией пользователя) — без ошибок. `mrd`/`mwr` к PL-адресам потребовали `configparams force-mem-access 1` (иначе XSCT блокирует доступ к адресам, не описанным в загруженном `.xsa`/software-проекте).
- [x] **Минимальный тест пройден полностью и с первого раза:** `ID` = `0x4C41_0001` (0x4000003C); single-shot захват (`test_pattern_en=1`, `NUM_SAMPLES=16`, `PKT_LEN=4`) → `STATUS.done` за 1 опрос, `SAMPLE_CNT=16`, `OVERFLOW_CNT=0`, `RDFO=4`, `RLR=0x10`; данные из `RDFD` (`0x03020100 07060504 0B0A0908 0F0E0D0C`) **побитово совпадают** с предсказанием `tb_la_core.sv`. Логи: `scripts/logs/xsct_bringup4.log`, `scripts/logs/xsct_capture_test.log`.
- [x] Bare-metal приложение (Vitis, прямой доступ через `Xil_In32`/`Xil_Out32`, без `XLlFifo`-драйвера) — `sw/la_platform` (платформа) + `sw/la_baremetal_test` (приложение), созданы через `vitis -s` (Python API Vitis 2023.2). Скомпилированный ELF загружен по JTAG и выполнен самостоятельно на ARM Cortex-A9 — вывод по UART (`/dev/ttyUSB1`, 115200): **"*** ALL TESTS PASSED ***"**, все проверки (ID, single-shot захват с `test_pattern_en`, данные через `axi_fifo_mm_s`) совпали с ожиданием. `XPAR_LA_CORE_0_BASEADDR`/`XPAR_AXI_FIFO_MM_S_0_BASEADDR` в `xparameters.h` подхватились автоматически, несмотря на то что `la_core` — не пакетированный IP, а голый module reference.
- [ ] Реальные сигналы на `probe_in` (пока проверено только `test_pattern_en`, не физические пробники)
- [ ] Linux-драйвер (`axis-fifo`) — отложено, пользователь пока на bare-metal

### Этап 7 (позже)
- [ ] Триггер (§5.4)
- [ ] Отдельный `clk_sample` от MMCM + CDC управления
- [ ] Переход на AXI DMA → HP0 (§2.2)

---

## 8. Правила для Claude Code

1. **Не писать с нуля** async FIFO, DMA, AXI4-Stream FIFO — только XPM / Xilinx IP, инстанцирование через TCL.
2. **Стиль RTL — как в существующих модулях:** синтаксис Verilog-2001 даже в `.sv` (`wire`/`reg`, `always @(posedge clk)`), синхронный активный низкий `rst_n`, AXI-Stream имена `s_axis_*` / `m_axis_*`, `timescale 1ns/1ps`, шапка-комментарий с назначением модуля. Это сохраняет совместимость с iverilog для модулей без XPM.
3. **Не менять поведение написанных модулей без testbench:** сначала tb, фиксирующий текущее поведение, затем правка, затем регрессия.
4. **AXI-Stream контракт:** TDATA/TLAST стабильны, пока `TVALID && !TREADY`; `TVALID` не зависит комбинационно от `TREADY`.
5. **CDC — только через XPM** (`xpm_fifo_async`, `xpm_cdc_*`), никаких самописных синхронизаторов для многобитных шин.
6. **Порядок упаковки сэмплов и карта регистров — контракт с ПО.** Любое изменение — обновить этот документ.
7. Vivado CLI: `vivado -mode batch -source <script>.tcl`; логи сохранять в `scripts/logs/`.
8. Спрашивать пользователя, а не угадывать: путь к `.xpr`, ОС на PS (bare-metal или Linux), глубину RX FIFO, был ли sampler проверен в железе и с каким результатом.

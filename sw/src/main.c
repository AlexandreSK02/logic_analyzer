/*
 * Minimal bare-metal bring-up test for the logic_analyzer PL (spec Этап 6).
 * No FSBL/OS beyond `standalone` -- direct register access via Xil_In32/
 * Xil_Out32, mirroring what was first verified by hand through XSCT
 * (scripts/xsct_capture_test.tcl in the Vivado project).
 *
 * Runs a single-shot capture with the sampler's internal test pattern
 * (no probe_in wiring needed), reads the result back through
 * axi_fifo_mm_s's AXI4-Lite register interface, and checks it against the
 * known packing order (spec §4.1: sample 0, the earliest, in the low bits).
 */

#include <stdint.h>
#include "xil_io.h"
#include "xil_printf.h"
#include "xparameters.h"

/* ---- ctrl_regs (la_core), spec §5.2 ---- */
#define CTRL_BASE        XPAR_LA_CORE_0_BASEADDR
#define REG_CTRL         (CTRL_BASE + 0x00)
#define REG_STATUS       (CTRL_BASE + 0x04)
#define REG_SAMPLE_DIV   (CTRL_BASE + 0x08)
#define REG_NUM_SAMPLES  (CTRL_BASE + 0x0C)
#define REG_OVERFLOW_CNT (CTRL_BASE + 0x1C)
#define REG_SAMPLE_CNT   (CTRL_BASE + 0x20)
#define REG_PKT_LEN      (CTRL_BASE + 0x28)
#define REG_HW_CONFIG    (CTRL_BASE + 0x2C)
#define REG_ID           (CTRL_BASE + 0x3C)

#define CTRL_ENABLE          (1u << 0)
#define CTRL_SOFT_RESET      (1u << 1)
#define CTRL_SINGLE_SHOT     (1u << 2)
#define CTRL_TEST_PATTERN_EN (1u << 3)

#define STATUS_RUNNING       (1u << 0)
#define STATUS_FIFO_OVERFLOW (1u << 1)
#define STATUS_TRIGGERED     (1u << 2)
#define STATUS_DONE          (1u << 3)

#define ID_EXPECTED 0x4C410001u

/* ---- axi_fifo_mm_s, AXI4-Lite register map (PG080) ---- */
#define FIFO_BASE  XPAR_AXI_FIFO_MM_S_0_BASEADDR
#define FIFO_RDFR  (FIFO_BASE + 0x18) /* Receive Data FIFO Reset */
#define FIFO_RDFO  (FIFO_BASE + 0x1C) /* Receive Data FIFO Occupancy (words) */
#define FIFO_RDFD  (FIFO_BASE + 0x20) /* Receive Data FIFO Data port */
#define FIFO_RLR   (FIFO_BASE + 0x24) /* Receive Length Register (bytes) */

#define NUM_SAMPLES_TEST 16u
#define PKT_LEN_TEST     4u
#define POLL_TRIES_MAX   100000u

int main(void)
{
    xil_printf("\r\n=== logic_analyzer bare-metal bring-up test ===\r\n");

    uint32_t id = Xil_In32(REG_ID);
    xil_printf("ID = 0x%08x (expected 0x%08x) -- %s\r\n",
               id, ID_EXPECTED, (id == ID_EXPECTED) ? "OK" : "MISMATCH");
    if (id != ID_EXPECTED) {
        xil_printf("*** ABORT: ID mismatch, AXI4-Lite path to ctrl_regs is not working ***\r\n");
        return -1;
    }

    uint32_t hw_config = Xil_In32(REG_HW_CONFIG);
    xil_printf("HW_CONFIG = 0x%08x (NUM_CHANNELS=%d, SAMPLES_PER_WORD=%d, log2(RX_DEPTH)=%d)\r\n",
               hw_config, hw_config & 0xFF, (hw_config >> 8) & 0xFF, (hw_config >> 16) & 0x1F);

    /* Program a word-aligned single-shot test-pattern capture. */
    xil_printf("\r\nProgramming single-shot test-pattern capture: NUM_SAMPLES=%d, PKT_LEN=%d\r\n",
               NUM_SAMPLES_TEST, PKT_LEN_TEST);
    Xil_Out32(REG_SAMPLE_DIV,  0);
    Xil_Out32(REG_NUM_SAMPLES, NUM_SAMPLES_TEST);
    Xil_Out32(REG_PKT_LEN,     PKT_LEN_TEST);
    Xil_Out32(REG_CTRL, CTRL_ENABLE | CTRL_SINGLE_SHOT | CTRL_TEST_PATTERN_EN);

    uint32_t status = 0;
    uint32_t tries = 0;
    while (!(status & STATUS_DONE) && tries < POLL_TRIES_MAX) {
        status = Xil_In32(REG_STATUS);
        tries++;
    }

    if (!(status & STATUS_DONE)) {
        xil_printf("*** FAIL: STATUS.done never set after %d polls (STATUS=0x%08x) ***\r\n",
                   tries, status);
        return -1;
    }
    xil_printf("STATUS.done set after %d poll(s), STATUS=0x%08x\r\n", tries, status);

    uint32_t sample_cnt   = Xil_In32(REG_SAMPLE_CNT);
    uint32_t overflow_cnt = Xil_In32(REG_OVERFLOW_CNT);
    xil_printf("SAMPLE_CNT=%d (expected %d), OVERFLOW_CNT=%d (expected 0)\r\n",
               sample_cnt, NUM_SAMPLES_TEST, overflow_cnt);

    uint32_t rdfo = Xil_In32(FIFO_RDFO);
    uint32_t rlr  = Xil_In32(FIFO_RLR);
    uint32_t nwords = (rlr & 0x7FFFFF) / 4;
    xil_printf("RDFO=%d words, RLR=0x%08x (%d words)\r\n", rdfo, rlr, nwords);

    int errors = 0;
    if (sample_cnt != NUM_SAMPLES_TEST) errors++;
    if (overflow_cnt != 0) errors++;
    if (nwords != PKT_LEN_TEST) errors++;

    for (uint32_t i = 0; i < nwords; i++) {
        uint32_t word = Xil_In32(FIFO_RDFD);
        /* test pattern: sample n = n (free-running counter), packed with
         * sample 0 (earliest) in the low byte -- spec §4.1 */
        uint32_t expected = 0;
        for (int s = 0; s < 4; s++) {
            expected |= ((4 * i + s) & 0xFF) << (8 * s);
        }
        int ok = (word == expected);
        if (!ok) errors++;
        xil_printf("  word %d = 0x%08x  expected 0x%08x  %s\r\n",
                   i, word, expected, ok ? "OK" : "MISMATCH");
    }

    /* Software acknowledges done by lowering CTRL.enable (spec §5.1). */
    Xil_Out32(REG_CTRL, 0);
    status = Xil_In32(REG_STATUS);
    xil_printf("\r\nSTATUS after lowering enable = 0x%08x (expect 0)\r\n", status);
    if (status != 0) errors++;

    if (errors == 0) {
        xil_printf("\r\n*** ALL TESTS PASSED ***\r\n");
    } else {
        xil_printf("\r\n*** TESTS FAILED: %d error(s) ***\r\n", errors);
    }

    return errors;
}

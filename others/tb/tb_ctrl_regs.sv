`timescale 1ns / 1ps
//
// Self-checking testbench for ctrl_regs.sv (AXI4-Lite slave). Verifies:
//   1. AW/W accepted independently, in either arrival order (spec §5.2)
//   2. RW registers round-trip (SAMPLE_DIV, NUM_SAMPLES, TRIGGER_*, PKT_LEN)
//   3. Byte-strobe-aware partial writes
//   4. CTRL.soft_reset: W1, self-clearing, stretches `soft_reset` for
//      SOFT_RESET_CYCLES, always reads back 0
//   5. STATUS is RO (writes ignored), reflects live datapath inputs
//   6. Unmapped addresses read 0, writes to RO/unmapped addresses ignored
//   7. HW_CONFIG / ID constants
//   8. BRESP/RRESP always OKAY
//
module tb_ctrl_regs;

    localparam CLK_PERIOD      = 10; // 100 MHz
    localparam SOFT_RESET_CYCLES = 16;

    logic clk = 0;
    always #(CLK_PERIOD/2) clk = ~clk;
    logic rst_n;

    logic [5:0]  s_axi_awaddr;
    logic [2:0]  s_axi_awprot;
    logic        s_axi_awvalid;
    wire         s_axi_awready;

    logic [31:0] s_axi_wdata;
    logic [3:0]  s_axi_wstrb;
    logic        s_axi_wvalid;
    wire         s_axi_wready;

    wire  [1:0]  s_axi_bresp;
    wire         s_axi_bvalid;
    logic        s_axi_bready;

    logic [5:0]  s_axi_araddr;
    logic [2:0]  s_axi_arprot;
    logic        s_axi_arvalid;
    wire         s_axi_arready;

    wire  [31:0] s_axi_rdata;
    wire  [1:0]  s_axi_rresp;
    wire         s_axi_rvalid;
    logic        s_axi_rready;

    wire         ctrl_enable, ctrl_single_shot, ctrl_test_pattern_en, soft_reset;
    wire  [15:0] sample_div;
    wire  [31:0] num_samples;
    wire  [1:0]  trigger_mode;
    wire  [5:0]  trigger_channel;
    wire  [31:0] trigger_value, trigger_mask, pkt_len;

    logic        status_running, status_done, status_fifo_overflow, status_triggered;
    logic [31:0] sample_cnt, overflow_cnt;
    logic [15:0] fifo_level;

    int unsigned error_count = 0;

    ctrl_regs #(
        .C_S_AXI_ADDR_WIDTH (6),
        .C_S_AXI_DATA_WIDTH (32),
        .NUM_CHANNELS       (8),
        .SAMPLES_PER_WORD   (4),
        .RX_DEPTH_LOG2      (15),
        .FIFO_LEVEL_WIDTH   (16),
        .SOFT_RESET_CYCLES  (SOFT_RESET_CYCLES)
    ) dut (
        .clk    (clk),
        .rst_n  (rst_n),

        .s_axi_awaddr  (s_axi_awaddr),
        .s_axi_awprot  (s_axi_awprot),
        .s_axi_awvalid (s_axi_awvalid),
        .s_axi_awready (s_axi_awready),
        .s_axi_wdata   (s_axi_wdata),
        .s_axi_wstrb   (s_axi_wstrb),
        .s_axi_wvalid  (s_axi_wvalid),
        .s_axi_wready  (s_axi_wready),
        .s_axi_bresp   (s_axi_bresp),
        .s_axi_bvalid  (s_axi_bvalid),
        .s_axi_bready  (s_axi_bready),
        .s_axi_araddr  (s_axi_araddr),
        .s_axi_arprot  (s_axi_arprot),
        .s_axi_arvalid (s_axi_arvalid),
        .s_axi_arready (s_axi_arready),
        .s_axi_rdata   (s_axi_rdata),
        .s_axi_rresp   (s_axi_rresp),
        .s_axi_rvalid  (s_axi_rvalid),
        .s_axi_rready  (s_axi_rready),

        .ctrl_enable          (ctrl_enable),
        .ctrl_single_shot     (ctrl_single_shot),
        .ctrl_test_pattern_en (ctrl_test_pattern_en),
        .soft_reset           (soft_reset),
        .sample_div           (sample_div),
        .num_samples          (num_samples),
        .trigger_mode         (trigger_mode),
        .trigger_channel      (trigger_channel),
        .trigger_value        (trigger_value),
        .trigger_mask         (trigger_mask),
        .pkt_len              (pkt_len),

        .status_running       (status_running),
        .status_done          (status_done),
        .status_fifo_overflow (status_fifo_overflow),
        .status_triggered     (status_triggered),
        .sample_cnt           (sample_cnt),
        .overflow_cnt         (overflow_cnt),
        .fifo_level           (fifo_level)
    );

    // ---------------------------------------------------------------
    // AXI4-Lite BFM tasks. aw_delay/w_delay (in clk cycles, from task
    // entry) let a caller put AW and W on entirely different cycles, in
    // either order -- exercising the independent-channel requirement.
    // ---------------------------------------------------------------
    task automatic axi_write(input [5:0] addr, input [31:0] data, input [3:0] strb,
                              input int aw_delay = 0, input int w_delay = 0);
        fork
            begin
                repeat (aw_delay) @(posedge clk);
                s_axi_awaddr  <= addr;
                s_axi_awprot  <= 3'b000;
                s_axi_awvalid <= 1'b1;
                @(posedge clk);
                while (!s_axi_awready) @(posedge clk);
                s_axi_awvalid <= 1'b0;
            end
            begin
                repeat (w_delay) @(posedge clk);
                s_axi_wdata  <= data;
                s_axi_wstrb  <= strb;
                s_axi_wvalid <= 1'b1;
                @(posedge clk);
                while (!s_axi_wready) @(posedge clk);
                s_axi_wvalid <= 1'b0;
            end
        join
        s_axi_bready <= 1'b1;
        @(posedge clk);
        while (!s_axi_bvalid) @(posedge clk);
        if (s_axi_bresp !== 2'b00) begin
            $error("[BRESP] addr=0x%02h bresp=%0d, expected OKAY @%0t", {addr,2'b00}, s_axi_bresp, $time);
            error_count++;
        end
        @(posedge clk);
        s_axi_bready <= 1'b0;
    endtask

    task automatic axi_read(input [5:0] addr, output [31:0] data);
        s_axi_araddr  <= addr;
        s_axi_arprot  <= 3'b000;
        s_axi_arvalid <= 1'b1;
        @(posedge clk);
        while (!s_axi_arready) @(posedge clk);
        s_axi_arvalid <= 1'b0;
        s_axi_rready  <= 1'b1;
        @(posedge clk);
        while (!s_axi_rvalid) @(posedge clk);
        data = s_axi_rdata;
        if (s_axi_rresp !== 2'b00) begin
            $error("[RRESP] addr=0x%02h rresp=%0d, expected OKAY @%0t", {addr,2'b00}, s_axi_rresp, $time);
            error_count++;
        end
        @(posedge clk);
        s_axi_rready <= 1'b0;
    endtask

    task automatic check_eq32(string what, logic [31:0] got, logic [31:0] exp);
        if (got !== exp) begin
            $error("[CHECK] %s: got=0x%08h expected=0x%08h @%0t", what, got, exp, $time);
            error_count++;
        end
    endtask

    task automatic check_reg(string what, logic [5:0] addr, logic [31:0] exp);
        logic [31:0] got;
        axi_read(addr, got);
        check_eq32(what, got, exp);
    endtask

    // Measures soft_reset's assertion length in clk cycles directly off the
    // signal itself, independent of how many extra cycles the AXI B-channel
    // handshake around the triggering write happens to take.
    int soft_reset_duration = -1;
    always @(posedge clk) begin
        if (rst_n) begin
            if (soft_reset)
                soft_reset_duration <= (soft_reset_duration < 0) ? 1 : soft_reset_duration + 1;
        end
    end

    // ---------------------------------------------------------------
    // Stimulus
    // ---------------------------------------------------------------
    logic [31:0] rd;

    initial begin
        rst_n            <= 0;
        s_axi_awvalid    <= 0;
        s_axi_wvalid     <= 0;
        s_axi_bready     <= 0;
        s_axi_arvalid    <= 0;
        s_axi_rready     <= 0;
        status_running   <= 0;
        status_done      <= 0;
        status_fifo_overflow <= 0;
        status_triggered <= 0;
        sample_cnt       <= 0;
        overflow_cnt      <= 0;
        fifo_level        <= 0;

        repeat (5) @(posedge clk);
        rst_n <= 1;
        @(posedge clk);

        // ---- Test 1: CTRL RW bits + soft_reset ignored on read/store ----
        $display("=== TEST 1: CTRL (enable/single_shot/test_pattern_en), soft_reset excluded from readback ===");
        axi_write(6'h00, 32'h0000_000D, 4'hF, 0, 0); // bits: enable=1,single_shot=1(bit2),test_pattern_en=1(bit3) => 0b1101
        check_eq32("ctrl_enable",          ctrl_enable,          1);
        check_eq32("ctrl_single_shot",     ctrl_single_shot,     1);
        check_eq32("ctrl_test_pattern_en", ctrl_test_pattern_en, 1);
        check_reg("CTRL readback", 6'h00, 32'h0000_000D);
        check_eq32("soft_reset inactive", soft_reset, 0);

        // ---- Test 2: soft_reset W1, self-clearing, stretches, reads 0 ----
        $display("=== TEST 2: CTRL.soft_reset (W1, self-clearing, %0d-cycle stretch) ===", SOFT_RESET_CYCLES);
        soft_reset_duration = -1;
        axi_write(6'h00, 32'h0000_000F, 4'hF, 0, 0); // same bits + soft_reset(bit1)=1
        // wait for it to finish stretching (the monitor above times the
        // exact assertion length off the signal itself, so this is immune
        // to however many extra cycles axi_write()'s own B-channel
        // handshake took before returning here)
        while (soft_reset) @(posedge clk);
        @(posedge clk);
        check_eq32("soft_reset stretch length", soft_reset_duration, SOFT_RESET_CYCLES);
        check_eq32("soft_reset self-cleared", soft_reset, 0);
        check_reg("CTRL bit1 always reads 0", 6'h00, 32'h0000_000D); // enable/single_shot/test_pattern_en unaffected

        axi_write(6'h00, 32'h0, 4'hF, 0, 0); // clear back to idle for later tests
        @(posedge clk);

        // ---- Test 3: STATUS is RO, reflects live inputs, write ignored ----
        $display("=== TEST 3: STATUS (RO) ===");
        status_running       <= 1;
        status_done          <= 0;
        status_fifo_overflow <= 1;
        status_triggered     <= 0;
        @(posedge clk);
        check_reg("STATUS running+overflow", 6'h04, 32'h0000_0003); // bit0=running,bit1=fifo_overflow
        axi_write(6'h04, 32'hFFFF_FFFF, 4'hF, 0, 0); // write attempt, must be ignored
        check_reg("STATUS write ignored", 6'h04, 32'h0000_0003);
        status_running       <= 0;
        status_fifo_overflow <= 0;
        status_done          <= 1;
        @(posedge clk);
        check_reg("STATUS done", 6'h04, 32'h0000_0008);
        status_done <= 0;
        @(posedge clk);

        // ---- Test 4: RW round-trip registers ----
        $display("=== TEST 4: SAMPLE_DIV / NUM_SAMPLES / TRIGGER_* / PKT_LEN round-trip ===");
        axi_write(6'h08, 32'h0000_1234, 4'hF, 0, 0);
        check_eq32("sample_div", sample_div, 16'h1234);
        check_reg("SAMPLE_DIV readback", 6'h08, 32'h0000_1234);

        axi_write(6'h0C, 32'h0001_0000, 4'hF, 0, 0);
        check_eq32("num_samples", num_samples, 32'h0001_0000);
        check_reg("NUM_SAMPLES readback", 6'h0C, 32'h0001_0000);

        axi_write(6'h10, 32'h0000_00A5, 4'hF, 0, 0); // mode=01, channel=6'b101001
        check_eq32("trigger_mode",    trigger_mode,    2'b01);
        check_eq32("trigger_channel", trigger_channel, 6'b101001);
        check_reg("TRIGGER_CFG readback", 6'h10, 32'h0000_00A5);

        axi_write(6'h14, 32'hDEAD_BEEF, 4'hF, 0, 0);
        check_eq32("trigger_value", trigger_value, 32'hDEAD_BEEF);
        check_reg("TRIGGER_VALUE readback", 6'h14, 32'hDEAD_BEEF);

        axi_write(6'h18, 32'hCAFE_F00D, 4'hF, 0, 0);
        check_eq32("trigger_mask", trigger_mask, 32'hCAFE_F00D);
        check_reg("TRIGGER_MASK readback", 6'h18, 32'hCAFE_F00D);

        axi_write(6'h28, 32'h0000_1FFC, 4'hF, 0, 0);
        check_eq32("pkt_len", pkt_len, 32'h0000_1FFC);
        check_reg("PKT_LEN readback", 6'h28, 32'h0000_1FFC);

        // ---- Test 5: byte-strobe-aware partial write ----
        $display("=== TEST 5: byte-strobe partial write (NUM_SAMPLES) ===");
        axi_write(6'h0C, 32'hAABB_CCDD, 4'hF, 0, 0); // full write first
        axi_write(6'h0C, 32'h1234_0000, 4'h3, 0, 0); // only bytes[1:0] updated
        check_reg("NUM_SAMPLES partial write", 6'h0C, 32'hAABB_0000);

        // ---- Test 6: unmapped addresses read 0, writes ignored ----
        $display("=== TEST 6: unmapped addresses ===");
        check_reg("unmapped 0x30", 6'h30, 32'h0);
        check_reg("unmapped 0x34", 6'h34, 32'h0);
        check_reg("unmapped 0x38", 6'h38, 32'h0);
        axi_write(6'h30, 32'hFFFF_FFFF, 4'hF, 0, 0);
        check_reg("unmapped 0x30 write ignored", 6'h30, 32'h0);

        // ---- Test 7: RO passthrough (OVERFLOW_CNT/SAMPLE_CNT/FIFO_LEVEL) ----
        $display("=== TEST 7: OVERFLOW_CNT / SAMPLE_CNT / FIFO_LEVEL passthrough ===");
        sample_cnt   <= 32'h0000_2222;
        overflow_cnt <= 32'h0000_0007;
        fifo_level   <= 16'h0155;
        @(posedge clk);
        check_reg("SAMPLE_CNT",   6'h20, 32'h0000_2222);
        check_reg("OVERFLOW_CNT", 6'h1C, 32'h0000_0007);
        check_reg("FIFO_LEVEL",   6'h24, 32'h0000_0155);

        // ---- Test 8: HW_CONFIG / ID constants ----
        $display("=== TEST 8: HW_CONFIG / ID ===");
        check_reg("HW_CONFIG", 6'h2C, {11'b0, 5'd15, 8'd4, 8'd8});
        check_reg("ID",        6'h3C, 32'h4C41_0001);

        // ---- Test 9: AW/W arriving on independent cycles, both orderings ----
        $display("=== TEST 9: AW/W on independent cycles (both orderings) ===");
        axi_write(6'h14, 32'h1111_2222, 4'hF, /*aw_delay=*/0, /*w_delay=*/5); // AW first, W 5 cycles later
        check_reg("AW-then-W", 6'h14, 32'h1111_2222);
        axi_write(6'h18, 32'h3333_4444, 4'hF, /*aw_delay=*/5, /*w_delay=*/0); // W first, AW 5 cycles later
        check_reg("W-then-AW", 6'h18, 32'h3333_4444);

        if (error_count == 0)
            $display("\n*** ALL TESTS PASSED ***");
        else
            $display("\n*** TESTS FAILED *** error_count=%0d", error_count);

        $finish;
    end

    // safety timeout
    initial begin
        #200000;
        $display("*** TIMEOUT ***");
        $finish;
    end

endmodule

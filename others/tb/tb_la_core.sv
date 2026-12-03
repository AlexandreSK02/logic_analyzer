`timescale 1ns / 1ps
//
// Integration testbench for la_core.v -- exercises the actual wiring
// between ctrl_regs/capture_ctrl/sampler/fifo_wrapper/axis_tlast_gen (each
// already unit-tested on its own) rather than re-deriving their internal
// logic. Drives the AXI4-Lite side like real software would:
//   1. Sanity: read ID (0x3C) over the AXI4-Lite bus that reaches ctrl_regs
//      through la_core's top-level ports.
//   2. Program PKT_LEN/NUM_SAMPLES/SAMPLE_DIV via AXI writes, start a
//      single-shot capture (test_pattern_en=1, so data is deterministic
//      without needing to drive probe_in) via CTRL, and check the words
//      that come out of m_axis_* end-to-end: data, TLAST exactly on the
//      last (capture-end + packet-boundary-aligned) word.
//   3. Poll STATUS.done over AXI, confirm SAMPLE_CNT, confirm irq_done
//      pulsed exactly once.
//
module tb_la_core;

    localparam NUM_CHANNELS = 8;
    localparam WORD_WIDTH   = 32;
    localparam SAMPLES_PER_WORD = WORD_WIDTH / NUM_CHANNELS;
    localparam CLK_PERIOD   = 10; // 100 MHz

    logic clk = 0;
    always #(CLK_PERIOD/2) clk = ~clk;
    logic aresetn;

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

    wire  [WORD_WIDTH-1:0] m_axis_tdata;
    wire                   m_axis_tvalid;
    logic                  m_axis_tready;
    wire                   m_axis_tlast;

    logic [NUM_CHANNELS-1:0] probe_in;
    wire                     irq_done;

    int unsigned error_count = 0;
    int unsigned word_count  = 0;

    la_core #(
        .NUM_CHANNELS       (NUM_CHANNELS),
        .WORD_WIDTH         (WORD_WIDTH),
        .DIV_WIDTH          (16),
        .FIFO_DEPTH         (1024),
        .RX_DEPTH_LOG2      (15),
        .C_S_AXI_ADDR_WIDTH (6),
        .C_S_AXI_DATA_WIDTH (32),
        .SOFT_RESET_CYCLES  (16)
    ) dut (
        .aclk    (clk),
        .aresetn (aresetn),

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

        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tready (m_axis_tready),
        .m_axis_tlast  (m_axis_tlast),

        .probe_in (probe_in),
        .irq_done (irq_done)
    );

    // ---------------------------------------------------------------
    // AXI4-Lite BFM tasks (same shape as tb_ctrl_regs.sv)
    // ---------------------------------------------------------------
    task automatic axi_write(input [5:0] addr, input [31:0] data, input [3:0] strb);
        s_axi_awaddr  <= addr;
        s_axi_awprot  <= 3'b000;
        s_axi_awvalid <= 1'b1;
        s_axi_wdata   <= data;
        s_axi_wstrb   <= strb;
        s_axi_wvalid  <= 1'b1;
        @(posedge clk);
        while (!s_axi_awready) @(posedge clk);
        s_axi_awvalid <= 1'b0;
        while (!s_axi_wready) @(posedge clk);
        s_axi_wvalid  <= 1'b0;
        s_axi_bready  <= 1'b1;
        @(posedge clk);
        while (!s_axi_bvalid) @(posedge clk);
        if (s_axi_bresp !== 2'b00) begin
            $error("[BRESP] addr=0x%02h bresp=%0d @%0t", {addr,2'b00}, s_axi_bresp, $time);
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
        @(posedge clk);
        s_axi_rready <= 1'b0;
    endtask

    // ---------------------------------------------------------------
    // Collect m_axis_* words end-to-end
    // ---------------------------------------------------------------
    logic [WORD_WIDTH-1:0] got_data_q[$];
    logic                  got_tlast_q[$];

    always @(posedge clk) begin
        if (aresetn && m_axis_tvalid && m_axis_tready) begin
            got_data_q.push_back(m_axis_tdata);
            got_tlast_q.push_back(m_axis_tlast);
            word_count++;
        end
    end

    int unsigned irq_pulses = 0;
    always @(posedge clk) if (aresetn && irq_done) irq_pulses++;

    // ---------------------------------------------------------------
    // Stimulus
    // ---------------------------------------------------------------
    logic [31:0] rd;

    initial begin
        aresetn       <= 0;
        s_axi_awvalid <= 0;
        s_axi_wvalid  <= 0;
        s_axi_bready  <= 0;
        s_axi_arvalid <= 0;
        s_axi_rready  <= 0;
        m_axis_tready <= 1;
        probe_in      <= 0;

        repeat (5) @(posedge clk);
        aresetn <= 1;
        @(posedge clk);

        // ---- 1. Sanity: ID register reaches ctrl_regs through la_core ----
        $display("=== TEST 1: ID register over AXI4-Lite through la_core ===");
        axi_read(6'h3C, rd);
        if (rd !== 32'h4C41_0001) begin
            $error("[ID] got=0x%08h expected=0x4C41_0001 @%0t", rd, $time);
            error_count++;
        end

        // ---- 2. Program a word-aligned single-shot test-pattern capture ----
        $display("=== TEST 2: single-shot test-pattern capture, NUM_SAMPLES=16, PKT_LEN=4 ===");
        axi_write(6'h08, 32'h0000_0000, 4'hF); // SAMPLE_DIV = 0 (sample every cycle)
        axi_write(6'h0C, 32'h0000_0010, 4'hF); // NUM_SAMPLES = 16
        axi_write(6'h28, 32'h0000_0004, 4'hF); // PKT_LEN = 4
        // CTRL: enable=1, single_shot=1(bit2), test_pattern_en=1(bit3) -> 0b1101
        axi_write(6'h00, 32'h0000_000D, 4'hF);

        // wait for STATUS.done
        rd = 0;
        while (rd[3] === 1'b0) axi_read(6'h04, rd);

        axi_read(6'h20, rd); // SAMPLE_CNT
        if (rd !== 32'd16) begin
            $error("[SAMPLE_CNT] got=%0d expected=16 @%0t", rd, $time);
            error_count++;
        end

        // let the last word drain through m_axis_*
        repeat (10) @(posedge clk);

        if (got_data_q.size() !== 4) begin
            $error("[WORDS] got %0d words, expected 4 @%0t", got_data_q.size(), $time);
            error_count++;
        end else begin
            // test_pattern_en packs a free-running counter 0,1,2,... in
            // sample order 0 (earliest) in the low bits (spec §4.1) --
            // word i = {4i+3, 4i+2, 4i+1, 4i}
            for (int w = 0; w < 4; w++) begin
                automatic logic [31:0] exp;
                automatic logic exp_tlast = (w == 3);
                exp = {8'(4*w+3), 8'(4*w+2), 8'(4*w+1), 8'(4*w+0)};
                if (got_data_q[w] !== exp) begin
                    $error("[DATA] word %0d = 0x%08h expected 0x%08h @%0t", w, got_data_q[w], exp, $time);
                    error_count++;
                end
                if (got_tlast_q[w] !== exp_tlast) begin
                    $error("[TLAST] word %0d = %0b expected %0b @%0t", w, got_tlast_q[w], exp_tlast, $time);
                    error_count++;
                end
            end
        end

        if (irq_pulses !== 1) begin
            $error("[IRQ] irq_done pulsed %0d times, expected 1 @%0t", irq_pulses, $time);
            error_count++;
        end

        // acknowledge: software lowers CTRL.enable after seeing done
        axi_write(6'h00, 32'h0000_0000, 4'hF);
        @(posedge clk);
        axi_read(6'h04, rd);
        if (rd[3] !== 1'b0) begin
            $error("[STATUS] done did not clear after lowering enable @%0t", $time);
            error_count++;
        end

        if (error_count == 0)
            $display("\n*** ALL TESTS PASSED *** total words checked=%0d", word_count);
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

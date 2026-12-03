`timescale 1ns / 1ps
//
// Integration testbench: Sampler -> fifo_wrapper (XPM async FIFO, CDC) ->
// axis_tlast_gen -> final consumer. Verifies:
//   1. data survives the clk_sample -> aclk domain crossing intact and in order
//   2. TLAST is asserted every pkt_len accepted words at the final output
//   3. end-to-end backpressure (random stalls at the DMA-facing output) never
//      drops a sample -- holdoff must propagate all the way back to the Sampler
//   4. FIFO never reports overflow when the AXI-Stream handshake is honored
//
module tb_datapath;

    localparam NUM_CHANNELS = 8;
    localparam WORD_WIDTH   = 32;
    localparam DIV_WIDTH    = 16;
    localparam SAMPLES_PER_WORD = WORD_WIDTH / NUM_CHANNELS;
    localparam FIFO_DEPTH   = 16;      // small depth -> full/backpressure exercised quickly
    localparam LEN_WIDTH    = 32;
    localparam PKT_LEN      = 4;       // TLAST every 4 words

    // clk_sample and aclk deliberately non-integer-related to stress CDC
    localparam SAMPLE_CLK_PERIOD = 17; // ~58.8 MHz
    localparam AXI_CLK_PERIOD    = 10; // 100 MHz

    logic clk_sample = 0;
    logic aclk       = 0;
    always #(SAMPLE_CLK_PERIOD/2.0) clk_sample = ~clk_sample;
    always #(AXI_CLK_PERIOD/2.0)    aclk       = ~aclk;

    logic rst_n;
    logic enable;
    logic [DIV_WIDTH-1:0] clk_div;
    logic [NUM_CHANNELS-1:0] probe_in;

    // sampler -> fifo_wrapper
    wire [WORD_WIDTH-1:0] samp_tdata;
    wire                  samp_tvalid;
    wire                  samp_tready;

    // fifo_wrapper -> axis_tlast_gen
    wire [WORD_WIDTH-1:0] fifo_tdata;
    wire                  fifo_tvalid;
    wire                  fifo_tready;
    wire                  fifo_overflow;
    wire [$clog2(FIFO_DEPTH):0] wr_data_count;
    wire [$clog2(FIFO_DEPTH):0] rd_data_count;

    // axis_tlast_gen -> final consumer
    wire [WORD_WIDTH-1:0] out_tdata;
    wire                  out_tvalid;
    logic                 out_tready;
    wire                  out_tlast;

    int unsigned error_count = 0;
    int unsigned word_count  = 0;

    sampler #(
        .NUM_CHANNELS (NUM_CHANNELS),
        .WORD_WIDTH   (WORD_WIDTH),
        .DIV_WIDTH    (DIV_WIDTH)
    ) u_sampler (
        .clk           (clk_sample),
        .rst_n         (rst_n),
        .enable        (enable),
        .clk_div       (clk_div),
        .probe_in      (probe_in),
        .m_axis_tdata  (samp_tdata),
        .m_axis_tvalid (samp_tvalid),
        .m_axis_tready (samp_tready)
    );

    fifo_wrapper #(
        .DATA_WIDTH (WORD_WIDTH),
        .FIFO_DEPTH (FIFO_DEPTH)
    ) u_fifo (
        .wr_clk        (clk_sample),
        .wr_rst_n      (rst_n),
        .s_axis_tdata  (samp_tdata),
        .s_axis_tvalid (samp_tvalid),
        .s_axis_tready (samp_tready),

        .rd_clk        (aclk),
        .m_axis_tdata  (fifo_tdata),
        .m_axis_tvalid (fifo_tvalid),
        .m_axis_tready (fifo_tready),

        .overflow      (fifo_overflow),
        .wr_data_count (wr_data_count),
        .rd_data_count (rd_data_count)
    );

    axis_tlast_gen #(
        .DATA_WIDTH (WORD_WIDTH),
        .LEN_WIDTH  (LEN_WIDTH)
    ) u_tlast_gen (
        .clk           (aclk),
        .rst_n         (rst_n),
        .pkt_len       (LEN_WIDTH'(PKT_LEN)),
        .s_axis_tdata  (fifo_tdata),
        .s_axis_tvalid (fifo_tvalid),
        .s_axis_tready (fifo_tready),
        .m_axis_tdata  (out_tdata),
        .m_axis_tvalid (out_tvalid),
        .m_axis_tready (out_tready),
        .m_axis_tlast  (out_tlast)
    );

    // ---------------------------------------------------------------
    // Golden scoreboard: mirror sampler's packing at the point of
    // capture (clk_sample domain), compare against the chain's final
    // output word-for-word, in order -- CDC through the FIFO must not
    // reorder or corrupt data.
    // ---------------------------------------------------------------
    logic [NUM_CHANNELS-1:0] expected_q[$];

    always @(posedge clk_sample) begin
        if (rst_n && u_sampler.sample_tick) begin
            expected_q.push_back(u_sampler.probe_sync_ff2);
        end
    end

    logic [WORD_WIDTH-1:0] golden_word_q[$];

    // Sampler discards an in-progress partial word (no flush wired up yet,
    // spec §4.1 p.2) whenever capture stops mid-word. Call this right after
    // dropping `enable` (and letting it settle for a cycle) so the golden
    // model's sample queue drops the same trailing, never-completed
    // samples -- otherwise word alignment drifts by 1..SAMPLES_PER_WORD-1
    // samples the next time capture starts.
    task automatic discard_partial_word();
        while (expected_q.size() % SAMPLES_PER_WORD != 0)
            void'(expected_q.pop_back());
    endtask

    always @(posedge clk_sample) begin
        if (rst_n && samp_tvalid && samp_tready) begin
            // sampler just emitted a completed word -- rebuild it the same
            // way sampler.v does, from the same golden sync samples
            automatic logic [WORD_WIDTH-1:0] w;
            for (int i = 0; i < SAMPLES_PER_WORD; i++) begin
                w[i*NUM_CHANNELS +: NUM_CHANNELS] = expected_q.pop_front();
            end
            golden_word_q.push_back(w);
        end
    end

    // ---------------------------------------------------------------
    // Check 1+3: final output data matches golden queue in order, and
    // overflow never asserts (backpressure must fully protect the FIFO)
    // ---------------------------------------------------------------
    always @(posedge aclk) begin
        if (rst_n && out_tvalid && out_tready) begin
            if (golden_word_q.size() == 0) begin
                $error("[DATA] output word with empty golden queue @%0t: tdata=%08h", $time, out_tdata);
                error_count++;
            end else begin
                automatic logic [WORD_WIDTH-1:0] expected = golden_word_q.pop_front();
                if (out_tdata !== expected) begin
                    $error("[DATA] mismatch @%0t: got=%08h expected=%08h", $time, out_tdata, expected);
                    error_count++;
                end else begin
                    word_count++;
                end
            end
        end
        if (rst_n && fifo_overflow) begin
            $error("[FIFO] unexpected overflow @%0t -- backpressure was not honored", $time);
            error_count++;
        end
    end

    // ---------------------------------------------------------------
    // Check 2: TLAST every PKT_LEN accepted words at the final output
    // ---------------------------------------------------------------
    longint unsigned pkt_word_idx = 0;

    always @(posedge aclk) begin
        if (rst_n && out_tvalid && out_tready) begin
            automatic bit expect_last = (pkt_word_idx == PKT_LEN - 1);
            if (out_tlast !== expect_last) begin
                $error("[TLAST] word_idx_in_pkt=%0d tlast=%0b expected=%0b @%0t",
                       pkt_word_idx, out_tlast, expect_last, $time);
                error_count++;
            end
            pkt_word_idx = expect_last ? 0 : pkt_word_idx + 1;
        end
    end

    // ---------------------------------------------------------------
    // Check 3b: AXI-Stream stability under backpressure at final stage
    // ---------------------------------------------------------------
    logic [WORD_WIDTH-1:0] out_tdata_q;
    logic out_tvalid_q, out_tready_q, out_tlast_q;

    always @(posedge aclk) begin
        if (rst_n) begin
            if (out_tvalid_q && !out_tready_q) begin
                if (!out_tvalid) begin
                    $error("[AXIS] out_tvalid retracted while waiting for tready @%0t", $time);
                    error_count++;
                end
                if (out_tdata !== out_tdata_q || out_tlast !== out_tlast_q) begin
                    $error("[AXIS] out_tdata/tlast changed while waiting for tready @%0t", $time);
                    error_count++;
                end
            end
        end
        out_tdata_q  <= out_tdata;
        out_tvalid_q <= out_tvalid;
        out_tready_q <= out_tready;
        out_tlast_q  <= out_tlast;
    end

    // ---------------------------------------------------------------
    // Randomized backpressure generator on the final consumer
    // ---------------------------------------------------------------
    bit backpressure_en = 0;

    always @(posedge aclk) begin
        if (!rst_n) begin
            out_tready <= 1'b1;
        end else if (backpressure_en) begin
            out_tready <= ($urandom_range(0, 99) < 60); // ~40% stall probability
        end else begin
            out_tready <= 1'b1;
        end
    end

    // ---------------------------------------------------------------
    // Stimulus
    // ---------------------------------------------------------------
    integer i;

    initial begin
        rst_n      <= 0;
        enable     <= 0;
        clk_div    <= '0;
        probe_in   <= '0;
        out_tready <= 1'b1;

        repeat (5) @(posedge clk_sample);
        rst_n <= 1;
        @(posedge clk_sample);

        // ---- Phase 1: continuous capture, no backpressure ----
        $display("=== PHASE 1: cross-clock data integrity, no backpressure, clk_div=0 ===");
        clk_div <= 16'd0;
        enable  <= 1;
        for (i = 0; i < 200; i = i + 1) begin
            probe_in <= i[7:0] ^ 8'hA5;
            @(posedge clk_sample);
        end

        // Stop capturing so the pipeline can actually reach empty: with no
        // capture_ctrl yet to auto-stop at a sample count, leaving enable
        // high at clk_div=0 free-runs the sampler forever on the last-held
        // probe_in, and golden_word_q would never hit exactly 0.
        enable <= 0;
        repeat (2) @(posedge clk_sample); // let `enable` settle so sample_tick truly stops
        discard_partial_word();

        // let the FIFO fully drain before moving on
        wait (golden_word_q.size() == 0);
        repeat (20) @(posedge aclk);
        $display("  words checked=%0d, errors so far=%0d", word_count, error_count);

        // ---- Phase 2: with divider, still no backpressure ----
        $display("=== PHASE 2: cross-clock integrity with clk_div=2 ===");
        clk_div <= 16'd2;
        enable  <= 1;
        for (i = 0; i < 200; i = i + 1) begin
            probe_in <= i[7:0];
            @(posedge clk_sample);
        end
        enable <= 0;
        repeat (2) @(posedge clk_sample);
        discard_partial_word();
        wait (golden_word_q.size() == 0);
        repeat (20) @(posedge aclk);
        $display("  words checked (cumulative)=%0d, errors so far=%0d", word_count, error_count);

        // ---- Phase 3: heavy random backpressure at the final stage,
        //      enough traffic to fill the (small) FIFO and force holdoff
        //      to propagate all the way back to the Sampler ----
        $display("=== PHASE 3: end-to-end backpressure, clk_div=0, FIFO_DEPTH=%0d ===", FIFO_DEPTH);
        clk_div <= 16'd0;
        enable  <= 1;
        backpressure_en <= 1;
        for (i = 0; i < 400; i = i + 1) begin
            probe_in <= i[7:0] ^ 8'h3C;
            @(posedge clk_sample);
        end
        backpressure_en <= 0;
        enable <= 0;
        repeat (2) @(posedge clk_sample);
        discard_partial_word();
        wait (golden_word_q.size() == 0);
        repeat (20) @(posedge aclk);
        $display("  words checked (cumulative)=%0d, errors so far=%0d", word_count, error_count);

        enable <= 0;
        repeat (10) @(posedge aclk);

        if (error_count == 0)
            $display("\n*** ALL TESTS PASSED *** total words checked=%0d", word_count);
        else
            $display("\n*** TESTS FAILED *** error_count=%0d", error_count);

        $finish;
    end

    // safety timeout
    initial begin
        #2000000;
        $display("*** TIMEOUT ***");
        $finish;
    end

endmodule

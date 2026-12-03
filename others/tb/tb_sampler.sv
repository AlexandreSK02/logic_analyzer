`timescale 1ns / 1ps
//
// Self-checking testbench for sampler.v
//
//   1. verifies the 2-FF synchronizer delay against a shadow model
//   2. verifies the programmable divider period (cycles between sample ticks)
//   3. verifies packing order/content via a golden-sample scoreboard queue
//   4. verifies AXI-Stream TDATA/TVALID stability under backpressure
//
module tb_sampler;

    localparam NUM_CHANNELS = 8;
    localparam WORD_WIDTH   = 32;
    localparam DIV_WIDTH    = 16;
    localparam SAMPLES_PER_WORD = WORD_WIDTH / NUM_CHANNELS;
    localparam CLK_PERIOD = 10; // 100 MHz

    logic                     clk = 0;
    logic                     rst_n;
    logic                     enable;
    logic [DIV_WIDTH-1:0]     clk_div;
    logic [NUM_CHANNELS-1:0]  probe_in;
    logic [WORD_WIDTH-1:0]    m_axis_tdata;
    logic                     m_axis_tvalid;
    logic                     m_axis_tready;

    int unsigned error_count = 0;
    int unsigned word_count  = 0;

    sampler #(
        .NUM_CHANNELS (NUM_CHANNELS),
        .WORD_WIDTH   (WORD_WIDTH),
        .DIV_WIDTH    (DIV_WIDTH)
    ) dut (
        .clk           (clk),
        .rst_n         (rst_n),
        .enable        (enable),
        .clk_div       (clk_div),
        .probe_in      (probe_in),
        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tready (m_axis_tready)
    );

    always #(CLK_PERIOD/2) clk = ~clk;

    // ---------------------------------------------------------------
    // Test 1: synchronizer latency shadow model
    // ---------------------------------------------------------------
    logic [NUM_CHANNELS-1:0] probe_d1, probe_d2;
    always_ff @(posedge clk) begin
        probe_d1 <= probe_in;
        probe_d2 <= probe_d1;
    end

    always @(negedge clk) begin
        if (rst_n) begin
            if (dut.probe_sync_ff1 !== probe_d1) begin
                $error("[SYNC] ff1 mismatch: dut=%0h expected=%0h @%0t", dut.probe_sync_ff1, probe_d1, $time);
                error_count++;
            end
            if (dut.probe_sync_ff2 !== probe_d2) begin
                $error("[SYNC] ff2 mismatch: dut=%0h expected=%0h @%0t", dut.probe_sync_ff2, probe_d2, $time);
                error_count++;
            end
        end
    end

    // ---------------------------------------------------------------
    // Test 2: divider period check (only meaningful while enabled and
    // never backpressured -- gated externally by check_divider_en)
    // ---------------------------------------------------------------
    bit check_divider_en = 0;
    longint cycle_count = 0;
    longint last_tick_cycle = -1;

    always @(posedge clk) if (rst_n) cycle_count++;

    always @(posedge clk) begin
        if (rst_n && dut.sample_tick) begin
            if (check_divider_en && last_tick_cycle != -1) begin
                automatic longint gap = cycle_count - last_tick_cycle;
                automatic longint expected_gap = clk_div + 1;
                if (gap != expected_gap) begin
                    $error("[DIV] tick gap=%0d expected=%0d @%0t", gap, expected_gap, $time);
                    error_count++;
                end
            end
            last_tick_cycle = cycle_count;
        end
    end

    // ---------------------------------------------------------------
    // Test 3: packing scoreboard -- golden queue of synced samples,
    // compared against every accepted AXIS word
    // ---------------------------------------------------------------
    logic [NUM_CHANNELS-1:0] expected_q[$];

    always @(posedge clk) begin
        if (rst_n && dut.sample_tick) begin
            expected_q.push_back(dut.probe_sync_ff2);
        end
    end

    always @(posedge clk) begin
        if (rst_n && m_axis_tvalid && m_axis_tready) begin
            automatic logic [WORD_WIDTH-1:0] expected_word;
            if (expected_q.size() < SAMPLES_PER_WORD) begin
                $error("[PACK] scoreboard underflow @%0t", $time);
                error_count++;
            end else begin
                for (int i = 0; i < SAMPLES_PER_WORD; i++) begin
                    expected_word[i*NUM_CHANNELS +: NUM_CHANNELS] = expected_q.pop_front();
                end
                if (m_axis_tdata !== expected_word) begin
                    $error("[PACK] tdata=%08h expected=%08h @%0t", m_axis_tdata, expected_word, $time);
                    error_count++;
                end else begin
                    word_count++;
                end
            end
        end
    end

    // ---------------------------------------------------------------
    // Test 4: AXI-Stream stability under backpressure
    // ---------------------------------------------------------------
    logic [WORD_WIDTH-1:0] tdata_q;
    logic tvalid_q, tready_q;

    always @(posedge clk) begin
        if (rst_n) begin
            if (tvalid_q && !tready_q) begin
                if (!m_axis_tvalid) begin
                    $error("[AXIS] tvalid retracted while waiting for tready @%0t", $time);
                    error_count++;
                end
                if (m_axis_tdata !== tdata_q) begin
                    $error("[AXIS] tdata changed while waiting for tready @%0t", $time);
                    error_count++;
                end
            end
        end
        tdata_q  <= m_axis_tdata;
        tvalid_q <= m_axis_tvalid;
        tready_q <= m_axis_tready;
    end

    // ---------------------------------------------------------------
    // Stimulus
    // ---------------------------------------------------------------
    integer i;

    initial begin
        rst_n         <= 0;
        enable        <= 0;
        clk_div       <= '0;
        probe_in      <= '0;
        m_axis_tready <= 1;

        repeat (5) @(posedge clk);
        rst_n <= 1;
        @(posedge clk);

        // ---- Test 1: synchronizer latency ----
        $display("=== TEST 1: synchronizer 2-cycle latency ===");
        enable <= 0;
        repeat (3) @(posedge clk);
        probe_in <= 8'hFF;
        repeat (3) @(posedge clk);
        probe_in <= 8'h00;
        repeat (3) @(posedge clk);
        probe_in <= 8'hA3;
        repeat (5) @(posedge clk);
        $display("  (checked continuously by shadow-model comparator, errors so far=%0d)", error_count);

        // ---- Test 2: programmable divider ----
        $display("=== TEST 2: divider timing, clk_div=3 (tick every 4 cycles) ===");
        probe_in <= 8'hA5;
        clk_div  <= 16'd3;
        enable   <= 1;
        check_divider_en = 1;
        last_tick_cycle  = -1;
        word_count = 0;
        wait (word_count >= 4);
        check_divider_en = 0;
        enable <= 0;
        repeat (4) @(posedge clk);
        $display("  words captured=%0d, errors so far=%0d", word_count, error_count);

        // ---- Test 3: packing order with a walking pattern, clk_div=0 ----
        $display("=== TEST 3: packing order/content, clk_div=0 (sample every cycle) ===");
        clk_div <= 16'd0;
        enable  <= 1;
        for (i = 0; i < 64; i = i + 1) begin
            probe_in <= i[7:0];
            @(posedge clk);
        end
        enable <= 0;
        repeat (4) @(posedge clk);
        $display("  words captured (cumulative)=%0d, errors so far=%0d", word_count, error_count);

        // ---- Test 4: backpressure ----
        $display("=== TEST 4: backpressure - tready deasserted mid-stream ===");
        clk_div  <= 16'd1;
        enable   <= 1;
        probe_in <= 8'h3C;
        fork
            begin
                wait (m_axis_tvalid);
                m_axis_tready <= 0;
                repeat (20) @(posedge clk);
                m_axis_tready <= 1;
            end
        join_none
        repeat (200) @(posedge clk);
        enable        <= 0;
        m_axis_tready <= 1;
        repeat (10) @(posedge clk);
        $display("  words captured (cumulative)=%0d, errors so far=%0d", word_count, error_count);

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

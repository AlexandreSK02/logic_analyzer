`timescale 1ns / 1ps
//
// Integration testbench for capture_ctrl.sv, driving a real sampler
// instance (not a mock) through it. Verifies:
//   1. single-shot, NUM_SAMPLES a multiple of SAMPLES_PER_WORD: exact word
//      count, TLAST on (only) the last word, done/running/SAMPLE_CNT
//   2. single-shot, NUM_SAMPLES NOT word-aligned: partial last word is
//      flushed, zero-padded above word_len, tagged TLAST
//   3. continuous mode: runs while enable=1, a mid-word stop flushes the
//      partial tail with TLAST, no data loss, clean idle afterwards
//   4. `clear` pulses exactly once per capture start
//   5. fifo_overflow diagnostic counting/sticky + reset on next capture
//
module tb_capture_ctrl;

    localparam NUM_CHANNELS = 8;
    localparam WORD_WIDTH   = 32;
    localparam DIV_WIDTH    = 16;
    localparam SAMPLES_PER_WORD = WORD_WIDTH / NUM_CHANNELS;
    localparam CLK_PERIOD   = 10; // 100 MHz

    logic clk = 0;
    always #(CLK_PERIOD/2) clk = ~clk;
    logic rst_n;

    // ctrl_regs-facing inputs
    logic                     enable;
    logic                     single_shot;
    logic [31:0]              num_samples;
    logic                     fifo_overflow_in;

    // capture_ctrl <-> sampler handshake
    wire                      sampler_enable;
    wire                      capture_last_sample;
    wire                      flush;
    wire                      sample_tick;
    wire                      clear;

    // status
    wire                      running, done, fifo_overflow_sticky;
    wire [31:0]                sample_cnt, overflow_cnt;

    // sampler I/O
    logic [DIV_WIDTH-1:0]      clk_div;
    logic [NUM_CHANNELS-1:0]   probe_in;
    wire  [WORD_WIDTH-1:0]     m_axis_tdata;
    wire                       m_axis_tvalid;
    logic                      m_axis_tready;
    wire                       m_axis_tlast;

    int unsigned error_count = 0;
    int unsigned word_count  = 0;

    capture_ctrl #(
        .NUM_SAMPLES_WIDTH (32),
        .CNT_WIDTH         (32)
    ) u_ctrl (
        .clk                  (clk),
        .rst_n                (rst_n),
        .enable               (enable),
        .single_shot          (single_shot),
        .num_samples          (num_samples),
        .sample_tick          (sample_tick),
        .sampler_enable       (sampler_enable),
        .capture_last_sample  (capture_last_sample),
        .flush                (flush),
        .clear                (clear),
        .fifo_overflow        (fifo_overflow_in),
        .running              (running),
        .done                 (done),
        .fifo_overflow_sticky (fifo_overflow_sticky),
        .sample_cnt           (sample_cnt),
        .overflow_cnt         (overflow_cnt)
    );

    sampler #(
        .NUM_CHANNELS (NUM_CHANNELS),
        .WORD_WIDTH   (WORD_WIDTH),
        .DIV_WIDTH    (DIV_WIDTH)
    ) u_sampler (
        .clk                  (clk),
        .rst_n                (rst_n),
        .enable               (sampler_enable),
        .clk_div              (clk_div),
        .test_pattern_en      (1'b0),
        .probe_in             (probe_in),
        .sample_tick          (sample_tick),
        .capture_last_sample  (capture_last_sample),
        .flush                (flush),
        .m_axis_tdata         (m_axis_tdata),
        .m_axis_tvalid        (m_axis_tvalid),
        .m_axis_tready        (m_axis_tready),
        .m_axis_tlast         (m_axis_tlast)
    );

    // ---------------------------------------------------------------
    // Golden scoreboard: one entry per real sample_tick, reconstructed
    // into words using the DUT's own word_len (samples actually packed
    // into that word -- SAMPLES_PER_WORD for a natural completion, fewer
    // for a flushed partial word) so partial-word zero-padding is verified
    // for free by comparing full words including the padded bits.
    // ---------------------------------------------------------------
    logic [NUM_CHANNELS-1:0] expected_q[$];

    always @(posedge clk) begin
        if (rst_n && sample_tick)
            expected_q.push_back(u_sampler.probe_sync_ff2);
    end

    // Collected per phase: (data, tlast) in arrival order.
    logic [WORD_WIDTH-1:0] got_data_q[$];
    logic                  got_tlast_q[$];

    always @(posedge clk) begin
        if (rst_n && m_axis_tvalid && m_axis_tready) begin
            automatic logic [WORD_WIDTH-1:0] w = '0;
            automatic int n = int'(u_sampler.word_len);
            if (expected_q.size() < n) begin
                $error("[SCOREBOARD] underflow: need %0d, have %0d @%0t", n, expected_q.size(), $time);
                error_count++;
            end else begin
                for (int i = 0; i < n; i++)
                    w[i*NUM_CHANNELS +: NUM_CHANNELS] = expected_q.pop_front();
                if (m_axis_tdata !== w) begin
                    $error("[DATA] tdata=%08h expected=%08h (word_len=%0d) @%0t", m_axis_tdata, w, n, $time);
                    error_count++;
                end else begin
                    word_count++;
                end
                got_data_q.push_back(m_axis_tdata);
                got_tlast_q.push_back(m_axis_tlast);
            end
        end
    end

    // `clear` pulse counter (checked per-phase by the stimulus below)
    int unsigned clear_pulses = 0;
    always @(posedge clk) if (rst_n && clear) clear_pulses++;

    // ---------------------------------------------------------------
    // Helper: verify the words collected since the last call all have
    // TLAST=0 except the very last one, which must have TLAST=1. Clears
    // the collection queues afterwards.
    // ---------------------------------------------------------------
    task automatic check_single_tlast(string phase);
        if (got_tlast_q.size() == 0) begin
            $error("[TLAST] %s: no words collected @%0t", phase, $time);
            error_count++;
        end else begin
            for (int i = 0; i < got_tlast_q.size(); i++) begin
                automatic bit expect_last = (i == got_tlast_q.size() - 1);
                if (got_tlast_q[i] !== expect_last) begin
                    $error("[TLAST] %s: word %0d tlast=%0b expected=%0b", phase, i, got_tlast_q[i], expect_last);
                    error_count++;
                end
            end
        end
        got_data_q.delete();
        got_tlast_q.delete();
    endtask

    task automatic check_eq(string what, logic [31:0] got, logic [31:0] exp);
        if (got !== exp) begin
            $error("[CHECK] %s: got=%0d expected=%0d @%0t", what, got, exp, $time);
            error_count++;
        end
    endtask

    // ---------------------------------------------------------------
    // Stimulus
    // ---------------------------------------------------------------
    integer i;

    initial begin
        rst_n            <= 0;
        enable            <= 0;
        single_shot       <= 0;
        num_samples       <= 0;
        clk_div           <= 0;
        probe_in          <= 0;
        m_axis_tready     <= 1;
        fifo_overflow_in  <= 0;

        repeat (5) @(posedge clk);
        rst_n <= 1;
        @(posedge clk);

        // ---- Phase A: single-shot, word-aligned NUM_SAMPLES ----
        $display("=== PHASE A: single-shot, NUM_SAMPLES=16 (word-aligned) ===");
        clear_pulses = 0;
        single_shot  <= 1;
        num_samples  <= 16;
        clk_div      <= 0;
        enable       <= 1;
        for (i = 0; i < 20; i = i + 1) begin
            probe_in <= i[7:0];
            @(posedge clk);
        end
        wait (done);
        @(posedge clk);
        check_eq("PHASE A sample_cnt", sample_cnt, 16);
        check_eq("PHASE A word_count",  word_count,  4);
        check_eq("PHASE A running",     running,     0);
        check_eq("PHASE A clear_pulses", clear_pulses, 1);
        check_single_tlast("PHASE A");
        $display("  sample_cnt=%0d words=%0d errors so far=%0d", sample_cnt, word_count, error_count);

        enable <= 0;
        repeat (3) @(posedge clk);
        check_eq("PHASE A done clears", done, 0);

        // ---- Phase B: single-shot, NOT word-aligned NUM_SAMPLES ----
        $display("=== PHASE B: single-shot, NUM_SAMPLES=15 (partial last word) ===");
        clear_pulses = 0;
        word_count   = 0;
        num_samples  <= 15;
        enable       <= 1;
        for (i = 0; i < 20; i = i + 1) begin
            probe_in <= i[7:0] ^ 8'hA5;
            @(posedge clk);
        end
        wait (done);
        @(posedge clk);
        check_eq("PHASE B sample_cnt", sample_cnt, 15);
        check_eq("PHASE B word_count",  word_count,  4); // 3 full + 1 flushed partial
        check_eq("PHASE B clear_pulses", clear_pulses, 1);
        check_single_tlast("PHASE B");
        $display("  sample_cnt=%0d words=%0d errors so far=%0d", sample_cnt, word_count, error_count);

        enable <= 0;
        repeat (3) @(posedge clk);

        // ---- Phase C: continuous mode, mid-word stop ----
        $display("=== PHASE C: continuous mode, stop mid-word ===");
        clear_pulses = 0;
        word_count   = 0;
        single_shot  <= 0;
        enable       <= 1;
        // 10 full words (40 samples) + 2 extra samples into an 11th word
        for (i = 0; i < 42; i = i + 1) begin
            probe_in <= i[7:0] ^ 8'h3C;
            @(posedge clk);
        end
        enable <= 0;
        // let the flush + drain settle, then check
        repeat (10) @(posedge clk);
        check_eq("PHASE C sample_cnt", sample_cnt, 42);
        check_eq("PHASE C word_count",  word_count,  11); // 10 full + 1 flushed partial (2 samples)
        check_eq("PHASE C done stays 0 (continuous mode)", done, 0);
        check_eq("PHASE C running", running, 0);
        check_eq("PHASE C clear_pulses", clear_pulses, 1);
        check_single_tlast("PHASE C");
        $display("  sample_cnt=%0d words=%0d errors so far=%0d", sample_cnt, word_count, error_count);

        // ---- Phase D: fifo_overflow diagnostic counting + reset on next capture ----
        $display("=== PHASE D: fifo_overflow diagnostic ===");
        single_shot <= 1;
        num_samples <= 4;
        enable      <= 1;
        @(posedge clk);
        fifo_overflow_in <= 1;
        @(posedge clk);
        fifo_overflow_in <= 0;
        repeat (2) @(posedge clk);
        fifo_overflow_in <= 1;
        @(posedge clk);
        fifo_overflow_in <= 0;
        wait (done);
        @(posedge clk);
        check_eq("PHASE D overflow_cnt",         overflow_cnt,         2);
        check_eq("PHASE D fifo_overflow_sticky",  fifo_overflow_sticky, 1);
        enable <= 0;
        repeat (3) @(posedge clk);

        // next capture must clear both
        single_shot <= 1;
        num_samples <= 4;
        enable      <= 1;
        wait (done);
        @(posedge clk);
        check_eq("PHASE D overflow_cnt reset",        overflow_cnt,         0);
        check_eq("PHASE D fifo_overflow_sticky reset", fifo_overflow_sticky, 0);
        enable <= 0;
        repeat (5) @(posedge clk);
        got_data_q.delete();
        got_tlast_q.delete();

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

`timescale 1ns / 1ps
//
// sampler: captures NUM_CHANNELS async probe inputs into an AXI4-Stream
// master. Single clock domain (the sampling clock); downstream Async FIFO
// performs the crossing into the AXI DMA clock domain.
//
// Pipeline: probe_in -> 2-FF synchronizer -> programmable divider gate
//         -> byte packer (SAMPLES_PER_WORD samples per TDATA word) -> AXIS
//
module sampler #(
    parameter NUM_CHANNELS = 8,    // probe width, also the per-sample width
    parameter WORD_WIDTH   = 32,   // AXI-Stream TDATA width
    parameter DIV_WIDTH    = 16    // width of the clk_div control register
)(
    input  wire                    clk,       // sampling clock
    input  wire                    rst_n,     // sync active-low reset

    // control (driven by AXI-Lite regs in later stages)
    input  wire                    enable,    // 1 = capture running
    input  wire [DIV_WIDTH-1:0]    clk_div,   // sample every (clk_div+1) clk cycles
    input  wire                    test_pattern_en, // 1 = pack a free-running counter instead of probe_in

    // async probe inputs
    input  wire [NUM_CHANNELS-1:0] probe_in,

    // capture-control handshake (driven by capture_ctrl, clk_sample domain)
    //   sample_tick        - pulses once per captured sample; capture_ctrl
    //                        uses it to count SAMPLE_CNT / detect the last
    //                        sample of a single-shot run.
    //   capture_last_sample- combinational, must be valid (and stay valid)
    //                        during the same cycle as the sample_tick that
    //                        captures the final sample of a single-shot
    //                        run. Marks the word currently being packed
    //                        (whichever one that sample lands in) as the
    //                        one to carry TLAST once it is emitted.
    //   flush              - one-cycle pulse; safe to assert unconditionally
    //                        (including the same cycle `enable` drops to
    //                        stop a capture) -- it is a no-op whenever there
    //                        is nothing partial to flush: samp_idx == 0
    //                        (nothing packed since the last full word) is
    //                        checked directly, and a still-draining previous
    //                        word (m_axis_tvalid == 1) always implies
    //                        samp_idx == 0 too, since sampling stays fully
    //                        blocked until that word is accepted. When it
    //                        does fire, it forces out whatever has been
    //                        packed so far (zero-padded), tagged TLAST --
    //                        for a continuous-mode stop, or a single-shot
    //                        run whose NUM_SAMPLES isn't word-aligned, with
    //                        a partial final word.
    output wire                    sample_tick,
    input  wire                    capture_last_sample,
    input  wire                    flush,

    // AXI4-Stream master -> Async FIFO
    output wire [WORD_WIDTH-1:0]   m_axis_tdata,
    output wire                    m_axis_tvalid,
    input  wire                    m_axis_tready,
    output wire                    m_axis_tlast
);

    localparam SAMPLES_PER_WORD = WORD_WIDTH / NUM_CHANNELS;
    localparam SAMP_IDX_WIDTH   = (SAMPLES_PER_WORD <= 1) ? 1 : $clog2(SAMPLES_PER_WORD);
    // +1 so WORD_LEN_WIDTH can hold SAMPLES_PER_WORD itself (a full word),
    // not just indices 0..SAMPLES_PER_WORD-1.
    localparam WORD_LEN_WIDTH    = SAMP_IDX_WIDTH + 1;

    // Elaboration-time parameter checks. Plain Verilog-2001 system tasks only
    // ($fatal/$error are SystemVerilog-only) so this stays iverilog-compatible.
    initial begin
        if (NUM_CHANNELS > WORD_WIDTH) begin
            $display("sampler: FATAL NUM_CHANNELS (%0d) > WORD_WIDTH (%0d) -- a single sample would not fit in one AXIS word", NUM_CHANNELS, WORD_WIDTH);
            $stop;
        end
        if (WORD_WIDTH % NUM_CHANNELS != 0)
            $display("sampler: WARNING WORD_WIDTH (%0d) is not a multiple of NUM_CHANNELS (%0d) -- the top %0d bit(s) of every word go unused", WORD_WIDTH, NUM_CHANNELS, WORD_WIDTH % NUM_CHANNELS);
    end

    // ---- 2-FF synchronizer ----
    // ASYNC_REG marks the first stage for the implementation tools (timing
    // exceptions, tight placement) -- probe_in itself is excluded from
    // timing via set_false_path in the constraints (spec §6.3). Purely a
    // synthesis/implementation attribute: no simulation behavior change.
    (* ASYNC_REG = "TRUE" *) reg [NUM_CHANNELS-1:0] probe_sync_ff1;
    (* ASYNC_REG = "TRUE" *) reg [NUM_CHANNELS-1:0] probe_sync_ff2;

    // ---- test pattern generator (test_pattern_en=1 replaces probe_sync_ff2) ----
    reg [NUM_CHANNELS-1:0] test_ctr;
    // === so an unconnected test_pattern_en (as in today's testbenches,
    // which predate this port) reads as a clean "off" instead of an
    // ambiguous ?: condition X-smearing every bit of sample_value.
    wire [NUM_CHANNELS-1:0] sample_value = (test_pattern_en === 1'b1) ? test_ctr : probe_sync_ff2;

    // ---- programmable divider ----
    reg [DIV_WIDTH-1:0] div_cnt;

    // ---- packer ----
    reg [SAMP_IDX_WIDTH-1:0]  samp_idx;
    reg [WORD_WIDTH-1:0]      pack_reg;
    reg                       word_valid;
    reg [WORD_LEN_WIDTH-1:0]  word_len;   // samples actually packed into the pending word (SAMPLES_PER_WORD for a full word)
    reg                       word_last;  // pending word must carry TLAST

    // holds the whole pipeline (including the divider) while a completed
    // word is waiting for the downstream AXI-Stream sink -- guarantees no
    // sample is silently dropped on backpressure. Zero data loss is a hard
    // requirement here (confirmed by the user): capture length on high
    // sample rates is bounded by downstream buffer depth instead.
    wire blocked = word_valid && !m_axis_tready;
    assign sample_tick = enable && !blocked && (div_cnt == clk_div);

    always @(posedge clk) begin
        if (!rst_n) begin
            probe_sync_ff1 <= {NUM_CHANNELS{1'b0}};
            probe_sync_ff2 <= {NUM_CHANNELS{1'b0}};
        end else begin
            probe_sync_ff1 <= probe_in;
            probe_sync_ff2 <= probe_sync_ff1;
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            div_cnt <= {DIV_WIDTH{1'b0}};
        end else if (!enable) begin
            div_cnt <= {DIV_WIDTH{1'b0}};
        end else if (!blocked) begin
            if (div_cnt == clk_div)
                div_cnt <= {DIV_WIDTH{1'b0}};
            else
                div_cnt <= div_cnt + 1'b1;
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            samp_idx   <= {SAMP_IDX_WIDTH{1'b0}};
            pack_reg   <= {WORD_WIDTH{1'b0}};
            word_valid <= 1'b0;
            word_len   <= {WORD_LEN_WIDTH{1'b0}};
            word_last  <= 1'b0;
            test_ctr   <= {NUM_CHANNELS{1'b0}};
        end else begin
            if (word_valid && m_axis_tready)
                word_valid <= 1'b0;

            if (sample_tick) begin
                pack_reg[samp_idx*NUM_CHANNELS +: NUM_CHANNELS] <= sample_value;
                test_ctr <= test_ctr + 1'b1;
                if (samp_idx == SAMPLES_PER_WORD-1) begin
                    samp_idx   <= {SAMP_IDX_WIDTH{1'b0}};
                    word_valid <= 1'b1;
                    word_len   <= SAMPLES_PER_WORD; // implicitly truncated to WORD_LEN_WIDTH bits
                    // === (not just a truthiness test) so an unconnected
                    // capture_last_sample (no capture_ctrl wired up yet)
                    // reads as a clean 0 instead of storing X into word_last.
                    word_last  <= (capture_last_sample === 1'b1);
                end else begin
                    samp_idx <= samp_idx + 1'b1;
                end
            end else if (flush && (samp_idx != {SAMP_IDX_WIDTH{1'b0}})) begin
                // Continuous-mode / single-shot stop mid-word: emit the
                // partial word (upper, never-written samples read back as 0
                // via the word_len mask below) tagged TLAST, then go idle.
                // Checked BEFORE the idle-reset branch below: capture_ctrl
                // is allowed to drop `enable` and pulse `flush` on the very
                // same cycle (see sampler.v port comments) -- if idle-reset
                // ran first it would wipe samp_idx/pack_reg before this
                // branch ever got a chance to flush them.
                samp_idx   <= {SAMP_IDX_WIDTH{1'b0}};
                word_valid <= 1'b1;
                word_len   <= samp_idx; // implicitly zero-extended to WORD_LEN_WIDTH bits
                word_last  <= 1'b1;
            end else if (!enable && !word_valid) begin
                // Idle and fully drained (nothing left to flush): safe to
                // wipe packer state so the next capture starts clean (no
                // leftover samples/index from the previous run). Guarded on
                // !word_valid so an in-flight word being drained right as
                // `enable` drops is never clobbered -- this fires either
                // while staying idle, or once the last pending word (flushed
                // or not) has been accepted.
                samp_idx <= {SAMP_IDX_WIDTH{1'b0}};
                pack_reg <= {WORD_WIDTH{1'b0}};
                test_ctr <= {NUM_CHANNELS{1'b0}};
            end
        end
    end

    // Only the samples actually packed into the pending word are driven
    // onto TDATA; any never-written high samples (partial word, flushed at
    // end of a continuous capture) read back as 0 rather than stale data
    // from a previous word.
    wire [WORD_WIDTH-1:0] word_mask = (word_len >= SAMPLES_PER_WORD)
                                       ? {WORD_WIDTH{1'b1}}
                                       : ({WORD_WIDTH{1'b1}} >> (WORD_WIDTH - word_len*NUM_CHANNELS));

    assign m_axis_tdata  = pack_reg & word_mask;
    assign m_axis_tvalid = word_valid;
    assign m_axis_tlast  = word_valid && word_last;

endmodule

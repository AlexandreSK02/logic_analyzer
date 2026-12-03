`timescale 1ns / 1ps
//
// capture_ctrl: single-shot / continuous capture orchestration, clk_sample
// domain. Sits between ctrl_regs and sampler (v1: clk_sample == aclk, so no
// CDC needed here yet -- see spec §3). Drives the sampler.enable/flush/
// capture_last_sample handshake and axis_tlast_gen's `clear`, and derives
// the STATUS/SAMPLE_CNT/OVERFLOW_CNT bookkeeping ctrl_regs exposes to the
// PS (spec §5.1/§5.2).
//
// enable (raw CTRL.enable from ctrl_regs) vs. sampler_enable (this module's
// output, wired to sampler.enable): they are the same signal except during
// a single-shot run's tail, where sampler_enable drops back to 0 on its own
// once NUM_SAMPLES samples have been taken, even though the PS is still
// holding CTRL.enable=1 (it only lowers it after polling STATUS.done, per
// spec §5.1).
//
module capture_ctrl #(
    parameter NUM_SAMPLES_WIDTH = 32,
    parameter CNT_WIDTH         = 32    // width of the SAMPLE_CNT / OVERFLOW_CNT status counters
)(
    input  wire                         clk, rst_n,        // sync active-low reset, clk_sample domain

    // control, from ctrl_regs
    input  wire                         enable,             // CTRL.enable, level, raw
    input  wire                         single_shot,        // CTRL.single_shot
    input  wire [NUM_SAMPLES_WIDTH-1:0] num_samples,        // NUM_SAMPLES register

    // handshake with sampler
    input  wire                         sample_tick,        // sampler.sample_tick
    output wire                         sampler_enable,     // -> sampler.enable
    output wire                         capture_last_sample,// -> sampler.capture_last_sample
    output wire                         flush,              // -> sampler.flush

    // handshake with axis_tlast_gen
    output wire                         clear,              // -> axis_tlast_gen.clear (pulse at capture start)

    // fifo_wrapper diagnostic (wr_clk domain == clk here, v1)
    input  wire                         fifo_overflow,

    // status, to ctrl_regs
    output wire                         running,            // STATUS.running
    output wire                         done,               // STATUS.done
    output wire                         fifo_overflow_sticky,// STATUS.fifo_overflow
    output wire [CNT_WIDTH-1:0]         sample_cnt,         // SAMPLE_CNT
    output wire [CNT_WIDTH-1:0]         overflow_cnt        // OVERFLOW_CNT
);

    reg enable_d;
    always @(posedge clk) begin
        if (!rst_n)
            enable_d <= 1'b0;
        else
            enable_d <= enable;
    end
    wire enable_rise = enable && !enable_d;

    reg                   sampler_enable_r;
    reg                   flush_r;
    reg                   clear_r;
    reg                   done_r;
    reg [CNT_WIDTH-1:0]   sample_cnt_r;
    reg [CNT_WIDTH-1:0]   overflow_cnt_r;
    reg                   fifo_overflow_sticky_r;

    // This is the sample_tick that captures the NUM_SAMPLES-th (last)
    // sample of a single-shot run. NUM_SAMPLES==0 is treated as "no target"
    // (never auto-stops) rather than underflowing num_samples-1 to a huge
    // count -- software is expected to always program a real target for
    // single-shot; this is just a safe fallback, not a supported mode.
    wire single_shot_last_tick = single_shot && sampler_enable_r && sample_tick &&
                                  (num_samples != {NUM_SAMPLES_WIDTH{1'b0}}) &&
                                  (sample_cnt_r == num_samples - 1'b1);

    // Stop as soon as either: the PS lowers CTRL.enable (continuous mode's
    // normal stop, or a single-shot abort), or single-shot just captured
    // its final sample. Safe to flush/drop sampler_enable the very same
    // cycle sample_tick fires -- sampler.v checks `flush` ahead of its own
    // idle-reset for exactly this reason (see its port comments).
    wire stop_now = sampler_enable_r && (!enable || single_shot_last_tick);

    always @(posedge clk) begin
        if (!rst_n) begin
            sampler_enable_r       <= 1'b0;
            flush_r                <= 1'b0;
            clear_r                <= 1'b0;
            done_r                 <= 1'b0;
            sample_cnt_r           <= {CNT_WIDTH{1'b0}};
            overflow_cnt_r         <= {CNT_WIDTH{1'b0}};
            fifo_overflow_sticky_r <= 1'b0;
        end else begin
            // one-cycle pulses: low by default, asserted below when earned
            flush_r <= 1'b0;
            clear_r <= 1'b0;

            // STATUS.done holds "until CTRL.enable is lowered" (spec §5.1);
            // continuously re-asserted at 0 whenever !enable so it is
            // already clean before the next capture's enable_rise. Placed
            // ahead of the stop_now block below so that, in the (rare) case
            // both fire the same cycle -- software happens to drop `enable`
            // on the exact tick the single-shot target is reached -- the
            // "target reached" outcome wins (last non-blocking write to
            // done_r in this always block takes precedence).
            if (!enable)
                done_r <= 1'b0;

            if (enable_rise) begin
                // Front edge of CTRL.enable: start a new capture. Resets
                // the per-capture counters/sticky flags and gives
                // axis_tlast_gen a fresh packet boundary (spec §5.1).
                sampler_enable_r       <= 1'b1;
                sample_cnt_r           <= {CNT_WIDTH{1'b0}};
                overflow_cnt_r         <= {CNT_WIDTH{1'b0}};
                fifo_overflow_sticky_r <= 1'b0;
                clear_r                <= 1'b1;
            end else begin
                if (sampler_enable_r && sample_tick)
                    sample_cnt_r <= sample_cnt_r + 1'b1;

                if (stop_now) begin
                    sampler_enable_r <= 1'b0;
                    flush_r          <= 1'b1; // no-op in sampler if there is nothing partial pending
                    if (single_shot_last_tick)
                        done_r <= 1'b1;
                end
            end

            // Diagnostic only (spec §4.2 p.1): with the sampler's zero-loss
            // backpressure policy this should never actually pulse.
            if (fifo_overflow) begin
                overflow_cnt_r         <= overflow_cnt_r + 1'b1;
                fifo_overflow_sticky_r <= 1'b1;
            end
        end
    end

    assign sampler_enable       = sampler_enable_r;
    assign flush                = flush_r;
    assign clear                = clear_r;
    assign capture_last_sample  = single_shot_last_tick;

    assign running              = sampler_enable_r;
    assign done                 = done_r;
    assign fifo_overflow_sticky = fifo_overflow_sticky_r;
    assign sample_cnt           = sample_cnt_r;
    assign overflow_cnt         = overflow_cnt_r;

endmodule

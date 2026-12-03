`timescale 1ns / 1ps
//
// Standalone hardware bring-up harness for sampler.v on the MicroPhase
// Z7-Lite (xc7z020clg400-2). Not part of the final logic-analyzer top level
// -- this exists purely to validate sampler.v on real silicon via JTAG/ILA
// before FIFO/DMA/PS integration.
//
// clk_50m/probe_in/reset button are real board pins (see constraints/z7lite.xdc).
// enable and clk_div are fixed constants; there is no VIO -- all verification
// is done black-box (probe_in in, m_axis_tdata/tvalid out) via an ILA.
//
module sampler_hw_test_top (
    input  wire       clk_50m,
    input  wire        rst_btn_n,
    input  wire [7:0]  probe_in,
    output wire        led_heartbeat_n,
    output wire        led_valid_n
);

    localparam [15:0] CLK_DIV = 16'd99; // sample_tick every 100 cycles @ 50MHz -> word every 400 cycles

    wire clk_ibuf;
    wire clk;

    IBUF  clk_ibuf_inst (.I(clk_50m), .O(clk_ibuf));
    BUFG  clk_bufg_inst (.I(clk_ibuf), .O(clk));

    // async-assert / sync-deassert reset synchronizer for the active-low button
    reg [1:0] rst_sync;
    always @(posedge clk or negedge rst_btn_n) begin
        if (!rst_btn_n)
            rst_sync <= 2'b00;
        else
            rst_sync <= {rst_sync[0], 1'b1};
    end
    wire rst_n = rst_sync[1];

    wire [31:0] m_axis_tdata;
    wire        m_axis_tvalid;
    wire        m_axis_tready = 1'b1; // no backpressure on this bring-up test

    sampler #(
        .NUM_CHANNELS (8),
        .WORD_WIDTH   (32),
        .DIV_WIDTH    (16)
    ) sampler_inst (
        .clk           (clk),
        .rst_n         (rst_n),
        .enable        (1'b1),
        .clk_div       (CLK_DIV),
        .probe_in      (probe_in),
        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tready (m_axis_tready)
    );

    // heartbeat LED: proves clk/reset are alive independent of the DUT
    reg [24:0] heartbeat_cnt;
    always @(posedge clk) begin
        if (!rst_n)
            heartbeat_cnt <= 25'd0;
        else
            heartbeat_cnt <= heartbeat_cnt + 1'b1;
    end
    assign led_heartbeat_n = ~heartbeat_cnt[24];

    // valid LED: stretched pulse on every accepted AXIS word
    reg [23:0] valid_stretch;
    wire word_accept = m_axis_tvalid && m_axis_tready;
    always @(posedge clk) begin
        if (!rst_n)
            valid_stretch <= 24'd0;
        else if (word_accept)
            valid_stretch <= 24'hFFFFFF;
        else if (valid_stretch != 24'd0)
            valid_stretch <= valid_stretch - 1'b1;
    end
    assign led_valid_n = ~(|valid_stretch);

    ila_0 ila_inst (
        .clk    (clk),
        .probe0 (probe_in),
        .probe1 (m_axis_tdata),
        .probe2 (m_axis_tvalid),
        .probe3 (m_axis_tready)
    );

endmodule

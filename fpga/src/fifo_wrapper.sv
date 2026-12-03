`timescale 1ns / 1ps
//
// fifo_wrapper: AXI4-Stream async FIFO between the sampling clock domain
// (Sampler output) and the AXI clock domain (DMA input). Thin AXI-Stream
// adapter around the Xilinx XPM_FIFO_ASYNC macro -- CDC/Gray-code handling
// is left entirely to the macro, per project convention (do not hand-roll
// async FIFOs).
//
module fifo_wrapper #(
    parameter DATA_WIDTH = 32,
    parameter FIFO_DEPTH = 1024   // must be a power of 2 (XPM_FIFO_ASYNC requirement), min 16
)(
    // ---- write side: sampling clock domain ----
    input  wire                    wr_clk,
    input  wire                    wr_rst_n,
    input  wire [DATA_WIDTH-1:0]   s_axis_tdata,
    input  wire                    s_axis_tlast,   // end-of-capture marker, crosses the CDC alongside tdata
    input  wire                    s_axis_tvalid,
    output wire                    s_axis_tready,

    // ---- read side: AXI clock domain ----
    input  wire                    rd_clk,
    output wire [DATA_WIDTH-1:0]   m_axis_tdata,
    output wire                    m_axis_tlast,
    output wire                    m_axis_tvalid,
    input  wire                    m_axis_tready,

    // ---- status (for Control Registers: OVERFLOW_CNT / FIFO_LEVEL) ----
    // With the sampler's zero-data-loss (full-holdoff) backpressure policy,
    // s_axis_tvalid/s_axis_tready are always honored end-to-end, so wr_en
    // is never asserted while the FIFO is full -- XPM's own `overflow`
    // should never assert in correct operation. It is wired through purely
    // as a protocol-violation diagnostic (e.g. a future producer that
    // ignores tready), not as an expected data-loss counter.
    output wire                    overflow,
    output wire [$clog2(FIFO_DEPTH):0] wr_data_count,
    output wire [$clog2(FIFO_DEPTH):0] rd_data_count
);

    wire wr_rst = ~wr_rst_n;

    wire full;
    wire empty;
    wire wr_rst_busy;
    wire rd_rst_busy;
    wire wr_en = s_axis_tvalid && !full && !wr_rst_busy;
    wire rd_en = m_axis_tvalid && m_axis_tready;

    // XPM ignores/ill-defines writes while wr_rst_busy is asserted, and
    // keeps dout invalid while rd_rst_busy is asserted (PG057) -- both
    // windows must be masked out here, or an AXI-Stream master/slave on
    // either side can act on the FIFO before it is actually ready.
    assign s_axis_tready = !full && !wr_rst_busy;
    assign m_axis_tvalid = !empty && !rd_rst_busy;

    xpm_fifo_async #(
        .FIFO_WRITE_DEPTH   (FIFO_DEPTH),
        .WRITE_DATA_WIDTH   (DATA_WIDTH+1),  // +1: tlast rides alongside tdata through the CDC
        .READ_DATA_WIDTH    (DATA_WIDTH+1),
        .READ_MODE          ("fwft"),        // first-word-fall-through: AXI-Stream needs dout valid combinationally with !empty
        .FIFO_READ_LATENCY  (0),
        .FULL_RESET_VALUE   (0),
        .USE_ADV_FEATURES   ("0707"),        // enable overflow/underflow + data_count on both sides
        .WR_DATA_COUNT_WIDTH ($clog2(FIFO_DEPTH)+1),
        .RD_DATA_COUNT_WIDTH ($clog2(FIFO_DEPTH)+1),
        .CDC_SYNC_STAGES    (2),
        .DOUT_RESET_VALUE   ("0"),
        .ECC_MODE           ("no_ecc"),
        .RELATED_CLOCKS     (0),
        .WAKEUP_TIME        (0)
    ) u_xpm_fifo_async (
        .rst           (wr_rst),
        .wr_clk        (wr_clk),
        .wr_en         (wr_en),
        .din           ({s_axis_tlast, s_axis_tdata}),
        .full          (full),
        .overflow      (overflow),
        .wr_data_count (wr_data_count),
        .prog_full     (),
        .wr_rst_busy   (wr_rst_busy),
        .almost_full   (),
        .wr_ack        (),

        .rd_clk        (rd_clk),
        .rd_en         (rd_en),
        .dout          ({m_axis_tlast, m_axis_tdata}),
        .empty         (empty),
        .underflow     (),
        .rd_data_count (rd_data_count),
        .prog_empty    (),
        .rd_rst_busy   (rd_rst_busy),
        .almost_empty  (),
        .data_valid    (),

        .sleep         (1'b0),
        .injectsbiterr (1'b0),
        .injectdbiterr (1'b0),
        .sbiterr       (),
        .dbiterr       ()
    );

endmodule

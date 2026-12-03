`timescale 1ns / 1ps
//
// axis_tlast_gen: combinational AXI4-Stream passthrough that inserts TLAST
// every pkt_len accepted words, for AXI DMA S2MM packet framing. Sits
// between fifo_wrapper and the DMA's S_AXIS_S2MM.
//
// pkt_len == 0 disables framing (TLAST held low, pure passthrough) -- used
// before Control Registers programs a real packet length.
//
module axis_tlast_gen #(
    parameter DATA_WIDTH = 32,
    parameter LEN_WIDTH  = 32
)(
    input  wire                    clk,
    input  wire                    rst_n,

    input  wire [LEN_WIDTH-1:0]    pkt_len,        // words per packet; 0 = disabled
    input  wire                    clear,          // one-cycle pulse: resync word_cnt to a packet boundary (pulse at capture start / soft_reset)

    // slave: from fifo_wrapper
    input  wire [DATA_WIDTH-1:0]   s_axis_tdata,
    input  wire                    s_axis_tlast,   // end-of-capture marker from upstream (sampler, via fifo_wrapper's CDC) -- OR'd into the outgoing TLAST and resyncs word_cnt
    input  wire                    s_axis_tvalid,
    output wire                    s_axis_tready,

    // master: to AXI DMA S_AXIS_S2MM
    output wire [DATA_WIDTH-1:0]   m_axis_tdata,
    output wire                    m_axis_tvalid,
    input  wire                    m_axis_tready,
    output wire                    m_axis_tlast
);

    reg [LEN_WIDTH-1:0] word_cnt;
    wire word_accept = s_axis_tvalid && m_axis_tready;

    // ">=" rather than "==" so a pkt_len lowered on the fly while word_cnt
    // is already past the new boundary still produces TLAST on the very
    // next accepted word, instead of free-running to a 32-bit wraparound.
    // (pkt_len is still expected to only change while idle, per the spec --
    // this is a defensive backstop, not a licence to change it mid-packet.)
    wire last_word = (pkt_len != {LEN_WIDTH{1'b0}}) && (word_cnt >= pkt_len - 1'b1);
    // === so an unconnected s_axis_tlast (nothing driving it yet upstream,
    // e.g. in today's testbenches without a capture_ctrl in the loop) reads
    // as a clean "not end of capture" instead of X propagating into
    // word_cnt/m_axis_tlast.
    wire tlast_in        = (s_axis_tlast === 1'b1);
    wire end_of_capture  = s_axis_tvalid && tlast_in;

    always @(posedge clk) begin
        if (!rst_n) begin
            word_cnt <= {LEN_WIDTH{1'b0}};
        end else if (clear) begin
            word_cnt <= {LEN_WIDTH{1'b0}};
        end else if (word_accept) begin
            word_cnt <= (last_word || end_of_capture) ? {LEN_WIDTH{1'b0}} : word_cnt + 1'b1;
        end
    end

    assign m_axis_tdata  = s_axis_tdata;
    assign m_axis_tvalid = s_axis_tvalid;
    assign s_axis_tready = m_axis_tready;
    // end-of-capture always forces TLAST, even on a pkt_len=0 (framing
    // disabled) stream -- store-and-forward on the AXI4-Stream FIFO IP
    // needs every capture to end in a TLAST or the tail never becomes
    // visible to the PS (spec §2.3/§4.3).
    assign m_axis_tlast  = s_axis_tvalid && (last_word || tlast_in);

endmodule

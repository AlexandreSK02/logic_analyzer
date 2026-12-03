`timescale 1ns / 1ps
//
// la_core: top-level RTL wrapper for the Block Design (spec §6.1). Wires
// together ctrl_regs + capture_ctrl + sampler + fifo_wrapper +
// axis_tlast_gen into the v1 datapath:
//
//   probe_in -> sampler -> fifo_wrapper (CDC) -> axis_tlast_gen -> m_axis_*
//   s_axi (AXI4-Lite) -> ctrl_regs -> capture_ctrl -> sampler/axis_tlast_gen
//
// v1: clk_sample == aclk (spec §3) -- fifo_wrapper's wr_clk/rd_clk are both
// tied to aclk here; it stays a real xpm_fifo_async instance as a deliberate
// seam for a future separate clk_sample (Этап 7), even though today it is
// operating same-clock.
//
// Must be plain Verilog (not SystemVerilog) -- Vivado does not support an
// SV top for BD module reference, even though the nested submodules are
// .sv (checked on 2023.2). The X_INTERFACE_INFO/X_INTERFACE_PARAMETER
// attributes below let the Block Design recognize S_AXI/M_AXIS/ACLK/ARESETN
// without packaging this as formal IP.
//
module la_core #(
    parameter NUM_CHANNELS       = 8,
    parameter WORD_WIDTH         = 32,
    parameter DIV_WIDTH          = 16,
    parameter FIFO_DEPTH         = 1024,  // fifo_wrapper (CDC layer only, spec §4.2 p.4)
    parameter RX_DEPTH_LOG2      = 15,    // informational, for ctrl_regs.HW_CONFIG -- the real
                                           // AXI4-Stream FIFO IP depth is set in create_bd.tcl (§6.2)
    parameter C_S_AXI_ADDR_WIDTH = 6,
    parameter C_S_AXI_DATA_WIDTH = 32,
    parameter SOFT_RESET_CYCLES  = 16
)(
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock_rtl:1.0 ACLK CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF S_AXI:M_AXIS, ASSOCIATED_RESET aresetn" *)
    input  wire                             aclk,

    (* X_INTERFACE_INFO = "xilinx.com:signal:reset_rtl:1.0 ARESETN RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input  wire                             aresetn,

    // ---- S_AXI: AXI4-Lite slave (control registers, spec §5.2) ----
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI AWADDR" *)
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]    s_axi_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI AWPROT" *)
    input  wire [2:0]                       s_axi_awprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI AWVALID" *)
    input  wire                             s_axi_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI AWREADY" *)
    output wire                             s_axi_awready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI WDATA" *)
    input  wire [C_S_AXI_DATA_WIDTH-1:0]    s_axi_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI WSTRB" *)
    input  wire [(C_S_AXI_DATA_WIDTH/8)-1:0] s_axi_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI WVALID" *)
    input  wire                             s_axi_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI WREADY" *)
    output wire                             s_axi_wready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI BRESP" *)
    output wire [1:0]                       s_axi_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI BVALID" *)
    output wire                             s_axi_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI BREADY" *)
    input  wire                             s_axi_bready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI ARADDR" *)
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]    s_axi_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI ARPROT" *)
    input  wire [2:0]                       s_axi_arprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI ARVALID" *)
    input  wire                             s_axi_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI ARREADY" *)
    output wire                             s_axi_arready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI RDATA" *)
    output wire [C_S_AXI_DATA_WIDTH-1:0]    s_axi_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI RRESP" *)
    output wire [1:0]                       s_axi_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI RVALID" *)
    output wire                             s_axi_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm_rtl:1.0 S_AXI RREADY" *)
    input  wire                             s_axi_rready,

    // ---- M_AXIS: to the AXI4-Stream FIFO IP (spec §2.3/§5.3) ----
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis_rtl:1.0 M_AXIS TDATA" *)
    output wire [WORD_WIDTH-1:0]            m_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis_rtl:1.0 M_AXIS TVALID" *)
    output wire                             m_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis_rtl:1.0 M_AXIS TREADY" *)
    input  wire                             m_axis_tready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis_rtl:1.0 M_AXIS TLAST" *)
    output wire                             m_axis_tlast,

    // ---- external: probe pins (plain port, wired to a top-level port by
    //      the BD wrapper / constraints, not an AXI-family interface) ----
    input  wire [NUM_CHANNELS-1:0]          probe_in,

    // ---- optional: rising edge of STATUS.done, spec §5.2 ----
    output wire                             irq_done
);

    // v1: soft_reset (from ctrl_regs) is combined with aresetn into the
    // internal reset for every OTHER module (spec §3/§5.2). ctrl_regs
    // itself must stay on the raw aresetn -- if its own soft_reset fed back
    // into its own reset, the W1 stretch counter would self-clear the
    // instant it started.
    wire soft_reset;
    wire internal_rst_n = aresetn & ~soft_reset;

    // ---- ctrl_regs <-> capture_ctrl/sampler/axis_tlast_gen wiring ----
    wire        ctrl_enable, ctrl_single_shot, ctrl_test_pattern_en;
    wire [15:0] sample_div;
    wire [31:0] num_samples;
    wire [1:0]  trigger_mode;
    wire [5:0]  trigger_channel;
    wire [31:0] trigger_value, trigger_mask;
    wire [31:0] pkt_len;

    wire        status_running, status_done, status_fifo_overflow;
    wire [31:0] sample_cnt, overflow_cnt;

    // ---- capture_ctrl <-> sampler/axis_tlast_gen ----
    wire sampler_enable, capture_last_sample, flush, clear, sample_tick;
    wire fifo_overflow;

    // ---- sampler -> fifo_wrapper -> axis_tlast_gen -> m_axis_* ----
    wire [WORD_WIDTH-1:0] samp_tdata;
    wire                  samp_tvalid, samp_tready, samp_tlast;

    wire [WORD_WIDTH-1:0] fifo_tdata;
    wire                  fifo_tvalid, fifo_tready, fifo_tlast;

    localparam FIFO_CNT_WIDTH = $clog2(FIFO_DEPTH) + 1;
    wire [FIFO_CNT_WIDTH-1:0] fifo_wr_data_count;
    wire [FIFO_CNT_WIDTH-1:0] fifo_rd_data_count; // unused today (no consumer yet)

    ctrl_regs #(
        .C_S_AXI_ADDR_WIDTH (C_S_AXI_ADDR_WIDTH),
        .C_S_AXI_DATA_WIDTH (C_S_AXI_DATA_WIDTH),
        .NUM_CHANNELS       (NUM_CHANNELS),
        .SAMPLES_PER_WORD   (WORD_WIDTH / NUM_CHANNELS),
        .RX_DEPTH_LOG2      (RX_DEPTH_LOG2),
        .FIFO_LEVEL_WIDTH   (FIFO_CNT_WIDTH),
        .SOFT_RESET_CYCLES  (SOFT_RESET_CYCLES)
    ) u_ctrl_regs (
        .clk    (aclk),
        .rst_n  (aresetn), // raw -- see internal_rst_n comment above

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
        .status_triggered     (1'b0), // §5.4 trigger not implemented yet
        .sample_cnt           (sample_cnt),
        .overflow_cnt         (overflow_cnt),
        .fifo_level           (fifo_wr_data_count)
    );

    capture_ctrl #(
        .NUM_SAMPLES_WIDTH (32),
        .CNT_WIDTH         (32)
    ) u_capture_ctrl (
        .clk                  (aclk),
        .rst_n                (internal_rst_n),
        .enable               (ctrl_enable),
        .single_shot          (ctrl_single_shot),
        .num_samples          (num_samples),
        .sample_tick          (sample_tick),
        .sampler_enable       (sampler_enable),
        .capture_last_sample  (capture_last_sample),
        .flush                (flush),
        .clear                (clear),
        .fifo_overflow        (fifo_overflow),
        .running              (status_running),
        .done                 (status_done),
        .fifo_overflow_sticky (status_fifo_overflow),
        .sample_cnt           (sample_cnt),
        .overflow_cnt         (overflow_cnt)
    );

    sampler #(
        .NUM_CHANNELS (NUM_CHANNELS),
        .WORD_WIDTH   (WORD_WIDTH),
        .DIV_WIDTH    (DIV_WIDTH)
    ) u_sampler (
        .clk                  (aclk),
        .rst_n                (internal_rst_n),
        .enable               (sampler_enable),
        .clk_div              (sample_div),
        .test_pattern_en      (ctrl_test_pattern_en),
        .probe_in             (probe_in),
        .sample_tick          (sample_tick),
        .capture_last_sample  (capture_last_sample),
        .flush                (flush),
        .m_axis_tdata         (samp_tdata),
        .m_axis_tvalid        (samp_tvalid),
        .m_axis_tready        (samp_tready),
        .m_axis_tlast         (samp_tlast)
    );

    fifo_wrapper #(
        .DATA_WIDTH (WORD_WIDTH),
        .FIFO_DEPTH (FIFO_DEPTH)
    ) u_fifo_wrapper (
        .wr_clk        (aclk),
        .wr_rst_n      (internal_rst_n),
        .s_axis_tdata  (samp_tdata),
        .s_axis_tlast  (samp_tlast),
        .s_axis_tvalid (samp_tvalid),
        .s_axis_tready (samp_tready),

        .rd_clk        (aclk), // v1: clk_sample == aclk, spec §3
        .m_axis_tdata  (fifo_tdata),
        .m_axis_tlast  (fifo_tlast),
        .m_axis_tvalid (fifo_tvalid),
        .m_axis_tready (fifo_tready),

        .overflow      (fifo_overflow),
        .wr_data_count (fifo_wr_data_count),
        .rd_data_count (fifo_rd_data_count)
    );

    axis_tlast_gen #(
        .DATA_WIDTH (WORD_WIDTH),
        .LEN_WIDTH  (32)
    ) u_axis_tlast_gen (
        .clk           (aclk),
        .rst_n         (internal_rst_n),
        .pkt_len       (pkt_len),
        .clear         (clear),
        .s_axis_tdata  (fifo_tdata),
        .s_axis_tlast  (fifo_tlast),
        .s_axis_tvalid (fifo_tvalid),
        .s_axis_tready (fifo_tready),
        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tready (m_axis_tready),
        .m_axis_tlast  (m_axis_tlast)
    );

    // irq_done: one-cycle pulse on the rising edge of STATUS.done (spec §5.2)
    reg status_done_d;
    always @(posedge aclk) begin
        if (!aresetn)
            status_done_d <= 1'b0;
        else
            status_done_d <= status_done;
    end
    assign irq_done = status_done && !status_done_d;

endmodule

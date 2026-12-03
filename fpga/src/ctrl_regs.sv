`timescale 1ns / 1ps
//
// ctrl_regs: hand-written AXI4-Lite slave, 32-bit data, 64-byte address
// space (16 word-aligned registers, spec §5.2). Sits on GP0 in la_core,
// aclk domain. AW/W channels are handled independently (address and data
// may arrive on different cycles) -- standard two-stage AXI4-Lite slave:
// accept address+data once both are valid, register them, then answer on
// B; same shape on the read side with R.
//
// Register map (byte offset):
//   0x00 CTRL         RW  [0]=enable [1]=soft_reset(W1, self-clears, reads 0)
//                          [2]=single_shot [3]=test_pattern_en
//   0x04 STATUS       RO  [0]=running [1]=fifo_overflow(sticky) [2]=triggered [3]=done
//   0x08 SAMPLE_DIV   RW  [15:0] clk_div
//   0x0C NUM_SAMPLES  RW  [31:0]
//   0x10 TRIGGER_CFG  RW  [1:0]=mode [7:2]=channel (stored only, trigger not implemented yet)
//   0x14 TRIGGER_VALUE RW [31:0] (stored only)
//   0x18 TRIGGER_MASK RW  [31:0] (stored only)
//   0x1C OVERFLOW_CNT RO  [31:0] (diagnostic, see capture_ctrl)
//   0x20 SAMPLE_CNT   RO  [31:0]
//   0x24 FIFO_LEVEL   RO  [31:0] (zero-extended fifo_wrapper.wr_data_count)
//   0x28 PKT_LEN      RW  [31:0]
//   0x2C HW_CONFIG    RO  [7:0]=NUM_CHANNELS [15:8]=SAMPLES_PER_WORD [20:16]=log2(RX_DEPTH)
//   0x30/0x34/0x38    RO  unused, reads 0
//   0x3C ID           RO  0x4C41_0001 ("LA", v1)
//
// Unmapped addresses read 0; writes to RO addresses/unmapped addresses are
// silently ignored. BRESP/RRESP are always OKAY (2'b00) -- this slave never
// signals a bus error.
//
module ctrl_regs #(
    parameter C_S_AXI_ADDR_WIDTH = 6,   // byte address, covers 0x00..0x3F
    parameter C_S_AXI_DATA_WIDTH = 32,
    parameter NUM_CHANNELS       = 8,
    parameter SAMPLES_PER_WORD   = 4,
    parameter RX_DEPTH_LOG2      = 15,  // log2(32768) default RX FIFO depth, spec §2.1/§2.3
    parameter FIFO_LEVEL_WIDTH   = 16,  // width of the wr_data_count input actually driven
    parameter SOFT_RESET_CYCLES  = 16   // spec §5.2: soft_reset held >=16 cycles
)(
    input  wire                            clk,
    input  wire                            rst_n,

    // ---- AXI4-Lite slave ----
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]   s_axi_awaddr,
    input  wire [2:0]                      s_axi_awprot,
    input  wire                            s_axi_awvalid,
    output wire                            s_axi_awready,

    input  wire [C_S_AXI_DATA_WIDTH-1:0]   s_axi_wdata,
    input  wire [(C_S_AXI_DATA_WIDTH/8)-1:0] s_axi_wstrb,
    input  wire                            s_axi_wvalid,
    output wire                            s_axi_wready,

    output wire [1:0]                      s_axi_bresp,
    output wire                            s_axi_bvalid,
    input  wire                            s_axi_bready,

    input  wire [C_S_AXI_ADDR_WIDTH-1:0]   s_axi_araddr,
    input  wire [2:0]                      s_axi_arprot,
    input  wire                            s_axi_arvalid,
    output wire                            s_axi_arready,

    output wire [C_S_AXI_DATA_WIDTH-1:0]   s_axi_rdata,
    output wire [1:0]                      s_axi_rresp,
    output wire                            s_axi_rvalid,
    input  wire                            s_axi_rready,

    // ---- to the datapath ----
    output wire                            ctrl_enable,
    output wire                            ctrl_single_shot,
    output wire                            ctrl_test_pattern_en,
    output wire                            soft_reset,          // active-high while stretching; la_core ANDs into internal rst_n
    output wire [15:0]                     sample_div,
    output wire [31:0]                     num_samples,
    output wire [1:0]                      trigger_mode,
    output wire [5:0]                      trigger_channel,
    output wire [31:0]                     trigger_value,
    output wire [31:0]                     trigger_mask,
    output wire [31:0]                     pkt_len,

    // ---- from the datapath ----
    input  wire                            status_running,
    input  wire                            status_done,
    input  wire                            status_fifo_overflow,
    input  wire                            status_triggered,     // tie 0 until §5.4 is implemented
    input  wire [31:0]                     sample_cnt,
    input  wire [31:0]                     overflow_cnt,
    input  wire [FIFO_LEVEL_WIDTH-1:0]     fifo_level
);

    localparam ADDR_LSB = 2; // 32-bit registers -> drop the byte-in-word bits
    localparam OKAY     = 2'b00;

    // =================================================================
    // AXI4-Lite write channel (AW/W handled independently, per spec)
    // =================================================================
    reg                          axi_awready;
    reg                          axi_wready;
    reg [C_S_AXI_ADDR_WIDTH-1:0] axi_awaddr;
    reg                          axi_bvalid;

    // Latch AWADDR the cycle AW is accepted (may be before, with, or after
    // WDATA arrives -- awready/wready each assert independently and a write
    // is committed only once both have been seen for the same transaction).
    wire aw_hs = s_axi_awvalid && axi_awready;
    wire w_hs  = s_axi_wvalid  && axi_wready;

    always @(posedge clk) begin
        if (!rst_n) begin
            axi_awready <= 1'b0;
            axi_wready  <= 1'b0;
            axi_awaddr  <= {C_S_AXI_ADDR_WIDTH{1'b0}};
            axi_bvalid  <= 1'b0;
        end else begin
            // AWREADY: accept a new address once we are idle (no pending
            // un-acked write) -- one outstanding write at a time, as befits
            // a simple register file.
            if (!axi_awready && !axi_wready && !axi_bvalid && s_axi_awvalid)
                axi_awready <= 1'b1;
            else
                axi_awready <= 1'b0;

            if (aw_hs) begin
                axi_awaddr <= s_axi_awaddr;
                axi_wready <= 1'b1; // now waiting for WDATA (may already be valid this same cycle)
            end else if (w_hs) begin
                axi_wready <= 1'b0; // write committed, done waiting
            end

            if (w_hs)
                axi_bvalid <= 1'b1;
            else if (s_axi_bready && axi_bvalid)
                axi_bvalid <= 1'b0;
        end
    end

    assign s_axi_awready = axi_awready;
    assign s_axi_wready  = axi_wready;
    assign s_axi_bvalid  = axi_bvalid;
    assign s_axi_bresp   = OKAY;

    wire [C_S_AXI_ADDR_WIDTH-ADDR_LSB-1:0] wr_word_addr = axi_awaddr[C_S_AXI_ADDR_WIDTH-1:ADDR_LSB];
    wire                                   do_write     = w_hs;

    // =================================================================
    // AXI4-Lite read channel
    // =================================================================
    reg                          axi_arready;
    reg [C_S_AXI_ADDR_WIDTH-1:0] axi_araddr;
    reg                          axi_rvalid;
    reg [C_S_AXI_DATA_WIDTH-1:0] axi_rdata;

    wire ar_hs = s_axi_arvalid && axi_arready;

    always @(posedge clk) begin
        if (!rst_n) begin
            axi_arready <= 1'b0;
            axi_araddr  <= {C_S_AXI_ADDR_WIDTH{1'b0}};
            axi_rvalid  <= 1'b0;
        end else begin
            if (!axi_arready && !axi_rvalid && s_axi_arvalid)
                axi_arready <= 1'b1;
            else
                axi_arready <= 1'b0;

            if (ar_hs) begin
                axi_araddr <= s_axi_araddr;
                axi_rvalid <= 1'b1;
            end else if (axi_rvalid && s_axi_rready) begin
                axi_rvalid <= 1'b0;
            end
        end
    end

    assign s_axi_arready = axi_arready;
    assign s_axi_rvalid  = axi_rvalid;
    assign s_axi_rresp   = OKAY;
    assign s_axi_rdata   = axi_rdata;

    // Combinational word index of the address being accepted THIS cycle
    // (ar_hs) -- used to compute the registered axi_rdata for next cycle.
    wire [C_S_AXI_ADDR_WIDTH-ADDR_LSB-1:0] rd_word_addr = s_axi_araddr[C_S_AXI_ADDR_WIDTH-1:ADDR_LSB];

    // =================================================================
    // Register storage
    // =================================================================
    reg        reg_enable;
    reg        reg_single_shot;
    reg        reg_test_pattern_en;
    reg [15:0] reg_sample_div;
    reg [31:0] reg_num_samples;
    reg [1:0]  reg_trigger_mode;
    reg [5:0]  reg_trigger_channel;
    reg [31:0] reg_trigger_value;
    reg [31:0] reg_trigger_mask;
    reg [31:0] reg_pkt_len;

    // CTRL.soft_reset: W1, self-clearing, stretches the reset it drives for
    // SOFT_RESET_CYCLES. Always reads back 0 (never stored as a plain bit).
    reg [$clog2(SOFT_RESET_CYCLES+1)-1:0] soft_reset_cnt;
    wire soft_reset_wr_pulse = do_write && (wr_word_addr == 'h0) && s_axi_wstrb[0] && s_axi_wdata[1];

    // Byte-strobe-aware merge of a write into an existing register value.
    function [31:0] apply_wstrb(input [31:0] cur, input [31:0] wdata, input [3:0] wstrb);
        apply_wstrb[7:0]   = wstrb[0] ? wdata[7:0]   : cur[7:0];
        apply_wstrb[15:8]  = wstrb[1] ? wdata[15:8]  : cur[15:8];
        apply_wstrb[23:16] = wstrb[2] ? wdata[23:16] : cur[23:16];
        apply_wstrb[31:24] = wstrb[3] ? wdata[31:24] : cur[31:24];
    endfunction

    always @(posedge clk) begin
        if (!rst_n) begin
            reg_enable          <= 1'b0;
            reg_single_shot     <= 1'b0;
            reg_test_pattern_en <= 1'b0;
            reg_sample_div      <= 16'd0;
            reg_num_samples     <= 32'd0;
            reg_trigger_mode    <= 2'd0;
            reg_trigger_channel <= 6'd0;
            reg_trigger_value   <= 32'd0;
            reg_trigger_mask    <= 32'd0;
            reg_pkt_len         <= 32'd0;
            soft_reset_cnt      <= {$clog2(SOFT_RESET_CYCLES+1){1'b0}};
        end else begin
            if (soft_reset_wr_pulse)
                soft_reset_cnt <= SOFT_RESET_CYCLES; // implicitly truncated/extended to the reg's width
            else if (soft_reset_cnt != 0)
                soft_reset_cnt <= soft_reset_cnt - 1'b1;

            if (do_write) begin
                case (wr_word_addr)
                    'h0: begin // CTRL
                        if (s_axi_wstrb[0]) begin
                            reg_enable          <= s_axi_wdata[0];
                            reg_single_shot     <= s_axi_wdata[2];
                            reg_test_pattern_en <= s_axi_wdata[3];
                            // bit 1 (soft_reset) is W1/self-clearing, handled above -- never stored
                        end
                    end
                    'h2: if (s_axi_wstrb[0] || s_axi_wstrb[1]) // SAMPLE_DIV
                             reg_sample_div <= s_axi_wdata[15:0];
                    'h3: reg_num_samples <= apply_wstrb(reg_num_samples, s_axi_wdata, s_axi_wstrb); // NUM_SAMPLES
                    'h4: begin // TRIGGER_CFG
                        if (s_axi_wstrb[0]) begin
                            reg_trigger_mode    <= s_axi_wdata[1:0];
                            reg_trigger_channel <= s_axi_wdata[7:2];
                        end
                    end
                    'h5: reg_trigger_value <= apply_wstrb(reg_trigger_value, s_axi_wdata, s_axi_wstrb); // TRIGGER_VALUE
                    'h6: reg_trigger_mask  <= apply_wstrb(reg_trigger_mask,  s_axi_wdata, s_axi_wstrb); // TRIGGER_MASK
                    'ha: reg_pkt_len       <= apply_wstrb(reg_pkt_len,       s_axi_wdata, s_axi_wstrb); // PKT_LEN
                    // 'h1 STATUS, 'h7 OVERFLOW_CNT, 'h8 SAMPLE_CNT, 'h9 FIFO_LEVEL,
                    // 'hb HW_CONFIG, 'hc/'hd/'he unused, 'hf ID: all RO / unmapped -- ignore
                    default: ;
                endcase
            end
        end
    end

    assign ctrl_enable          = reg_enable;
    assign ctrl_single_shot     = reg_single_shot;
    assign ctrl_test_pattern_en = reg_test_pattern_en;
    assign soft_reset           = (soft_reset_cnt != 0);
    assign sample_div           = reg_sample_div;
    assign num_samples          = reg_num_samples;
    assign trigger_mode         = reg_trigger_mode;
    assign trigger_channel      = reg_trigger_channel;
    assign trigger_value        = reg_trigger_value;
    assign trigger_mask         = reg_trigger_mask;
    assign pkt_len              = reg_pkt_len;

    // =================================================================
    // Read data mux
    // =================================================================
    wire [7:0] hwc_num_channels     = NUM_CHANNELS;     // implicitly truncated to 8 bits
    wire [7:0] hwc_samples_per_word = SAMPLES_PER_WORD;  // implicitly truncated to 8 bits
    wire [4:0] hwc_rx_depth_log2    = RX_DEPTH_LOG2;     // implicitly truncated to 5 bits
    wire [31:0] hw_config = {11'b0, hwc_rx_depth_log2, hwc_samples_per_word, hwc_num_channels};
    wire [31:0] status    = {28'b0, status_done, status_triggered, status_fifo_overflow, status_running};
    wire [31:0] ctrl_ro    = {28'b0, reg_test_pattern_en, reg_single_shot, 1'b0, reg_enable}; // bit1 (soft_reset) always reads 0

    always @(posedge clk) begin
        if (!rst_n) begin
            axi_rdata <= 32'd0;
        end else if (ar_hs) begin
            case (rd_word_addr)
                'h0: axi_rdata <= ctrl_ro;
                'h1: axi_rdata <= status;
                'h2: axi_rdata <= {16'b0, reg_sample_div};
                'h3: axi_rdata <= reg_num_samples;
                'h4: axi_rdata <= {24'b0, reg_trigger_channel, reg_trigger_mode};
                'h5: axi_rdata <= reg_trigger_value;
                'h6: axi_rdata <= reg_trigger_mask;
                'h7: axi_rdata <= overflow_cnt;
                'h8: axi_rdata <= sample_cnt;
                'h9: axi_rdata <= {{(32-FIFO_LEVEL_WIDTH){1'b0}}, fifo_level};
                'ha: axi_rdata <= reg_pkt_len;
                'hb: axi_rdata <= hw_config;
                'hf: axi_rdata <= 32'h4C41_0001;
                default: axi_rdata <= 32'd0; // 'hc/'hd/'he unused + anything beyond the map
            endcase
        end
    end

endmodule

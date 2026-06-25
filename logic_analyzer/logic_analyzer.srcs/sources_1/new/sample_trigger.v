module sample_trigger#(

parameter CHANNELS = 16
)(
input wire                  clk, //200MHz
input wire                  reset,

// trigger GPIO, 16 Channels
input wire [CHANNELS-1:0]   channels,
output wire                 trigger_out

    );
    
    
    
endmodule

// Pin wrapper for place-and-route only: the engine has a few hundred wide ports, more
// than an FPGA package has pins. Inputs are shifted in one bit per cycle and every
// output bit is folded into one registered pin, so no logic is removed and the timing paths
// inside the engine are the same as in the real design.
module synth_top #(
    parameter int DIM   = 8,
    parameter int MAX_M = 256
) (
    input  logic clk,
    input  logic rst_n,
    input  logic sin,
    input  logic start,
    input  logic stall,
    output logic ready_q,
    output logic busy_q,
    output logic done_q,
    output logic c_valid_q,
    output logic sout
);
  localparam int IN_W = 8, ACC_W = 32;
  localparam int MW = $clog2(MAX_M), DW = $clog2(DIM);
  // a_we, a_waddr, a_wdata, w_we, w_waddr, w_wdata, m, k, n
  localparam int SW = 1 + MW + DIM * IN_W + 1 + DW + DIM * IN_W + (MW + 1) + 2 * (DW + 1);

  logic [SW-1:0] sh;
  always_ff @(posedge clk) sh <= {sh[SW-2:0], sin};

  logic [DIM*ACC_W-1:0] c_row;
  logic [MW-1:0] c_index;
  logic ready, busy, done, c_valid;

  matmul_engine #(
      .DIM  (DIM),
      .MAX_M(MAX_M)
  ) engine (
      .clk    (clk),
      .rst_n  (rst_n),
      .a_we   (sh[0]),
      .a_waddr(sh[1+:MW]),
      .a_wdata(sh[1+MW+:DIM*IN_W]),
      .w_we   (sh[1+MW+DIM*IN_W]),
      .w_waddr(sh[2+MW+DIM*IN_W+:DW]),
      .w_wdata(sh[2+MW+DIM*IN_W+DW+:DIM*IN_W]),
      .m      (sh[2+MW+2*DIM*IN_W+DW+:MW+1]),
      .k      (sh[3+2*MW+2*DIM*IN_W+DW+:DW+1]),
      .n      (sh[4+2*MW+2*DIM*IN_W+2*DW+:DW+1]),
      .start  (start),
      .stall  (stall),
      .ready  (ready),
      .busy   (busy),
      .done   (done),
      .c_valid(c_valid),
      .c_index(c_index),
      .c_row  (c_row)
  );

  // Outputs are registered so the pads add no delay to the paths being measured.
  always_ff @(posedge clk) begin
    sout      <= ^{c_row, c_index};
    ready_q   <= ready;
    busy_q    <= busy;
    done_q    <= done;
    c_valid_q <= c_valid;
  end
endmodule

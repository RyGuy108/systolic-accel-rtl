// One processing element of the weight-stationary systolic array.
//
// The weight is loaded once (w_load) and stays put. Every enabled cycle the
// element multiplies the activation passing through it by that weight, adds the
// partial sum arriving from the element above, and registers both outputs: the
// activation moves one column right and the sum moves one row down.
//
// The accumulator is ACC_W bits and wraps on overflow, like the simulator's
// int32 adder (see docs/MAC.md for the sizing).
module mac #(
    parameter int IN_W  = 8,
    parameter int ACC_W = 32
) (
    input  logic                    clk,
    input  logic                    rst_n,     // synchronous, active low
    input  logic                    en,        // 0 holds every register (array stall)
    input  logic                    w_load,
    input  logic signed [ IN_W-1:0] w_in,
    input  logic signed [ IN_W-1:0] a_in,
    input  logic signed [ACC_W-1:0] psum_in,
    output logic signed [ IN_W-1:0] a_out,
    output logic signed [ACC_W-1:0] psum_out
);
  localparam int PROD_W = 2 * IN_W;

  logic signed [IN_W-1:0] weight;
  logic signed [PROD_W-1:0] product;
  logic signed [ACC_W-1:0] sum;

  // Combinational datapath: blocking assignments are fine here.
  always_comb begin
    product = a_in * weight;
    sum     = psum_in + ACC_W'(product);  // sign-extends, then wraps at ACC_W bits
  end

  // Registers: non-blocking, so every element samples its neighbours'
  // values from before this edge.
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      weight   <= '0;
      a_out    <= '0;
      psum_out <= '0;
    end else begin
      if (w_load) weight <= w_in;
      if (en) begin
        a_out    <= a_in;
        psum_out <= sum;
      end
    end
  end
endmodule

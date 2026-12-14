// 8x8 weight-stationary systolic array built from mac cells.
//
// Row r of the array holds row r of the weight tile (input index k = r) and
// column c holds output column n = c. Activations enter on the left, one per
// row, and move right; partial sums start at 0 on top and move down, so the
// bottom of column c carries finished dot products for output column c.
//
// Vector ports are flat, element i in bits [i*W +: W], so that every tool reads
// them (Yosys's built-in parser does not take multi-dimensional packed ports).
module systolic_array #(
    parameter int DIM   = 8,
    parameter int IN_W  = 8,
    parameter int ACC_W = 32
) (
    input  logic                 clk,
    input  logic                 rst_n,
    input  logic                 en,
    input  logic [      DIM-1:0] w_load,      // one bit per array row
    input  logic [ DIM*IN_W-1:0] w_row,       // weights for the row that is loading
    input  logic [ DIM*IN_W-1:0] a_left,      // one activation per row
    output logic [DIM*ACC_W-1:0] psum_bottom  // one sum per column
);
  // a_wire[r][c]: activation entering PE (r, c); p_wire[r][c]: partial sum entering it.
  logic [IN_W-1:0] a_wire[DIM][DIM+1];
  logic [ACC_W-1:0] p_wire[DIM+1][DIM];

  for (genvar r = 0; r < DIM; r++) begin : g_left
    assign a_wire[r][0] = a_left[r*IN_W+:IN_W];
  end
  for (genvar c = 0; c < DIM; c++) begin : g_top
    assign p_wire[0][c] = '0;
    assign psum_bottom[c*ACC_W+:ACC_W] = p_wire[DIM][c];
  end

  for (genvar r = 0; r < DIM; r++) begin : g_row
    for (genvar c = 0; c < DIM; c++) begin : g_col
      mac #(
          .IN_W (IN_W),
          .ACC_W(ACC_W)
      ) pe (
          .clk     (clk),
          .rst_n   (rst_n),
          .en      (en),
          .w_load  (w_load[r]),
          .w_in    (w_row[c*IN_W+:IN_W]),
          .a_in    (a_wire[r][c]),
          .psum_in (p_wire[r][c]),
          .a_out   (a_wire[r][c+1]),
          .psum_out(p_wire[r+1][c])
      );
    end
  end

  // The last column's activation outputs leave the array unused.
  logic unused;
  always_comb begin
    unused = 1'b0;
    for (int r = 0; r < DIM; r++) unused = unused ^ (^a_wire[r][DIM]);
  end
endmodule

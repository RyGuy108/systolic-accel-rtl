// Pin wrapper for place-and-route of one MAC cell (see synth_top.sv).
module synth_mac (
    input  logic clk,
    input  logic rst_n,
    input  logic sin,
    input  logic en,
    input  logic w_load,
    output logic sout
);
  logic [47:0] sh;  // w_in, a_in, psum_in
  always_ff @(posedge clk) sh <= {sh[46:0], sin};
  logic [7:0] a_out;
  logic [31:0] psum_out;
  mac pe (
      .clk     (clk),
      .rst_n   (rst_n),
      .en      (en),
      .w_load  (w_load),
      .w_in    (sh[7:0]),
      .a_in    (sh[15:8]),
      .psum_in (sh[47:16]),
      .a_out   (a_out),
      .psum_out(psum_out)
  );
  always_ff @(posedge clk) sout <= ^{a_out, psum_out};
endmodule

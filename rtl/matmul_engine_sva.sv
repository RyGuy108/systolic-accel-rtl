// Handshake and protocol assertions for matmul_engine, attached with `bind` so the
// design file stays free of checker code. Verilator checks them when built with
// --assert (the tests do); a failure stops the simulation with the property name.
module matmul_engine_sva #(
    parameter int MAX_M = 256
) (
    input logic                     clk,
    input logic                     rst_n,
    input logic                     start,
    input logic [$clog2(MAX_M):0]   m,
    input logic                     stall,
    input logic                     ready,
    input logic                     busy,
    input logic                     done,
    input logic                     c_valid,
    input logic [$clog2(MAX_M)-1:0] c_index
);
  // Rows of C seen since the last accepted start, and the m that start asked for.
  logic [$clog2(MAX_M):0] rows, m_req;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      rows  <= '0;
      m_req <= '0;
    end else if (start && ready) begin
      rows  <= '0;
      m_req <= m;
    end else if (c_valid) begin
      rows <= rows + 1'b1;
    end
  end

  default clocking cb @(posedge clk);
  endclocking

  // --- start handshake ---
  // The host may only start an idle engine.
  a_start_only_when_ready :
  assert property (disable iff (!rst_n) start |-> ready);
  // An accepted start makes the engine busy on the next cycle.
  a_start_then_busy :
  assert property (disable iff (!rst_n) start && ready |=> busy);
  // ready and busy are never both high.
  a_ready_xor_busy :
  assert property (disable iff (!rst_n) !(ready && busy));

  // --- result stream ---
  // A row leaves only while busy and not stalled.
  a_valid_needs_busy :
  assert property (disable iff (!rst_n) c_valid |-> busy && !stall);
  // Rows leave in order, 0, 1, 2, ...
  a_rows_in_order :
  assert property (disable iff (!rst_n) c_valid |-> 32'(c_index) == 32'(rows));
  // ... and never past m.
  a_row_below_m :
  assert property (disable iff (!rst_n) c_valid |-> 32'(c_index) < 32'(m_req));

  // --- completion ---
  // done comes only after all m rows, lasts one cycle, and the engine is then ready.
  a_done_after_all_rows :
  assert property (disable iff (!rst_n) done |-> rows == m_req);
  a_done_one_cycle_then_ready :
  assert property (disable iff (!rst_n) done |=> !done && ready);
  // A stalled engine cannot finish on that cycle.
  a_stall_keeps_busy :
  assert property (disable iff (!rst_n) busy && stall |=> busy);

  // --- reset ---
  // While reset is held every handshake output is low (not disabled by reset).
  a_quiet_in_reset :
  assert property (!rst_n |-> !ready && !busy && !done && !c_valid);
endmodule

bind matmul_engine matmul_engine_sva #(.MAX_M(MAX_M)) sva (.*);

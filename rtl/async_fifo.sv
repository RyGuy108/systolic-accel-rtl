// Dual-clock FIFO between the DMA engine (write side) and the array (read side).
//
// Classic Gray-pointer design: each side keeps a binary pointer for addressing and a
// Gray copy of it, one bit wider than the address so full and empty can be told apart.
// Only the Gray pointers cross clock domains, through two-flop synchronizers. A Gray
// count changes one bit per step, so a synchronizer that samples it mid-change sees
// either the old or the new value, never a mix. The synchronized pointer is always a
// little old, which makes full and empty conservative but never wrong.
//
// Read data is first-word-fall-through: r_data shows the head entry while !r_empty.
// Resets are asynchronous, active low, one per domain.
module async_fifo #(
    parameter int DATA_W = 64,
    parameter int ADDR_W = 3  // depth = 2**ADDR_W
) (
    // write side (DMA clock)
    input  logic              wclk,
    input  logic              wrst_n,
    input  logic              w_en,
    input  logic [DATA_W-1:0] w_data,
    output logic              w_full,
    // read side (array clock)
    input  logic              rclk,
    input  logic              rrst_n,
    input  logic              r_en,
    output logic [DATA_W-1:0] r_data,
    output logic              r_empty
);
  localparam int DEPTH = 1 << ADDR_W;
  localparam int PW = ADDR_W + 1;

  logic [DATA_W-1:0] mem[DEPTH];

  // ---- write domain ----
  logic [PW-1:0] wbin, wgray, wbin_next, wgray_next;
  logic [PW-1:0] rgray_w1, rgray_w2;  // read pointer, synchronized into wclk

  assign wbin_next  = wbin + PW'(w_en && !w_full);
  assign wgray_next = (wbin_next >> 1) ^ wbin_next;

  always_ff @(posedge wclk or negedge wrst_n) begin
    if (!wrst_n) begin
      wbin     <= '0;
      wgray    <= '0;
      rgray_w1 <= '0;
      rgray_w2 <= '0;
      w_full   <= 1'b0;
    end else begin
      wbin     <= wbin_next;
      wgray    <= wgray_next;
      rgray_w1 <= rgray;
      rgray_w2 <= rgray_w1;
      // Full when the write pointer is one lap ahead: in Gray code that is the top two
      // bits inverted and the rest equal.
      w_full   <= wgray_next == {~rgray_w2[PW-1:PW-2], rgray_w2[PW-3:0]};
    end
  end

  always_ff @(posedge wclk) begin
    if (w_en && !w_full) mem[wbin[ADDR_W-1:0]] <= w_data;
  end

  // ---- read domain ----
  logic [PW-1:0] rbin, rgray, rbin_next, rgray_next;
  logic [PW-1:0] wgray_r1, wgray_r2;  // write pointer, synchronized into rclk

  assign rbin_next  = rbin + PW'(r_en && !r_empty);
  assign rgray_next = (rbin_next >> 1) ^ rbin_next;

  always_ff @(posedge rclk or negedge rrst_n) begin
    if (!rrst_n) begin
      rbin     <= '0;
      rgray    <= '0;
      wgray_r1 <= '0;
      wgray_r2 <= '0;
      r_empty  <= 1'b1;
    end else begin
      rbin     <= rbin_next;
      rgray    <= rgray_next;
      wgray_r1 <= wgray;
      wgray_r2 <= wgray_r1;
      r_empty  <= rgray_next == wgray_r2;
    end
  end

  assign r_data = mem[rbin[ADDR_W-1:0]];
`ifdef FORMAL
  // ---- formal properties (formal/async_fifo.sby, scripts/prove_fifo.sh) ----
  // Both clocks are free inputs: any frequencies, any phase, edges may coincide.
  // Each step of the proof is one tick of the solver's global clock.
  function automatic logic [PW-1:0] g2b(input logic [PW-1:0] g);
    for (int i = 0; i < PW; i++) g2b[i] = ^(g >> i);
  endfunction

  logic f_past_valid = 1'b0;
  always @($global_clock) f_past_valid <= 1'b1;

  // Both domains start in reset, then stay out of it.
  always @(*) begin
    if (!f_past_valid) assume (!wrst_n && !rrst_n);
    else assume (wrst_n && rrst_n);
  end

  logic [PW-1:0] f_rq1, f_rq2, f_wq1, f_wq2, f_count;
  assign f_rq1   = g2b(rgray_w1);
  assign f_rq2   = g2b(rgray_w2);
  assign f_wq1   = g2b(wgray_r1);
  assign f_wq2   = g2b(wgray_r2);
  assign f_count = wbin - rbin;

  always @(*) begin
    if (f_past_valid) begin
      // Gray copies agree with the binary pointers.
      assert (wgray == ((wbin >> 1) ^ wbin));
      assert (rgray == ((rbin >> 1) ^ rbin));
      // Never more than DEPTH entries: no overflow, no underflow.
      assert (f_count <= PW'(DEPTH));
      // Each synchronized copy is an older value of the pointer it follows:
      // rq2 <= rq1 <= rbin <= wq2 <= wq1 <= wbin, counted from wbin backwards.
      assert (PW'(wbin - rbin) <= PW'(wbin - f_rq1));
      assert (PW'(wbin - f_rq1) <= PW'(wbin - f_rq2));
      assert (PW'(wbin - f_rq2) <= PW'(DEPTH));
      assert (PW'(f_wq2 - rbin) <= PW'(f_wq1 - rbin));
      assert (PW'(f_wq1 - rbin) <= f_count);
      // The flags are safe: never "not full" when the write side might overrun,
      // never "not empty" when there is nothing to read.
      if (!w_full) assert (PW'(wbin - f_rq2) < PW'(DEPTH));
      if (!r_empty) assert (f_wq2 != rbin);
      // So in particular, against the true occupancy:
      if (f_count == PW'(DEPTH)) assert (w_full);
      if (f_count == 0) assert (r_empty);
    end
  end

  // A Gray pointer changes at most one bit per step: this is what makes it safe to
  // synchronize. (Each step of the global clock is at most one edge of each clock.)
  always @($global_clock) begin
    if (f_past_valid) begin
      assert ($onehot0(wgray ^ $past(wgray)));
      assert ($onehot0(rgray ^ $past(rgray)));
    end
  end

  // Data integrity: follow one arbitrary pointer value f_ptr. The last value written
  // there must still be in memory while that entry is live, and must be what the read
  // side sees when it reaches it.
  (* anyconst *) logic [PW-1:0] f_ptr;
  logic [DATA_W-1:0] f_val;
  always_ff @(posedge wclk) begin
    if (wrst_n && w_en && !w_full && wbin == f_ptr) f_val <= w_data;
  end
  logic f_live;
  assign f_live = PW'(f_ptr - rbin) < f_count;
  always @(*) begin
    if (f_past_valid && f_live) begin
      assert (mem[f_ptr[ADDR_W-1:0]] == f_val);
      if (rbin == f_ptr && !r_empty) assert (r_data == f_val);
    end
  end

  // Reachability (scripts/prove_fifo.sh runs these as a cover check), so the proof
  // is not passing because the FIFO can never fill, drain or deliver.
  always @(*) begin
    if (f_past_valid) begin
      cover (w_full);
      cover (f_live && rbin == f_ptr && !r_empty && r_en);
      cover (f_count == 0 && wbin[PW-1]);  // drained after more than one lap
    end
  end
`endif
endmodule

// One matmul instruction of the accelerator: C[m][n] = A[m][k] x W[k][n].
//
// The host fills the A and W buffers through the write ports, then pulses
// `start` while `ready` is high. The engine loads the weight tile into the
// array (DIM cycles, one row per cycle), streams A through it (m + 2*DIM - 1
// cycles) and emits one finished row of C per cycle on c_valid / c_row.
// `done` pulses once after the last row. `stall` freezes the whole engine for a
// cycle, the way a scratchpad bank conflict does in the simulator.
//
// Timing matches the cycle-level simulator (systolic-accel-sim, docs/TIMING.md):
// a matmul keeps the array busy for DIM + m + 2*DIM - 1 cycles, 31 for m = 8.
module matmul_engine #(
    parameter int DIM   = 8,
    parameter int IN_W  = 8,
    parameter int ACC_W = 32,
    parameter int MAX_M = 256
) (
    input  logic                             clk,
    input  logic                             rst_n,
    // host writes
    input  logic                             a_we,
    input  logic [  $clog2(MAX_M)-1:0]       a_waddr,
    input  logic [ DIM*IN_W-1:0]             a_wdata,   // row of A, element i in [i*8 +: 8]
    input  logic                             w_we,
    input  logic [    $clog2(DIM)-1:0]       w_waddr,
    input  logic [ DIM*IN_W-1:0]             w_wdata,   // row of W
    // control
    input  logic                             start,
    input  logic [  $clog2(MAX_M):0]         m,        // 1..MAX_M
    input  logic [    $clog2(DIM):0]         k,        // 1..DIM
    input  logic [    $clog2(DIM):0]         n,        // 1..DIM
    input  logic                             stall,
    output logic                             ready,
    output logic                             busy,
    output logic                             done,
    // results
    output logic                             c_valid,
    output logic [  $clog2(MAX_M)-1:0]       c_index,
    output logic [DIM*ACC_W-1:0]             c_row      // row of C, element j in [j*32 +: 32]
);
  localparam int SKEW = 2 * DIM - 1;  // extra stream cycles: input skew + column drain
  localparam int MW = $clog2(MAX_M);
  localparam int TW = $clog2(MAX_M + SKEW) + 1;

  typedef enum logic [1:0] {
    IDLE,
    LOAD,
    STREAM,
    DONE
  } state_t;

  state_t state;
  logic [TW-1:0] step;  // weight row while loading, stream step while streaming
  logic [MW:0] m_q;
  logic [$clog2(DIM):0] k_q, n_q;

  logic [DIM*IN_W-1:0] a_mem[MAX_M];
  logic [DIM*IN_W-1:0] w_mem[DIM];

  always_ff @(posedge clk) begin
    if (a_we) a_mem[a_waddr] <= a_wdata;
    if (w_we) w_mem[w_waddr] <= w_wdata;
  end

  wire advance = !stall;
  // Outputs are quiet while reset is held. Reset is synchronous, so during the reset
  // cycle the state register still holds the interrupted matmul; without the rst_n
  // term a row of C from the cancelled matmul could leave (found by the random test).
  assign ready = rst_n && state == IDLE;
  assign busy  = rst_n && (state == LOAD || state == STREAM);
  assign done  = rst_n && state == DONE;

  // ---- control FSM -------------------------------------------------------
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state <= IDLE;
      step  <= '0;
      m_q   <= '0;
      k_q   <= '0;
      n_q   <= '0;
    end else begin
      case (state)
        IDLE:
        if (start) begin
          state <= LOAD;
          step  <= '0;
          m_q   <= m;
          k_q   <= k;
          n_q   <= n;
        end
        LOAD:
        if (advance) begin
          if (step == TW'(DIM - 1)) begin
            state <= STREAM;
            step  <= '0;
          end else begin
            step <= step + 1'b1;
          end
        end
        STREAM:
        if (advance) begin
          if (step == TW'(m_q) + TW'(SKEW - 1)) state <= DONE;
          else step <= step + 1'b1;
        end
        DONE: state <= IDLE;
        default: state <= IDLE;
      endcase
    end
  end

  // ---- weight load: row `step` of the tile, masked to k x n ----------------
  logic [DIM-1:0] w_load;
  logic [DIM*IN_W-1:0] w_row;
  always_comb begin
    w_load = '0;
    w_row  = '0;
    if (state == LOAD && advance) begin
      w_load[step[$clog2(DIM)-1:0]] = 1'b1;
      for (int c = 0; c < DIM; c++) begin
        if (TW'(step) < TW'(k_q) && c < 32'(n_q))
          w_row[c*IN_W+:IN_W] = w_mem[step[$clog2(DIM)-1:0]][c*IN_W+:IN_W];
      end
    end
  end

  // ---- A buffer read: synchronous, one row ahead ----------------------------
  // Block RAM only has registered reads, so row t is read on the edge that starts
  // stream step t: row 0 on the last load cycle, row t + 1 during step t.
  // A stall holds the address and the data.
  logic [MW-1:0] a_raddr;
  logic a_ren;
  logic [DIM*IN_W-1:0] a_rdata;
  always_comb begin
    a_ren   = 1'b0;
    a_raddr = '0;
    if (state == LOAD && advance && step == TW'(DIM - 1)) a_ren = 1'b1;
    if (state == STREAM && advance) begin
      a_ren   = 1'b1;
      a_raddr = MW'(step + 1'b1);
    end
  end
  always_ff @(posedge clk) begin
    if (a_ren) a_rdata <= a_mem[a_raddr];
  end

  // Whether the row just read is a real row (index < m), and which array rows carry
  // data (index < k). Both are registered next to the read data, so the compare
  // logic is not in front of the multipliers of array row 0 (see docs/SYNTHESIS.md).
  logic a_row_valid;
  logic [DIM-1:0] k_mask;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      a_row_valid <= 1'b0;
      k_mask      <= '0;
    end else begin
      if (a_ren) a_row_valid <= state == LOAD || TW'(step) + 1'b1 < TW'(m_q);
      if (state == IDLE && start) begin
        for (int r = 0; r < DIM; r++) k_mask[r] <= r < 32'(k);
      end
    end
  end

  // ---- input skew: array row r sees A[t - r][r] at stream step t -----------
  logic [DIM*IN_W-1:0] a_now;  // row t of A, or zeros past the end
  always_comb begin
    for (int r = 0; r < DIM; r++) begin
      a_now[r*IN_W+:IN_W] = (a_row_valid && k_mask[r]) ? a_rdata[r*IN_W+:IN_W] : '0;
    end
  end

  // skew[r][j] holds A[t - 1 - j][r]; row r takes stage r - 1.
  logic [IN_W-1:0] skew[DIM][DIM-1];
  logic [DIM*IN_W-1:0] a_left;
  always_comb begin
    a_left[0+:IN_W] = a_now[0+:IN_W];
    for (int r = 1; r < DIM; r++) a_left[r*IN_W+:IN_W] = skew[r][r-1];
  end

  always_ff @(posedge clk) begin
    if (!rst_n || state == LOAD) begin
      for (int r = 0; r < DIM; r++)
      for (int j = 0; j < DIM - 1; j++) skew[r][j] <= '0;
    end else if (state == STREAM && advance) begin
      for (int r = 0; r < DIM; r++) begin
        skew[r][0] <= a_now[r*IN_W+:IN_W];
        for (int j = 1; j < DIM - 1; j++) skew[r][j] <= skew[r][j-1];
      end
    end
  end

  // ---- the array ------------------------------------------------------------
  logic [DIM*ACC_W-1:0] psum_bottom;
  systolic_array #(
      .DIM  (DIM),
      .IN_W (IN_W),
      .ACC_W(ACC_W)
  ) array (
      .clk        (clk),
      .rst_n      (rst_n),
      .en         (state == STREAM && advance),
      .w_load     (w_load),
      .w_row      (w_row),
      .a_left     (a_left),
      .psum_bottom(psum_bottom)
  );

  // ---- output de-skew: column c finishes row m at step m + DIM - 1 + c, so it
  // waits DIM - 1 - c more steps and the whole row leaves together.
  logic [ACC_W-1:0] deskew[DIM][DIM-1];
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      for (int c = 0; c < DIM; c++)
      for (int j = 0; j < DIM - 1; j++) deskew[c][j] <= '0;
    end else if (state == STREAM && advance) begin
      for (int c = 0; c < DIM - 1; c++) begin
        deskew[c][0] <= psum_bottom[c*ACC_W+:ACC_W];
        for (int j = 1; j < DIM - 1; j++) deskew[c][j] <= deskew[c][j-1];
      end
    end
  end

  always_comb begin
    for (int c = 0; c < DIM; c++) begin
      // Column c is delayed DIM - 1 - c steps: the last column not at all.
      if (c == DIM - 1) c_row[c*ACC_W+:ACC_W] = psum_bottom[c*ACC_W+:ACC_W];
      else c_row[c*ACC_W+:ACC_W] = deskew[c][DIM-2-c];
      if (c >= 32'(n_q)) c_row[c*ACC_W+:ACC_W] = '0;
    end
  end

  assign c_valid = busy && state == STREAM && advance && step >= TW'(SKEW);
  assign c_index = MW'(step - TW'(SKEW));

  // ---- argument checks (handshakes are in matmul_engine_sva.sv) -------------
`ifndef SYNTHESIS
  always @(posedge clk) begin
    if (rst_n) begin
      if (state == IDLE && start) begin
        assert (m >= 1 && 32'(m) <= MAX_M) else $error("m out of range");
        assert (k >= 1 && 32'(k) <= DIM) else $error("k out of range");
        assert (n >= 1 && 32'(n) <= DIM) else $error("n out of range");
      end
    end
  end
`endif
endmodule

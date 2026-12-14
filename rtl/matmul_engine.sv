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
    input  logic signed [DIM-1:0][ IN_W-1:0] a_wdata,
    input  logic                             w_we,
    input  logic [    $clog2(DIM)-1:0]       w_waddr,
    input  logic signed [DIM-1:0][ IN_W-1:0] w_wdata,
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
    output logic signed [DIM-1:0][ACC_W-1:0] c_row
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

  logic signed [DIM-1:0][IN_W-1:0] a_mem[MAX_M];
  logic signed [DIM-1:0][IN_W-1:0] w_mem[DIM];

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
  logic signed [DIM-1:0][IN_W-1:0] w_row;
  always_comb begin
    w_load = '0;
    w_row  = '0;
    if (state == LOAD && advance) begin
      w_load[step[$clog2(DIM)-1:0]] = 1'b1;
      for (int c = 0; c < DIM; c++) begin
        if (TW'(step) < TW'(k_q) && c < int'(n_q)) w_row[c] = w_mem[step[$clog2(DIM)-1:0]][c];
      end
    end
  end

  // ---- input skew: array row r sees A[t - r][r] at stream step t -----------
  logic signed [DIM-1:0][IN_W-1:0] a_now;  // row t of A, or zeros past the end
  always_comb begin
    a_now = '0;
    if (state == STREAM && step < TW'(m_q)) begin
      for (int r = 0; r < DIM; r++) begin
        if (r < int'(k_q)) a_now[r] = a_mem[step[MW-1:0]][r];
      end
    end
  end

  // skew[r][j] holds A[t - 1 - j][r]; row r takes stage r - 1.
  logic signed [IN_W-1:0] skew[DIM][DIM-1];
  logic signed [DIM-1:0][IN_W-1:0] a_left;
  always_comb begin
    a_left[0] = a_now[0];
    for (int r = 1; r < DIM; r++) a_left[r] = skew[r][r-1];
  end

  always_ff @(posedge clk) begin
    if (!rst_n || state == LOAD) begin
      for (int r = 0; r < DIM; r++)
      for (int j = 0; j < DIM - 1; j++) skew[r][j] <= '0;
    end else if (state == STREAM && advance) begin
      for (int r = 0; r < DIM; r++) begin
        skew[r][0] <= a_now[r];
        for (int j = 1; j < DIM - 1; j++) skew[r][j] <= skew[r][j-1];
      end
    end
  end

  // ---- the array ------------------------------------------------------------
  logic signed [DIM-1:0][ACC_W-1:0] psum_bottom;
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
  logic signed [ACC_W-1:0] deskew[DIM][DIM-1];
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      for (int c = 0; c < DIM; c++)
      for (int j = 0; j < DIM - 1; j++) deskew[c][j] <= '0;
    end else if (state == STREAM && advance) begin
      for (int c = 0; c < DIM - 1; c++) begin
        deskew[c][0] <= psum_bottom[c];
        for (int j = 1; j < DIM - 1; j++) deskew[c][j] <= deskew[c][j-1];
      end
    end
  end

  always_comb begin
    for (int c = 0; c < DIM; c++) begin
      // Column c is delayed DIM - 1 - c steps: the last column not at all.
      if (c == DIM - 1) c_row[c] = psum_bottom[c];
      else c_row[c] = deskew[c][DIM-2-c];
      if (c >= int'(n_q)) c_row[c] = '0;
    end
  end

  assign c_valid = busy && state == STREAM && advance && step >= TW'(SKEW);
  assign c_index = MW'(step - TW'(SKEW));

  // ---- argument checks (handshakes are in matmul_engine_sva.sv) -------------
`ifndef SYNTHESIS
  always @(posedge clk) begin
    if (rst_n) begin
      if (state == IDLE && start) begin
        assert (m >= 1 && int'(m) <= MAX_M) else $error("m out of range");
        assert (k >= 1 && int'(k) <= DIM) else $error("k out of range");
        assert (n >= 1 && int'(n) <= DIM) else $error("n out of range");
      end
    end
  end
`endif
endmodule

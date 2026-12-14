// UVM test for rtl/mac.sv. One file so it can be pasted into EDA Playground's
// testbench pane (see uvm/README.md). The checks match tb/test_mac.py: a reference model
// of the cell, random inputs biased to the corners, and coverage of the cases that
// matter (signed extremes, weight loads, stalls, resets, accumulator overflow).

`include "uvm_macros.svh"

interface mac_if (input logic clk);
  logic               rst_n, en, w_load;
  logic signed [ 7:0] w_in, a_in;
  logic signed [31:0] psum_in;
  logic signed [ 7:0] a_out;
  logic signed [31:0] psum_out;

  // Drive 1 ns after the edge, sample just before it.
  clocking drv_cb @(posedge clk);
    default output #1ns;
    output rst_n, en, w_load, w_in, a_in, psum_in;
  endclocking
  clocking mon_cb @(posedge clk);
    default input #1step;
    input rst_n, en, w_load, w_in, a_in, psum_in, a_out, psum_out;
  endclocking
endinterface

package mac_uvm_pkg;
  import uvm_pkg::*;

  // ---------------------------------------------------------------- transaction
  class mac_item extends uvm_sequence_item;
    rand bit               rst_n, en, w_load;
    rand bit signed [ 7:0] w_in, a_in;
    rand bit signed [31:0] psum_in;
    // filled in by the monitor: outputs seen at the same edge (results of the previous one)
    bit signed      [ 7:0] a_out;
    bit signed      [31:0] psum_out;

    constraint c_ctrl {
      rst_n dist {1 := 98, 0 := 2};
      en dist {1 := 80, 0 := 20};
      w_load dist {1 := 10, 0 := 90};
    }
    constraint c_corners {
      a_in dist {-128 := 10, 127 := 10, 0 := 5, [-127 : 126] :/ 75};
      w_in dist {-128 := 10, 127 := 10, 0 := 5, [-127 : 126] :/ 75};
      psum_in dist {
        32'sh7fff_ffff := 5, 32'sh8000_0000 := 5,
        [32'sh7fff_0000 : 32'sh7fff_fffe] :/ 10,   // near the top: overflow on add
        [32'sh8000_0001 : 32'sh8000_ffff] :/ 10,   // near the bottom: underflow
        [-32'sd100000 : 32'sd100000] :/ 70
      };
    }

    `uvm_object_utils_begin(mac_item)
      `uvm_field_int(rst_n, UVM_ALL_ON)
      `uvm_field_int(en, UVM_ALL_ON)
      `uvm_field_int(w_load, UVM_ALL_ON)
      `uvm_field_int(w_in, UVM_ALL_ON | UVM_DEC)
      `uvm_field_int(a_in, UVM_ALL_ON | UVM_DEC)
      `uvm_field_int(psum_in, UVM_ALL_ON | UVM_DEC)
    `uvm_object_utils_end

    function new(string name = "mac_item");
      super.new(name);
    endfunction
  endclass

  // ---------------------------------------------------------------- sequences
  class reset_seq extends uvm_sequence #(mac_item);
    `uvm_object_utils(reset_seq)
    function new(string name = "reset_seq");
      super.new(name);
    endfunction
    task body();
      repeat (2) `uvm_do_with(req, {rst_n == 0;})
    endtask
  endclass

  class random_seq extends uvm_sequence #(mac_item);
    `uvm_object_utils(random_seq)
    int unsigned n = 10000;
    function new(string name = "random_seq");
      super.new(name);
    endfunction
    task body();
      repeat (n) `uvm_do(req)
    endtask
  endclass

  // ---------------------------------------------------------------- driver
  class mac_driver extends uvm_driver #(mac_item);
    `uvm_component_utils(mac_driver)
    virtual mac_if vif;
    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction
    function void build_phase(uvm_phase phase);
      if (!uvm_config_db#(virtual mac_if)::get(this, "", "vif", vif))
        `uvm_fatal("NOVIF", "no virtual interface")
    endfunction
    task run_phase(uvm_phase phase);
      forever begin
        seq_item_port.get_next_item(req);
        @(vif.drv_cb);
        vif.drv_cb.rst_n   <= req.rst_n;
        vif.drv_cb.en      <= req.en;
        vif.drv_cb.w_load  <= req.w_load;
        vif.drv_cb.w_in    <= req.w_in;
        vif.drv_cb.a_in    <= req.a_in;
        vif.drv_cb.psum_in <= req.psum_in;
        seq_item_port.item_done();
      end
    endtask
  endclass

  // ---------------------------------------------------------------- monitor
  class mac_monitor extends uvm_monitor;
    `uvm_component_utils(mac_monitor)
    virtual mac_if vif;
    uvm_analysis_port #(mac_item) ap;
    function new(string name, uvm_component parent);
      super.new(name, parent);
      ap = new("ap", this);
    endfunction
    function void build_phase(uvm_phase phase);
      if (!uvm_config_db#(virtual mac_if)::get(this, "", "vif", vif))
        `uvm_fatal("NOVIF", "no virtual interface")
    endfunction
    task run_phase(uvm_phase phase);
      forever begin
        mac_item t;
        @(vif.mon_cb);
        if ($isunknown(vif.mon_cb.rst_n)) continue;  // before the first drive
        t = mac_item::type_id::create("t");
        t.rst_n    = vif.mon_cb.rst_n;
        t.en       = vif.mon_cb.en;
        t.w_load   = vif.mon_cb.w_load;
        t.w_in     = vif.mon_cb.w_in;
        t.a_in     = vif.mon_cb.a_in;
        t.psum_in  = vif.mon_cb.psum_in;
        t.a_out    = vif.mon_cb.a_out;
        t.psum_out = vif.mon_cb.psum_out;
        ap.write(t);
      end
    endtask
  endclass

  // ---------------------------------------------------------------- scoreboard
  // Keeps the same cycle model as tb/models.py. Each sample carries the inputs at
  // an edge and the outputs from the edge before, so: compare, then step the model.
  class mac_scoreboard extends uvm_subscriber #(mac_item);
    `uvm_component_utils(mac_scoreboard)
    bit signed [7:0] weight, a_q;
    bit signed [31:0] psum_q;
    bit started;
    int unsigned checked, errors, overflows;

    covergroup cg with function sample (mac_item t, bit overflow);
      cp_a: coverpoint t.a_in {bins min = {-128}; bins max = {127}; bins zero = {0};
                               bins neg = {[-127 : -1]}; bins pos = {[1 : 126]};}
      cp_w: coverpoint weight {bins min = {-128}; bins max = {127}; bins zero = {0};
                               bins other = {[-127 : -1], [1 : 126]};}
      cp_ctrl: coverpoint {t.rst_n, t.en, t.w_load} {
        bins reset = {3'b000, 3'b001, 3'b010, 3'b011};
        bins stall = {3'b100}; bins stall_load = {3'b101};
        bins run = {3'b110}; bins run_load = {3'b111};
      }
      cp_ovf: coverpoint overflow iff (t.rst_n && t.en) {bins no = {0}; bins yes = {1};}
      x_extremes: cross cp_a, cp_w {
        ignore_bins mid = binsof(cp_a.neg) || binsof(cp_a.pos) || binsof(cp_w.other);
      }
    endgroup

    function new(string name, uvm_component parent);
      super.new(name, parent);
      cg = new();
    endfunction

    function void write(mac_item t);
      longint full;
      bit signed [31:0] sum;
      bit overflow;
      if (started) begin
        checked++;
        if (t.a_out !== a_q || t.psum_out !== psum_q) begin
          errors++;
          `uvm_error("MISMATCH", $sformatf("a_out %0d (want %0d) psum_out %0d (want %0d)",
                                            t.a_out, a_q, t.psum_out, psum_q))
        end
      end
      full = longint'(t.psum_in) + longint'(t.a_in) * longint'(weight);
      sum = full[31:0];  // wraps like the 32-bit adder
      overflow = (full != longint'(sum));
      cg.sample(t, overflow);
      if (!t.rst_n) begin
        weight = 0; a_q = 0; psum_q = 0; started = 1;
        return;
      end
      if (t.en) begin
        a_q = t.a_in;
        psum_q = sum;
        if (overflow) overflows++;
      end
      if (t.w_load) weight = t.w_in;  // after the multiply: it uses the old weight
    endfunction

    function void report_phase(uvm_phase phase);
      `uvm_info("SCORE", $sformatf("%0d cycles checked, %0d errors, %0d overflows, coverage %.1f%%",
                                   checked, errors, overflows, cg.get_inst_coverage()), UVM_NONE)
      if (checked < 1000) `uvm_error("SCORE", "too few cycles checked")
    endfunction
  endclass

  // ---------------------------------------------------------------- env and test
  class mac_env extends uvm_env;
    `uvm_component_utils(mac_env)
    uvm_sequencer #(mac_item) sqr;
    mac_driver drv;
    mac_monitor mon;
    mac_scoreboard sb;
    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction
    function void build_phase(uvm_phase phase);
      sqr = uvm_sequencer#(mac_item)::type_id::create("sqr", this);
      drv = mac_driver::type_id::create("drv", this);
      mon = mac_monitor::type_id::create("mon", this);
      sb  = mac_scoreboard::type_id::create("sb", this);
    endfunction
    function void connect_phase(uvm_phase phase);
      drv.seq_item_port.connect(sqr.seq_item_export);
      mon.ap.connect(sb.analysis_export);
    endfunction
  endclass

  class mac_random_test extends uvm_test;
    `uvm_component_utils(mac_random_test)
    mac_env env;
    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction
    function void build_phase(uvm_phase phase);
      env = mac_env::type_id::create("env", this);
    endfunction
    task run_phase(uvm_phase phase);
      reset_seq rs = reset_seq::type_id::create("rs");
      random_seq rnd = random_seq::type_id::create("rnd");
      phase.raise_objection(this);
      rs.start(env.sqr);
      rnd.start(env.sqr);
      #20ns;  // let the monitor see the last edge
      phase.drop_objection(this);
    endtask
  endclass
endpackage

module tb_top;
  import uvm_pkg::*;
  import mac_uvm_pkg::*;

  logic clk = 0;
  always #5ns clk = ~clk;

  mac_if vif (clk);
  mac dut (
      .clk(clk), .rst_n(vif.rst_n), .en(vif.en), .w_load(vif.w_load),
      .w_in(vif.w_in), .a_in(vif.a_in), .psum_in(vif.psum_in),
      .a_out(vif.a_out), .psum_out(vif.psum_out)
  );

  initial begin
    uvm_config_db#(virtual mac_if)::set(null, "*", "vif", vif);
    run_test("mac_random_test");
  end
endmodule

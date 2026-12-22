// Copyright 2026 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51

// Kai Berszin <kberszin@iis.ee.ethz.ch>

// relobi_encoder -> relobi_tmr_decoder -> 3 copies of a memory subordinate.
//  - writes and reads go through without faults
//  - a wrong rdata in copy 1 is voted out and sets r_fault_o
//  - a flipped address bit sets decoder_fault_o[0] once, in the handshake cycle only

`include "obi/typedef.svh"

module tb_relobi_tmr_decoder;

  localparam obi_pkg::obi_cfg_t Cfg = obi_pkg::ObiDefaultConfig;
  localparam int unsigned NumWords = 16;

  `OBI_TYPEDEF_MINIMAL_A_OPTIONAL(a_optional_t)
  `OBI_TYPEDEF_MINIMAL_R_OPTIONAL(r_optional_t)
  `OBI_TYPEDEF_A_CHAN_T(obi_a_chan_t, Cfg.AddrWidth, Cfg.DataWidth, Cfg.IdWidth, a_optional_t)
  `OBI_TYPEDEF_DEFAULT_REQ_T(obi_req_t, obi_a_chan_t)
  `OBI_TYPEDEF_R_CHAN_T(obi_r_chan_t, Cfg.DataWidth, Cfg.IdWidth, r_optional_t)
  `OBI_TYPEDEF_RSP_T(obi_rsp_t, obi_r_chan_t)
  `RELOBI_TYPEDEF_ALL_WITH_OPTIONAL(rel, Cfg, a_optional_t, r_optional_t)

  logic clk = 1'b0, rst_n = 1'b0;
  always #5ns clk = ~clk;

  obi_req_t           mgr_req;
  obi_rsp_t           mgr_rsp;
  rel_req_t           rel_req, rel_req_flip, rel_req_dut;
  rel_rsp_t           rel_rsp;
  obi_req_t [2:0]     sbr_req;
  obi_rsp_t [2:0]     sbr_rsp, sbr_rsp_dut;
  logic     [1:0]     decoder_fault;
  logic               r_fault, flip_en, corrupt_en, gnt_en;
  int unsigned        errors = 0, decoder_fault_cycles = 0, r_fault_cycles = 0;

  relobi_encoder #(
    .Cfg          ( Cfg          ),
    .relobi_req_t ( rel_req_t    ),
    .relobi_rsp_t ( rel_rsp_t    ),
    .obi_req_t    ( obi_req_t    ),
    .obi_rsp_t    ( obi_rsp_t    ),
    .a_optional_t ( a_optional_t ),
    .r_optional_t ( r_optional_t )
  ) i_encoder (
    .req_i     ( mgr_req ),
    .rsp_o     ( mgr_rsp ),
    .rel_req_o ( rel_req ),
    .rel_rsp_i ( rel_rsp ),
    .fault_o   (         )
  );

  assign rel_req_dut = flip_en ? rel_req ^ rel_req_flip : rel_req;

  relobi_tmr_decoder #(
    .ObiCfg          ( Cfg          ),
    .relobi_req_t    ( rel_req_t    ),
    .relobi_rsp_t    ( rel_rsp_t    ),
    .relobi_r_chan_t ( rel_r_chan_t ),
    .obi_req_t       ( obi_req_t    ),
    .obi_rsp_t       ( obi_rsp_t    ),
    .a_optional_t    ( a_optional_t ),
    .r_optional_t    ( r_optional_t )
  ) i_dut (
    .rel_req_i       ( rel_req_dut   ),
    .rel_rsp_o       ( rel_rsp       ),
    .req_o           ( sbr_req       ),
    .rsp_i           ( sbr_rsp_dut   ),
    .decoder_fault_o ( decoder_fault ),
    .r_fault_o       ( r_fault       )
  );

  // Subordinate copies: grant while gnt_en is set, respond one cycle after the grant
  for (genvar i = 0; i < 3; i++) begin : gen_sbr
    logic [Cfg.DataWidth-1:0] mem [NumWords];
    assign sbr_rsp[i].gnt = sbr_req[i].req & gnt_en;
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        sbr_rsp[i].rvalid <= 1'b0;
        sbr_rsp[i].r      <= '0;
      end else begin
        sbr_rsp[i].rvalid <= sbr_req[i].req & gnt_en;
        if (sbr_req[i].req & gnt_en) begin
          if (sbr_req[i].a.we) mem[sbr_req[i].a.addr[2+:$clog2(NumWords)]] <= sbr_req[i].a.wdata;
          sbr_rsp[i].r.rdata <= mem[sbr_req[i].a.addr[2+:$clog2(NumWords)]];
          sbr_rsp[i].r.rid   <= sbr_req[i].a.aid;
        end
      end
    end
  end

  always_comb begin
    sbr_rsp_dut = sbr_rsp;
    if (corrupt_en) sbr_rsp_dut[1].r.rdata = ~sbr_rsp[1].r.rdata;
  end

  always @(posedge clk) begin
    if (rst_n) begin
      if (|decoder_fault) decoder_fault_cycles++;
      if (r_fault)        r_fault_cycles++;
      if (decoder_fault[1]) begin
        $error("[TB] uncorrectable decoder fault");
        errors++;
      end
    end
  end

  task automatic access(input logic we, input logic [31:0] addr, input logic [31:0] wdata,
                        output logic [31:0] rdata);
    @(negedge clk);
    mgr_req.req     = 1'b1;
    mgr_req.a.we    = we;
    mgr_req.a.addr  = addr;
    mgr_req.a.wdata = wdata;
    do @(posedge clk); while (!mgr_rsp.gnt);   // the handshake happens at this edge
    @(negedge clk);
    mgr_req.req = 1'b0;
    while (!mgr_rsp.rvalid) @(negedge clk);
    rdata = mgr_rsp.r.rdata;
    if (mgr_rsp.r.err) begin
      $error("[TB] err response for 0x%h", addr);
      errors++;
    end
  endtask

  task automatic check_read(input logic [31:0] addr, input logic [31:0] exp, input string what);
    logic [31:0] rdata;
    access(1'b0, addr, '0, rdata);
    if (rdata !== exp) begin
      $error("[TB] %s: read 0x%h from 0x%h, expected 0x%h", what, rdata, addr, exp);
      errors++;
    end
  endtask

  task automatic check_faults(input string what, input int unsigned exp_decoder,
                              input bit exp_r);
    if (decoder_fault_cycles != exp_decoder) begin
      $error("[TB] %s: decoder_fault_o set for %0d cycles, expected %0d", what,
             decoder_fault_cycles, exp_decoder);
      errors++;
    end
    if ((r_fault_cycles != 0) != exp_r) begin
      $error("[TB] %s: r_fault_o set for %0d cycles", what, r_fault_cycles);
      errors++;
    end
    decoder_fault_cycles = 0;
    r_fault_cycles       = 0;
  endtask

  initial begin
    logic [31:0] unused;
    mgr_req      = '0;
    flip_en      = 1'b0;
    corrupt_en   = 1'b0;
    gnt_en       = 1'b1;
    rel_req_flip = '0;
    rel_req_flip.a.addr[5] = 1'b1;
    repeat (3) @(negedge clk);
    rst_n = 1'b1;

    for (int unsigned i = 0; i < 4; i++) access(1'b1, 4 * i, 32'hc0de_0000 + i, unused);
    for (int unsigned i = 0; i < 4; i++) check_read(4 * i, 32'hc0de_0000 + i, "no fault");
    repeat (2) @(negedge clk);
    check_faults("no fault", 0, 1'b0);

    corrupt_en = 1'b1;
    check_read(4, 32'hc0de_0001, "wrong rdata in copy 1");
    corrupt_en = 1'b0;
    check_faults("wrong rdata in copy 1", 0, 1'b1);

    // The flipped bit is there for 4 cycles before the grant: one fault pulse only
    gnt_en  = 1'b0;
    flip_en = 1'b1;
    fork
      access(1'b1, 32'h8, 32'h5a5a_5a5a, unused);
      begin
        repeat (4) @(negedge clk);
        if (decoder_fault_cycles != 0) begin
          $error("[TB] decoder_fault_o set while the request waits for gnt");
          errors++;
        end
        gnt_en = 1'b1;
      end
    join
    flip_en = 1'b0;
    check_faults("flipped address bit", 1, 1'b0);
    check_read(32'h8, 32'h5a5a_5a5a, "after the flipped address bit");

    $display("[TB] %s: %0d errors", errors ? "FAIL" : "PASS", errors);
    $finish;
  end

endmodule

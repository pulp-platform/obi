// Copyright 2026 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51

`include "obi/typedef.svh"

module tb_obi_demux;
  bit no_rready_done, rready_done;
  tb_obi_demux_case #(.UseRReady(1'b0)) no_rready (.done_o(no_rready_done));
  tb_obi_demux_case #(.UseRReady(1'b1)) with_rready (.done_o(rready_done));

  initial begin
    wait (no_rready_done && rready_done);
    $display("OBI demux passed with and without RReady");
    $finish;
  end
endmodule

module tb_obi_demux_case #(
  parameter bit UseRReady = 1'b0
) (
  output bit done_o
);
  timeunit 1ns;
  timeprecision 1ps;

  localparam time CyclTime = 10ns;
  localparam time ApplTime = 2ns;

  function automatic obi_pkg::obi_cfg_t cfg();
    obi_pkg::obi_cfg_t c = obi_pkg::ObiDefaultConfig;
    c.UseRReady = UseRReady;
    c.CombGnt = 1'b1;
    return c;
  endfunction

  localparam obi_pkg::obi_cfg_t ObiCfg = cfg();
  `OBI_TYPEDEF_ALL(obi, ObiCfg)
  typedef obi_req_t req_t;
  typedef obi_rsp_t rsp_t;

  logic clk, rst_n, select;
  req_t sub_req;
  rsp_t sub_rsp;
  req_t [1:0] mgr_req;
  rsp_t [1:0] mgr_rsp;

  obi_demux #(
    .ObiCfg(cfg()),
    .obi_req_t(req_t),
    .obi_rsp_t(rsp_t),
    .NumMgrPorts(2),
    .NumMaxTrans(4)
  ) dut (
    .clk_i(clk),
    .rst_ni(rst_n),
    .sbr_port_select_i(select),
    .sbr_port_req_i(sub_req),
    .sbr_port_rsp_o(sub_rsp),
    .mgr_ports_req_o(mgr_req),
    .mgr_ports_rsp_i(mgr_rsp)
  );

  clk_rst_gen #(
    .ClkPeriod   (CyclTime),
    .RstClkCycles(1)
  ) i_clk_rst_gen (
    .clk_o (clk),
    .rst_no(rst_n)
  );

  task automatic tick();
    @(posedge clk);
    #ApplTime;
  endtask

  initial begin
    sub_req = '0;
    mgr_rsp = '0;
    select = '0;
    @(posedge rst_n);
    tick();
    sub_req.req = 1;
    sub_req.a.addr = 32'h1000;
    sub_req.rready = 1;
    mgr_rsp[0].gnt = 1;
    mgr_rsp[1].gnt = 1;
    #1;
    if (!mgr_req[0].req || !sub_rsp.gnt || mgr_req[1].req)
      $fatal(1, "Initial request was not forwarded to port 0");
    tick();

    select = 1;
    sub_req.a.addr = 32'h2000;
    #1;
    if (mgr_req[1].req || sub_rsp.gnt)
      $fatal(1, "Port 1 forwarded before the old response");
    if (UseRReady) begin
      sub_req.rready = 0;
      mgr_rsp[0].rvalid = 1;
      mgr_rsp[0].r.rdata = 32'h1234;
      tick();
      if (mgr_req[1].req || !sub_rsp.rvalid || sub_rsp.r.rdata != 32'h1234)
        $fatal(1, "A stalled response lost its original port");
      sub_req.rready = 1;
    end else begin
      mgr_rsp[0].rvalid = 1;
      mgr_rsp[0].r.rdata = 32'h1234;
    end

    // R-24: a transition on rvalid must not forward a different
    // destination's request before the retirement edge.
    #1;
    if (mgr_req[1].req || sub_rsp.gnt || !sub_rsp.rvalid)
      $fatal(1, "UseRReady=%0d: cross-port request depended on rvalid", UseRReady);
    tick();
    mgr_rsp[0].rvalid = 0;
    #1;
    if (!mgr_req[1].req || !sub_rsp.gnt || mgr_req[1].a.addr != 32'h2000)
      $fatal(1, "Port 1 did not open after the old response retired");
    tick();

    // Back-to-back requests to the same destination remain possible.
    sub_req.a.addr = 32'h2004;
    #1;
    if (!mgr_req[1].req || !sub_rsp.gnt || mgr_req[1].a.addr != 32'h2004)
      $fatal(1, "Same-destination request was unnecessarily stalled");
    tick();
    sub_req.req = 0;
    mgr_rsp[1].rvalid = 1;
    mgr_rsp[1].r.rdata = 32'habcd;
    #1;
    if (!sub_rsp.rvalid || sub_rsp.r.rdata != 32'habcd)
      $fatal(1, "Port 1 response was not routed back");
    tick();
    mgr_rsp[1].r.rdata = 32'hface;
    #1;
    if (!sub_rsp.rvalid || sub_rsp.r.rdata != 32'hface)
      $fatal(1, "Second outstanding response was not routed back");
    tick();
    mgr_rsp[1].rvalid = 0;

    // Switch back to port 0 once port 1 has drained.
    select = 0;
    sub_req.req = 1;
    sub_req.a.addr = 32'h3000;
    #1;
    if (!mgr_req[0].req || !sub_rsp.gnt || mgr_req[1].req || mgr_req[0].a.addr != 32'h3000)
      $fatal(1, "Switch back to port 0 failed");
    tick();

    // Fill up to NumMaxTrans outstanding requests, then the next one stalls.
    for (int i = 1; i < 4; i++) begin
      #1;
      if (!sub_rsp.gnt)
        $fatal(1, "Request %0d stalled before NumMaxTrans", i);
      tick();
    end
    #1;
    if (mgr_req[0].req || sub_rsp.gnt)
      $fatal(1, "Request beyond NumMaxTrans was not stalled");

    // Retire one response, with backpressure if rready is used.
    mgr_rsp[0].rvalid = 1;
    mgr_rsp[0].r.rdata = 32'h5555;
    if (UseRReady) begin
      sub_req.rready = 0;
      #1;
      if (mgr_req[0].rready || mgr_req[1].rready)
        $fatal(1, "rready was not forwarded to the manager ports");
      tick();
      #1;
      if (sub_rsp.gnt || !sub_rsp.rvalid || sub_rsp.r.rdata != 32'h5555)
        $fatal(1, "A stalled port 0 response retired early");
      sub_req.rready = 1;
    end
    #1;
    if (!sub_rsp.rvalid || sub_rsp.r.rdata != 32'h5555)
      $fatal(1, "Port 0 response was not routed back");
    tick();
    mgr_rsp[0].rvalid = 0;
    #1;
    if (!mgr_req[0].req || !sub_rsp.gnt)
      $fatal(1, "Requests did not resume after a response retired");
    tick();
    done_o = 1;
  end
endmodule

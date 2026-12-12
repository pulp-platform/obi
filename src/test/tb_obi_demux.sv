// Copyright 2026 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51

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
  function automatic obi_pkg::obi_cfg_t cfg();
    obi_pkg::obi_cfg_t c = obi_pkg::ObiDefaultConfig;
    c.UseRReady = UseRReady;
    return c;
  endfunction

  typedef struct packed {
    logic req;
    logic [31:0] a;
    logic rready;
  } req_t;
  typedef struct packed {
    logic gnt;
    logic rvalid;
    logic [31:0] r;
  } rsp_t;

  bit clk, rst_n, select;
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

  task automatic tick();
    #5 clk = 1;
    #5 clk = 0;
  endtask

  initial begin
    sub_req = '0;
    mgr_rsp = '0;
    tick();
    rst_n = 1;
    sub_req.req = 1;
    sub_req.a = 32'h1000;
    sub_req.rready = 1;
    mgr_rsp[0].gnt = 1;
    mgr_rsp[1].gnt = 1;
    #1;
    if (!mgr_req[0].req || !sub_rsp.gnt || mgr_req[1].req)
      $fatal(1, "Initial request was not forwarded to port 0");
    tick();

    select = 1;
    sub_req.a = 32'h2000;
    #1;
    if (mgr_req[1].req || sub_rsp.gnt)
      $fatal(1, "Port 1 forwarded before the old response");
    if (UseRReady) begin
      sub_req.rready = 0;
      mgr_rsp[0].rvalid = 1;
      mgr_rsp[0].r = 32'h1234;
      tick();
      if (mgr_req[1].req || !sub_rsp.rvalid || sub_rsp.r != 32'h1234)
        $fatal(1, "A stalled response lost its original port");
      sub_req.rready = 1;
    end else begin
      mgr_rsp[0].rvalid = 1;
      mgr_rsp[0].r = 32'h1234;
    end

    // R-21.1: a transition on rvalid must not forward a different
    // destination's request before the retirement edge.
    #1;
    if (mgr_req[1].req || sub_rsp.gnt || !sub_rsp.rvalid)
      $fatal(1, "UseRReady=%0d: cross-port request depended on rvalid", UseRReady);
    tick();
    mgr_rsp[0].rvalid = 0;
    #1;
    if (!mgr_req[1].req || !sub_rsp.gnt || mgr_req[1].a != 32'h2000)
      $fatal(1, "Port 1 did not open after the old response retired");
    tick();

    // Back-to-back requests to the same destination remain possible.
    sub_req.a = 32'h2004;
    #1;
    if (!mgr_req[1].req || !sub_rsp.gnt || mgr_req[1].a != 32'h2004)
      $fatal(1, "Same-destination request was unnecessarily stalled");
    tick();
    sub_req.req = 0;
    mgr_rsp[1].rvalid = 1;
    mgr_rsp[1].r = 32'habcd;
    #1;
    if (!sub_rsp.rvalid || sub_rsp.r != 32'habcd)
      $fatal(1, "Port 1 response was not routed back");
    tick();
    mgr_rsp[1].r = 32'hface;
    #1;
    if (!sub_rsp.rvalid || sub_rsp.r != 32'hface)
      $fatal(1, "Second outstanding response was not routed back");
    tick();
    done_o = 1;
  end
endmodule

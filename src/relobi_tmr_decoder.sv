// Copyright 2026 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51

// Kai Berszin <kberszin@iis.ee.ethz.ch>

/// Connects a relOBI subordinate port to the 3 copies of a TMR subordinate. Each copy
/// decodes the relOBI request itself and drives its own gnt and rvalid. The R channels of
/// the copies are voted.
module relobi_tmr_decoder #(
  parameter obi_pkg::obi_cfg_t ObiCfg = obi_pkg::ObiDefaultConfig,

  parameter type relobi_req_t    = logic,
  parameter type relobi_rsp_t    = logic,
  parameter type relobi_r_chan_t = logic,
  parameter type obi_req_t       = logic,
  parameter type obi_rsp_t       = logic,
  parameter type a_optional_t    = logic,
  parameter type r_optional_t    = logic
) (
  input  relobi_req_t       rel_req_i,
  output relobi_rsp_t       rel_rsp_o,

  output obi_req_t    [2:0] req_o,
  input  obi_rsp_t    [2:0] rsp_i,

  /// Decoder faults of all copies, [0] correctable and [1] uncorrectable. Set only in the
  /// cycle of a handshake, thus one pulse for each transfer.
  output logic        [1:0] decoder_fault_o,
  /// The R channels of the copies disagree. A copy keeps its last response, thus this is a
  /// level until the next response.
  output logic              r_fault_o
);

  relobi_rsp_t    [2:0]      copy_rsp;
  relobi_r_chan_t [2:0]      copy_r;
  logic           [2:0][1:0] copy_fault;
  logic           [2:0]      copy_hs;

  for (genvar i = 0; i < 3; i++) begin : gen_copy
    relobi_decoder #(
      .Cfg          ( ObiCfg       ),
      .relobi_req_t ( relobi_req_t ),
      .relobi_rsp_t ( relobi_rsp_t ),
      .obi_req_t    ( obi_req_t    ),
      .obi_rsp_t    ( obi_rsp_t    ),
      .a_optional_t ( a_optional_t ),
      .r_optional_t ( r_optional_t )
    ) i_decoder (
      .rel_req_i ( rel_req_i     ),
      .rel_rsp_o ( copy_rsp[i]   ),
      .req_o     ( req_o[i]      ),
      .rsp_i     ( rsp_i[i]      ),
      .fault_o   ( copy_fault[i] )
    );

    // The decoder checks the request in each cycle, also while it waits for gnt
    assign copy_hs[i]          = req_o[i].req & rsp_i[i].gnt;
    assign copy_r[i]           = copy_rsp[i].r;
    assign rel_rsp_o.gnt[i]    = copy_rsp[i].gnt[0];
    assign rel_rsp_o.rvalid[i] = copy_rsp[i].rvalid[0];
  end

  relobi_tmr_r #(
    .ObiCfg       ( ObiCfg          ),
    .obi_r_chan_t ( relobi_r_chan_t ),
    .r_optional_t ( r_optional_t    )
  ) i_r_voter (
    .three_r_i ( copy_r      ),
    .voted_r_o ( rel_rsp_o.r ),
    .fault_o   ( r_fault_o   )
  );

  assign decoder_fault_o = ({2{copy_hs[0]}} & copy_fault[0]) |
                           ({2{copy_hs[1]}} & copy_fault[1]) |
                           ({2{copy_hs[2]}} & copy_fault[2]);

endmodule

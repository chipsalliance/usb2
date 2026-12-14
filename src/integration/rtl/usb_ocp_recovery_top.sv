// SPDX-License-Identifier: Apache-2.0
//------------------------------------------------------------------------------
// usb_ocp_recovery_top.sv
//
// OCP Recovery v1.1 USB transport integration wrapper.  This module accepts
// the pre-filtered EP0 recovery stream from usb_ocp_recovery_post_sync_arb, decodes the
// class request, arbitrates USB-vs-external register access, and connects the
// regblock, CMS FIFO backing store, and protocol-error state.
//
// Instantiates:
//   A2 : usb_ocp_recovery_ctrl_decode (SV)
//   A3 : usb_ocp_recovery_rb_adapter + peakrdl-generated usb_ocp_recovery
//        (regblock from third_party/usb2/systemrdl/usb_ocp_recovery_reg.rdl)
//   A4 : usb_ocp_recovery_cms_fifo    (SV)
//
// Clock / Reset:
//   Single clock `clk`, synchronous active-low `rst_ni`.
//------------------------------------------------------------------------------

module usb_ocp_recovery_top
  import usb_ocp_recovery_pkg::*;
#(
  parameter int           FIFO_DEPTH_DWORDS = usb_ocp_recovery_pkg::OCP_FIFO_PHYSICAL_DEPTH_DWORDS,
  parameter int           RECOVERY_LOCAL_ADDR_WIDTH =
      usb_ocp_recovery_pkg::OCP_RECOVERY_APERTURE_ADDR_W
)(
  input  logic                    clk,
  input  logic                    rst_ni,

  //----------------------------------------------------------------------------
  // Upper-side 32-bit control-transfer surface driven by VHDL
  // usb_ocp_recovery_post_sync_arb.
  //----------------------------------------------------------------------------
  input  logic                    rec_setup_pkt_vld,
  input  logic [63:0]             rec_setup_pkt,
  input  logic [11:0]             rec_setup_generation,
  input  logic                    rec_setup_owner_ocp,
  input  logic [2:0]              rec_post_sync_arb_state,

  input  logic [31:0]             rec_ctrl_out_data,
  input  logic                    rec_ctrl_out_vld,
  input  logic                    rec_ctrl_out_last,
  output logic                    rec_ctrl_out_rdy,

  output logic [31:0]             rec_ctrl_in_data,
  output logic [3:0]              rec_ctrl_in_be,
  output logic                    rec_ctrl_in_vld,
  output logic                    rec_ctrl_in_last,
  input  logic                    rec_ctrl_in_rdy,
  output logic [6:0]              rec_ctrl_in_resp_bytes,
  output logic                    rec_ctrl_in_resp_known,

  output logic                    rec_ctrl_set_stall,
  input  logic                    rec_ctrl_xfer_done,
  input  logic                    rec_ctrl_xfer_abort,
  input  logic                    rec_ctrl_fifo_batch_abort,
  input  logic                    rec_ctrl_fifo_batch_reset,
  input  logic                    rec_ctrl_length_error,
  input  logic                    rec_ctrl_crc_error,

  // Emergency-fallback path-disable control: mirrors CALIPTRA_CTRL.OCP_PATH_DISABLE
  // (regblock field, EXT/firmware write-only via cpuif_req/swwe gating -- see
  // rb_hwif_in assignment below) out to the VHDL arbiter
  // (usb_ocp_recovery_post_sync_arb ocp_path_disable_i), which forces legacy
  // SIE pass-through when set. Both this module and the arbiter live in
  // dev_axi_aclk, so no synchronizer is needed for this same-domain
  // registered signal.
  output logic                    rec_ocp_path_disable,
  output logic                    rec_ocp_claim_abort,
  output logic                    rec_fw_protocol_error_req,
  output logic [6:0]              rec_fifo_free_dwords,
  input  logic                    rec_fifo_reservation_active,

  //----------------------------------------------------------------------------
  // AHB slave for the aperture-local Recovery register window.
  //----------------------------------------------------------------------------
  input  logic [RECOVERY_LOCAL_ADDR_WIDTH-1:0] rec_ahb_haddr,
  input  logic [1:0]              rec_ahb_htrans,
  input  logic [2:0]              rec_ahb_hsize,
  input  logic                    rec_ahb_hwrite,
  input  logic [31:0]             rec_ahb_hwdata,
  input  logic                    rec_ahb_hsel,
  input  logic                    rec_ahb_hreadyin,
  output logic [31:0]             rec_ahb_hrdata,
  output logic                    rec_ahb_hreadyout,
  output logic [1:0]              rec_ahb_hresp,

  //----------------------------------------------------------------------------
  // Recovery data-plane sideband.
  //----------------------------------------------------------------------------
  output logic                    payload_available,
  output logic                    recovery_image_activated
);

  //////////////////////////////////////////////////////////////////////////////
  // Internal wiring
  //////////////////////////////////////////////////////////////////////////////

  // --- A2 (USB master) reg-bus (word-wide; offset is a WORD index) ---
  logic [7:0]                 usb_rb_cmd;
  logic [15:0]                usb_rb_offset;
  logic                       usb_rb_wr;
  logic                       usb_rb_rd;
  logic [31:0]                usb_rb_wdata;
  logic [3:0]                 usb_rb_wstrb;
  logic [31:0]                usb_rb_rdata;
  logic                       usb_rb_ack;
  logic                       usb_rb_err;
  logic                       usb_is_fifo_cmd;
  logic [31:0]                usb_hw_rdata;
  logic                       usb_hw_ack;
  logic                       usb_hw_err;
  logic                       usb_protocol_error_set;
  logic                       decode_protocol_error_vld;
  logic [7:0]                 decode_protocol_error_code;
  logic                       fw_protocol_error_req;
  logic                       fw_protocol_error_accept;
  logic                       device_id_cmd_enabled;
  logic                       device_reset_cmd_enabled;
  logic                       vendor_cmd_enabled;

  logic [7:0]                 usb_device_reset_ctrl_next;
  logic                       usb_device_reset_ctrl_we;
  logic [7:0]                 usb_device_reset_forced_next;
  logic                       usb_device_reset_forced_we;
  logic [7:0]                 usb_device_reset_iface_next;
  logic                       usb_device_reset_iface_we;
  logic [7:0]                 usb_recovery_ctrl_cms_next;
  logic                       usb_recovery_ctrl_cms_we;
  logic [7:0]                 usb_recovery_ctrl_img_sel_next;
  logic                       usb_recovery_ctrl_img_sel_we;
  logic [7:0]                 usb_recovery_ctrl_activate_next;
  logic                       usb_recovery_ctrl_activate_we;
  logic [7:0]                 usb_vendor_next;
  logic                       usb_vendor_we;

  // --- USB direct FIFO command path into A4 (32-bit word + byte strobe) ---
  logic                       fifo_rb_sel;
  logic [7:0]                 fifo_rb_cmd;
  logic [15:0]                fifo_rb_offset;
  logic                       fifo_rb_wr;
  logic                       fifo_rb_rd;
  logic [31:0]                fifo_rb_wdata;
  logic [3:0]                 fifo_rb_wstrb;
  logic [31:0]                fifo_rb_rdata;
  logic                       fifo_rb_ack;
  logic                       fifo_rb_err;
  logic                       usb_fifo_req;
  logic                       usb_fifo_packet_active_q;
  logic                       fifo_batch_reset_q;
  logic                       fifo_batch_reset_start;
  logic                       usb_fifo_owned;
  logic [3:0]                 cpuif_wr_strb;
  logic                       ext_fifo_ctrl_0_access;
  logic                       ext_fifo_ctrl_1_access;
  logic                       ext_fifo_data_read;
  logic                       ext_fifo_data_write;

  // --- AHB slave client into the EXT/CPUif adapter ---
  logic                       ahb_dv;
  logic                       ahb_hld;
  logic                       ahb_err;
  logic                       ahb_write;
  logic [31:0]                ahb_wdata;
  logic [RECOVERY_LOCAL_ADDR_WIDTH-1:0] ahb_addr;
  logic [31:0]                ahb_rdata;
  logic                       ahb_hresp;

  // OCP Recovery v1.1 Sec 9.2 defines PROTOCOL_ERROR clear-on-read for the
  // Recovery Agent USB command. The control decoder pulses this only after a
  // completed USB DEVICE_STATUS read; firmware cpuif reads are non-destructive.
  logic                       proto_err_rd_pulse;
  logic [7:0]                 protocol_error_q;
  logic                       ocp_claim_abort_clear;
  logic                       protocol_error_general_clear;

  // --- adapter <-> regblock cpuif passthrough ---
  logic        cpuif_req;
  logic        cpuif_req_is_wr;
  logic [OCP_RECOVERY_APERTURE_ADDR_W-1:0] cpuif_addr;
  logic [31:0] cpuif_wr_data;
  logic [31:0] cpuif_wr_biten;
  logic        cpuif_rd_ack;
  logic        cpuif_rd_err;
  logic [31:0] cpuif_rd_data;
  logic        cpuif_wr_ack;
  logic        cpuif_wr_err;

  // --- regblock hwif structs ---
  usb_ocp_recovery_reg_pkg::usb_ocp_recovery_reg__in_t  rb_hwif_in;
  usb_ocp_recovery_reg_pkg::usb_ocp_recovery_reg__out_t rb_hwif_out;

  // USB Recovery Agent hardware endpoint. This path consumes the ctrl_decode
  // command stream without touching the firmware CPUif. FIFO commands are
  // identified here but selected only by the response mux below.
  logic        usb_hw_access;
  logic        usb_hw_supported_cmd;
  logic [15:0] usb_hw_cmd_len;
  logic [15:0] usb_hw_byte_offset;

  // --- A4 status (image push not used in EP0-only mode but A4 still drives) ---
  logic                       image_push_done;
  logic                       fifo_overflow;
  logic                       batch_aborted;
  logic [$clog2(FIFO_DEPTH_DWORDS+1)-1:0] fifo_free_dwords;
  logic [$clog2(FIFO_DEPTH_DWORDS+1)-1:0] fifo_image_remaining_dwords;

  // --- INDIRECT_FIFO_* values from A4 (cms_fifo) into the A3 regblock.
  //     CTRL fields are stored read-back mirrors. STATUS and DATA are
  //     storage-less live hwif views of cms_fifo. ---
  logic [7:0]                 fifo_ctrl_cms;
  logic                       fifo_ctrl_reset;
  logic [31:0]                fifo_ctrl_image_size;
  logic [31:0]                fifo_status_word_0;
  logic [31:0]                fifo_status_word_1;
  logic [31:0]                fifo_status_word_2;
  logic [31:0]                fifo_status_word_3;
  logic [31:0]                fifo_status_word_4;
  logic [31:0]                fifo_data_peek;

  logic       usb_req_now;

`ifndef SYNTHESIS
  // synopsys translate_off
  initial begin
    assert (RECOVERY_LOCAL_ADDR_WIDTH == OCP_RECOVERY_APERTURE_ADDR_W)
      else $fatal(1, "Recovery AHB address width must match the register aperture");
  end
  // synopsys translate_on
`endif

  ahb_slv_sif #(
    .AHB_DATA_WIDTH   (32),
    .CLIENT_DATA_WIDTH(32),
    .AHB_ADDR_WIDTH   (RECOVERY_LOCAL_ADDR_WIDTH),
    .CLIENT_ADDR_WIDTH(RECOVERY_LOCAL_ADDR_WIDTH)
  ) u_rec_ahb_slv_sif (
    .hclk       (clk),
    .hreset_n   (rst_ni),
    .haddr_i    (rec_ahb_haddr),
    .hwdata_i   (rec_ahb_hwdata),
    .hsel_i     (rec_ahb_hsel),
    .hwrite_i   (rec_ahb_hwrite),
    .hready_i   (rec_ahb_hreadyin),
    .htrans_i   (rec_ahb_htrans),
    .hsize_i    (rec_ahb_hsize),
    .hresp_o    (ahb_hresp),
    .hreadyout_o(rec_ahb_hreadyout),
    .hrdata_o   (rec_ahb_hrdata),
    .dv         (ahb_dv),
    .hld        (ahb_hld),
    .err        (ahb_err),
    .write      (ahb_write),
    .wdata      (ahb_wdata),
    .addr       (ahb_addr),
    .rdata      (ahb_rdata)
  );

  assign rec_ahb_hresp = {1'b0, ahb_hresp};

  assign usb_req_now = usb_rb_wr | usb_rb_rd;

  // USB FIFO commands connect directly to cms_fifo. Non-FIFO USB accesses are
  // served directly by the hardware-interface endpoint.
  assign usb_fifo_req = usb_is_fifo_cmd & (usb_rb_wr | usb_rb_rd);
  always_ff @(posedge clk or negedge rst_ni) begin
    if (!rst_ni) fifo_batch_reset_q <= 1'b0;
    else         fifo_batch_reset_q <= rec_ctrl_fifo_batch_reset;
  end
  assign fifo_batch_reset_start = rec_ctrl_fifo_batch_reset && !fifo_batch_reset_q;
  // Hold EXT FIFO accesses through explicit flush and physical-reset entry.
  // Sustained disconnect must not block firmware FIFO control/status access.
  // The explicit-reset pulse is registered, avoiding a decode loop.
  assign usb_fifo_owned = usb_fifo_req || usb_fifo_packet_active_q
                        || rec_fifo_reservation_active || fifo_ctrl_reset
                        || fifo_batch_reset_start;
  assign usb_rb_rdata = usb_is_fifo_cmd ? fifo_rb_rdata : usb_hw_rdata;
  assign usb_rb_ack   = usb_is_fifo_cmd ? fifo_rb_ack   : usb_hw_ack;
  assign usb_rb_err   = usb_is_fifo_cmd ? fifo_rb_err   : usb_hw_err;

  //////////////////////////////////////////////////////////////////////////////
  // EP0 SETUP routing
  //
  // The VHDL arbiter (usb_ocp_recovery_post_sync_arb) performs OCP class decode inline
  // on the captured SETUP beat and pre-filters rec_setup_pkt_vld so that only
  // OCP-class SETUPs ever pulse into this SV stack.  All non-OCP SETUPs flow
  // through the arbiter to the legacy SIE unmodified, so standard USB
  // enumeration (GET_DESCRIPTOR / SET_ADDRESS / SET_CONFIGURATION /
  // GET_STATUS / ...) continues to be handled by the MCU EPCS.  See
  // usb_ocp_recovery_post_sync_arb.m.vhdl for the class-match definition
  // (OCP Recovery v1.1 Sec 8.5.1; USB 2.0 Sec 9.3 Tbl 9-2 SETUP byte layout).
  //
  // Because the arbiter delivers only claimed SETUPs, this module treats every
  // rec_setup_pkt_vld pulse as a recovery request and does not need a second
  // SETUP classifier or a local claim flop.
  //////////////////////////////////////////////////////////////////////////////


  //////////////////////////////////////////////////////////////////////////////
  // A2 : USB control-endpoint request decoder -> reg-bus master
  //////////////////////////////////////////////////////////////////////////////

  usb_ocp_recovery_ctrl_decode #(
    .FIFO_DEPTH_DWORDS (FIFO_DEPTH_DWORDS)
  ) u_a2_ctrl_decode (
    .clk             (clk),
    .rst_ni          (rst_ni),

    .setup_pkt_vld   (rec_setup_pkt_vld),
    .setup_pkt       (rec_setup_pkt),
    .ctrl_out_data   (rec_ctrl_out_data),
    .ctrl_out_vld    (rec_ctrl_out_vld),
    .ctrl_out_last   (rec_ctrl_out_last),
    .ctrl_out_rdy    (rec_ctrl_out_rdy),
    .ctrl_in_data    (rec_ctrl_in_data),
    .ctrl_in_be      (rec_ctrl_in_be),
    .ctrl_in_vld     (rec_ctrl_in_vld),
    .ctrl_in_last    (rec_ctrl_in_last),
    .ctrl_in_rdy     (rec_ctrl_in_rdy),
    .ctrl_in_resp_bytes(rec_ctrl_in_resp_bytes),
    .ctrl_in_resp_known(rec_ctrl_in_resp_known),
    .ctrl_set_stall  (rec_ctrl_set_stall),
    .ctrl_xfer_done  (rec_ctrl_xfer_done),
    .ctrl_xfer_abort (rec_ctrl_xfer_abort),
    .device_id_cmd_enabled(device_id_cmd_enabled),
    .device_reset_cmd_enabled(device_reset_cmd_enabled),
    .vendor_cmd_enabled(vendor_cmd_enabled),
    .fifo_image_remaining_dwords(fifo_image_remaining_dwords),
    .proto_err_rd_pulse (proto_err_rd_pulse),
    .protocol_error_vld (decode_protocol_error_vld),
    .protocol_error_code(decode_protocol_error_code),

    .rb_cmd          (usb_rb_cmd),
    .rb_offset       (usb_rb_offset),
    .rb_wr           (usb_rb_wr),
    .rb_rd           (usb_rb_rd),
    .rb_wdata        (usb_rb_wdata),
    .rb_wstrb        (usb_rb_wstrb),
    .rb_rdata        (usb_rb_rdata),
    .rb_ack          (usb_rb_ack),
    .rb_err          (usb_rb_err)
  );

  assign device_id_cmd_enabled =
      rb_hwif_out.PROT_CAP_2.AGENT_CAPS_IDENTIFICATION.value;
  assign device_reset_cmd_enabled =
      rb_hwif_out.PROT_CAP_2.AGENT_CAPS_FORCED_RECOVERY.value |
      rb_hwif_out.PROT_CAP_2.AGENT_CAPS_MGMT_RESET.value |
      rb_hwif_out.PROT_CAP_2.AGENT_CAPS_DEVICE_RESET.value |
      rb_hwif_out.PROT_CAP_2.AGENT_CAPS_INTERFACE_ISOLATION.value |
      rb_hwif_out.PROT_CAP_2.AGENT_CAPS_FLASHLESS_BOOT.value;
  assign vendor_cmd_enabled =
      rb_hwif_out.PROT_CAP_2.AGENT_CAPS_VENDOR_COMMAND.value;

  //////////////////////////////////////////////////////////////////////////////
  // A3 : EXT/AHB reg-bus adapter + peakrdl-generated regblock
  //
  // The adapter translates held EXT requests into one-shot accesses on the
  // regblock's 32-bit passthrough CPU interface. USB Recovery Agent commands
  // use the hardware-interface and FIFO paths above.
  // The regblock (usb_ocp_recovery_reg) is generated by peakrdl from
  // third_party/usb2/systemrdl/usb_ocp_recovery_reg.rdl and is the single
  // source of truth for field layout, reset values, and the SoC byte-flat
  // address window.
  //////////////////////////////////////////////////////////////////////////////

  always_comb begin
    usb_hw_access       = usb_rb_wr | usb_rb_rd;
    usb_is_fifo_cmd     = ((usb_rb_cmd == OCP_CMD_INDIRECT_FIFO_CTRL) && usb_rb_wr)
                        || ((usb_rb_cmd == OCP_CMD_INDIRECT_FIFO_STATUS) && usb_rb_rd)
                        ||  (usb_rb_cmd == OCP_CMD_INDIRECT_FIFO_DATA);
    usb_hw_supported_cmd = 1'b1;
    usb_hw_cmd_len       = '0;
    usb_hw_byte_offset   = {usb_rb_offset[13:0], 2'b00};
    usb_hw_rdata         = '0;
    usb_hw_ack           = usb_hw_access;
    usb_hw_err           = 1'b0;
    usb_protocol_error_set = 1'b0;

    usb_device_reset_ctrl_next      = usb_rb_wdata[7:0];
    usb_device_reset_ctrl_we        = 1'b0;
    usb_device_reset_forced_next    = usb_rb_wdata[15:8];
    usb_device_reset_forced_we      = 1'b0;
    usb_device_reset_iface_next     = usb_rb_wdata[23:16];
    usb_device_reset_iface_we       = 1'b0;
    usb_recovery_ctrl_cms_next      = usb_rb_wdata[7:0];
    usb_recovery_ctrl_cms_we        = 1'b0;
    usb_recovery_ctrl_img_sel_next  = usb_rb_wdata[15:8];
    usb_recovery_ctrl_img_sel_we    = 1'b0;
    usb_recovery_ctrl_activate_next = usb_rb_wdata[23:16];
    usb_recovery_ctrl_activate_we   = 1'b0;
    usb_vendor_next                 = usb_rb_wdata[7:0];
    usb_vendor_we                   = 1'b0;

    unique case (usb_rb_cmd)
      OCP_CMD_PROT_CAP: begin
        usb_hw_cmd_len     = OCP_LEN_PROT_CAP;
        unique case (usb_rb_offset)
          16'd0: usb_hw_rdata = rb_hwif_out.PROT_CAP_0.REC_MAGIC_STRING_0.value;
          16'd1: usb_hw_rdata = rb_hwif_out.PROT_CAP_1.REC_MAGIC_STRING_1.value;
          16'd2: usb_hw_rdata = {
            rb_hwif_out.PROT_CAP_2.AGENT_CAPS_RESERVED.value,
            rb_hwif_out.PROT_CAP_2.AGENT_CAPS_FIFO_CMS_SUPPORT.value,
            rb_hwif_out.PROT_CAP_2.AGENT_CAPS_FLASHLESS_BOOT.value,
            rb_hwif_out.PROT_CAP_2.AGENT_CAPS_VENDOR_COMMAND.value,
            rb_hwif_out.PROT_CAP_2.AGENT_CAPS_HARDWARE_STATUS.value,
            rb_hwif_out.PROT_CAP_2.AGENT_CAPS_INTERFACE_ISOLATION.value,
            rb_hwif_out.PROT_CAP_2.AGENT_CAPS_PUSH_C_IMAGE.value,
            rb_hwif_out.PROT_CAP_2.AGENT_CAPS_LOCAL_C_IMAGE.value,
            rb_hwif_out.PROT_CAP_2.AGENT_CAPS_RECOVERY_MEM_ACCESS.value,
            rb_hwif_out.PROT_CAP_2.AGENT_CAPS_DEVICE_STATUS.value,
            rb_hwif_out.PROT_CAP_2.AGENT_CAPS_DEVICE_RESET.value,
            rb_hwif_out.PROT_CAP_2.AGENT_CAPS_MGMT_RESET.value,
            rb_hwif_out.PROT_CAP_2.AGENT_CAPS_FORCED_RECOVERY.value,
            rb_hwif_out.PROT_CAP_2.AGENT_CAPS_IDENTIFICATION.value,
            rb_hwif_out.PROT_CAP_2.REC_PROT_VERSION.value
          };
          16'd3: usb_hw_rdata = {
            rb_hwif_out.PROT_CAP_3.RESERVED_31_24.value,
            rb_hwif_out.PROT_CAP_3.HEARTBEAT_PERIOD.value,
            rb_hwif_out.PROT_CAP_3.MAX_RESP_TIME.value,
            rb_hwif_out.PROT_CAP_3.NUM_OF_CMS_REGIONS.value
          };
          default: usb_hw_err = usb_rb_rd;
        endcase
      end
      OCP_CMD_DEVICE_ID: begin
        usb_hw_cmd_len     = OCP_LEN_DEVICE_ID;
        unique case (usb_rb_offset)
          16'd0: usb_hw_rdata = {
            rb_hwif_out.DEVICE_ID_0.DATA_3_2.value,
            rb_hwif_out.DEVICE_ID_0.VENDOR_SPECIFIC_STR_LENGTH.value,
            rb_hwif_out.DEVICE_ID_0.DESC_TYPE.value
          };
          16'd1: usb_hw_rdata = rb_hwif_out.DEVICE_ID_1.DATA_7_4.value;
          16'd2: usb_hw_rdata = rb_hwif_out.DEVICE_ID_2.DATA_11_8.value;
          16'd3: usb_hw_rdata = rb_hwif_out.DEVICE_ID_3.DATA_15_12.value;
          16'd4: usb_hw_rdata = rb_hwif_out.DEVICE_ID_4.DATA_19_16.value;
          16'd5: usb_hw_rdata = rb_hwif_out.DEVICE_ID_5.DATA_23_20.value;
          default: usb_hw_err = usb_rb_rd;
        endcase
      end
      OCP_CMD_DEVICE_STATUS: begin
        usb_hw_cmd_len     = OCP_LEN_DEVICE_STATUS;
        if (usb_rb_offset == 16'd0) begin
          usb_hw_rdata = {
            rb_hwif_out.DEVICE_STATUS_0.REC_REASON_CODE.value,
            protocol_error_q,
            rb_hwif_out.DEVICE_STATUS_0.DEV_STATUS.value
          };
        end else if (usb_rb_offset == 16'd1) begin
          usb_hw_rdata = {16'h0000, rb_hwif_out.DEVICE_STATUS_1.HEARTBEAT.value};
        end else if (usb_rb_offset < 16'd16) begin
          usb_hw_rdata = '0;
        end else begin
          usb_hw_err = usb_rb_rd;
        end
      end
      OCP_CMD_DEVICE_RESET: begin
        usb_hw_cmd_len = OCP_LEN_DEVICE_RESET;
        usb_hw_rdata   = {8'h00, rb_hwif_out.DEVICE_RESET.IF_CTRL.value,
                          rb_hwif_out.DEVICE_RESET.FORCED_RECOVERY.value,
                          rb_hwif_out.DEVICE_RESET.RESET_CTRL.value};
        if (usb_rb_wr) begin
          usb_device_reset_ctrl_we   = usb_rb_wstrb[0];
          usb_device_reset_forced_we = usb_rb_wstrb[1];
          usb_device_reset_iface_we  = usb_rb_wstrb[2];
          // OCP Recovery v1.1 Sec 9.1/9.2: validate against the advertised
          // capabilities without suppressing commitment of the scalar fields.
          usb_hw_err =
              !(
                   (usb_device_reset_ctrl_next == OCP_DR_RESET_NONE) ||
                  ((usb_device_reset_ctrl_next == OCP_DR_RESET_DEVICE) && rb_hwif_out.PROT_CAP_2.AGENT_CAPS_DEVICE_RESET.value) ||
                  ((usb_device_reset_ctrl_next == OCP_DR_RESET_MGMT) && rb_hwif_out.PROT_CAP_2.AGENT_CAPS_MGMT_RESET.value)
               ) ||
              !(
                   (usb_device_reset_forced_next == OCP_DR_FORCED_NONE) ||
                  ((usb_device_reset_forced_next == OCP_DR_FORCED_FLASHLESS) && rb_hwif_out.PROT_CAP_2.AGENT_CAPS_FLASHLESS_BOOT.value) ||
                  ((usb_device_reset_forced_next == OCP_DR_FORCED_RECOVERY) && rb_hwif_out.PROT_CAP_2.AGENT_CAPS_FORCED_RECOVERY.value)
               ) ||
              !(
                   (usb_device_reset_iface_next == OCP_DR_IFACE_DISABLED) ||
                  ((usb_device_reset_iface_next == OCP_DR_IFACE_ENABLED) && rb_hwif_out.PROT_CAP_2.AGENT_CAPS_INTERFACE_ISOLATION.value)
               );
        end
      end
      OCP_CMD_RECOVERY_CTRL: begin
        usb_hw_cmd_len = OCP_LEN_RECOVERY_CTRL;
        usb_hw_rdata   = {8'h00, rb_hwif_out.RECOVERY_CTRL.ACTIVATE_REC_IMG.value,
                          rb_hwif_out.RECOVERY_CTRL.REC_IMG_SEL.value,
                          rb_hwif_out.RECOVERY_CTRL.CMS.value};
        if (usb_rb_wr) begin
          usb_recovery_ctrl_cms_we        = usb_rb_wstrb[0];
          usb_recovery_ctrl_img_sel_we    = usb_rb_wstrb[1];
          usb_recovery_ctrl_activate_we   = usb_rb_wstrb[2];
          usb_hw_err =
              (
                  (usb_recovery_ctrl_img_sel_next == OCP_RC_IMG_SEL_CMS) &&
                  (usb_recovery_ctrl_cms_next >= rb_hwif_out.PROT_CAP_3.NUM_OF_CMS_REGIONS.value)
              ) ||
             !(
                  (usb_recovery_ctrl_img_sel_next == OCP_RC_IMG_SEL_NONE) ||
                  (usb_recovery_ctrl_img_sel_next == OCP_RC_IMG_SEL_CMS) ||
                 ((usb_recovery_ctrl_img_sel_next == OCP_RC_IMG_SEL_LOCAL) && rb_hwif_out.PROT_CAP_2.AGENT_CAPS_LOCAL_C_IMAGE.value)
              ) ||
              (
                  (usb_recovery_ctrl_activate_next != OCP_RC_ACTIVATE_NONE) &&
                  (usb_recovery_ctrl_activate_next != OCP_RC_ACTIVATE_CODE)
              );
        end
      end
      OCP_CMD_RECOVERY_STATUS: begin
        usb_hw_cmd_len     = OCP_LEN_RECOVERY_STATUS;
        usb_hw_rdata       = {
          16'h0,
          rb_hwif_out.RECOVERY_STATUS.VENDOR_SPECIFIC_STATUS.value,
          rb_hwif_out.RECOVERY_STATUS.REC_IMG_INDEX.value,
          rb_hwif_out.RECOVERY_STATUS.DEV_REC_STATUS.value
        };
      end
      OCP_CMD_HW_STATUS: begin
        usb_hw_cmd_len     = OCP_LEN_HW_STATUS;
        usb_hw_rdata       = {
          rb_hwif_out.HW_STATUS.VENDOR_HW_STATUS_LEN.value,
          rb_hwif_out.HW_STATUS.CTEMP.value,
          rb_hwif_out.HW_STATUS.VENDOR_HW_STATUS.value,
          rb_hwif_out.HW_STATUS.RESERVED_7_3.value,
          rb_hwif_out.HW_STATUS.FATAL_ERR.value,
          rb_hwif_out.HW_STATUS.SOFT_ERR.value,
          rb_hwif_out.HW_STATUS.TEMP_CRITICAL.value
        };
      end
      OCP_CMD_INDIRECT_FIFO_CTRL: begin
        usb_hw_cmd_len = OCP_LEN_INDIRECT_FIFO_CTRL;
        if (usb_rb_rd) begin
          unique case (usb_rb_offset)
            16'd0: usb_hw_rdata = {fifo_ctrl_image_size[15:0],
                                    {7'h0, fifo_ctrl_reset}, fifo_ctrl_cms};
            16'd1: usb_hw_rdata = {16'h0, fifo_ctrl_image_size[31:16]};
            default: usb_hw_err = 1'b1;
          endcase
        end
      end
      OCP_CMD_INDIRECT_FIFO_STATUS: begin
        usb_hw_cmd_len = OCP_LEN_INDIRECT_FIFO_STATUS;
        if (usb_rb_wr) begin
          usb_protocol_error_set = 1'b1;
        end
      end
      OCP_CMD_INDIRECT_FIFO_DATA: begin
        // FIFO DATA is implemented entirely by the direct CMS FIFO path.
        // Keeping it out of the default case prevents accepted OUT beats from
        // being misreported as unsupported commands.
      end
      OCP_CMD_VENDOR: begin
        usb_hw_cmd_len = OCP_LEN_VENDOR;
        usb_hw_rdata   = {24'h0, rb_hwif_out.VENDOR.VENDOR_DATA.value};
        if (usb_rb_wr) begin
          usb_vendor_we = usb_rb_wstrb[0];
        end
      end
      default: begin
        usb_hw_supported_cmd = 1'b0;
        usb_protocol_error_set = usb_hw_access;
      end
    endcase

    if (usb_hw_access && !usb_is_fifo_cmd && usb_hw_supported_cmd
        && (usb_hw_byte_offset >= usb_hw_cmd_len)) begin
      usb_hw_err = 1'b1;
    end
  end

  usb_ocp_recovery_rb_adapter u_a3_adapter (
    .clk             (clk),
    .rst_ni          (rst_ni),

    .ext_dv          (ahb_dv),
    .ext_write       (ahb_write),
    .ext_wdata       (ahb_wdata),
    .ext_addr        (ahb_addr[OCP_RECOVERY_APERTURE_ADDR_W-1:0]),
    .ext_rdata       (ahb_rdata),
    .ext_hld         (ahb_hld),
    .ext_err         (ahb_err),

    .usb_req         (usb_req_now),
    .usb_fifo_owned  (usb_fifo_owned),
    .payload_available(payload_available),

     .cpuif_req       (cpuif_req),
     .cpuif_req_is_wr (cpuif_req_is_wr),
     .cpuif_addr      (cpuif_addr),
     .cpuif_wr_data   (cpuif_wr_data),
     .cpuif_wr_biten  (cpuif_wr_biten),
     .cpuif_rd_ack    (cpuif_rd_ack),
     .cpuif_rd_err    (cpuif_rd_err),
     .cpuif_rd_data   (cpuif_rd_data),
     .cpuif_wr_ack    (cpuif_wr_ack),
     .cpuif_wr_err    (cpuif_wr_err)
    );

  // Integration policy: retain the first published error until a completed USB
  // DEVICE_STATUS read clears it. USB producers win simultaneous publication;
  // a decoder error still in its output pipeline cannot replace a stored error.
  always_ff @(posedge clk or negedge rst_ni) begin
    if (!rst_ni) begin
      protocol_error_q <= OCP_PROTOCOL_ERROR_NONE;
    end else begin
      if (proto_err_rd_pulse) begin
        protocol_error_q <= OCP_PROTOCOL_ERROR_NONE;
      end else if (decode_protocol_error_vld
          && (protocol_error_q == OCP_PROTOCOL_ERROR_NONE)) begin
        protocol_error_q <= decode_protocol_error_code;
      end else if (rec_ctrl_length_error
          && (protocol_error_q == OCP_PROTOCOL_ERROR_NONE)) begin
        protocol_error_q <= OCP_PROTOCOL_ERROR_LENGTH;
      end else if (rec_ctrl_crc_error
          && (protocol_error_q == OCP_PROTOCOL_ERROR_NONE)) begin
        protocol_error_q <= OCP_PROTOCOL_ERROR_CRC;
      end else if (usb_protocol_error_set
          && (protocol_error_q == OCP_PROTOCOL_ERROR_NONE)) begin
        protocol_error_q <= OCP_PROTOCOL_ERROR_UNSUPPORTED_COMMAND;
      end else if (fw_protocol_error_accept
          && (protocol_error_q == OCP_PROTOCOL_ERROR_NONE)) begin
        protocol_error_q <= OCP_PROTOCOL_ERROR_GENERAL;
      end
    end
  end

  // Emergency-fallback OCP path-disable control: drive out to the VHDL arbiter
  // (usb_ocp_recovery_post_sync_arb ocp_path_disable_i via the vendor IP wrapper
  // hierarchy) from the Caliptra-specific CALIPTRA_CTRL register (outside the
  // OCP command aperture). Same-domain (dev_axi_aclk) registered field value; no
  // synchronizer needed.
  assign rec_ocp_path_disable = rb_hwif_out.CALIPTRA_CTRL.OCP_PATH_DISABLE.value;
  // Use the stored, self-clearing request bit instead of the combinational
  // swmod transaction pulse. This register boundary prevents abort-driven USB
  // request suppression from feeding back into EXT arbitration.
  assign rec_ocp_claim_abort =
      rb_hwif_out.CALIPTRA_CTRL.OCP_CLAIM_ABORT.value;
  assign ocp_claim_abort_clear =
      rb_hwif_out.CALIPTRA_CTRL.OCP_CLAIM_ABORT.value;
  assign fw_protocol_error_req =
      rb_hwif_out.CALIPTRA_CTRL.OCP_PROTOCOL_ERROR_GENERAL.swmod
      && cpuif_req
      && cpuif_req_is_wr
      && cpuif_wr_biten[2]
      && cpuif_wr_data[2];
  assign protocol_error_general_clear =
      rb_hwif_out.CALIPTRA_CTRL.OCP_PROTOCOL_ERROR_GENERAL.value;
  // Do not let a firmware error preempt reserved RX capture or an irrevocable
  // accepted-DATA drain. Abort history is not an admission prerequisite.
  assign fw_protocol_error_accept = fw_protocol_error_req
                                  && !rec_fifo_reservation_active;
  assign rec_fw_protocol_error_req = fw_protocol_error_accept;
  assign rec_fifo_free_dwords = fifo_free_dwords;

  assign cpuif_wr_strb = { |cpuif_wr_biten[31:24],
                           |cpuif_wr_biten[23:16],
                           |cpuif_wr_biten[15:8],
                           |cpuif_wr_biten[7:0] };

  assign ext_fifo_ctrl_0_access = cpuif_req && rb_hwif_out.INDIRECT_FIFO_CTRL_0.CMS.swacc;
  assign ext_fifo_ctrl_1_access = cpuif_req && rb_hwif_out.INDIRECT_FIFO_CTRL_1.IMAGE_SIZE.swacc;
  assign ext_fifo_data_read = cpuif_req
                            && !cpuif_req_is_wr
                            && rb_hwif_out.INDIRECT_FIFO_DATA.DATA.swacc;
  assign ext_fifo_data_write = cpuif_req
                             && cpuif_req_is_wr
                             && rb_hwif_out.INDIRECT_FIFO_DATA.DATA.swacc;

  // --------------------------------------------------------------------------
  // hwif_in wiring.
  //
  // PROT_CAP and DEVICE_ID are firmware-configurable cpuif storage and are
  // exposed to the USB endpoint through hwif_out. DEVICE_STATUS_0 fields
  // DEV_STATUS / REC_REASON_CODE and DEVICE_STATUS_1.HEARTBEAT are
  // firmware-owned cpuif storage. PROT_ERROR comes from protocol_error_q.
  // The remaining DEVICE_STATUS bytes (Sec 9.2 bytes 6..63) carry optional
  // vendor status and remain tied to 0 until a vendor extension populates them.
  //
  // RECOVERY_STATUS (Sec 9.2) byte 0 splits low nibble =
  // DEV_REC_STATUS, high nibble = REC_IMG_INDEX; byte 1 = vendor.
  // HW_STATUS is firmware-owned cpuif storage. The USB Recovery Agent direct
  // read path consumes the same regblock storage via rb_hwif_out above, keeping
  // host reads and EXT reads coherent.
  //
  // INDIRECT_FIFO_CTRL / INDIRECT_FIFO_STATUS / INDIRECT_FIFO_DATA are EXT-cpuif
  // visible through the generated regblock, but usb_ocp_recovery_cms_fifo.sv
  // remains the live owner of control, status, payload, and indices. CTRL uses
  // generated read-back storage; STATUS and DATA read hwif next directly.
  //
  // The adapter only forwards regblock cpuif errors for in-window accesses, so
  // a regblock-side decode miss cannot surface as an rb_err /
  // AXI error response.  Every regblock byte in the address window is backed by
  // a declared field per the generated package (usb_ocp_recovery_reg_pkg.sv).
  // --------------------------------------------------------------------------
  always_comb begin
    rb_hwif_in = '{default: '0};
    rb_hwif_in.rst_ni = rst_ni;

    // PROT_CAP is firmware-configurable through cpuif and exposed to the USB
    // endpoint through hwif_out. Its RDL hw=r properties make the stored values
    // visible without permitting a hardware write.

    // Host writes replace the request bytes through the hardware interface;
    // the regblock applies W1C to RESET_CTRL and ACTIVATE_REC_IMG on cpuif only.
    rb_hwif_in.DEVICE_RESET.RESET_CTRL.next       = usb_device_reset_ctrl_next;
    rb_hwif_in.DEVICE_RESET.RESET_CTRL.we         = usb_device_reset_ctrl_we;
    rb_hwif_in.DEVICE_RESET.FORCED_RECOVERY.next  = usb_device_reset_forced_next;
    rb_hwif_in.DEVICE_RESET.FORCED_RECOVERY.we    = usb_device_reset_forced_we;
    rb_hwif_in.DEVICE_RESET.IF_CTRL.next          = usb_device_reset_iface_next;
    rb_hwif_in.DEVICE_RESET.IF_CTRL.we            = usb_device_reset_iface_we;
    rb_hwif_in.RECOVERY_CTRL.CMS.next             = usb_recovery_ctrl_cms_next;
    rb_hwif_in.RECOVERY_CTRL.CMS.we               = usb_recovery_ctrl_cms_we;
    rb_hwif_in.RECOVERY_CTRL.REC_IMG_SEL.next     = usb_recovery_ctrl_img_sel_next;
    rb_hwif_in.RECOVERY_CTRL.REC_IMG_SEL.we       = usb_recovery_ctrl_img_sel_we;
    rb_hwif_in.RECOVERY_CTRL.ACTIVATE_REC_IMG.next = usb_recovery_ctrl_activate_next;
    rb_hwif_in.RECOVERY_CTRL.ACTIVATE_REC_IMG.we   = usb_recovery_ctrl_activate_we;
    rb_hwif_in.VENDOR.VENDOR_DATA.next            = usb_vendor_next;
    rb_hwif_in.VENDOR.VENDOR_DATA.we              = usb_vendor_we;

    // DEVICE_STATUS_0 byte 1 is hardware-owned. Device status and recovery
    // reason are firmware-owned cpuif storage.
    rb_hwif_in.DEVICE_STATUS_0.PROT_ERROR.next = protocol_error_q;

    // CALIPTRA_CTRL is outside the USB command aperture and is reachable only
    // through the EXT CPUif path.
    rb_hwif_in.CALIPTRA_CTRL.OCP_CLAIM_ABORT.next = 1'b0;
    rb_hwif_in.CALIPTRA_CTRL.OCP_CLAIM_ABORT.we = ocp_claim_abort_clear;
    rb_hwif_in.CALIPTRA_CTRL.OCP_PROTOCOL_ERROR_GENERAL.next = 1'b0;
    rb_hwif_in.CALIPTRA_CTRL.OCP_PROTOCOL_ERROR_GENERAL.we = protocol_error_general_clear;

    // OCP Recovery v1.1 Sec 9.2 reserves INDIRECT_FIFO_STATUS bits 7:2.
    // Local history lives outside that command aperture. REGION_RESET uses
    // only generated storage; its hwset wins W1C at the actual FIFO flush.
    // Other fields remain live CMS/arbiter readback.
    rb_hwif_in.CALIPTRA_STATUS.REGION_RESET.hwset = fifo_ctrl_reset;
    rb_hwif_in.CALIPTRA_STATUS.OVERFLOW.next = fifo_overflow;
    rb_hwif_in.CALIPTRA_STATUS.IMAGE_DONE.next = image_push_done;
    rb_hwif_in.CALIPTRA_STATUS.BATCH_ABORTED.next = batch_aborted;
    rb_hwif_in.CALIPTRA_STATUS.POST_SYNC_ARB_STATE.next = rec_post_sync_arb_state;
    rb_hwif_in.CALIPTRA_SETUP_DEBUG.GENERATION.next = rec_setup_generation;
    rb_hwif_in.CALIPTRA_SETUP_DEBUG.OWNER_OCP.next = rec_setup_owner_ocp;

    // INDIRECT_FIFO_CTRL read-back: cms_fifo is the live owner and drives the
    // mirrored regblock copy. CTRL_0 byte0 = CMS, byte1 bit0 = region-reset
    // (sticky). CTRL_1 = IMAGE_SIZE in DWORD units. RESET is zero-extended into
    // byte 1 to match the field.
    rb_hwif_in.INDIRECT_FIFO_CTRL_0.CMS.next        = fifo_ctrl_cms;
    rb_hwif_in.INDIRECT_FIFO_CTRL_0.RESET.next      = {7'b0, fifo_ctrl_reset};
    rb_hwif_in.INDIRECT_FIFO_CTRL_1.IMAGE_SIZE.next = fifo_ctrl_image_size;

    // INDIRECT_FIFO_STATUS live words from cms_fifo. OCP Recovery v1.1 Sec 9.2
    // defines the five DWORD status record at 0x18C..0x19C.
    rb_hwif_in.INDIRECT_FIFO_STATUS_0.EMPTY.next             = fifo_status_word_0[0];
    rb_hwif_in.INDIRECT_FIFO_STATUS_0.FULL.next              = fifo_status_word_0[1];
    rb_hwif_in.INDIRECT_FIFO_STATUS_0.RESERVED_7_2.next      = fifo_status_word_0[7:2];
    rb_hwif_in.INDIRECT_FIFO_STATUS_0.REGION_TYPE.next       = fifo_status_word_0[15:8];
    rb_hwif_in.INDIRECT_FIFO_STATUS_0.RESERVED_31_16.next    = fifo_status_word_0[31:16];
    rb_hwif_in.INDIRECT_FIFO_STATUS_1.WRITE_INDEX.next       = fifo_status_word_1;
    rb_hwif_in.INDIRECT_FIFO_STATUS_2.READ_INDEX.next        = fifo_status_word_2;
    rb_hwif_in.INDIRECT_FIFO_STATUS_3.FIFO_SIZE.next         = fifo_status_word_3;
    rb_hwif_in.INDIRECT_FIFO_STATUS_4.MAX_TRANSFER_SIZE.next = fifo_status_word_4;

    // INDIRECT_FIFO_DATA is a storage-less live hardware read. The same
    // read-qualified swacc event that returns this value pops the FIFO at the
    // following clock edge, so software observes the pre-pop head exactly once.
    rb_hwif_in.INDIRECT_FIFO_DATA.DATA.next = fifo_data_peek;
  end

  usb_ocp_recovery_reg u_a3_regblock (
    .clk                  (clk),
    .rst                  (~rst_ni), // Legacy generated compatibility reset port.

    .s_cpuif_req          (cpuif_req),
    .s_cpuif_req_is_wr    (cpuif_req_is_wr),
    // The generated RDL addrmap spans the package-defined recovery aperture.
    .s_cpuif_addr         (cpuif_addr[OCP_RECOVERY_APERTURE_ADDR_W-1:0]),
    .s_cpuif_wr_data      (cpuif_wr_data),
    .s_cpuif_wr_biten     (cpuif_wr_biten),
    .s_cpuif_req_stall_wr (/* unused */),
    .s_cpuif_req_stall_rd (/* unused */),
    .s_cpuif_rd_ack       (cpuif_rd_ack),
    .s_cpuif_rd_err       (cpuif_rd_err),
    .s_cpuif_rd_data      (cpuif_rd_data),
    .s_cpuif_wr_ack       (cpuif_wr_ack),
    .s_cpuif_wr_err       (cpuif_wr_err),

    .hwif_in              (rb_hwif_in),
    .hwif_out             (rb_hwif_out)
  );

  // USB FIFO traffic owns the direct cms_fifo command port. EXT fifo accesses
  // are mediated through the regblock cpuif and the cms_fifo hwif-event bridge
  // below, so they never share this direct port and therefore cannot inject
  // backpressure into the Recovery Agent data stream.
  always_ff @(posedge clk or negedge rst_ni) begin
    if (!rst_ni) begin
      usb_fifo_packet_active_q <= 1'b0;
    end else begin
      if (rec_ctrl_xfer_done || rec_ctrl_xfer_abort) begin
        usb_fifo_packet_active_q <= 1'b0;
      end else if (usb_fifo_req) begin
        usb_fifo_packet_active_q <= 1'b1;
      end
    end
  end

  always_comb begin
    fifo_rb_sel    = usb_fifo_req;
    fifo_rb_cmd    = usb_rb_cmd;
    fifo_rb_offset = usb_rb_offset;
    fifo_rb_wr     = usb_rb_wr;
    fifo_rb_rd     = usb_rb_rd;
    fifo_rb_wdata  = usb_rb_wdata;
    fifo_rb_wstrb  = usb_rb_wstrb;
  end

  //////////////////////////////////////////////////////////////////////////////
  // A4 : CMS indirect-memory FIFO + window (EP0-only; bulk ports removed)
  //////////////////////////////////////////////////////////////////////////////

  usb_ocp_recovery_cms_fifo #(
    .FIFO_DEPTH (FIFO_DEPTH_DWORDS)
  ) u_a4_cms_fifo (
    .clk             (clk),
    .rst_ni          (rst_ni),
    .num_cms_regions (rb_hwif_out.PROT_CAP_3.NUM_OF_CMS_REGIONS.value),

     .fifo_rb_sel     (fifo_rb_sel),
     .fifo_rb_cmd     (fifo_rb_cmd),
     .fifo_rb_offset  (fifo_rb_offset),
     .fifo_rb_wr      (fifo_rb_wr),
     .fifo_rb_rd      (fifo_rb_rd),
     .fifo_rb_wdata   (fifo_rb_wdata),
     .fifo_rb_wstrb   (fifo_rb_wstrb),
     .fifo_rb_rdata   (fifo_rb_rdata),
     .fifo_rb_ack     (fifo_rb_ack),
     .fifo_rb_err     (fifo_rb_err),

     .ext_fifo_ctrl_0_access (ext_fifo_ctrl_0_access),
     .ext_fifo_ctrl_1_access (ext_fifo_ctrl_1_access),
     .ext_fifo_data_read (ext_fifo_data_read),
     .ext_fifo_data_write (ext_fifo_data_write),
     .ext_cpuif_req_is_wr (cpuif_req_is_wr),
     .ext_cpuif_wr_data   (cpuif_wr_data),
     .ext_cpuif_wr_strb   (cpuif_wr_strb),

      .image_push_done   (image_push_done),
      .fifo_overflow     (fifo_overflow),
      .payload_available (payload_available),
      .batch_aborted     (batch_aborted),
      .fifo_free_dwords  (fifo_free_dwords),
      .fifo_image_remaining_dwords (fifo_image_remaining_dwords),
      .fifo_abort_i      (rec_ctrl_fifo_batch_abort),
      .fifo_reset_i      (rec_ctrl_fifo_batch_reset),
      .fifo_ctrl_cms        (fifo_ctrl_cms),
      .fifo_ctrl_reset      (fifo_ctrl_reset),
     .fifo_ctrl_image_size (fifo_ctrl_image_size),
     .fifo_status_word_0   (fifo_status_word_0),
     .fifo_status_word_1   (fifo_status_word_1),
      .fifo_status_word_2   (fifo_status_word_2),
      .fifo_status_word_3   (fifo_status_word_3),
      .fifo_status_word_4   (fifo_status_word_4),
      .fifo_data_peek       (fifo_data_peek)
    );

  assign recovery_image_activated =
      (rb_hwif_out.RECOVERY_CTRL.ACTIVATE_REC_IMG.value == 8'h0F);

  //////////////////////////////////////////////////////////////////////////////
  // Assertions
  //////////////////////////////////////////////////////////////////////////////
  // synopsys translate_off
  always_ff @(posedge clk) begin
    if (rst_ni) begin
      assert (!(usb_rb_wr && usb_rb_rd))
        else $error("usb_ocp_recovery_top: usb master asserted wr+rd");
      // An EXT response may overlap an independent direct USB response, but
      // the overlap must not issue a new register access.
      if (usb_rb_ack && ahb_dv && !ahb_hld) begin
        assert (!cpuif_req)
          else $error("usb_ocp_recovery_top: overlapping ACK issued an EXT CPUif request");
      end
      if (usb_rb_wr && (usb_rb_cmd == OCP_CMD_INDIRECT_FIFO_DATA)) begin
        assert (rec_fifo_reservation_active && rec_ctrl_out_vld
                && !rec_ctrl_xfer_abort && !rec_setup_pkt_vld)
          else $error("usb_ocp_recovery_top: FIFO drain lost exclusive decoder/reservation ownership");
      end
      if ($past(rst_ni) &&
          $past(usb_rb_wr && (usb_rb_cmd == OCP_CMD_INDIRECT_FIFO_DATA)
                && !usb_rb_ack && !rec_ctrl_xfer_abort)
          && !rec_ctrl_xfer_abort) begin
        assert (usb_rb_wr &&
                $stable({usb_rb_cmd, usb_rb_offset, usb_rb_wdata, usb_rb_wstrb}))
          else $error("usb_ocp_recovery_top: committed FIFO command changed under backpressure");
      end
      if (rec_fifo_reservation_active) begin
        assert (!(ext_fifo_ctrl_0_access || ext_fifo_ctrl_1_access
                  || ext_fifo_data_read || ext_fifo_data_write))
          else $error("usb_ocp_recovery_top: CPUif mutated/stole reserved FIFO capacity");
        assert (!rec_fw_protocol_error_req)
          else $error("usb_ocp_recovery_top: firmware general error preempted reserved drain");
      end
      if (fifo_ctrl_reset || fifo_batch_reset_start) begin
        assert (!(ext_fifo_ctrl_0_access || ext_fifo_ctrl_1_access
                  || ext_fifo_data_read || ext_fifo_data_write))
          else $error("usb_ocp_recovery_top: EXT FIFO access crossed the flush boundary");
      end
      if ($past(rst_ni) && $past(fifo_ctrl_reset)) begin
        assert (rb_hwif_out.CALIPTRA_STATUS.REGION_RESET.value)
          else $error("usb_ocp_recovery_top: explicit FIFO reset lost REGION_RESET history");
      end
      if ($past(rst_ni) && $past(proto_err_rd_pulse)) begin
        assert (protocol_error_q == OCP_PROTOCOL_ERROR_NONE)
          else $error("usb_ocp_recovery_top: protocol error did not clear on completed USB DEVICE_STATUS read");
      end
      if (fw_protocol_error_accept) begin
        assert (!rec_fifo_reservation_active)
          else $error("usb_ocp_recovery_top: firmware general error accepted during reserved FIFO drain");
      end
      if (fw_protocol_error_req && rec_fifo_reservation_active) begin
        assert (!rec_fw_protocol_error_req)
          else $error("usb_ocp_recovery_top: invalid firmware general error request reached USB");
      end
      if (protocol_error_general_clear) begin
        assert (rb_hwif_in.CALIPTRA_CTRL.OCP_PROTOCOL_ERROR_GENERAL.we
                && !rb_hwif_in.CALIPTRA_CTRL.OCP_PROTOCOL_ERROR_GENERAL.next)
          else $error("usb_ocp_recovery_top: firmware general error field did not self-clear");
      end
      if (decode_protocol_error_vld) begin
        assert (decode_protocol_error_code != OCP_PROTOCOL_ERROR_NONE)
          else $error("usb_ocp_recovery_top: decoder raised an empty protocol error");
      end
      if ($past(rst_ni) && $past(fw_protocol_error_accept)
          && ($past(protocol_error_q) == OCP_PROTOCOL_ERROR_NONE)
          && !$past(proto_err_rd_pulse)
          && !$past(decode_protocol_error_vld)
          && !$past(rec_ctrl_length_error)
          && !$past(rec_ctrl_crc_error)
          && !$past(usb_protocol_error_set)) begin
        assert (protocol_error_q == OCP_PROTOCOL_ERROR_GENERAL)
          else $error("usb_ocp_recovery_top: firmware general error was not recorded");
      end
      if ($past(rst_ni)
          && ($past(protocol_error_q) == OCP_PROTOCOL_ERROR_NONE)
          && $past(decode_protocol_error_vld)
          && !$past(proto_err_rd_pulse)) begin
        assert (protocol_error_q == $past(decode_protocol_error_code))
          else $error("usb_ocp_recovery_top: USB error lost first-error priority");
      end
      if ($past(rst_ni) && $past(rec_ctrl_crc_error)
          && ($past(protocol_error_q) == OCP_PROTOCOL_ERROR_NONE)
          && !$past(proto_err_rd_pulse)
          && !$past(decode_protocol_error_vld)
          && !$past(rec_ctrl_length_error)) begin
        assert (protocol_error_q == OCP_PROTOCOL_ERROR_CRC)
          else $error("usb_ocp_recovery_top: write DATA CRC error was not recorded");
      end
    end
  end
  // synopsys translate_on

endmodule

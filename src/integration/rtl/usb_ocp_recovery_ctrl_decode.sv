// SPDX-License-Identifier: Apache-2.0
//=============================================================================
// usb_ocp_recovery_ctrl_decode
//-----------------------------------------------------------------------------
// OCP Secure Firmware Recovery v1.1 USB EP0 class-request decoder.
//
// Spec refs:
//   - OCP Recovery v1.1 Sec 8.5 (USB transport mapping to class-specific
//     control requests on EP0)
//   - OCP Recovery v1.1 Sec 9.1 (command framing), Sec 9.2 (register/command
//     list: PROT_CAP .. INDIRECT_FIFO_DATA, codes OCP_CMD_MIN..OCP_CMD_MAX)
//   - USB 2.0 Sec 9.3/9.4 (SETUP packet format and standard requests)
//
// Role:
//   Sit above the reg-bus adapter (A3).  The VHDL arbiter forwards class-
//   filtered EP0 SETUP transactions; this module classifies the OCP command
//   and streams the data stage between the arbiter control-transfer surface
//   (32-bit word + byte-enable) and the word-wide rb_* reg bus.
//
// Data plane:
//   One 32-bit word is moved per rb_* beat; wLength remains byte-granular so
//   the final word can be partial.
//     end-of-transfer fires when (word_offset+1)*4 >= wLength.
//     final-word valid byte count = wLength - word_offset*4, clamped 1..4.
//     final-word byte-enable mask  = (1 << count) - 1; full words use 4'hF.
//   OUT (writes): drive rb_wdata = ctrl_out_data, rb_wstrb = word mask.
//   IN  (reads) : issue rb_rd with rb_wstrb = word mask, latch rb_rdata,
//                 drive ctrl_in_data + ctrl_in_be (be meaningful only on the
//                 final partial word).
//
// SETUP packet layout (little-endian, per USB 2.0 Table 9-2):
//   byte0    : bmRequestType
//   byte1    : bRequest
//   byte2..3 : wValue (LSB first)
//   byte4..5 : wIndex (LSB first)
//   byte6..7 : wLength (LSB first)
// setup_pkt[63:0] is byte0 in [7:0], byte7 in [63:56].
//
// Control plane (FSM):
//   S_IDLE  - wait for SETUP; classify.
//   S_WRITE - stream OUT words to the reg bus.
//   S_READ  - issue one same-cycle combinational read per cycle and either
//             retire it immediately or hold it in a skid register if the VHDL
//             arbiter backpressures.
//   S_RDONE - drive a zero-length ctrl_in_last terminating beat for a clean
//             short-packet end (rb_err past the command's valid length).
//   S_STALL - pulse ctrl_set_stall for one cycle.
//   S_WAIT  - wait for ctrl_xfer_done after completion.
//=============================================================================

module usb_ocp_recovery_ctrl_decode #(
  parameter int FIFO_DEPTH_DWORDS =
      usb_ocp_recovery_pkg::OCP_FIFO_PHYSICAL_DEPTH_DWORDS
) (
  input  logic        clk,
  input  logic        rst_ni,              // async active-low

  // from the arbiter control EP surface (32-bit word + byte-enable)
  input  logic        setup_pkt_vld,
  input  logic [63:0] setup_pkt,
  input  logic [31:0] ctrl_out_data,
  input  logic        ctrl_out_vld,
  input  logic        ctrl_out_last,
  output logic        ctrl_out_rdy,
  output logic [31:0] ctrl_in_data,
  output logic [3:0]  ctrl_in_be,
  output logic        ctrl_in_vld,
  output logic        ctrl_in_last,
  input  logic        ctrl_in_rdy,
  output logic [6:0]  ctrl_in_resp_bytes,
  output logic        ctrl_in_resp_known,
  output logic        ctrl_set_stall,
  input  logic        ctrl_xfer_done,
  input  logic        ctrl_xfer_abort,
  input  logic        device_id_cmd_enabled,
  input  logic        device_reset_cmd_enabled,
  input  logic        vendor_cmd_enabled,
  // Image DWORDs remaining before IMAGE_SIZE (CMS FIFO, saturated at depth).
  input  logic [$clog2(FIFO_DEPTH_DWORDS+1)-1:0] fifo_image_remaining_dwords,
  output logic        proto_err_rd_pulse,
  output logic        protocol_error_vld,
  output logic [7:0]  protocol_error_code,

  // to/from regs (A3) -- word-wide reg bus, rb_offset is a WORD index
  output logic [7:0]  rb_cmd,
  output logic [15:0] rb_offset,
  output logic        rb_wr,
  output logic        rb_rd,
  output logic [31:0] rb_wdata,
  output logic [3:0]  rb_wstrb,
  input  logic [31:0] rb_rdata,
  input  logic        rb_ack,
  input  logic        rb_err
);

  // OCP Recovery v1.1 Sec 9.2 command-code bounds from the shared package.
  import usb_ocp_recovery_pkg::*;

  //---------------------------------------------------------------------------
  // Decoded SETUP fields (combinational view of setup_pkt)
  //---------------------------------------------------------------------------
  logic [7:0]  bmrt_s;
  logic [7:0]  brq_s;
  logic [15:0] wvalue_s;
  logic [15:0] windex_s;
  logic [15:0] wlength_s;
  logic        is_class_s;
  logic        is_interface_s;
  logic        is_in_s;
  logic [7:0]  cmd_code_s;
  logic        cmd_code_valid_s;
  logic        ocp_req_valid_s;
  logic        cmd_supported_s;
  logic        direction_legal_s;
  logic        length_legal_s;
  logic [15:0] write_dwords_s;
  logic        image_fit_s;
  ocp_response_meta_t response_meta_s;
  logic [15:0]        read_length_s;
  logic        protocol_error_vld_d;
  logic [7:0]  protocol_error_code_d;

  always_comb begin
    bmrt_s      = setup_pkt[USB_SETUP_BMREQUESTTYPE_LSB +: 8];
    brq_s       = setup_pkt[USB_SETUP_BREQUEST_LSB +: 8];
    wvalue_s    = setup_pkt[USB_SETUP_WVALUE_LSB +: 16];
    windex_s    = setup_pkt[USB_SETUP_WINDEX_LSB +: 16];
    wlength_s   = setup_pkt[USB_SETUP_WLENGTH_LSB +: 16];

    is_class_s       = (bmrt_s[BMRT_TYPE_LSB +: 2] == BMRT_TYPE_CLASS);
    is_interface_s   = (bmrt_s[BMRT_RECIPIENT_LSB +: 5] == BMRT_RECIPIENT_IFACE);
    is_in_s          = bmrt_s[BMRT_DIRECTION_BIT];
    cmd_code_s       = wvalue_s[7:0];
    cmd_code_valid_s = (cmd_code_s >= OCP_CMD_MIN) && (cmd_code_s <= OCP_CMD_MAX);
    ocp_req_valid_s  =    (brq_s == OCP_BREQUEST_XFER)
                       && (wvalue_s[15:8] == OCP_SETUP_RESERVED_BYTE)
                       && is_class_s
                       && is_interface_s
                       && (windex_s[15:8] == OCP_SETUP_RESERVED_BYTE)
                       && cmd_code_valid_s;
    response_meta_s  = ocp_response_meta(cmd_code_s);
    read_length_s    = 16'(response_meta_s.bytes);
  end

  // OCP Recovery v1.1 Sec 9.2 command support and access direction. Commands
  // omitted from this implementation remain unsupported in both directions.
  always_comb begin
    cmd_supported_s   = 1'b0;
    direction_legal_s = 1'b0;
    unique case (cmd_code_s)
      OCP_CMD_PROT_CAP,
      OCP_CMD_DEVICE_STATUS,
      OCP_CMD_RECOVERY_STATUS,
      OCP_CMD_HW_STATUS,
      OCP_CMD_INDIRECT_FIFO_STATUS: begin
        cmd_supported_s   = 1'b1;
        direction_legal_s = is_in_s;
      end
      OCP_CMD_DEVICE_ID:
        begin
          cmd_supported_s   = device_id_cmd_enabled;
          direction_legal_s = is_in_s;
        end
      OCP_CMD_DEVICE_RESET:
        begin
          cmd_supported_s   = device_reset_cmd_enabled;
          direction_legal_s = 1'b1;
        end
      OCP_CMD_RECOVERY_CTRL,
      OCP_CMD_INDIRECT_FIFO_CTRL:
        begin
          cmd_supported_s   = 1'b1;
          direction_legal_s = 1'b1;
        end
      OCP_CMD_INDIRECT_FIFO_DATA:
        begin
          cmd_supported_s   = 1'b1;
          direction_legal_s = !is_in_s;
        end
      OCP_CMD_VENDOR:
        begin
          cmd_supported_s   = vendor_cmd_enabled;
          direction_legal_s = 1'b1;
        end
      default: begin end
    endcase
  end

  // OCP Recovery v1.1 Sec 8.5.1 requires every USB IN request to set wLength
  // to wMaxRdTransferSize so the device controls the returned length. OUT
  // requests retain command-specific payload constraints from Sec 9.2.
  // INDIRECT_FIFO_DATA must also fit the IMAGE_SIZE remainder: a write past
  // the image end is a length write error (Sec 9.2 DEVICE_STATUS code 03h)
  // and is rejected at SETUP, before any DATA is accepted, instead of being
  // held off by capacity NAKs that the remainder can never satisfy. The
  // remainder saturates at the FIFO depth, which exceeds the largest legal
  // payload, so the DWORD comparison is exact.
  assign write_dwords_s = (wlength_s + 16'd3) >> 2;
  assign image_fit_s    = (write_dwords_s <= 16'(fifo_image_remaining_dwords));

  always_comb begin
    length_legal_s = 1'b0;
    if (is_in_s) begin
      length_legal_s =
          (wlength_s == 16'(OCP_USB_MIN_TRANSFER_SIZE));
    end else begin
      unique case (cmd_code_s)
        OCP_CMD_DEVICE_RESET:
          length_legal_s =
              (wlength_s == 16'(OCP_SPEC_LEN_DEVICE_RESET));
        OCP_CMD_RECOVERY_CTRL:
          length_legal_s =
              (wlength_s == 16'(OCP_SPEC_LEN_RECOVERY_CTRL));
        OCP_CMD_INDIRECT_FIFO_CTRL:
          length_legal_s =
              (wlength_s == 16'(OCP_SPEC_LEN_INDIRECT_FIFO_CTRL));
        OCP_CMD_INDIRECT_FIFO_DATA:
          length_legal_s =
              (wlength_s >= 16'(OCP_SPEC_MIN_LEN_INDIRECT_FIFO_DATA)) &&
              (wlength_s <= 16'(OCP_USB_MIN_TRANSFER_SIZE)) &&
              image_fit_s;
        OCP_CMD_VENDOR:
          length_legal_s = (wlength_s == 16'(OCP_LEN_VENDOR));
        default: begin end
      endcase
    end
  end

  //---------------------------------------------------------------------------
  // FSM
  //---------------------------------------------------------------------------
  typedef enum logic [2:0] {
    S_IDLE  = 3'd0,
    S_WRITE = 3'd1,
    S_READ  = 3'd2,
    S_STALL = 3'd3,
    S_WAIT  = 3'd4,
    S_RDONE = 3'd5
  } state_t;

  state_t state_q, state_d;

  //---------------------------------------------------------------------------
  // Latched SETUP fields. offset_q is a WORD index. length_q is the effective
  // transfer byte count: raw wLength for OUT and implementation response bytes
  // for an accepted IN request.
  //---------------------------------------------------------------------------
  logic [7:0]  cmd_q,     cmd_d;
  logic        is_in_q,   is_in_d;
  logic [15:0] length_q,  length_d;
  logic [15:0] offset_q,  offset_d;     // word index
  logic [6:0]  resp_bytes_q, resp_bytes_d;
  logic        resp_known_q, resp_known_d;
  logic [31:0] hold_data_q,  hold_data_d;
  logic [3:0]  hold_be_q,    hold_be_d;
  logic        hold_last_q,  hold_last_d;
  logic        hold_vld_q,   hold_vld_d;

  //---------------------------------------------------------------------------
  // Partial-final-word arithmetic (combinational, from offset_q / length_q).
  //   byte_base       = offset_q * 4
  //   remaining_bytes = length_q - byte_base
  //   is_last_word    = remaining_bytes <= 4
  //   word_mask       = byte-enable mask of the current word
  //---------------------------------------------------------------------------
  logic [15:0] byte_base;
  logic [16:0] remaining_bytes;
  logic        is_last_word;
  logic [3:0]  word_mask;
  always_comb begin
    byte_base       = {offset_q[13:0], 2'b00};
    remaining_bytes = {1'b0, length_q} - {1'b0, byte_base};
    is_last_word    = (remaining_bytes <= 17'd4);
    if (remaining_bytes >= 17'd4) begin
      word_mask = 4'hF;
    end else begin
      unique case (remaining_bytes[1:0])
        2'd1:    word_mask = 4'h1;
        2'd2:    word_mask = 4'h3;
        2'd3:    word_mask = 4'h7;
        default: word_mask = 4'hF; // remaining_bytes==0 cannot occur mid-xfer
      endcase
    end
  end

  //---------------------------------------------------------------------------
  // Sequential
  //---------------------------------------------------------------------------
  always_ff @(posedge clk or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q  <= S_IDLE;
      cmd_q    <= '0;
      is_in_q  <= 1'b0;
      length_q <= '0;
      offset_q <= '0;
      resp_bytes_q <= '0;
      resp_known_q <= 1'b0;
      hold_data_q  <= '0;
      hold_be_q    <= '0;
      hold_last_q  <= 1'b0;
      hold_vld_q   <= 1'b0;
    end else begin
      state_q  <= state_d;
      cmd_q    <= cmd_d;
      is_in_q  <= is_in_d;
      length_q <= length_d;
      offset_q <= offset_d;
      resp_bytes_q <= resp_bytes_d;
      resp_known_q <= resp_known_d;
      hold_data_q  <= hold_data_d;
      hold_be_q    <= hold_be_d;
      hold_last_q  <= hold_last_d;
      hold_vld_q   <= hold_vld_d;
    end
  end

  always_ff @(posedge clk or negedge rst_ni) begin
    if (!rst_ni) begin
      protocol_error_vld  <= 1'b0;
      protocol_error_code <= OCP_PROTOCOL_ERROR_NONE;
    end
    else begin
      protocol_error_vld  <= protocol_error_vld_d;
      protocol_error_code <= protocol_error_code_d;
    end
  end

  //---------------------------------------------------------------------------
  // Next-state / outputs
  //---------------------------------------------------------------------------
  always_comb begin
    // Defaults
    state_d        = state_q;
    cmd_d          = cmd_q;
    is_in_d        = is_in_q;
    length_d       = length_q;
    offset_d       = offset_q;
    resp_bytes_d   = resp_bytes_q;
    resp_known_d   = resp_known_q;
    hold_data_d    = hold_data_q;
    hold_be_d      = hold_be_q;
    hold_last_d    = hold_last_q;
    hold_vld_d     = hold_vld_q;

    ctrl_out_rdy   = 1'b0;
    ctrl_in_data   = '0;
    ctrl_in_be     = '0;
    ctrl_in_vld    = 1'b0;
    ctrl_in_last   = 1'b0;
    ctrl_in_resp_bytes = resp_bytes_q;
    ctrl_in_resp_known = resp_known_q;
    ctrl_set_stall = (state_q == S_STALL);
    protocol_error_vld_d = 1'b0;
    protocol_error_code_d = OCP_PROTOCOL_ERROR_NONE;
    proto_err_rd_pulse = ctrl_xfer_done
                       && (state_q == S_WAIT)
                       && is_in_q
                        && (cmd_q == OCP_CMD_DEVICE_STATUS)
                       && (length_q >= 16'(OCP_SPEC_MIN_LEN_DEVICE_STATUS));

    rb_cmd         = cmd_q;
    rb_offset      = offset_q;
    rb_wr          = 1'b0;
    rb_rd          = 1'b0;
    rb_wdata       = ctrl_out_data;
    rb_wstrb       = word_mask;

    // Global early-termination escape (USB 2.0 Sec 8.5.3.2 host abort).
    if (ctrl_xfer_abort) begin
      state_d        = S_IDLE;
      cmd_d          = '0;
      is_in_d        = 1'b0;
      length_d       = '0;
      offset_d       = '0;
      resp_bytes_d   = '0;
      resp_known_d   = 1'b0;
      hold_data_d    = '0;
      hold_be_d      = '0;
      hold_last_d    = 1'b0;
      hold_vld_d     = 1'b0;
    end else if (ctrl_xfer_done) begin
      state_d  = S_IDLE;
      offset_d = '0;
      resp_bytes_d = '0;
      resp_known_d = 1'b0;
      hold_data_d  = '0;
      hold_be_d    = '0;
      hold_last_d  = 1'b0;
      hold_vld_d   = 1'b0;
    end else begin
    unique case (state_q)
      //-----------------------------------------------------------------------
      S_IDLE: begin
        if (setup_pkt_vld) begin
          cmd_d    = cmd_code_s;
          is_in_d  = is_in_s;
          offset_d = '0;
          hold_data_d  = '0;
          hold_be_d    = '0;
          hold_last_d  = 1'b0;
          hold_vld_d   = 1'b0;
          if ((brq_s != OCP_BREQUEST_XFER)
              || (wvalue_s[15:8] != OCP_SETUP_RESERVED_BYTE)
              || !is_class_s
              || !is_interface_s
              || (windex_s[15:8] != OCP_SETUP_RESERVED_BYTE)) begin
            length_d     = '0;
            resp_bytes_d = '0;
            resp_known_d = 1'b0;
            protocol_error_vld_d = 1'b1;
            protocol_error_code_d = OCP_PROTOCOL_ERROR_GENERAL;
            state_d = S_STALL;
          end else if (!ocp_req_valid_s || !cmd_supported_s ||
                       !direction_legal_s) begin
            length_d     = '0;
            resp_bytes_d = '0;
            resp_known_d = 1'b0;
            protocol_error_vld_d = 1'b1;
            protocol_error_code_d = OCP_PROTOCOL_ERROR_UNSUPPORTED_COMMAND;
            state_d = S_STALL;
          end else if (!length_legal_s) begin
            length_d     = '0;
            resp_bytes_d = '0;
            resp_known_d = 1'b0;
            protocol_error_vld_d = 1'b1;
            protocol_error_code_d = is_in_s ? OCP_PROTOCOL_ERROR_GENERAL
                                            : OCP_PROTOCOL_ERROR_LENGTH;
            state_d = S_STALL;
          end else if (is_in_s) begin
            length_d     = read_length_s;
            resp_bytes_d = read_length_s[6:0];
            resp_known_d = response_meta_s.known;
            if (read_length_s == '0) begin
              state_d = S_RDONE;
            end else begin
              state_d = S_READ;
            end
          end else begin
            length_d     = wlength_s;
            resp_bytes_d = '0;
            resp_known_d = 1'b0;
            state_d = S_WRITE;
          end
        end
      end

      //-----------------------------------------------------------------------
      // OUT data stage: word-stream from host -> reg bus.
      //-----------------------------------------------------------------------
      S_WRITE: begin
        rb_wr        = ctrl_out_vld;
        rb_wdata     = ctrl_out_data;
        rb_wstrb     = word_mask;
        ctrl_out_rdy = rb_ack;

        if (ctrl_out_vld && rb_ack) begin
          if (rb_err) begin
            if ((cmd_q == OCP_CMD_DEVICE_RESET) || (cmd_q == OCP_CMD_RECOVERY_CTRL)) begin
              protocol_error_vld_d  = 1'b1;
              protocol_error_code_d = OCP_PROTOCOL_ERROR_UNSUPPORTED_PARAMETER;
            end
            state_d = S_STALL;
          end else begin
            offset_d = offset_q + 16'd1;
            if (ctrl_out_last || is_last_word) begin
              state_d = S_WAIT;
            end
          end
        end
      end

      //-----------------------------------------------------------------------
      // IN data stage: present a same-cycle response every cycle the rb path
      // acks, or replay the held skid word while backpressured.
      //
      // rb_err semantics on the read path:
      //   - rb_err with offset_q == 0: the very first word of the command is
      //     unreadable (genuinely declined / bad command) -> STALL.
      //   - rb_err with offset_q != 0: the read ran one word PAST the command's
      //     valid length (rb_adapter "offset past command window", e.g. the
      //     5th word of PROT_CAP which is only 16 valid bytes).  This is a
      //     CLEAN short-packet end-of-data, NOT a protocol error.  We have
      //     already delivered offset_q valid words, so terminate the DATA
      //     stage gracefully via S_RDONE (USB 2.0 Sec 8.5.3.2 / 5.5.3: a data
      //     stage shorter than wLength terminates the transfer; the host
      //     accepts the short packet as end-of-data).
      //-----------------------------------------------------------------------
      S_READ: begin
        if (hold_vld_q) begin
          ctrl_in_data = hold_data_q;
          ctrl_in_be   = hold_be_q;
          ctrl_in_vld  = 1'b1;
          ctrl_in_last = hold_last_q;
          if (ctrl_in_rdy) begin
            hold_data_d = '0;
            hold_be_d   = '0;
            hold_last_d = 1'b0;
            hold_vld_d  = 1'b0;
            offset_d    = offset_q + 16'd1;
            if (hold_last_q) begin
              state_d = S_WAIT;
            end
          end
        end else begin
          rb_rd    = 1'b1;
          rb_wstrb = word_mask;
          if (rb_ack) begin
            if (rb_err) begin
              if (offset_q == 16'd0) begin
                state_d = S_STALL;
              end else begin
                state_d = S_RDONE;
              end
            end else begin
              ctrl_in_data = rb_rdata;
              ctrl_in_be   = word_mask;
              ctrl_in_vld  = 1'b1;
              ctrl_in_last = is_last_word;
              if (ctrl_in_rdy) begin
                offset_d = offset_q + 16'd1;
                if (is_last_word) begin
                  state_d = S_WAIT;
                end
              end else begin
                hold_data_d = rb_rdata;
                hold_be_d   = word_mask;
                hold_last_d = is_last_word;
                hold_vld_d  = 1'b1;
              end
            end
          end
        end
      end

      //-----------------------------------------------------------------------
      S_STALL: begin
        state_d        = S_WAIT;
      end

      //-----------------------------------------------------------------------
      // Short-packet terminating beat.  The valid words were already
      // delivered in prior S_READ cycles; drive one final zero-length beat
      // (ctrl_in_be = 0) with ctrl_in_last = 1 so the arbiter queue marks the
      // response complete without adding bytes to the packet payload.
      //-----------------------------------------------------------------------
      S_RDONE: begin
        ctrl_in_data = '0;
        ctrl_in_be   = '0;
        ctrl_in_vld  = 1'b1;
        ctrl_in_last = 1'b1;
        if (ctrl_in_rdy) begin
          hold_data_d = '0;
          hold_be_d   = '0;
          hold_last_d = 1'b0;
          hold_vld_d  = 1'b0;
          state_d = S_WAIT;
        end
      end

      //-----------------------------------------------------------------------
      S_WAIT: begin
        if (ctrl_xfer_done) begin
          state_d  = S_IDLE;
          offset_d = '0;
          resp_bytes_d = '0;
          resp_known_d = 1'b0;
          hold_data_d  = '0;
          hold_be_d    = '0;
          hold_last_d  = 1'b0;
          hold_vld_d   = 1'b0;
        end
      end

      default: state_d = S_IDLE;
    endcase
    end // !ctrl_xfer_done
  end

  //---------------------------------------------------------------------------
  // Assertions (synthesis-ignored)
  //---------------------------------------------------------------------------
`ifndef SYNTHESIS
  always_ff @(posedge clk) begin
    if (rst_ni) begin
      if (setup_pkt_vld) begin
        assert (!$isunknown(setup_pkt))
          else $error("ctrl_decode: setup_pkt has X with vld high");
      end
      if (ctrl_out_vld) begin
        assert (!$isunknown(ctrl_out_data))
          else $error("ctrl_decode: ctrl_out_data X with vld high");
      end
      if (ctrl_xfer_abort) begin
        assert (!rb_wr && !rb_rd)
          else $error("ctrl_decode: abort issued a register access");
      end
      if (rb_ack) begin
        assert (!$isunknown(rb_rdata))
          else $error("ctrl_decode: rb_rdata X with ack high");
      end
      if (hold_vld_q && !ctrl_in_rdy && $past(hold_vld_q && !ctrl_in_rdy)) begin
        assert ($stable(hold_data_q) && $stable(hold_be_q) && $stable(hold_last_q))
          else $error("ctrl_decode: held read word changed while ctrl_in was backpressured");
      end
      if (proto_err_rd_pulse) begin
        assert (ctrl_xfer_done && (state_q == S_WAIT) && is_in_q
                && (cmd_q == OCP_CMD_DEVICE_STATUS))
          else $error("ctrl_decode: PROTOCOL_ERROR clear was not a completed IN DEVICE_STATUS transfer");
        assert (length_q >= 16'(OCP_SPEC_MIN_LEN_DEVICE_STATUS))
          else $error("ctrl_decode: completed DEVICE_STATUS response was shorter than the specification minimum");
      end
      if (setup_pkt_vld) begin
        assert (is_class_s && is_interface_s)
          else $error("ctrl_decode: setup_pkt_vld asserted on non-OCP class/interface SETUP");
      end
      if (setup_pkt_vld && is_in_s && cmd_supported_s &&
          direction_legal_s && length_legal_s) begin
        assert (!response_meta_s.known || (response_meta_s.bytes <= 7'(OCP_MAX_IMPLEMENTED_RESPONSE_BYTES)))
          else $error("ctrl_decode: response metadata exceeds the single-packet implementation bound");
        assert (!response_meta_s.known || (read_length_s <= wlength_s))
          else $error("ctrl_decode: accepted response length exceeded wLength");
        assert (response_meta_s.known || (read_length_s == '0))
          else $error("ctrl_decode: unknown response metadata must not fall back to wLength");
      end
      if (protocol_error_vld) begin
        assert (protocol_error_code != OCP_PROTOCOL_ERROR_NONE)
          else $error("ctrl_decode: protocol error valid without a coded error");
      end
      if (protocol_error_vld_d) begin
        // Parameter rejection may be reported while committing a write.
        assert (!rb_rd && (!rb_wr ||
                (protocol_error_code_d == OCP_PROTOCOL_ERROR_UNSUPPORTED_PARAMETER)))
          else $error("ctrl_decode: rejected command issued an unintended register access");
      end
      assert (!(rb_wr && rb_rd))
        else $error("ctrl_decode: rb_wr and rb_rd asserted simultaneously");
    end
  end
`endif

endmodule : usb_ocp_recovery_ctrl_decode

# SPDX-License-Identifier: Apache-2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
# http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# USB compound-wrapper CDC setup constraints.

set usb_cdc_top ip_xxx_3511_hs_mem_compound_wrapper

# =============================================================================
# Analysis-wide CDC recognition preferences
# =============================================================================

# Allow enable-controlled crossings to end at memory objects as well as
# registers. This applies to every memory destination in the loaded USB model.
cdc preference dmux -memory_as_rx

# Enable the explicit receive-enable specifications below. This switch names
# no signals and does not bypass their functional control checks.
cdc specification on -syncenable

# =============================================================================
# Asynchronous FIFO pointer encoding
# =============================================================================

# Each registered pointer changes by at most one bit per source clock.
# Keep them in separate groups because reads and writes advance independently.
cdc signal {fifo_wptr_gray_q} -gray_coded -module caliptra_prim_fifo_async
cdc signal {fifo_rptr_gray_q} -gray_coded -module caliptra_prim_fifo_async

# =============================================================================
# Fixed functional configuration
# =============================================================================

# caliptra_ss_top ties off the wake overrides, disables external hub enable,
# and advertises a self-powered device.
netlist constant {sys_donotwakeup_n} 1'b1 -module $usb_cdc_top
netlist constant {sys_dev_wakeup_n}  1'b1 -module $usb_cdc_top
netlist constant {USB_EnableHub}     1'b0 -module $usb_cdc_top
netlist constant {USB_self_powered}  1'b1 -module $usb_cdc_top

# Functional traffic runs outside scan mode and uses the normal clock and reset paths.
netlist constant {scan_mode}        1'b0 -module $usb_cdc_top

# scan_pie_clk_sel only selects the PIE clock while scan_mode is 1.
netlist constant {scan_pie_clk_sel} 1'b0 -module $usb_cdc_top

# Production firmware never writes the debug-only, self-clearing OCP_CLAIM_ABORT command.
netlist constant {u_ocp_recovery.u_a3_regblock.field_storage.CALIPTRA_CTRL.OCP_CLAIM_ABORT} 1'b0 -module $usb_cdc_top

# Questa propagates constants through registers, including those with nonconstant enables.
# Removes no_sync/multi_bits/async_reset_no_sync findings for constant usb_hubenable_ss,
# rsp_snap_maxpacket_r/rsp_snap_iso_r/rsp_snap_disabled_r, the unselected test-mode branch,
# and inactive ULPI outputs in UTMI mode.
netlist constant propagation -enable

# =============================================================================
# Clock and reset roots
# =============================================================================

# Define the wrapper's three independent input clocks. The mode SDC selects
# which PHY clock drives the PIE; the AXI clock drives the register and DMA side.
netlist clock {usb_axi_aclk} -module $usb_cdc_top -group {USB_AXI_CLK}
netlist clock {utmi_clk}     -module $usb_cdc_top -group {USB_UTMI_CLK}
netlist clock {ulpi_clk}     -module $usb_cdc_top -group {USB_ULPI_CLK}

# usb_axi_aresetn asserts and deasserts synchronously to usb_axi_aclk and is held with the clock running.
# USB functional flops use it, or the PIE reset_n derived from it, as a synchronous reset.
# -async -sync: it also asynchronously resets the PIE reset synchronizer (sync_s_reset_n/sync_ss_reset_n)
# and asynchronously sets the UTMI clock qualifier (utmi_clk_not_ok_s/_ss).
netlist reset {usb_axi_aresetn} -active_low -async -sync -module $usb_cdc_top
netlist port domain {usb_axi_aresetn} -clock {usb_axi_aclk} -module $usb_cdc_top

# =============================================================================
# Asynchronous port domains
# =============================================================================

# External VBus detector indication has no source clock.
netlist port domain {USB_VBus} -async -module $usb_cdc_top

# The UTMI clock-lock status from the SoC (caliptra_ss_top cptra_ss_usb_utmi_clk_lock_i) has no source clock (USB2_uArch_Description.md:361);
# With usb2 PR #209 it asynchronously sets the utmi_clk_not_ok_s/_ss UTMI clock qualifier and is also ANDed with clock_on in its
# clocked input; the resulting combo_logic and async_reset_combo_logic findings are waived in usb_utmi.waivers.tcl.
netlist port domain {sys_utmi_clkin_lock} -async -module $usb_cdc_top

# usb_needclk is unused in Caliptra-SS and has no receiving logic.
netlist port domain {usb_needclk} -ignore -module $usb_cdc_top

# =============================================================================
# USB AXI clock domain
# =============================================================================

# AXI-facing interfaces, policy inputs, interrupts and status outputs
set usb_axi_ports {
    combo_axi_if_*
    dev0_mem_axi_if_*
    dev1_csr_axi_if_*
    dev1_mem_axi_if_*
    combo_enable_axi_user_filtering_i
    combo_priv_axi_users_i*
    dev1_enable_axi_user_filtering_i
    dev1_priv_axi_users_i*
    dev0_usb_irq
    dev0_usb_fiq
    dev1_usb_irq
    dev1_usb_fiq
    payload_available
    ocp_firmware_activated
}
netlist port domain {*}$usb_axi_ports -clock {usb_axi_aclk} -module $usb_cdc_top
# The boundary flops use usb_axi_aresetn as a synchronous reset.
netlist port resetdomain {*}$usb_axi_ports -reset {usb_axi_aresetn} -sync -active_low -module $usb_cdc_top

# Packet SRAM interface, clocked by AXI with no associated reset
set usb_sram_ports {
    dev0_mem_q
    dev0_mem_d
    dev0_mem_cs
    dev0_mem_a
    dev0_mem_web_out
    dev0_mem_bsel
    dev1_mem_q
    dev1_mem_d
    dev1_mem_cs
    dev1_mem_a
    dev1_mem_web_out
    dev1_mem_bsel
}
netlist port domain {*}$usb_sram_ports -clock {usb_axi_aclk} -module $usb_cdc_top
netlist port resetdomain {*}$usb_sram_ports -no_reset -module $usb_cdc_top

# =============================================================================
# USB UTMI clock domain
# =============================================================================

# UTMI PHY ports are launched and captured on utmi_clk. Their PIE flops reset synchronously from reset_n, the output of the
# async-assert/sync-release pie_clk reset synchronizer on usb_axi_aresetn (proc_pie_reset_gen in
# ip_xxx_3511_hs_mem_compound_structure.a.vhdl). The UTMI clock gate is held open while reset_n is low.
set usb_utmi_ports {
    utmi_rxdata
    utmi_rxvalid
    utmi_rxactive
    utmi_rxerror
    utmi_txdata
    utmi_txvalid
    utmi_txready
    utmi_reset
    utmi_suspendm
    utmi_xcvrselect
    utmi_termselect
    utmi_opmode
    utmi_linestate
    utmi_vcontrol
    utmi_vcontrolloadm
    utmi_vstatus
}
netlist port domain {*}$usb_utmi_ports -clock {utmi_clk} -module $usb_cdc_top
netlist port resetdomain {*}$usb_utmi_ports -reset {usb_axi_aresetn} -sync -active_low -module $usb_cdc_top

# External PHY loads VControl under VControlLoadM (UTMI v1.05, sections 4.3/5.21).
cdc port attribute {utmi_vcontrol} -external_sync

# External PHY owns synchronization of the asynchronous reset input.
cdc port attribute {utmi_reset} -external_sync

# =============================================================================
# USB ULPI clock domain
# =============================================================================

# ULPI PHY ports use ulpi_clk and the same synchronous reset_n as the UTMI ports. ulpi_ddr_sel is included
# because it selects how ulpi_rxdata is decoded in that domain (ip_xxx_3511_hs_mem_compound_structure.a.vhdl:2690-2694).
set usb_ulpi_ports {
    ulpi_rxdata
    ulpi_txdata
    ulpi_txenable
    ulpi_dir
    ulpi_stp
    ulpi_nxt
    ulpi_ddr_sel
}
netlist port domain {*}$usb_ulpi_ports -clock {ulpi_clk} -module $usb_cdc_top
netlist port resetdomain {*}$usb_ulpi_ports -reset {usb_axi_aresetn} -sync -active_low -module $usb_cdc_top

# =============================================================================
# Receive enables for bundled data
# =============================================================================

# EPINFO response metadata loads on the rising edge of synchronized valid; toggle and TX data bypass this register.
cdc specification syncenable -module $usb_cdc_top \
    -to {u_hub_compound.usb_synchronizer_1.u_epinfo_capture.data_o} \
    -rx_enable {u_hub_compound.usb_synchronizer_1.u_epinfo_capture.ctrl_sync}

# EPINFO toggle: HCLK -> PIE
# The toggle bypasses u_epinfo_capture; it changes in HCLK only at bus reset, EP0 SETUP success, the READ_EPINFO TR or
# rate-feedback clear (1 HCLK after epinfo_sync_valid rises), the post-EndTransfer flip, or an OCP mux switch with its valid.
# PIE samples it only in states entered under the synchronized epinfo_valid (usb_pie.m.vhdl:2395, 2511), 3+ pie_clk edges later.
# -disable_control_check: CDC skips its functional check that the -rx_enable signal controls the Tx data path.
# That means CDC does not prove the toggle settles before epinfo_valid; correctness relies on usb_axi_aclk >= 60 MHz and an immediate DMA grant.
# Needed because epinfo_valid only gates PIE FSM state entry; toggle_mismatch_r is set from packet_handling_state_r in a later state,
# so that state register is the second enable.
cdc specification syncenable -module $usb_cdc_top \
    -to {u_hub_compound.usb_pie_1.ignore_data_r u_hub_compound.usb_pie_1.toggle_mismatch_r u_hub_compound.usb_pie_1.crc16_result_r} \
    -rx_enable {u_hub_compound.usb_synchronizer_1.u_epinfo_capture.valid_o u_hub_compound.usb_pie_1.packet_handling_state_r} \
    -tx_clock {USB_AXI_CLK} \
    -disable_control_check

# End-of-transfer status: PIE -> HCLK
# PIE registers the payload on the same FsClk edge that flips src_toggle and holds it until the next end-of-transfer launch
# (usb_synchronizer.m.vhdl:352, usb_toggle_bus_synchronizer.sv:53-58); HCLK loads it when toggle_sync differs from toggle_seen (:70-81).
# -disable_control_check: CDC skips its functional check that the -rx_enable signal disables the Tx data path (Questa CDC User Guide, DMUX scheme step 5).
# That means CDC does not prove the hold. There is no acknowledge: correctness relies on usb_axi_aclk >= 60 MHz (USB2_uArch_Description.md:1355)
# so HCLK captures within 4 cycles of a launch, before the next launch, which needs a new received packet (usb_pie.m.vhdl:2111-2113).
# Worst-case margin (rxerror on the next PID, minimum HS inter-packet delay and SYNC) is thin at exactly 60 MHz; PHY receive latency and any usb_axi_aclk above 60 MHz add to it.
# Needed because the load enable is beat_event = toggle_sync ^ toggle_seen, an XOR that no single synchronized select controls; usb2 PR #145 made this a simple_dmux.
cdc specification syncenable -module $usb_cdc_top \
    -to {u_hub_compound.usb_synchronizer_1.u_endtransfer_capture.dst_data_o} \
    -rx_enable {u_hub_compound.usb_synchronizer_1.u_endtransfer_capture.toggle_sync} \
    -disable_control_check

# Recovery TX payload: HCLK -> PIE
# Confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/95
# Recovery buffers the response before launch; PIE checks synchronized TX valid for the first beat and each refill.
# -disable_control_check: CDC skips the functional check that the specified enable controls this data path.
# That means the selected beat must settle and remain stable through PIE capture; the directive does not prove that timing.
# Needed because PIE loads TX data under data_fifo_fill_tx, decoded from valid and protocol state; RX and clear also write data_fifo_r.
cdc specification syncenable -module $usb_cdc_top \
    -from {u_hub_compound.usb_ocp_recovery_post_sync_arb_1.tx_buf_r} \
    -to {u_hub_compound.usb_pie_1.data_fifo_r} \
    -rx_enable {u_hub_compound.usb_synchronizer_1.epinfo_txdata_valid_ss} \
    -disable_control_check

# The designer confirmed hub_phy_endtoggle qualifies hub_phy_rdata; VSTATUS must hold through the HCLK capture.
cdc specification syncenable -module $usb_cdc_top \
    -from {utmi_vstatus} \
    -to {u_hub_compound.usb_ep0_hub_descr_1.ep0_mem[15][23:16]} \
    -rx_enable {u_hub_compound.usb_ep0_hub_descr_1.hub_phy_endtoggle} \
    -tx_clock {USB_UTMI_CLK} -rx_clock {USB_AXI_CLK}

# PIE holds the ULPI read byte until the next read; hub_phy_endtoggle enables its HCLK capture.
cdc specification syncenable -module $usb_cdc_top \
    -from {u_hub_compound.usb_pie_1.ulpi_xreg_rdata_r} \
    -to {u_hub_compound.usb_ep0_hub_descr_1.ep0_mem[15][23:16]} \
    -rx_enable {u_hub_compound.usb_ep0_hub_descr_1.hub_phy_endtoggle} \
    -tx_clock {USB_ULPI_CLK} -rx_clock {USB_AXI_CLK}

# =============================================================================
# Firmware readback and low-power configuration
# =============================================================================

# Firmware read timing confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/108
# Firmware normally reads speed after the bus-reset-complete interrupt, once dev_speed_r has settled.
cdc signal {u_hub_compound.usb_pie_1.dev_speed_r} -stable -module $usb_cdc_top

# Confirmed in GH commit: https://github.com/chipsalliance/usb2/pull/101/changes/92f971a6ebb04f4f10e242ae057cd14b65ea6a20
# Firmware configures LPM support before traffic uses it and leaves it steady during a transaction.
cdc signal {u_hub_compound.usb_synchronizer_1.sync_usbreg_lpm_sup} -stable -module $usb_cdc_top

# Confirmed in GH commit: https://github.com/chipsalliance/usb2/pull/101/changes/92f971a6ebb04f4f10e242ae057cd14b65ea6a20
# The software HIRD setting must settle before the PIE uses it during LPM.
cdc signal {u_hub_compound.usb_synchronizer_1.sync_usbreg_lpm_hird_sw} -stable -module $usb_cdc_top

# Confirmed in GH commit: https://github.com/chipsalliance/usb2/pull/101/changes/92f971a6ebb04f4f10e242ae057cd14b65ea6a20
# The NYET policy is configured before the PIE uses it to answer LPM requests.
cdc signal {u_hub_compound.usb_synchronizer_1.sync_usbreg_lpm_nyet} -stable -module $usb_cdc_top

# PLL pass-through confirmed in https://github.com/chipsalliance/usb2/pull/101/commits/92f971a6ebb04f4f10e242ae057cd14b65ea6a20
# PIE assumes the combined hub/device FORCE_NEEDCLK request is settled; clock-control transitions are not checked.
cdc signal {u_hub_compound.usb_pie_1.usbreg_pll_on} -stable -module $usb_cdc_top

# =============================================================================
# Device addressing and enable
# =============================================================================

# Confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/75
# The current address changes at address commit or reset; PIE compares it on a later token.
cdc signal {u_hub_compound.reg_dev_addr} -stable -module $usb_cdc_top
cdc signal {u_hub_compound.usb_reg_if_1.reg_dev_addr} -stable -module $usb_cdc_top
cdc signal {u_hub_compound.usb_reg_if_2.reg_dev_addr} -stable -module $usb_cdc_top

# Confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/76
# The pending address is staged during address setup; PIE compares it on a later token.
cdc signal {u_hub_compound.reg_dev_addr_tmp} -stable -module $usb_cdc_top
cdc signal {u_hub_compound.usb_reg_if_1.reg_dev_addr_tmp} -stable -module $usb_cdc_top
cdc signal {u_hub_compound.usb_reg_if_2.reg_dev_addr_tmp} -stable -module $usb_cdc_top

# Treat debounced VBUS as steady while the device is attached. It feeds device
# enable and HCLK interrupt logic; this does not verify attach/detach timing.
# The VBUS CDC assumption is tracked in https://github.com/chipsalliance/usb2/issues/112.
cdc signal {u_hub_compound.usb_synchronizer_1.sync_vbusdebounced_ss} -stable -module $usb_cdc_top

# See https://github.com/chipsalliance/usb2/issues/79 for the device enable timing.
# PIE checks the enable vector on token reception, after connect and bus reset. This assumes the whole vector has settled.
cdc signal {u_hub_compound.usb_pie_1.usbreg_deviceenabled} -stable -module $usb_cdc_top

# =============================================================================
# PHY test-mode controls
# =============================================================================

# The designer confirmed that software programs the test mode and holds it until reset.
# PIE assumes the selected hub/device value is settled; this does not verify test entry, exit or mux switching.
cdc signal {u_hub_compound.usb_pie_1.usbreg_phy_test_mode} -stable -module $usb_cdc_top

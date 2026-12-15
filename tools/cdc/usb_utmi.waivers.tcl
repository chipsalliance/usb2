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

# CDC waivers for fixed UTMI mode.

set usb_cdc_top ip_xxx_3511_hs_mem_compound_wrapper

# =============================================================================
# Asynchronous wake assertion and clock startup
# =============================================================================

# Related wake behavior reviewed in https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041
# Approved design behavior: a glitch on this asynchronous set/load can only
# assert clock_on unnecessarily and reload clk_off_counter. The extra clock-on
# interval (N cycles) is controlled by CLOCKOFF_CYCLE and is acceptable.
# Wake assertion must remain asynchronous: when clock_on = 0, the UTMI clock
# is not guaranteed to be running, so wake cannot wait for UTMI clock edges.
# Limit these waivers to the reviewed sources and two wake-control
# registers in UTMI mode.
set usb_async_wake_message {Reviewed intentional asynchronous clock-wakeup set/load: a glitch only causes extra clock_on time controlled by CLOCKOFF_CYCLE. The UTMI clock may be stopped while clock_on = 0, so wake assertion must remain asynchronous.}

foreach usb_async_wake_source {
    {^USB_VBus$}
    {^u_hub_compound[.]usb_dev_connect$}
    {^u_hub_compound[.]usbreg_remotewakeup$}
    {^u_hub_compound[.]usbreg_lpmremotewakeup$}
    {^u_hub_compound[.]usb_ep0_hub_descr_1[.]ep0_mem\[12\]\[21\]$}
    {^u_hub_compound[.]usb_ep0_hub_descr_1[.]ep0_mem\[15\]\[25\]$}
} {
    foreach usb_async_wake_destination {
        {^u_hub_compound[.]clk_off_counter$}
        {^u_hub_compound[.]clock_on$}
    } {
        cdc report item -regexp -scheme async_reset_no_sync \
            -from $usb_async_wake_source -to $usb_async_wake_destination \
            -rx_clock {USB_UTMI_CLK} \
            -module $usb_cdc_top -status waived \
            -message $usb_async_wake_message
    }
}

# =============================================================================
# UTMI LPM HIRD readback
# =============================================================================

# Confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/109#issuecomment-6893996593
# Violation: multi_bits. HCLK captures the four UTMI-domain HIRD bits without a synchronizer.
# Waiver reason: firmware reads this field only after the LPM L1 request interrupt, when HIRD has been stable for multiple cycles.
cdc report item -regexp -scheme multi_bits \
    -from {^u_hub_compound[.]usb_pie_1[.]pie_lpm_hird_hw$} \
    -to {^u_hub_compound[.]usb_ep0_hub_descr_1[.]ep0_mem\[13\]\[3:0\]$} \
    -tx_clock {USB_UTMI_CLK} -rx_clock {USB_AXI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: firmware reads HIRD only after the LPM L1 request interrupt, when it is stable. https://github.com/chipsalliance/usb2/issues/109}

# =============================================================================
# UTMI transmit mode selection
# =============================================================================

# Confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041
# Caution reconvergence_83435: TX data-valid, connect, wake, and PHY test-mode controls meet at UTMI TXVALID.
# Waiver reason: packet TX, wake signaling, and test signaling are separate PIE modes, not fields of one transaction.
cdc report item -regexp -scheme reconvergence \
    -from {^u_hub_compound[.]usb_synchronizer_1[.](usbreg_phy_test_mode_toggle_sss|(u_epinfo_txdata_valid_sync|u_dev_connect_sync|u_lpmremotewakeup_sync|u_remotewakeup_sync)[.]u_sync_2[.]gen_generic[.]u_impl_generic[.]q_o)$} \
    -to {^u_hub_compound[.]usb_pie_1[.]utmi_txvalid$} \
    -tx_clock {USB_UTMI_CLK} -rx_clock {USB_UTMI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: independent transmit, connect, and wake controls do not require same-cycle arrival; PHY test signaling is selected separately. https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041}

# =============================================================================
# ULPI logic inactive in fixed UTMI mode
# =============================================================================

# Confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041
# Caution reconvergence_65793: USB clock activity and ULPI awake meet at clock_counter_ahb.
# Waiver reason: awake and clock activity do not need to arrive together; fixed UTMI does not use this ULPI low-power decode.
cdc report item -regexp -scheme reconvergence \
    -from {^u_hub_compound[.](clock_counter_usb_msb_zz|u_ulpi_awake_sync[.]u_sync_2[.]gen_generic[.]u_impl_generic[.]q_o)$} \
    -to {^u_hub_compound[.]clock_counter_ahb$} \
    -tx_clock {USB_AXI_CLK} -rx_clock {USB_AXI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: independent awake and clock-activity indicators; the low-power decode is unused in fixed UTMI. https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041}

# Confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041
# Caution reconvergence_73063: PHY start, connect, wake, and test controls meet in the ULPI command arbiter in fixed UTMI.
# Waiver reason: the controls are independent, and the ULPI operational FSM does not issue these commands in UTMI mode.
cdc report item -regexp -scheme reconvergence \
    -from {^u_hub_compound[.]usb_synchronizer_1[.](sync_phy_start_sss|usbreg_phy_test_mode_toggle_sss|(u_dev_connect_sync|u_lpmremotewakeup_sync|u_remotewakeup_sync)[.]u_sync_2[.]gen_generic[.]u_impl_generic[.]q_o)$} \
    -to {^u_hub_compound[.]usb_pie_1[.]ulpi_arb_reg_nxt$} \
    -tx_clock {USB_UTMI_CLK} -rx_clock {USB_UTMI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: independent requests reconverge in ULPI command arbitration, which is inactive in fixed UTMI. https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041}

# Confirmed in GH PR https://github.com/chipsalliance/usb2/pull/209
# Violation: async_reset_combo_logic. Reset (usb_axi_aresetn) and PLL lock loss (sys_utmi_clkin_lock low) are combined
# in the asynchronous set of the UTMI clock qualifier utmi_clk_not_ok_s/_ss.
# Waiver reason: the combination is the intended immediate clock-gate disable: any source asserts the set without a
# utmi_clk edge, and release is synchronized by the two stages on utmi_clk (ip_xxx_3511_hs_mem_compound_structure.a.vhdl).
# A glitch on the combined set can only assert the disable early, never release it.
cdc report item -regexp -scheme async_reset_combo_logic \
    -from {^(usb_axi_aresetn|sys_utmi_clkin_lock)$} \
    -to {^u_hub_compound[.]utmi_clk_not_ok_s$} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: intended asynchronous assert of the UTMI clock-gate disable on reset or PLL lock loss; release is synchronized by two utmi_clk stages. https://github.com/chipsalliance/usb2/pull/209}

# Confirmed in GH PR https://github.com/chipsalliance/usb2/pull/209
# Violation: combo_logic. sys_utmi_clkin_lock is ANDed with clock_on in the clocked input of utmi_clk_not_ok_s.
# Waiver reason: in functional mode the asynchronous set already holds both stages while the lock is low, so the clocked
# input is sampled only after the set releases; release still needs two utmi_clk edges after the lock is high.
cdc report item -regexp -scheme combo_logic \
    -from {^sys_utmi_clkin_lock$} \
    -to {^u_hub_compound[.]utmi_clk_not_ok_s$} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: the asynchronous set holds the qualifier while the lock is low; the clocked input only times the synchronized release. https://github.com/chipsalliance/usb2/pull/209}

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

# CDC waivers for fixed ULPI mode.

set usb_cdc_top ip_xxx_3511_hs_mem_compound_wrapper

# =============================================================================
# Asynchronous wake assertion and clock startup
# =============================================================================

# Related wake behavior reviewed in https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041
# Approved design behavior: a glitch on this asynchronous set/load can only
# assert clock_on unnecessarily and reload clk_off_counter. The extra clock-on
# interval (N cycles) is controlled by CLOCKOFF_CYCLE and is acceptable.
# Wake assertion must remain asynchronous: when clock_on = 0, the ULPI clock
# is not guaranteed to be running, so wake cannot wait for ULPI clock edges.
# Limit these waivers to the reviewed sources and two wake-control
# registers in ULPI mode.
cdc report item -regexp -scheme async_reset_no_sync \
    -from {^(USB_VBus|u_hub_compound[.](usb_dev_connect|usbreg_remotewakeup|usbreg_lpmremotewakeup|usb_ep0_hub_descr_1[.]ep0_mem\[(12\]\[21|15\]\[25)\]))$} \
    -to {^u_hub_compound[.](clk_off_counter|clock_on)$} \
    -rx_clock {USB_ULPI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed intentional asynchronous clock-wakeup set/load: a glitch only causes extra clock_on time controlled by CLOCKOFF_CYCLE. The ULPI clock may be stopped while clock_on = 0, so wake assertion must remain asynchronous.}

# Low-power select, device connect, hub PLL_ON/PHY_START, and both device PLL_ON bits feed the wake request.
# Remote wake added in https://github.com/chipsalliance/usb2/pull/158: L2/L1 remote wake is held until the PIE leaves suspend.
set usb_ulpi_wake_sources {^u_hub_compound[.](dataline_low_power_en|usb_dev_connect|usbreg_remotewakeup|usbreg_lpmremotewakeup|usb_ep0_hub_descr_1[.]ep0_mem\[(12\]\[9|15\]\[25)\]|usb_reg_if_[12][.]reg_dev_pll_on)$}

# Related low-power exit timing: https://github.com/chipsalliance/usb2/issues/133
# Caution: dmux. STP must be able to assert from these HCLK sources without an edge of the stopped ULPI clock.
cdc report item -regexp -scheme dmux \
    -from $usb_ulpi_wake_sources -to {^ulpi_stp$} \
    -tx_clock {USB_AXI_CLK} -rx_clock {USB_ULPI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: low-power STP must assert asynchronously to wake the PHY while its clock is stopped. https://github.com/chipsalliance/usb2/issues/133}

# Caution: dmux. After restart the PIE samples the same asynchronous request with DIR high to leave low power.
# This assumes the request holds through that edge; the waiver does not establish pulse capture or glitch-free restart.
cdc report item -regexp -scheme dmux \
    -from $usb_ulpi_wake_sources -to {^u_hub_compound[.]usb_pie_1[.]ulpi_wakeup_sync$} \
    -tx_clock {USB_AXI_CLK} -rx_clock {USB_ULPI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: the wake request is asynchronous and must persist through a PIE clock edge with DIR high for the low-power FSM to sample it. https://github.com/chipsalliance/usb2/issues/133}

unset usb_ulpi_wake_sources

# =============================================================================
# ULPI LPM HIRD readback
# =============================================================================

# Confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/109#issuecomment-6893996593
# Violation: multi_bits. HCLK captures the four ULPI-domain HIRD bits without a synchronizer.
# Waiver reason: firmware reads this field only after the LPM L1 request interrupt, when HIRD has been stable for multiple cycles.
cdc report item -regexp -scheme multi_bits \
    -from {^u_hub_compound[.]usb_pie_1[.]pie_lpm_hird_hw$} \
    -to {^u_hub_compound[.]usb_ep0_hub_descr_1[.]ep0_mem\[13\]\[3:0\]$} \
    -tx_clock {USB_ULPI_CLK} -rx_clock {USB_AXI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: firmware reads HIRD only after the LPM L1 request interrupt, when it is stable. https://github.com/chipsalliance/usb2/issues/109}

# no_sync_33993 and no_sync_87241: HCLK selects the DDR line-state bits sampled by dp_s and dm_s on the ULPI clock.
# The low-power decoder must respond while ULPI is gated; it cannot wait for an edge of the stopped clock.
# This exception does not establish that the select is stable on restart or that changing lanes cannot cause a false wake.
cdc report item -regexp -scheme no_sync \
    -from {^u_hub_compound[.]dataline_low_power_en$} \
    -to {^u_hub_compound[.](dp_s|dm_s)$} \
    -tx_clock {USB_AXI_CLK} -rx_clock {USB_ULPI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: low-power line-state selection must operate with ULPI gated. This waiver does not establish a glitch-free DDR lane handoff on restart.}

# async_reset_no_sync: hub PLL_ON (ep0_mem[12][9]) and the two device PLL_ON bits feed set_clock_on.
# A force-clock request must work while ULPI is stopped. At these two registers it sets clock_on and reloads the clock-off delay.
cdc report item -regexp -scheme async_reset_no_sync \
    -from {^u_hub_compound[.](usb_ep0_hub_descr_1[.]ep0_mem\[12\]\[9\]|usb_reg_if_[12][.]reg_dev_pll_on)$} \
    -to {^u_hub_compound[.](clk_off_counter|clock_on)$} \
    -tx_clock {USB_AXI_CLK} -rx_clock {USB_ULPI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: PLL_ON must wake the stopped clock asynchronously. An extra assertion at these two registers only extends the clock-on interval.}

# async_reset_no_sync: dataline_low_power_en qualifies the line-state and interrupt wake inputs while ULPI can be stopped.
# An extra request at these two registers can keep the clock on longer; this does not waive the PHY wake output or prove release timing.
cdc report item -regexp -scheme async_reset_no_sync \
    -from {^u_hub_compound[.]dataline_low_power_en$} \
    -to {^u_hub_compound[.](clk_off_counter|clock_on)$} \
    -tx_clock {USB_AXI_CLK} -rx_clock {USB_ULPI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: low-power wake set/load must operate while ULPI is stopped. An extra assertion at these two registers only extends the clock-on interval.}

# Related UTMI qualifier reset fix: https://github.com/chipsalliance/usb2/issues/63
# async_reset_no_sync_73247 and _42527: usb_axi_aresetn asynchronously sets both UTMI clock qualifier stages.
# With sys_utmi_clkin_lock low both stages stay high after reset; fixed ULPI selects ulpi_clk instead of their gated UTMI clock.
cdc report item -regexp -scheme async_reset_no_sync \
    -from {^usb_axi_aresetn$} \
    -to {^u_hub_compound[.]utmi_clk_not_ok_(s|ss)$} \
    -tx_clock {USB_AXI_CLK} -rx_clock {USB_UTMI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: fixed ULPI leaves the UTMI clock leg unselected and its lock input low. This does not cover clock switching. https://github.com/chipsalliance/usb2/issues/63}

# Independent awake and clock-activity indicators: https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041
# reconvergence_65793: both indicators feed the active ULPI low-power timer in HCLK.
# Awake takes priority and reloads the counter; otherwise sampled clock activity restarts a countdown in progress.
# The inputs are not a bundled update. This assumes their separate arrival cannot cause premature low-power decode.
cdc report item -regexp -scheme reconvergence \
    -from {^u_hub_compound[.](clock_counter_usb_msb_zz|u_ulpi_awake_sync[.]u_sync_2[.]gen_generic[.]u_impl_generic[.]q_o)$} \
    -to {^u_hub_compound[.]clock_counter_ahb$} \
    -tx_clock {USB_AXI_CLK} -rx_clock {USB_AXI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: awake and clock activity are independent timer inputs. Their separate arrival must not cause premature low-power decode. https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041}

# Related TX, connect and wake control review: https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041
# reconvergence_2313: packet valid, PHY access, connect, wake and test controls meet at the ULPI TX data register.
# The PIE arbitrates register access while the packet path is idle and selects the output byte by transmit state.
# This assumes skew changes when a request is serviced, not the byte of a transfer already in progress.
cdc report item -regexp -scheme reconvergence \
    -from {^u_hub_compound[.]usb_synchronizer_1[.](sync_phy_start_sss|usbreg_phy_test_mode_toggle_sss|(u_epinfo_txdata_valid_sync|u_dev_connect_sync|u_lpmremotewakeup_sync|u_remotewakeup_sync)[.]u_sync_2[.]gen_generic[.]u_impl_generic[.]q_o)$} \
    -to {^u_hub_compound[.]usb_pie_1[.]ulpi_txdata$} \
    -tx_clock {USB_ULPI_CLK} -rx_clock {USB_ULPI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: the ULPI transmit state selects packet or command bytes. Overlapping requests must not change a transfer already in progress. https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041}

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

# Permanent USB CDC waivers.

set usb_cdc_top ip_xxx_3511_hs_mem_compound_wrapper

# =============================================================================
# LPM status and wake permission
# =============================================================================

# Confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041
# Caution reconvergence_86283: bus reset and LPM remote-wake permission meet on HCLK read-data bit 20.
# Waiver reason: bit 20 is held permission, not a transaction event; it need not update atomically with reset.
cdc report item -regexp -scheme reconvergence \
    -from {^u_hub_compound[.]usb_synchronizer_1[.](sync_busreset_sss|u_lpm_rw_sync[.]u_sync_2[.]gen_generic[.]u_impl_generic[.]q_o)$} \
    -to {^combo_axi_if_r_sub[.]rdata\[20\]$} \
    -tx_clock {USB_AXI_CLK} -rx_clock {USB_AXI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: LPM permission readback does not need to arrive with bus reset. https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041}

# Confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041
# Caution reconvergence_22378: synchronized LPM suspend and remote-wake permission meet at the HCLK wake control.
# Waiver reason: suspend state and wake permission are separate qualifiers, not a bundled update requiring same-cycle arrival.
# -from omitted: Questa does not match -from against the caliptra_prim sync-cell starts of this item; -to, scheme, and clocks select the single crossing.
cdc report item -regexp -scheme reconvergence \
    -to {^u_hub_compound[.]usbreg_lpmremotewakeup$} \
    -tx_clock {USB_AXI_CLK} -rx_clock {USB_AXI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: LPM suspend and remote-wake permission qualify wake independently. https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041}

# =============================================================================
# Bus reset, packet accounting and interrupts
# =============================================================================

# Confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041
# Caution reconvergence_57987: synchronized bus reset and TX-data-fetched meet at tx_bytes_sent_r in HCLK.
# Waiver reason: USB bus reset signaling does not overlap packet data. With UTMI and HCLK running at 60 MHz,
# the last packet's fetch pulse crosses in about 50-67 ns, well before the PIE's 3.2 us full-speed reset debounce.
# The device is idle for packet traffic at reset, and reset has priority to clear tx_bytes_sent_r to zero.
cdc report item -regexp -scheme reconvergence \
    -from {^u_hub_compound[.]usb_synchronizer_1[.](sync_busreset_sss|sync_sieint_txdatafetched_sss)$} \
    -to {^u_hub_compound[.]usb_ocp_recovery_post_sync_arb_1[.]tx_bytes_sent_r$} \
    -tx_clock {USB_AXI_CLK} -rx_clock {USB_AXI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: With UTMI and HCLK running at 60 MHz, the last TX fetch crosses before bus reset, and reset clears tx_bytes_sent_r with priority. https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041}

# Confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041
# Caution reconvergence_75105: bus reset and SETUP received meet at the hub EP0 toggle in HCLK.
# Waiver reason: the bus-reset interval separates the previous SETUP from reset, and reset wins on a coincident edge.
cdc report item -regexp -scheme reconvergence \
    -from {^u_hub_compound[.]usb_synchronizer_1[.](sync_busreset_sss|sync_sieint_setup_received_sss)$} \
    -to {^u_hub_compound[.]hub_ep0_toggle\[0\]$} \
    -tx_clock {USB_AXI_CLK} -rx_clock {USB_AXI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: the previous SETUP crosses before bus reset, and reset has priority over the toggle update. https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041}

# Confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041
# Caution reconvergence_78739: bus reset, suspend, and LPM suspend meet at Device 0 interrupt status.
# Waiver reason: reset and suspend changes independently set sticky status; either arrival order records the event.
cdc report item -regexp -scheme reconvergence \
    -from {^u_hub_compound[.]usb_synchronizer_1[.](sync_busreset_sss|(u_lpm_suspend_sync|u_suspend_sync)[.]u_sync_2[.]gen_generic[.]u_impl_generic[.]q_o)$} \
    -to {^u_hub_compound[.]usb_reg_if_1[.]reg_dev_int_status$} \
    -tx_clock {USB_AXI_CLK} -rx_clock {USB_AXI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: reset and suspend changes independently set sticky interrupt status and need not arrive together. https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041}

# Confirmed in GH Issue https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041
# Caution reconvergence_mixed_99091: bus reset, TX fetched, and RX FIFO write-pointer bits meet at dma_set_int.
# Waiver reason: DMA consumes TX fetched and RX FIFO data in different states; bus reset overrides interrupt generation.
cdc report item -regexp -scheme reconvergence_mixed \
    -from {^u_hub_compound[.]usb_synchronizer_1[.](sync_busreset_sss|sync_sieint_txdatafetched_sss|u_rx_fifo[.]sync_wptr[.]u_sync_2[.]gen_generic[.]u_impl_generic[.]q_o\[[012]\])$} \
    -to {^u_hub_compound[.]usb_dma_1[.]dma_set_int$} \
    -tx_clock {USB_AXI_CLK} -rx_clock {USB_AXI_CLK} \
    -module $usb_cdc_top -status waived \
    -message {Reviewed: IN and OUT DMA activity is state-qualified; the bus-reset interval separates traffic and reset clears the interrupt. https://github.com/chipsalliance/usb2/issues/134#issuecomment-7312947041}

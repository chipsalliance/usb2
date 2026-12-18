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

# Define 60 MHz root clocks for setup; AXI's maximum operating frequency remains unspecified.
create_clock -name usb_axi_aclk -period 16.666667 [get_ports usb_axi_aclk]
create_clock -name utmi_clk -period 16.666667 [get_ports utmi_clk]
create_clock -name ulpi_clk -period 16.666667 [get_ports ulpi_clk]

# Assume no phase relationship between AXI, UTMI and ULPI clock families in this setup model.
set_clock_groups -asynchronous -group {usb_axi_aclk} -group {utmi_clk}
set_clock_groups -asynchronous -group {usb_axi_aclk} -group {ulpi_clk}
set_clock_groups -asynchronous -group {utmi_clk} -group {ulpi_clk}

# Analyze normal functional operation with scan mode disabled; this selects the functional PIE clock and reset.
set_case_analysis 0 [get_ports scan_mode]

# scan_pie_clk_sel only selects the PIE clock while scan_mode is 1.
set_case_analysis 0 [get_ports scan_pie_clk_sel]

# Declare the external active-low reset. Integration contract: it asserts and releases synchronously to
# usb_axi_aclk and is held with usb_axi_aclk running. USB functional flops use it as a synchronous reset.
# -both: it is still an asynchronous reset/set for the PIE reset synchronizer (sync_s_reset_n/sync_ss_reset_n)
# and the UTMI clock qualifier (utmi_clk_not_ok_s/_ss).
create_reset -name usb_axi_aresetn -both -value low [get_ports usb_axi_aresetn]

# u_hub_compound/reset_n (PIE reset) is not declared: with scan_mode = 0 it is the output of the async-assert,
# sync-release pie_clk synchronizer on usb_axi_aresetn (proc_pie_reset_gen in
# ip_xxx_3511_hs_mem_compound_structure.a.vhdl). PIE flops use it as a synchronous reset.

# Declare independently asserting reset signals inside USB.
# PLL lock loss asynchronously sets the UTMI clock qualifier (usb2 PR #209).
create_reset -name usb_utmi_clkin_lock -async -value low [get_ports sys_utmi_clkin_lock]
create_reset -name usb_clock_on_set    -async -value high -type set  [get_nets u_hub_compound/set_clock_on]


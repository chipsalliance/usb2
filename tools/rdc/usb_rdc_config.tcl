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

# Include reset corruption between different clock domains in analysis runs.
configure_rdc_corrupt -report_rdc_on_cdc true

# Integration requirement: gate usb_axi_aclk before asserting usb_axi_aresetn
# and keep the clock gated throughout reset assertion. This protects the SRAM
# and other deeper reset domains from observing reset while their clock is active.
set_rdc_define_assertion_sequence -from_reset {usb_axi_aresetn} -to_clock {usb_axi_aclk}

# usb_clock_on_set only drives clock_on high (wake). From clock_on it can only release the UTMI clock qualifier, never set it;
# the qualifier is set by reset, sys_utmi_clkin_lock low, or clock_on low (ip_xxx_3511_hs_mem_compound_structure.a.vhdl, usb2 PR #209).
set_reset_sense -reset {usb_clock_on_set} u_hub_compound/clock_on/Q

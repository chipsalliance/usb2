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

# Select ulpi_clk at the programmed PHY mode bit, which drives the PIE clock mux.
set_case_analysis 1 {u_hub_compound.usb_ep0_hub_descr_1.ep0_mem[15][31]}

# Select the ULPI datapath after the mode bit has crossed into the PIE domain.
# This models steady state only; reset and PHY-mode entry are not checked here.
set_case_analysis 1 {u_hub_compound.usb_synchronizer_1.sync_phy_mode_ss}

# In fixed ULPI mode the integration holds the unused UTMI clock-lock input low.
set_case_analysis 0 {sys_utmi_clkin_lock}

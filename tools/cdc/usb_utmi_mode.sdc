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

# Fixed UTMI PHY clock selection
# ep0_mem[15][31] selects utmi_clk for the PIE when zero.
# Runtime PHY-mode switching is outside this steady-state analysis.
set_case_analysis 0 {u_hub_compound.usb_ep0_hub_descr_1.ep0_mem[15][31]}

# Inactive ULPI low-power STP path
# Fixed UTMI from reset cannot select the asynchronous ULPI STP mux input.
set_case_analysis 0 {u_hub_compound.usb_pie_1.ulpi_async_mode_r}

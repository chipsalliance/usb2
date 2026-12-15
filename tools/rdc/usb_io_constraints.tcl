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

# Collect AXI-facing interfaces, policy inputs and status outputs for AXI clock assignment.
set usb_axi_boundary_ports {}
foreach usb_axi_pattern {combo_axi_if_* dev0_mem_axi_if_* dev1_csr_axi_if_* dev1_mem_axi_if_* combo_enable_axi_user_filtering_i combo_priv_axi_users_i* dev1_priv_axi_users_i* dev1_enable_axi_user_filtering_i dev0_usb_irq dev0_usb_fiq dev1_usb_irq dev1_usb_fiq payload_available ocp_firmware_activated} {
    set usb_axi_matches [get_ports -quiet $usb_axi_pattern]
    if {[sizeof_collection $usb_axi_matches] == 0} {
        error "USB RDC: AXI boundary pattern matched no ports: $usb_axi_pattern"
    }
    foreach_in_collection usb_axi_port $usb_axi_matches {
        lappend usb_axi_boundary_ports [get_object_name $usb_axi_port]
    }
}

# Collect SRAM ports separately from AXI interfaces that share the dev*_mem_* prefix.
set usb_sram_boundary_ports {}
foreach_in_collection usb_sram_port [get_ports {dev0_mem_* dev1_mem_*}] {
    set usb_sram_name [get_object_name $usb_sram_port]
    # The SRAM address prefix also matches dev*_mem_axi_if_*.
    if {![string match "*_axi_if_*" $usb_sram_name]} {
        lappend usb_sram_boundary_ports $usb_sram_name
    }
}
if {[llength $usb_sram_boundary_ports] == 0} {
    error "USB RDC: SRAM boundary matched no ports"
}

# Assign AXI-facing ports to the AXI clock domain within the USB wrapper.
set_constraints_scope -module ip_xxx_3511_hs_mem_compound_wrapper
define_attribute -name usb_axi_boundary
set_clock_attribute usb_axi_boundary -clock_objects usb_axi_aclk
set_reset_attribute usb_axi_boundary -reset_objects usb_axi_aresetn
apply_attribute usb_axi_boundary -objects $usb_axi_boundary_ports

# Associate the external reset input with AXI for its synchronous-release contract.
define_attribute -name usb_axi_reset_source
set_clock_attribute usb_axi_reset_source -clock_objects usb_axi_aclk
apply_attribute usb_axi_reset_source -objects usb_axi_aresetn

# Assign SRAM interface ports to AXI without adding reset or retention assumptions.
define_attribute -name usb_sram_boundary
set_clock_attribute usb_sram_boundary -clock_objects usb_axi_aclk
apply_attribute usb_sram_boundary -objects $usb_sram_boundary_ports

# UTMI shares the USB core reset domain. The reset remains asynchronous to
# utmi_clk, so RDC still checks the AXI-reset-to-UTMI-clock relationship.
define_attribute -name usb_utmi_boundary
set_clock_attribute usb_utmi_boundary -clock_objects utmi_clk
set_reset_attribute usb_utmi_boundary -reset_objects usb_axi_aresetn
apply_attribute usb_utmi_boundary -objects {utmi_rxdata* utmi_rxvalid utmi_rxactive utmi_rxerror utmi_txdata* utmi_txvalid utmi_txready utmi_xcvrselect utmi_termselect utmi_opmode* utmi_linestate* utmi_vcontrol* utmi_vstatus*}

# ULPI shares the USB core reset domain. The reset remains asynchronous to
# ulpi_clk, so RDC still checks the AXI-reset-to-ULPI-clock relationship.
define_attribute -name usb_ulpi_boundary
set_clock_attribute usb_ulpi_boundary -clock_objects ulpi_clk
set_reset_attribute usb_ulpi_boundary -reset_objects usb_axi_aresetn
apply_attribute usb_ulpi_boundary -objects {ulpi_rxdata* ulpi_txdata* ulpi_txenable ulpi_dir ulpi_stp ulpi_nxt}
end_constraints_scope

puts "USB RDC I/O constraints: AXI=[llength $usb_axi_boundary_ports], SRAM=[llength $usb_sram_boundary_ports] clock-associated ports"

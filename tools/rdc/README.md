# USB VC SpyGlass RDC Constraints and Waivers

VC SpyGlass RDC collateral for `ip_xxx_3511_hs_mem_compound_wrapper`
(`src/integration/rtl/`). Tool: VC SpyGlass RDC Y-2026.03-SP1-1. The run is
RTL-only; no liberty (.db) cells are needed.

## Files

| File | Purpose |
|---|---|
| `usb_common.sdc` | Clocks, clock groups, scan-mode case analysis and the declared asynchronous resets/sets, shared by both modes. |
| `usb_utmi_mode.sdc` | Steady-state UTMI mode selection (`phy_mode` = 0). |
| `usb_ulpi_mode.sdc` | Steady-state ULPI mode selection (`phy_mode` = 1). |
| `usb_rdc_config.tcl` | Analysis settings: RDC reporting on CDC paths and the AXI reset-to-clock assertion order. |
| `usb_io_constraints.tcl` | Port clock and reset attributes for the AXI, SRAM, UTMI and ULPI boundaries. |
| `usb_rdc.waivers` | Reviewed exceptions. |

For each mode, read `usb_common.sdc` and the matching `usb_<mode>_mode.sdc` as
design constraints. Source `usb_rdc_config.tcl` and `usb_io_constraints.tcl`
before `check_rdc`, and source `usb_rdc.waivers` before reporting.

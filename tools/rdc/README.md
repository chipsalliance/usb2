# USB VC SpyGlass RDC Constraints and Waivers

VC SpyGlass RDC collateral for `ip_xxx_3511_hs_mem_compound_wrapper`
(`src/integration/rtl/`). Tool: VC SpyGlass RDC Y-2026.03-SP1-1. The run is
RTL-only; no liberty (.db) cells are needed.

## Files

| File | Purpose |
|---|---|
| `usb_common.sdc` | Clocks, clock groups, scan-mode case analysis and the declared resets/sets, shared by both modes. |
| `usb_utmi_mode.sdc` | Steady-state UTMI mode selection (`phy_mode` = 0). |
| `usb_ulpi_mode.sdc` | Steady-state ULPI mode selection (`phy_mode` = 1). |
| `usb_rdc_config.tcl` | Analysis settings: RDC reporting on CDC paths. |
| `usb_io_constraints.tcl` | Port clock and reset attributes for the AXI, SRAM, UTMI and ULPI boundaries. |
| `usb_rdc.waivers` | Reviewed exceptions. |

For each mode, read `usb_common.sdc` and the matching `usb_<mode>_mode.sdc` as
design constraints. Source `usb_rdc_config.tcl` and `usb_io_constraints.tcl`
before `check_rdc`, and source `usb_rdc.waivers` before reporting.

## Reset Architecture

USB functional flops use synchronous resets. `usb_axi_aresetn` must assert
and release synchronously to `usb_axi_aclk`, with `usb_axi_aclk` running for
at least two rising edges while it is asserted. Do not gate `usb_axi_aclk`
during reset.

The PIE (`pie_clk`) flops use `reset_n` synchronously. `reset_n` comes from an
async-assert, sync-release synchronizer (`sync_s_reset_n`, `sync_ss_reset_n`),
so the PIE gets at least two reset edges whenever its clock starts. While
`reset_n` is low, the UTMI clock gate is forced open.

Only these flops keep an asynchronous reset or set:

| Flops | Async control | Reason |
|---|---|---|
| `sync_s_reset_n`, `sync_ss_reset_n` | `usb_axi_aresetn` | PIE reset synchronizer. `pie_clk` may be stopped during reset. |
| `utmi_clk_not_ok_s`, `utmi_clk_not_ok_ss` | `usb_axi_aresetn`, `sys_utmi_clkin_lock` low, `clock_on` low | Synchronizer for the UTMI clock qualifier. It must close the gate without a `utmi_clk` edge. |
| `clock_on`, `clk_off_counter` | `reset_n`, `set_clock_on` | Clock-start request. It must wake the PHY while `pie_clk` is stopped. |

`pie_hresetn` (`usb_axi_aresetn` AND `reset_n` synchronized to `usb_axi_aclk`
by `u_pie_rst_done_sync`) holds the `usb_axi_aclk` receivers of PIE signals
in `usb_synchronizer_1` in reset until the PIE has been reset.

The `caliptra_prim_*` cells from caliptra-rtl also use synchronous resets.

`usb_axi_aresetn` is declared with `create_reset -both`. The former
reset-to-clock assertion sequence (clock gated during reset) no longer applies.

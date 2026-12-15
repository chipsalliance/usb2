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

## Reset model

- `usb_axi_aresetn` is the only external reset.
- The PIE reset (`u_hub_compound/reset_n`) is deliberately not declared. With
  `scan_mode` = 0 it is the 2-flop synchronized copy of `usb_axi_aresetn` and
  asserts with it, so the tool infers it from `usb_axi_aresetn`. Declaring it
  separately creates false RDC_CORRUPT_OBSERVED and SETUP_RESET_CONV_MUX
  findings.
- `set_clock_on` is declared as an asynchronous set (`usb_clock_on_set`). It is
  the intentional wake request that turns the PHY clock back on while it is
  stopped.
- `sys_utmi_clkin_lock` is declared as an active-low asynchronous reset
  (`usb_utmi_clkin_lock`). With usb2 PR #209, PLL lock loss asynchronously sets
  the UTMI clock qualifier `utmi_clk_not_ok_s`/`_ss`, which disables the UTMI
  clock gate.
- `set_reset_sense` stops `usb_clock_on_set` at `u_hub_compound/clock_on/Q`:
  from there it can only release the qualifier, never set it.

## Conventions

Every constraint and waiver has a comment that states why it is safe, citing
RTL file and line and the usb2 GitHub issue or pull request that confirmed it.

## Status

These files match usb2 with PR #209. Both modes: 0 unwaived errors. Waived:

- the `clock_on` wake into the qualifier's clocked input
  (RDC_CORRUPT_OBSERVED, usb2 #65 and PR #60);
- the `clock_on` and `clk_off_counter` set-pin glitch warnings
  (INTEGRITY_RESET_GLITCH, usb2 #134);
- the asynchronous disable of the latch-based UTMI clock gate
  (RDC_CLOCK_CORRUPT_OBSERVED, UTMI only, PR #209);
- the intentional `set_reset_sense` stop (SETUP_RESET_SENSE_SANITY, PR #209).

A flow that leaves `link_library` empty (RTL-only) also reports the TCL notice
`COM_OPT010`; set `search_path` before reading the design to avoid `COM_OPT009`.

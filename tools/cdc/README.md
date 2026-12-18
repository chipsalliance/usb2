# USB Questa CDC Constraints and Waivers

Questa CDC collateral for `ip_xxx_3511_hs_mem_compound_wrapper`
(`src/integration/rtl/`). Tool: Questa CDC 2025.1_1.

The constraints reflect the `caliptra_ss_top` integration (for example the
`sys_donotwakeup_n`, `sys_dev_wakeup_n`, `USB_EnableHub` and `USB_self_powered`
tie-offs). They are not a generic all-configurations USB IP setup.

## Files

| File | Loaded for | Purpose |
|---|---|---|
| `usb.constraints.tcl` | UTMI and ULPI | Clocks, resets, port domains, integration tie-offs, scan-mode constants, receive-enable specifications and `-stable` assumptions. |
| `usb.waivers.tcl` | UTMI and ULPI | Reviewed reconvergence crossings shared by both PHY modes. |
| `usb_utmi_mode.sdc` | UTMI only | Selects the steady-state UTMI PHY clock. |
| `usb_utmi.waivers.tcl` | UTMI only | Reviewed crossings specific to fixed UTMI mode. |
| `usb_ulpi_mode.sdc` | ULPI only | Selects the steady-state ULPI PHY clock. |
| `usb_ulpi.waivers.tcl` | ULPI only | Reviewed crossings specific to fixed ULPI mode (asynchronous wake, HIRD readback). |

For a UTMI run, load `usb.constraints.tcl`, `usb.waivers.tcl` and
`usb_utmi.waivers.tcl` as CDC Tcl files and `usb_utmi_mode.sdc` as the SDC.
For a ULPI run, use the `usb_ulpi_*` files instead. Neither mode checks a live
PHY-mode switch.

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

The constraints declare `usb_axi_aresetn` with `-async -sync` and give the
boundary ports a synchronous reset domain. Review on the next run: in ULPI
mode, `reset_n` (`ulpi_clk`) reaches the UTMI clock-gate enable. That gate
output is not selected as `pie_clk` in fixed ULPI mode.

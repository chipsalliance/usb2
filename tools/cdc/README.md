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

## Firmware mode

`usb.constraints.tcl` reads the optional environment variable
`USB_CDC_FW_MODE`:

- `production` (default): holds `OCP_CLAIM_ABORT` at 0 and treats
  `epinfo_sync_toggle_o` as stable. These are firmware and protocol
  assumptions, not RTL tie-offs.
- `debug`: leaves both unconstrained so CDC analyzes their transitions.

## Conventions

Every constraint and waiver has a comment that states why it is safe, citing
RTL file and line and, where one exists, the usb2 GitHub issue that confirmed
it. Constraints that weaken a Questa check (for example
`-disable_control_check`) also state what the check skips, what correctness then
relies on, and why the option is needed.

## Status at usb2 1eb90ac

| Mode | Violations | Cautions | Evaluations | Waived |
|---|---|---|---|---|
| UTMI | 1 | 0 | 140 | 23 |
| ULPI | 0 | 0 | 152 | 41 |

The UTMI violation is a `combo_logic` crossing: the asynchronous
`sys_utmi_clkin_lock` is ANDed with `clock_on` before the
`utmi_clk_not_ok_s`/`_ss` 2-flop synchronizer
(`ip_xxx_3511_hs_mem_compound_structure.a.vhdl:2647`). It is intentionally not
waived. Removing it needs an RTL change, for example synchronizing
`sys_utmi_clkin_lock` to `utmi_clk` before the AND. In ULPI mode the lock input
is held low, so the path is inactive.

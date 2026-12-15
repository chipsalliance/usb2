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

## Status

These files match usb2 with PR #209 (asynchronous UTMI clock gating on PLL
lock loss). On RTL without PR #209, the UTMI and ULPI qualifier waivers do not
match.

| Mode | Violations | Cautions | Evaluations | Waived |
|---|---|---|---|---|
| UTMI | 0 | 0 | 139 | 25 |
| ULPI | 0 | 0 | 152 | 39 |

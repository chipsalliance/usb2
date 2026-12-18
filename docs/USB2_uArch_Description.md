# USB 2.0 Compound Device IP

## Architecture, Integration, and Operational Guide

The USB 2.0 compound device is composed of one hub with 2 embedded downstream ports.
Each downstream port contains a software-controlled downstream device, called DEV0 and DEV1.

The three USB functions share one USB Protocol and Interface Engine and one
Endpoint Data Manager, while using different endpoint implementations:

```text
Embedded Hub
  Hardware-managed EP0 and EP1 IN
  Internal control and descriptor register file

DEV0 and DEV1
  Software-controlled register interfaces
  Independent Endpoint RAMs
```

This document is intended as an architectural, integration, and debug guide.
It describes how to navigate the RTL, connect the IP, understand its control
and data paths, and follow representative USB transactions in simulation.

## Document Structure

### 1. Introduction

Defines the IP scope, USB function mapping, terminology, and distinction
between the hardware-managed Hub and the RAM-based software devices.

### 2. Detailed Architecture Diagram

Provides the main visual reference for the complete architecture, including
the shared PIE and DMA, clock-domain crossing, Hub subsystem, DEV0/DEV1
subsystems, routing logic, AXI interfaces, and external Endpoint RAMs.

### 3. Top-Level Configuration Generics

Describes the parameters controlling PHY support, endpoint resources,
buffering capabilities, memory widths, memory capacity, and address
generation.

### 4. Top-Level Interfaces

Documents the external integration boundary, including clocks, resets,
power-management controls, UTMI and ULPI, AXI interfaces, native RAM
interfaces, interrupts, observation outputs, and test controls..

### 5. RTL Block Descriptions

Explains the role, connectivity, and architectural ownership of each major
RTL block and of the functional logic implemented directly in the top level.
This includes the DEV0 OCP Recovery path: the DEV0 EP0 arbiter, the Recovery
service stack, the CMS image FIFO, and the Recovery register aperture
([DEV0 OCP Recovery](#dev0-ocp-recovery)).

### 6. Internal Functional Interfaces

Describes the main control, endpoint-context, payload, and memory interfaces
between the internal blocks, including signal names, widths, directions, and
routing behavior.

### 7. Operational Flows

Follows representative USB transactions through the architecture:

- standard and descriptor requests to Hub EP0;
- Hub Class requests to Hub EP0;
- Hub Status Change transfers on EP1 IN;
- control transfers to DEV0 or DEV1, including the claimed DEV0 OCP Recovery
  control transfer;
- Bulk IN and Bulk OUT transfers to DEV0 or DEV1.

The flows identify the participating blocks, context lookups, memory
accesses, response paths, runtime-state updates, and principal signals useful
for simulation debug.

## Suggested Reading Paths

```text
Integration:
  Configuration Generics -> Top-Level Interfaces -> Architecture Diagram

RTL development:
  Architecture Diagram -> Block Descriptions -> Functional Interfaces

Verification and debug:
  Architecture Diagram -> Operational Flows -> Debug Observability

DEV0 OCP Recovery:
  Architecture Diagram -> DEV0 OCP Recovery -> Control Transfer to DEV0 or DEV1
  -> Programmer's Guide (OCP Recovery Programming)
```

## Diagram Conventions

```text
Solid block:
  Instantiated RTL component

Dashed block:
  Top-level logic or functional aggregation

Stacked blocks:
  Independent DEV0 and DEV1 instances

Function 0:
  Embedded Hub

Function 1:
  DEV0, connected to Hub Port 1

Function 2:
  DEV1, connected to Hub Port 2
```

Some diagram connections represent functional paths rather than every
intermediate RTL net. The detailed block and interface sections provide the
corresponding implementation-level references.


## Architecture Overview

The IP implements a USB 2.0 compound device composed of:

- one USB Hub with 2 embedded ports;
- two software-controlled downstream USB devices, DEV0 and DEV1;
- one shared USB Protocol and Interface Engine;
- one shared endpoint data manager;
- a DEV0 EP0 OCP Recovery path with a CMS FIFO and registers accessible through
  Combo AXI (see [DEV0 OCP Recovery](#dev0-ocp-recovery));
- independent control interfaces and Endpoint RAMs for DEV0 and DEV1.

The USB Hub is assigned function index `0`, DEV0 is assigned index `1`,
and DEV1 is assigned index `2`.

The shared USB Protocol and Interface Engine receives the enable state,
current address, and temporary address of all three functions. For each USB
transaction, the protocol engine performs function address matching and
generates the selected-function index.

The selected-function index controls:

- Hub versus software-device access selection;
- DEV0 versus DEV1 Endpoint RAM selection;
- endpoint-context selection;
- SETUP-event routing;
- DMA endpoint-state update routing;
- grant and read-data response selection.

The Hub with 2 embedded devices uses a register-based implementation. Its 
EP0 and EP1 IN runtime contexts are maintained by dedicated hardware, 
while Hub control, descriptors, stored responses, and SETUP request decode 
information are maintained in an internal register file.

DEV0 and DEV1 use independent Endpoint RAMs containing their Endpoint Lists,
endpoint contexts, and TX/RX payload buffers. Each RAM can be accessed both
by the internal USB data path and through the corresponding external AXI interface.

The USB protocol logic operates in the pie_clk domain. The pie_clk is either the 
60MHz UTMI clock or the 60MHz ULPI clock (dependent on which PHY interface is 
selected). The AXI interfaces, endpoint processing, register interfaces, 
Hub control, and DMA operation share the usb_axi_aclk system-side clock domain.
Within the Compound core, usb_axi_aclk is connected to hclk. A dedicated 
clock-domain bridge transfers control, status, event, context, and payload 
information between the system-side and USB protocol domains.

The Hub, DEV0, and DEV1 do not support LPM L1 (Sleep) or remote wakeup from
L2 (USB Suspend). Host-initiated resume from L2 is supported. The LPM and
remote-wake controls in this document show hardware behavior only. For the
firmware settings, see
[Programmers Guide scope](USB2_Programmers_Guide.md#1-scope).

### Functional Architecture

The following diagram provides a simplified functional view of the USB
compound device architecture. It highlights the main architectural functions
and the principal control and data flows without reproducing the complete
internal RTL structure.

![USB Two-Port Compound Device Functional Diagram](USB_uArch_Functional_Architecture.svg)
 
The following sections progressively expand this functional view and describe
the corresponding RTL structure, internal connectivity, and operational
behavior.

The functional view shows the DEV0 EP0 OCP Recovery path as an arbiter that
splits DEV0 EP0 traffic between the ordinary endpoint DMA and the OCP Recovery
service stack. The arbiter, the Recovery stack, the image FIFO, and the Recovery
register path appear in the functional, RTL, and detailed diagrams as
"Arbiter", "OCP Recovery", "FIFO Access", and "Image FIFO"; "post-sync-arbiter",
"FIFO Commands", and "CMS Image FIFO"; and
`usb_ocp_recovery_post_sync_arb_1`, "Recovery Register Access", and "Recovery
Register AHB". [Recovery Connection Map](#recovery-connection-map) maps each of
these to the connections.

---

## Top-Level Interfaces

Unless otherwise stated, the dimensions and behavior described in this
section refer to the default IP configuration defined in the preceding
Top-Level Configuration Generics section.

Generic expressions are retained where they provide useful integration
information.

### Interface Overview

The IP top-level exposes interfaces for:

- system clock, reset, and power-management coordination;
- connection to an external USB 2.0 PHY through UTMI or ULPI;

- native connection to the two external Endpoint RAM macros or memory models;
- independent DEV0 and DEV1 interrupt reporting;
- OCP Recovery sideband outputs (`payload_available` and
  `ocp_firmware_activated`);
- static configuration and testability;
- USB frame timing observation.
- AXI access to the embedded Hub control and descriptor register file and
  the DEV0 control and status registers through the Combo interface;
- independent AXI access to the DEV1 control and status registers;
- independent AXI access to the DEV0 and DEV1 Endpoint RAMs;

DEV0 and DEV1 expose structurally equivalent control, Endpoint RAM, and
interrupt interfaces. The `dev0_` and `dev1_` prefixes identify the target
software-controlled USB function.

UTMI and ULPI are alternative PHY interfaces. The selected PHY clock is used
as `pie_clk` by the shared USB Protocol and Interface Engine.

---

### Interface Categories

| Category | Interfaces | Purpose |
|---|---|---|
| System integration | Clock, reset, clock request, wake-up, VBUS, and analog control | Connects the IP to the system clocking, reset, power-management, and analog-control infrastructure. |
| USB PHY | UTMI and ULPI | Connects the shared USB PIE to an external USB 2.0 PHY. |
| System control | Combo and DEV1 CSR AXI interfaces | Allows an external system master to access the Hub control and descriptor register file and the DEV0 and DEV1 control and status registers. |
| Endpoint memory access | DEV0 and DEV1 memory AXI interfaces | Allows an external system master to initialize, inspect, and update the corresponding software-device Endpoint RAM. |
| Native memory | DEV0/DEV1 Endpoint RAM native interfaces | Connects the IP to the two external Endpoint RAM macros or memory models. |
| Interrupt and observation | DEV0/DEV1 IRQ and FIQ, OCP Recovery sideband outputs, and frame toggle | Reports software-device events, reports OCP Recovery image availability and activation, and exposes USB frame timing. |
| Configuration and test | Hub configuration, self-powered indication, and DFT controls | Provides static integration configuration and test support. |

---

### Common Interface Conventions

Unless otherwise stated:

- All AXI interfaces operate in the usb_axi_aclk domain.
- The AXI interfaces and system-side USB logic are reset by
  `usb_axi_aresetn`.
- DEV0 and DEV1 interfaces are structurally equivalent and use the `dev0_`
  and `dev1_` prefixes.
- Native RAM chip-select outputs are active high.
- Native RAM write-enable outputs are active low.
- Native RAM write-selection masks are active high.

---

### Clock-Domain Summary

| Domain | Clock | Main Functions |
|---|---|---|
| System-side domain | `usb_axi_aclk` | AXI interfaces, DEV0/DEV1 register interfaces, shared Endpoint Data Manager, memory-access logic, Hub control, and top-level control logic |
| USB protocol domain | `pie_clk` | Shared USB PIE, packet processing, USB bus-event control, PHY-side protocol logic, and VBUS debounce |
| UTMI PHY mode | `utmi_clk` | Selected as `pie_clk` when UTMI mode is active |
| ULPI PHY mode | `ulpi_clk` | Selected as `pie_clk` when ULPI mode is active |

---

## System Integration Interfaces

The system integration interfaces connect the IP to the surrounding clock,
reset, power-management, and analog-control infrastructure.

### Clock and Reset Interface

The IP exposes one system-side AXI clock and active-low reset:

- usb_axi_aclk clocks the AXI interfaces and the system-side USB logic;
- usb_axi_aresetn resets the AXI interfaces and the system-side USB logic.

The system-side AXI interfaces and USB functional logic operate in the same
clock and reset domain.

All USB functional flops use synchronous resets. `usb_axi_aclk` must run
while `usb_axi_aresetn` is asserted. The `usb_axi_aclk` logic takes its reset
values on the first rising edge that samples `usb_axi_aresetn` low.

Before being applied to the USB protocol domain, usb_axi_aresetn passes
through a two-stage reset synchronizer clocked by pie_clk
(`sync_s_reset_n`, `sync_ss_reset_n`). Only these two flops keep an
asynchronous reset: `reset_n` asserts as soon as `usb_axi_aresetn` asserts and
releases on `pie_clk`. The PIE flops use `reset_n` synchronously.
`pie_clk` may be stopped while `usb_axi_aresetn` is asserted, for example
while the PHY is suspended, while `sys_utmi_clkin_lock` is low, or in ULPI
mode before `PHY_MODE` selects `ulpi_clk`. `reset_n` stays low until
`pie_clk` has given at least two rising edges, so the PIE is always reset
when its clock starts, however late.

When `pie_clk` comes from `utmi_clk`, release of the synchronizer also
waits until the UTMI clock qualifier (`utmi_clk_not_ok_ss`) is low. The PIE
therefore leaves reset only on a qualified `utmi_clk`. While `reset_n` is low,
the UTMI clock gate is forced open so that the synchronous PIE reset sees
`utmi_clk` edges.

Until `pie_clk` delivers its first edge with `reset_n` low, the PIE flops hold
their previous values. At power-up these values are undefined. The following
keep defined values while `reset_n` is low:

- `ulpi_stp` is forced high and `ulpi_txenable` low, so the link never drives
  the ULPI data bus before the PIE is reset.
- `utmi_suspendm` follows `clock_on` (high), so the UTMI PHY can start its clock.
- The `usb_axi_aclk` receivers of PIE signals in `usb_synchronizer_1`, and the
  ULPI low-power detectors, use `pie_hresetn = usb_axi_aresetn AND
  pie_rst_done_ss`, where `pie_rst_done_ss` is `reset_n` synchronized to
  `usb_axi_aclk`. They stay in reset until the PIE has been reset, and the
  unregistered PIE status passthroughs (speed, HIRD, error type, PHY read data)
  are masked to their reset values.

The other UTMI outputs (`utmi_txvalid`, `utmi_opmode`, `utmi_termselect`,
`utmi_xcvrselect`, `utmi_txdata`) are undefined until `utmi_clk` runs with
`reset_n` low. In UTMI mode the PHY clock runs during reset because
`utmi_suspendm` is high and the clock gate is forced open.

A reset mux selects the PIE reset. For DFT controllability during scan,
`scan_mode` selects `usb_axi_aresetn`:

```text
reset_n = sync_ss_reset_n   when scan_mode = 0
reset_n = usb_axi_aresetn   when scan_mode = 1
```

During normal functional operation, `scan_mode` must remain low.

In normal mode, `pie_clk` is selected by the Hub register bit `PHY_MODE`:

```text
phy_mode = 0 -> pie_clk = utmi_clk
phy_mode = 1 -> pie_clk = ulpi_clk
```

In scan mode, `scan_pie_clk_sel` selects `pie_clk` instead of `PHY_MODE`:

```text
scan_pie_clk_sel = 0 -> pie_clk = utmi_clk
scan_pie_clk_sel = 1 -> pie_clk = ulpi_clk
```

| Signal | Direction | Width | Clock Domain | Active Level | Description |
|---|---:|---:|---|---|---|
| `usb_axi_aclk` | Input | 1 | - | Rising edge | System-side clock for the AXI interfaces, DEV0 and DEV1 register interfaces, shared Endpoint Data Manager, memory-access logic, Hub-control logic, and top-level control processes. |
| `usb_axi_aresetn` | Input | 1 | `usb_axi_aclk` | Active low | Active-low synchronous reset for the AXI interfaces and system-side USB logic. Must assert and deassert synchronously to `usb_axi_aclk` and stay asserted for at least two `usb_axi_aclk` rising edges with the clock running. It asynchronously asserts the `pie_clk` reset synchronizer; its deassertion is synchronized before entering the `pie_clk` domain. |
| `utmi_clk` | Input | 1 | - | Rising edge | Clock supplied by the UTMI PHY. It is selected as `pie_clk` in normal UTMI mode, or in scan mode when `scan_pie_clk_sel = 0`. |
| `ulpi_clk` | Input | 1 | - | Rising edge | Clock supplied by the ULPI PHY. It is selected as `pie_clk` in normal ULPI mode, or in scan mode when `scan_pie_clk_sel = 1`. |
| `sys_utmi_clkin_lock` | Input | 1 | Async | Active high | Indicates that the UTMI input clock is available and stable. It qualifies the UTMI clock-status and low-power transition logic. In functional mode, low asynchronously asserts the UTMI clock-gate disable; the default `usb_and_icg` closes the gate in the next low phase of `utmi_clk`. Re-enabling after it returns high is synchronized to `utmi_clk`. While the PIE reset is asserted, the gate is forced open regardless of this input. |

The reset distribution is summarized below:

```text
usb_axi_aresetn
  -> synchronous reset of the AXI interfaces and system-side USB logic
  -> two-stage async-assert, sync-release synchronizer in the pie_clk domain
     (release also waits for the UTMI clock qualifier when pie_clk = utmi_clk)
  -> reset_n: synchronous reset for usb_pie_1 and the other pie_clk flops
  -> reset_n low forces the UTMI clock gate open

scan_mode
  -> for DFT controllability during scan, selects usb_axi_aresetn as the
     PIE reset and disables selected asynchronous clock-control paths
```

---

### Clock Request and Wake-Up Interface

This interface coordinates USB clock availability and wake-up behavior with
the surrounding system power-management logic.

`usb_needclk` is generated by the top-level Clock, Reset, and Power-Control
logic. Its behavior depends on the selected PHY mode, current USB activity,
clock-shutdown state, availability of asynchronous low-power indications,
and pending internal wake-up requests.

| Signal | Direction | Width | Clock Domain | Active Level | Description |
|---|---:|---:|---|---|---|
| `usb_needclk` | Output | 1 | Async | Active high | Requests that the USB reference clock to the UTMI PHY remains available or be restarted. Driven by a `pie_clk` flop that can be set asynchronously. |
| `sys_donotwakeup_n` | Input | 1 | Async | Active low | When low, inhibits the `set_clock_on` and `set_clock_on_ulpi` wake requests. It does not immediately force `usb_needclk` low; clock shutdown follows the countdown and reset behavior described below. Not synchronized internally. |
| `sys_dev_wakeup_n` | Input | 1 | Async | Active low | External system wake-up request. A low value contributes to the internal clock/wake requests when `sys_donotwakeup_n` is high. Not synchronized internally. |
| `sys_utmi_clkin_lock` | Input | 1 | Async | Active high | Qualifies UTMI clock availability and the associated low-power control logic. In functional mode, low asynchronously asserts the UTMI clock-gate disable; the default `usb_and_icg` closes the gate in the next low phase of `utmi_clk`. Re-enabling after it returns high is synchronized to `utmi_clk`. While the PIE reset is asserted, the gate is forced open regardless of this input. |

In both UTMI and ULPI modes, `usb_needclk` reflects `clock_on`. Reset asserts
`clock_on`; an allowed `set_clock_on` request reloads the clock-off counter
when asynchronous operation is enabled. Otherwise, `clock_on` remains high
until the `pie_clk`-driven counter expires. The counter is not UTMI-only.
`clock_on` and the clock-off counter keep an asynchronous set and load from
`reset_n` and `set_clock_on`. They are a clock-start request, not functional
state: they must wake the PHY while `pie_clk` is stopped.

The wake-request conditions include the forced-clock setting, connection or
PHY-mode changes, external wake requests, PHY-register access, and applicable
line-state or low-power indications. These requests are gated by
`sys_donotwakeup_n`. In UTMI mode, `utmi_suspendm` follows `clock_on`; in ULPI
mode, PHY wake is requested separately through `ulpi_pwrctrl_wakeup`.
Consequently, driving `sys_donotwakeup_n` low is not an immediate clock-off
acknowledgement.

The UTMI clock qualifier (`utmi_clk_not_ok_s` and `utmi_clk_not_ok_ss`),
ANDed with the PIE reset `reset_n`, drives the disable input of the UTMI clock
gate before the `pie_clk` multiplexer:

```text
clk_disable = utmi_clk_not_ok_ss and reset_n
```

The gate is therefore forced open while the PIE reset is asserted, so the
synchronous PIE reset sees `utmi_clk` edges. The qualifier flops are a
synchronizer for asynchronous conditions and keep an asynchronous set.
Reset sets the qualifier asynchronously in all modes. When
`scan_mode` is low, `sys_utmi_clkin_lock` low or `clock_on` low also sets it
asynchronously. The disable therefore asserts without a `utmi_clk` edge, even if
the PLL has lost lock and `utmi_clk` has stopped.

The default `usb_and_icg` updates its enable only while `utmi_clk` is low. An
asserted disable does not truncate a clock pulse that is already high, and it
does not force a clock that has stopped high to go low. The gate closes during
the next low phase of `utmi_clk`.

Outside reset, the gate re-enables only after three conditions are met:
`usb_axi_aresetn` is released, `sys_utmi_clkin_lock` and `clock_on` are both
high, and two `utmi_clk` edges have passed. When `scan_mode` is high, only reset
sets the qualifier asynchronously; otherwise it follows the clocked qualifier.

After `usb_axi_aresetn` releases in UTMI mode, the sequence on `utmi_clk` is:
two edges to clear the qualifier, then two edges to release `reset_n`. The gate
is open for all of them because `reset_n` is still low.

The top-level wake-up logic can detect changes in the USB line state and ULPI
low-power interrupt indications. A pending wake-up request remains asserted
until the USB clock is running and the PIE has left the low-power state.

---

### VBUS and Analog Control Interface

This interface connects the IP to the USB VBUS-detection and external
analog-control logic.

`USB_VBus` is supplied to `usb_pie_1`. The PIE exports the corresponding
VBUS-valid state as `pie_vbusvalid`. Top-level logic debounces that state in
the `pie_clk` domain before transferring the filtered result to the `hclk`
domain as `sync_VBusDebounced`.

The functional path is:

```text
USB_VBus
  -> usb_pie_1
  -> pie_vbusvalid
  -> VBUS debounce in pie_clk domain
  -> VBusDebounced
  -> usb_synchronizer_1
  -> sync_VBusDebounced
```

| Signal | Direction | Width | Clock Domain | Active Level | Description |
|---|---:|---:|---|---|---|
| `USB_VBus` | Input | 1 | Async | Active high | External VBUS-present indication supplied to the shared USB PIE. Synchronized internally for VBUS debounce. In UTMI mode, it is also used directly, without synchronization, as an asynchronous clock wake-up request. |

---

## USB PHY Interfaces

The IP supports external USB PHY connectivity through UTMI or ULPI.

The available PHY implementations are controlled by `C_UTMI_SUPPORT` and
`C_ULPI_SUPPORT`. When both interfaces are enabled, the active PHY mode is
selected by the Hub register bit `PHY_MODE`.

Only one PHY interface is active at a time. The selected PHY clock becomes
the shared `pie_clk`.

### UTMI PHY Interface

The UTMI interface connects the shared USB PIE to an external USB 2.0 UTMI
PHY.

> **Implementation note:** The UTMI receive and transmit paths are registered
> in the `pie_clk` domain. PHY operating controls are generated by the PIE
> bus-event logic according to the current USB speed and bus state.

#### UTMI Receive Path

| Signal | Direction | Width | Clock Domain | Description |
|---|---:|---:|---|---|
| `utmi_rxdata[7:0]` | Input | 8 | `utmi_clk` | Receive-data bus from the UTMI PHY. |
| `utmi_rxvalid` | Input | 1 | `utmi_clk` | Indicates that `utmi_rxdata[7:0]` contains valid receive data. |
| `utmi_rxactive` | Input | 1 | `utmi_clk` | Indicates that USB packet reception is in progress. |
| `utmi_rxerror` | Input | 1 | `utmi_clk` | Indicates an error in the currently received USB packet. |
| `utmi_linestate[1:0]` | Input | 2 | `utmi_clk` | Current single-ended USB line state. Bit 0 is used as the internal `D+` state and bit 1 as the internal `D-` state. Also used without a clock for low-power wake detection. |

A received byte is accepted by the packet-processing logic when
`utmi_rxvalid` and `utmi_rxactive` are high and `utmi_rxerror` is low.

#### UTMI Transmit Path

| Signal | Direction | Width | Clock Domain | Description |
|---|---:|---:|---|---|
| `utmi_txdata[7:0]` | Output | 8 | `utmi_clk` | Transmit-data bus from the shared USB PIE to the UTMI PHY. |
| `utmi_txvalid` | Output | 1 | `utmi_clk` | Indicates that valid transmit data is present on `utmi_txdata[7:0]`. |
| `utmi_txready` | Input | 1 | `utmi_clk` | Indicates that the UTMI PHY has accepted the current transmit byte and is ready for the next byte. |

During USB packet and test-packet transmission, `utmi_txdata[7:0]` remains
stable until the PHY asserts `utmi_txready`.

#### UTMI PHY Controls

| Signal | Direction | Width | Clock Domain | Active Level or Encoding | Description |
|---|---:|---:|---|---|---|
| `utmi_reset` | Output | 1 | `usb_axi_aclk` | Active high | Active-high reset pulse for the external UTMI PHY. It is low while `usb_axi_aresetn` is asserted, high for 63 `usb_axi_aclk` cycles after `usb_axi_aresetn` deasserts, and then low until the next `usb_axi_aresetn` assertion. Driven from `usb_axi_aclk`, not `utmi_clk`. The SoC or PHY is responsible for synchronizing it into the PHY clock domain if the PHY requires it. |
| `utmi_suspendm` | Output | 1 | Async | Active low | Controls PHY suspend. A low value requests suspend. Driven by a `pie_clk` flop that can be set asynchronously, so it can change while `utmi_clk` is stopped. The PHY must treat it as asynchronous. |
| `utmi_xcvrselect` | Output | 1 | `utmi_clk` | Encoded | Selects the UTMI transceiver. The current RTL drives zero for High-Speed operation and one for Full-Speed operation. |
| `utmi_termselect` | Output | 1 | `utmi_clk` | Encoded | Selects the PHY termination mode. The current RTL drives zero during normal High-Speed operation and one during Full-Speed operation and selected reset, chirp, suspend, and resume states. |
| `utmi_opmode[1:0]` | Output | 2 | `utmi_clk` | Encoded | Selects the PHY operating mode. The PIE uses `00` for normal operation, `01` while disconnected, and `10` during non-encoded signaling states. |

`utmi_suspendm` is generated by top-level clock, reset, and wake-up logic
rather than being a direct copy of the PIE suspend state. This allows the PHY
to remain active while clock shutdown or wake-up handling is still in
progress.

#### Vendor-Specific UTMI Register Access

| Signal | Direction | Width | Clock Domain | Active Level or Encoding | Description |
|---|---:|---:|---|---|---|
| `utmi_vcontrol[3:0]` | Output | 4 | `usb_axi_aclk` | Encoded | Carries bits `[3:0]` of the software-programmed PHY address during a vendor-specific UTMI access. Driven from a `usb_axi_aclk` register, not `utmi_clk`. It is held stable while `utmi_vcontrolloadm` is low. The SoC or PHY is responsible for synchronizing it into the PHY clock domain if the PHY requires it. |
| `utmi_vcontrolloadm` | Output | 1 | `utmi_clk` | Active low | Initiates or loads a vendor-specific PHY control operation. |
| `utmi_vstatus[7:0]` | Input | 8 | `utmi_clk` | Encoded | Vendor-specific PHY status or read-data input returned to the software-visible PHY access path. |

The vendor-specific UTMI register-access interface allows system software to
access implementation-specific PHY configuration or status information
through the USB register-control path. `utmi_vcontrol` and
`utmi_vcontrolloadm` drive the access toward the external PHY, while
`utmi_vstatus` returns PHY status or read data to the software-visible control
path. Software uses the Hub UTMI+/ULPI PHY debug register: `PHY_ADDR[3:0]`
drives `utmi_vcontrol`, setting `PHY_ACCESS` drives `utmi_vcontrolloadm` low,
and `utmi_vstatus` is returned in `PHY_RDATA`. The PHY vendor defines the
meaning of the control codes and status bits.

When no vendor-specific access is active, `utmi_vcontrolloadm` remains
deasserted high. `utmi_vcontrol[3:0]` follows `PHY_ADDR[3:0]` in UTMI mode
and is zero in ULPI mode.

---

### ULPI PHY Interface

The ULPI interface connects the shared USB PIE to an external USB 2.0 ULPI
PHY.

The top level exposes separate receive-data, transmit-data, and
transmit-enable signals. When connected to a conventional bidirectional ULPI
data bus, the integration wrapper must implement the required I/O direction
control.

| Signal | Direction | Width | Clock Domain | Active Level or Encoding | Description |
|---|---:|---:|---|---|---|
| `ulpi_clk` | Input | 1 | - | Rising edge | Clock supplied by the ULPI PHY. It becomes `pie_clk` when ULPI mode is selected. |
| `ulpi_rxdata[7:0]` | Input | 8 | `ulpi_clk` | Encoded | Data received from the ULPI PHY. Depending on the operating state, it carries USB packet data, RX commands, PHY-register read data, or low-power indications. Also used without a clock for low-power wake detection. |
| `ulpi_txdata[7:0]` | Output | 8 | `ulpi_clk` | Encoded | Data transmitted toward the ULPI PHY, including USB packet data, transmit commands, and PHY-register commands. |
| `ulpi_txenable` | Output | 1 | `ulpi_clk` | Active high | Enables the IP to drive the external ULPI data bus. |
| `ulpi_dir` | Input | 1 | `ulpi_clk` | Encoded | Indicates the current bus direction. Low allows USB link to drive the data bus; high indicates that the PHY is driving the bus. Also used without a clock for low-power wake detection. |
| `ulpi_stp` | Output | 1 | `ulpi_clk` | Active high | ULPI stop and control output. Can also assert without `ulpi_clk` to request wake-up. |
| `ulpi_nxt` | Input | 1 | `ulpi_clk` | Active high | ULPI handshake input used to qualify transmitted or received information. |
| `ulpi_ddr_sel` | Input | 1 | Async | Encoded | Selects the low-power indication mapping on `ulpi_rxdata[7:0]`. It does not select the normal ULPI packet-transfer mode. Not synchronized internally; must be held static during operation. |

If the ULPI interface is not used, all the ulpi input signals can be tied low, and all output signals can remain open.

During ULPI low-power operation, asynchronous line-state and wake-up
information is interpreted according to the following mapping:

| `ulpi_ddr_sel` | Line-State Bits | Wake-Up Interrupt Bit |
|---:|---|---:|
| `0` | `ulpi_rxdata[1:0]` | `ulpi_rxdata[3]` |
| `1` | `ulpi_rxdata[5:4]` | `ulpi_rxdata[7]` |

These asynchronous values are accepted only after `ulpi_dir` has remained
high through the internal synchronization stages and the USB clock has been
detected as stopped.

> **Verification note:** The ULPI path is structurally implemented by the
> RTL. Supported and validated configurations should be documented
> separately from this interface definition.

---

## AXI System Access Interfaces

The IP exposes four AXI subordinate interfaces for system access:

- `combo_axi_if` provides access to the DEV0 control and status registers,
  the Hub control and descriptor register file, and the OCP Recovery
  registers;
- `dev0_mem_axi_if` provides access to the DEV0 Endpoint RAM;
- `dev1_csr_axi_if` provides access to the DEV1 control and status registers;
- `dev1_mem_axi_if` provides access to the DEV1 Endpoint RAM.

The internal protocol conversion and routing used to reach these resources
are implementation details and are not exposed at the IP boundary.

### Common AXI Interface Characteristics

All four AXI interfaces:

- operate in the `usb_axi_aclk` clock domain;
- use `usb_axi_aresetn` as the active-low reset;
- provide separate AXI read and write channels;
- use 32-bit read and write data;
- return AXI read and write responses to the requesting system master.

### AXI Access Restrictions

All four AXI interfaces support only aligned 32-bit DWORD accesses:

- the address must be 4-byte aligned and `ARSIZE`/`AWSIZE` must be `3'b010`;
- INCR, WRAP, and FIXED bursts are supported, provided the burst geometry is
  legal; each beat is issued internally as a single 32-bit transfer;
- a misaligned address or any other `AxSIZE` causes the whole burst to be
  rejected without accessing the target. A rejected read returns zero data
  with `SLVERR` on every beat. A rejected write accepts and discards every
  data beat and returns a single `SLVERR`;
- `WSTRB` is neither checked nor honored. A write beat with partial or zero
  strobes is not rejected and writes the entire DWORD. Byte or halfword
  updates require a firmware read-modify-write of the containing DWORD.

Each interface also applies an AXI USER allowlist filter. When filtering is
enabled, a read's `ARUSER` or a write's `AWUSER` must exactly match an
allowlist entry; otherwise the burst is rejected with `SLVERR` in the same
way. The Combo and DEV0 Endpoint Memory interfaces share one filter enable and
allowlist. The DEV1 Control and Status and DEV1 Endpoint Memory interfaces
share a second, independent filter enable and allowlist.

The SoC should treat the Combo and DEV0 Endpoint Memory interfaces as
higher-privilege interfaces, because they give access to the OCP Recovery registers. 
The SoC should also add AXI fabric protection that prevents unauthorized AXI 
managers from accessing these interfaces.

The Combo interface performs address-based selection of the DEV0 control and
status registers, the Hub control and descriptor register file, and the
OCP Recovery registers. The other three AXI interfaces each provide
access to one dedicated resource.

### Combo Control AXI Interface

The `combo_axi_if` subordinate interface provides system access to the DEV0
control and status registers, the OCP Recovery registers, and the Hub control
and descriptor register file. The following map uses the default
`C_HUB_FIFO_SIZE = 196` words. Offsets are byte offsets from the
system-assigned Combo base address.

| Internal block | Start offset | End offset |
|:---------------|:-------------|:-----------|
| DEV0 control and status registers | `0x0000` | `0x003F` |
| Unmapped (fixed) | `0x0040` | `0x07FF` |
| OCP Recovery registers | `0x0800` | `0x0FFF` |
| Hub control and descriptor register file (parameter-dependent end) | `0x1000` | `0x13FF` |
| Unmapped after Hub (parameter-dependent) | `0x1400` | `0x1FFF` |

**`C_HUB_FIFO_SIZE` changes the Hub end offset and the trailing unmapped
range; the earlier ranges stay fixed.** Calculate the boundaries as follows
(`ceil` rounds up):

```text
N = C_HUB_FIFO_SIZE          (196 to 4096 DWORDs inclusive; default 196)
H = 4 * 2^ceil(log2(N))      (Hub aperture in bytes)
U = 0x1000 + H               (first byte offset after Hub)
C = 2^ceil(log2(U))          (Combo window size in bytes)
```

The Hub ends at `U - 1`. The trailing unmapped range is `U` through `C - 1`;
if `U == C`, no trailing unmapped region exists.

An access to an unmapped offset returns `SLVERR`. Address bits at and above
`log2(C)` are ignored, so the Combo map repeats above the Combo window. The
system Combo base address must therefore be aligned to `C` bytes. All
accesses must also follow the [AXI Access Restrictions](#axi-access-restrictions).

The internal AHB decoder behind the Combo interface maps DEV0 only at
`0x0000` to `0x003F`, not the whole lower 2 KiB. The AXI-to-AHB bridge applies
the access restrictions above before any internal AHB transfer starts, and the
Recovery target receives an 11-bit aperture-relative address. These behaviors
are described in
[Recovery Register Aperture and Access Paths](#recovery-register-aperture-and-access-paths).
The system address map, the Combo base address and window, the access policy for
the Combo interface, and the integration requirements are defined in the
[Caliptra SS Hardware Specification](https://github.com/chipsalliance/caliptra-ss/blob/main/docs/CaliptraSSHardwareSpecification.md#combo-axi-memory-map)
and the
[Caliptra SS Integration Specification](https://github.com/chipsalliance/caliptra-ss/blob/main/docs/CaliptraSSIntegrationSpecification.md#usb-recovery-bring-up-and-error-handling).

### DEV1 Control and Status AXI Interface

The `dev1_csr_axi_if` subordinate interface provides dedicated system access
to the DEV1 control and status registers.

DEV0 control and status registers are instead accessed through the
`combo_axi_if` subordinate interface.

DEV0 and DEV1 maintain independent register state. Their register definitions
are described separately in the Programming Model section.

---

## Endpoint Memory Interfaces

The IP uses two external Endpoint RAMs:

- one DEV0 Endpoint RAM;
- one DEV1 Endpoint RAM.

Each memory has:

- a dedicated AXI subordinate interface for system access;
- a native RAM interface connected to the physical memory;
- an internal USB-side requester.

The internal USB requester and the corresponding AXI interface share access
to the physical memory.

### DEV0 and DEV1 Endpoint Memory AXI Interfaces

The `dev0_mem_axi_if` and `dev1_mem_axi_if` subordinate interfaces provide
independent system access to the corresponding Endpoint RAM.

These interfaces allow the system to initialize, inspect, and update:

- Endpoint Lists and endpoint contexts;
- TX and RX payload buffers;
- endpoint buffer addresses and transfer parameters.

Internal USB accesses have priority over system accesses. An AXI transaction
may therefore be delayed while the corresponding Endpoint RAM is being used
by the internal Endpoint Data Manager.

---

### Common Native RAM Behavior

The two software-device native RAM interfaces share the following conventions:

- synchronous operation relative to `usb_axi_aclk`;
- active-high chip select;
- active-low write enable;
- word-addressed native address;
- active-high write-selection mask;
- chip select retained as required by the memory-access timing.

Internal USB memory requests have priority over system accesses through the
corresponding AXI interface.

### Software-Device Endpoint RAM Native Interfaces

DEV0 and DEV1 use independent native memory ports.

| DEV0 Signal | DEV1 Signal | Direction | Width | Clock Domain | Description |
|---|---|---:|---:|---|---|
| `dev0_mem_q[RAM_DATAWIDTH-1:0]` | `dev1_mem_q[RAM_DATAWIDTH-1:0]` | Input | `RAM_DATAWIDTH` | `usb_axi_aclk` | Read-data bus from the corresponding Endpoint RAM. |
| `dev0_mem_d[RAM_DATAWIDTH-1:0]` | `dev1_mem_d[RAM_DATAWIDTH-1:0]` | Output | `RAM_DATAWIDTH` | `usb_axi_aclk` | Write-data bus to the corresponding Endpoint RAM. |
| `dev0_mem_cs` | `dev1_mem_cs` | Output | 1 | `usb_axi_aclk` | Active-high RAM chip select. |
| `dev0_mem_a[RAM_ADDRWIDTH-1:0]` | `dev1_mem_a[RAM_ADDRWIDTH-1:0]` | Output | `RAM_ADDRWIDTH` | `usb_axi_aclk` | Native RAM word address. |
| `dev0_mem_web_out` | `dev1_mem_web_out` | Output | 1 | `usb_axi_aclk` | Active-low write enable. Low identifies a write; high identifies a read. |
| `dev0_mem_bsel[RAM_DATAWIDTH-1:0]` | `dev1_mem_bsel[RAM_DATAWIDTH-1:0]` | Output | `RAM_DATAWIDTH` | `usb_axi_aclk` | Active-high write-selection mask identifying the affected part of the RAM word. |

With the default configuration, each native RAM interface provides:

- 64-bit read and write data;
- a 15-bit native word address;
- a 64-bit write-selection mask;
- an individually addressable capacity of 256 KiB.

The capacity is set per device by `C_DEV0_RAM_ADDRWIDTH` and
`C_DEV1_RAM_ADDRWIDTH`; for example, a 13-bit native word address provides
64 KiB. The physical RAM may be smaller than the address width allows. In
that case the result of an access beyond the implemented RAM depends on how
the integrated RAM decodes the unused upper address bits; no AXI error is
returned.

---

## Interrupt and Observation Interfaces

### Software-Device Interrupt Interfaces

DEV0 and DEV1 independently generate one standard interrupt request and one
fast interrupt request.

Each device can report:

- frame events;
- device-level events;
- endpoint events.

Each event source has independent status, enable, and routing control. A
routing value of zero selects IRQ; a routing value of one selects FIQ.

The outputs are active-high and level-sensitive. An output remains asserted
while at least one enabled and pending event is routed to that output.

| DEV0 Signal | DEV1 Signal | Direction | Width | Clock Domain | Description |
|---|---|---:|---:|---|---|
| `dev0_usb_irq` | `dev1_usb_irq` | Output | 1 | `usb_axi_aclk` | Active-high standard interrupt request. |
| `dev0_usb_fiq` | `dev1_usb_fiq` | Output | 1 | `usb_axi_aclk` | Active-high fast interrupt request. |

DEV0 and DEV1 maintain independent interrupt status, enable, and routing
state.

---

### OCP Recovery Sideband Outputs

The IP wrapper provides two level outputs from the OCP Recovery stack. They are
not interrupts and are not routed through the DEV0 interrupt controller.

| Signal | Direction | Width | Clock Domain | Active Level | Description |
|---|---:|---:|---|---|---|
| `payload_available` | Output | 1 | `usb_axi_aclk` | Active high | Asserts when the CMS image FIFO is full or when the final image data has been pushed, and stays asserted until the FIFO is empty. It is also the published-batch admission interlock. See [CMS Image FIFO](#cms-image-fifo). |
| `ocp_firmware_activated` | Output | 1 | `usb_axi_aclk` | Active high | High while `RECOVERY_CTRL.ACTIVATE_REC_IMG` holds `0x0F`. The request does not self-clear. See [Firmware-Owned Recovery State](#firmware-owned-recovery-state). |

`USB_FrameToggle` toggles once per USB frame in Full-Speed mode and once per
microframe in High-Speed mode:

- Full-Speed: one transition every 1 ms;
- High-Speed: one transition every 125 us.

Because the output toggles rather than pulses, its complete waveform
frequency is:

- 500 Hz in Full-Speed mode;
- 4 kHz in High-Speed mode.

| Signal | Direction | Width | Clock Domain | Description |
|---|---:|---:|---|---|
| `USB_FrameToggle` | Output | 1 | `pie_clk` | Frame or microframe timing toggle generated by the shared USB PIE. Its transition interval depends on the current USB speed. |

> **Debug note:** The internal timer can continue to generate transitions in
> the absence of a valid SOF. Valid SOF reception realigns the timer near the
> expected interval boundary.

`USB_FrameToggle` must not be interpreted as a fixed 1 kHz clock.

---

### USB DMA Write-Access Observation (Core Only)

These outputs exist on the VHDL core (`u_hub_compound`) only. The AXI wrapper
terminates them on unused internal wires, so they are not wrapper ports and
are not available to the integrator. They are listed for debug observability.

They expose the write qualification and selected DWORD lanes of the
shared internal USB DMA access before the request is routed toward the Hub,
DEV0, or DEV1 resource.

The outputs do not identify the selected USB function, target resource,
address, write data, or transfer completion.

| Signal | Direction | Width | Clock Domain | Active Level | Description |
|---|---:|---:|---|---|---|
| `usb_dma_dword_selection[1:0]` | Output | 2 | `usb_axi_aclk` | Active high | Identifies the selected 32-bit portions of the internal RAM word. With the default 64-bit RAM, bit 0 selects bits `[31:0]` and bit 1 selects bits `[63:32]`. |
| `usb_dma_write_access` | Output | 1 | `usb_axi_aclk` | Active high | Indicates an active write request from the shared Endpoint Data Manager. |

---

## Static Configuration and Test Interfaces

### Hub and Device Configuration Interface

| Signal | Direction | Width | Clock Domain | Active Level | Description |
|---|---:|---:|---|---|---|
| `USB_EnableHub` | Input | 1 | Async | Active high | Hardware Hub-mode override. While high, hardware forces both `HUB_EN` and `HUB_DCON` in the HUB Control register to 1 every cycle, overriding software writes. Synchronized internally. |
| `USB_self_powered` | Input | 1 | Async | Active high | Self-powered indication. The effective Self Powered status is this input OR the `SELF_POWERED` bit in the HUB Control register; it is returned in bit 0 of the Hub standard Device `GET_STATUS` response. Synchronized internally. |

While `USB_EnableHub` is high, software cannot clear `HUB_EN` or `HUB_DCON`.
Because both stay set, the hub descriptor and SETUP-match storage are
write-locked and software cannot disconnect the hub. Hold `USB_EnableHub` low
if firmware must program the hub descriptors or control the hub connection.

The effective self-powered status is consumed by the Hub EP0 Request Handler
when generating the standard Device `GET_STATUS` response. `USB_self_powered`
should be treated as a static integration input or held stable while the
request is processed.

---

### Testability Interface

| Signal | Direction | Width | Clock Domain | Active Level | Description |
|---|---:|---:|---|---|---|
| `scan_mode` | Input | 1 | Async | Active high | DFT scan mode. When high, selects `usb_axi_aresetn` as the PIE reset, selects `pie_clk` from `scan_pie_clk_sel`, and disables selected asynchronous clock-control paths. It must remain low during normal functional operation. Not synchronized internally; must be held static. |
| `scan_pie_clk_sel` | Input | 1 | Async | - | PIE clock select used when `scan_mode` is high: `0` selects `utmi_clk`; `1` selects `ulpi_clk`. Ignored when `scan_mode` is low. Not synchronized internally; must be held static. |

---

## Integration Requirements and Constraints

The following requirements apply at the current IP top-level boundary:

- `usb_axi_aclk` clocks the AXI interfaces and the system-side USB logic.
- `usb_axi_aresetn` is a synchronous reset for the AXI interfaces and the
  system-side USB logic. It must assert and deassert synchronously to
  `usb_axi_aclk` and stay asserted for at least two `usb_axi_aclk` rising
  edges. `usb_axi_aclk` must not be gated while it is asserted.
- `usb_axi_aresetn` is internally synchronized before entering the
  `pie_clk` domain. The PIE needs no minimum reset width: it receives at least
  two reset edges whenever `pie_clk` starts. Until then, the UTMI transmit
  and mode outputs are not reset (see
  [Clock and Reset Interface](#clock-and-reset-interface)). Run the UTMI PHY
  clock during reset if the PHY needs defined controls at that time.
- Only the PIE reset synchronizer, the UTMI clock qualifier, and the
  `clock_on` clock-start request keep asynchronous resets or sets.
- `sys_donotwakeup_n` and `sys_dev_wakeup_n` are used directly by the
  top-level power-control logic and are not internally synchronized.
- Asynchronous system-control inputs require appropriate integration-level
  CDC handling or timing qualification.
- `USB_self_powered` should normally be treated as a static configuration
  input.
- UTMI and ULPI are alternative PHY interfaces. PHY mode is a static
  configuration: program it before the Hub connects and do not change it
  after that.
- Native RAM chip selects are active high.
- Native RAM write enables are active low.
- Internal USB memory requests have priority over system accesses through
  the corresponding AXI interface.
- The system address map, Combo base address, AXI access policy, and the
  connection of the OCP Recovery sideband outputs are defined by the Caliptra
  Subsystem. The OCP Recovery registers and image FIFO are reachable through
  Combo AXI and must be protected as described in the
  [Caliptra SS Integration Specification](https://github.com/chipsalliance/caliptra-ss/blob/main/docs/CaliptraSSIntegrationSpecification.md#usb-recovery-bring-up-and-error-handling).
- `scan_mode` is test-only and must remain low during normal operation.
- Configurations differing from the documented default configuration require
  dedicated elaboration and functional validation.

### Technology-Specific Cell Replacement

The following cells are generic placeholders. Integrators must replace them with cells from the technology library of their fabrication vendor.

| Cell | Use | Replacement |
|---|---|---|
| `caliptra_prim_flop_2sync` | All clock-domain-crossing synchronizers, including the pointer synchronizers inside `caliptra_prim_fifo_async` | Technology-specific synchronizer cell. Replace `caliptra_prim_flop_2sync.sv`. |
| `caliptra_prim_generic_clock_mux2` | `pie_clk` selection between `utmi_clk` and `ulpi_clk` | Technology-specific glitchless clock multiplexer. |
| `caliptra_prim_generic_rst_mux2` | PIE reset selection by `scan_mode` | Technology-specific glitchless reset multiplexer. |
| `usb_and_icg` | UTMI clock gate before the `pie_clk` multiplexer | Technology-specific clock gate that holds its output low while `clk_disable` is high. Define `USB_USER_AND_ICG` as the name of the clock-gate module, with ports `clk`, `clk_disable`, `te`, and `clk_cg`, or replace `usb_and_icg.sv`. `te = 1` forces the clock on, overriding `clk_disable`. USB ties `te` low; scan insertion drives the technology cell's test enable. |

Replace the `caliptra_prim_generic_*` cells through `CALIPTRA_PRIM_MODULE_PREFIX`, as described in [Primitive Instantiation](https://github.com/chipsalliance/caliptra-rtl/blob/main/docs/CaliptraIntegrationSpecification.md#primitive-instantiation) and [Reset Multiplexor Instantiation](https://github.com/chipsalliance/caliptra-rtl/blob/main/docs/CaliptraIntegrationSpecification.md#reset-multiplexor-instantiation).

---

## Complete Top-Level Signal Index

| Signal or Prefix | Category | Interface |
|---|---|---|
| `usb_axi_aclk`, `usb_axi_aresetn` | System integration | AXI Clock and Reset |
| `usb_needclk`, `sys_donotwakeup_n`, `sys_dev_wakeup_n`, `sys_utmi_clkin_lock` | System integration | Clock Request and Wake-Up |
| `USB_VBus` | System integration | VBUS and Analog Control |
| `utmi_*` | USB PHY | UTMI |
| `ulpi_*` | USB PHY | ULPI |
| `combo_axi_if_*` | System access | Combo Control AXI |
| `dev1_csr_axi_if_*` | System access | DEV1 Control and Status AXI |
| `dev0_mem_axi_if_*` | Endpoint memory access | DEV0 Endpoint Memory AXI |
| `dev1_mem_axi_if_*` | Endpoint memory access | DEV1 Endpoint Memory AXI |
| `dev0_mem_*`, `dev1_mem_*` | Native memory | Endpoint RAM |
| `dev0_usb_irq`, `dev0_usb_fiq`, `dev1_usb_irq`, `dev1_usb_fiq` | Interrupt | Software-Device Interrupts |
| `payload_available`, `ocp_firmware_activated` | Observation | OCP Recovery Sideband Outputs |
| `USB_FrameToggle` | Observation | Frame Timing |
| `USB_EnableHub`, `USB_self_powered` | Static configuration | Hub and Device Configuration |
| `scan_mode`, `scan_pie_clk_sel` | Test | Testability |

## Main RTL Blocks

The following diagram expands the functional architecture and shows its
mapping to the main RTL blocks and implementation-level partitions.

![USB Two-Port Compound Device RTL Diagram](USB_uArch_RTL_Architecture.svg)

The following subsections describe the responsibilities, connectivity, and
implementation references of the RTL blocks shown in the diagram.

---

#### Detailed RTL Architecture Reference

The following diagram provides the complete implementation-level view of the
architecture. It identifies the RTL components and functional logic involved
in each path, the operations performed by each block, and the names and
directions of the signals composing the main internal interfaces.

The diagram also shows the function-selection and routing logic, endpoint
resources, memory-access paths, response paths, and clock-domain crossings,
providing a detailed visual reference for RTL navigation, integration, and
simulation debug.

![USB Two-Port Compound Device Detailed Block Diagram](USB_uArch_Detailed_Block_Diagram.svg)

**Navigation tip:** Click the diagram to open it separately, then select
**Raw** to inspect and navigate it at full resolution.

---

### USB 2.0 UTMI or ULPI PHY

The external PHY implements the electrical and low-level signaling interface
to the USB bus.

The IP supports UTMI and ULPI interface alternatives. The selected PHY clock
is used to generate `pie_clk`, while the active PHY interface exchanges
packet data, line state, transmit control, receive status, and low-power
signaling with the shared USB Protocol and Interface Engine.

The PHY boundary is external to the compound-device IP.

---

### `usb_pie_1` - USB Protocol and Interface Engine

**Entity:** `usb_pie`  
**Source:** `RTL/usb_pie.m.vhdl`  
**Clock domain:** `pie_clk`

`usb_pie_1` is the shared USB protocol engine used by the embedded Hub, DEV0,
and DEV1.

The PIE performs:

- UTMI and ULPI interface control;
- USB packet transmission and reception;
- token and packet-type decoding;
- USB address matching;
- Hub, DEV0, or DEV1 function selection;
- endpoint number and direction decoding;
- endpoint-context request generation;
- TX and RX payload exchange;
- USB handshake generation;
- transfer completion and result reporting;
- USB reset, suspend, resume, and LPM handling;
- Full-Speed and High-Speed protocol handling;
- USB frame and microframe timing.

The PIE receives an aggregated function-selection context containing the
effective enable, current address, and temporary address of each USB
function. When a token is accepted, the PIE generates `pie_dev_selected` to
identify the target function.

The PIE does not know whether the selected endpoint context is implemented
in registers or RAM. It uses a common endpoint-information interface and
relies on the downstream routing and endpoint data path to obtain context and
payload information.

For a received SETUP transaction, the PIE:

1. selects the addressed USB function;
2. requests the associated EP0 context;
3. identifies the transaction as SETUP;
4. transfers the eight-byte SETUP payload to the endpoint data manager;
5. generates a SETUP-received event once the packet has been accepted.

The PIE does not use EOP to check the length of a token, SOF, or handshake
packet. It accepts a token or SOF packet when its three bytes, including
CRC5, are correct. It accepts a handshake packet when its PID byte is
correct. Bytes received after these bytes and before EOP do not change the
result. A compliant host does not send these bytes (USB 2.0 8.4.1, 8.4.5).

When the PIE receives an IN token for an isochronous endpoint with `A = 0`
or `S = 1`, it sends no data packet. The data for that frame or microframe
is lost. To send data or a zero-length packet, firmware must set `A = 1`
before the IN token.

For a high-bandwidth isochronous endpoint, the PIE expects all transactions
of one microframe to that endpoint one after the other. If an IN, OUT,
SETUP, or PING token to a different endpoint or USB address comes between
them, the PIE ends the isochronous transfer for that microframe and sets
`ERR_CODE`. It does not answer that token.

At High-Speed, the PIE answers a bulk or control OUT DATA packet with NYET
when `NBytes` of the buffer in use is not more than the maximum packet
size. For a double-buffered endpoint, the PIE does not check the other
buffer. The host then sends PING. The PIE answers PING with ACK when the
buffer in use is active, and with NAK when it is not. No data is lost, but
throughput is lower.

---

### `usb_synchronizer_1` - USB Clock-Domain Bridge

**Entity:** `usb_synchronizer`  
**Source:** `RTL/usb_synchronizer.m.vhdl`  
**Clock domains:** `pie_clk` and `hclk`

`usb_synchronizer_1` is the central clock-domain bridge between the USB
protocol domain and the system-side endpoint-processing domain.

The bridge transfers:

- endpoint-context requests;
- endpoint number, direction, and SETUP indication;
- selected-function index;
- SETUP-received events;
- endpoint context and runtime state;
- TX and RX payload data;
- transfer-completion and result events;
- bus reset, suspend, LPM, speed, and frame information;
- USB/PHY control and PHY register-access information.

The implementation uses synchronization methods appropriate to the type of
information being transferred, including status synchronization, event
transfer, and event-qualified data transfer.

Architecturally, the block establishes the boundary between:

- USB packet and link processing in the `pie_clk` domain;
- endpoint context, payload, register, and Hub processing in the `hclk`
  domain.

---

### `usb_dma_1` - Endpoint Data Manager

**Entity:** `usb_dma`  
**Source:** `RTL/usb_dma.m.vhdl`  
**Clock domain:** `hclk`

`usb_dma_1` is the shared endpoint context and payload-transfer engine for
the Hub, DEV0, and DEV1.

For each request generated by the PIE, the endpoint data manager first
retrieves the context of the selected endpoint. The returned context allows
the PIE to determine whether the endpoint is active, disabled, stalled, or
ready to transfer data, as well as the current toggle, available byte count,
maximum packet information, and endpoint type.

After the context lookup, the endpoint data manager performs the required
payload operation:

- TX payload fetch for an IN transaction;
- RX payload store for an OUT transaction;
- eight-byte SETUP payload transfer for a SETUP transaction;
- endpoint runtime-state update after transfer completion.

For a SETUP transaction, the endpoint data manager applies special behavior,
including:

- forcing an eight-byte transfer size;
- selecting the SETUP buffer entry;
- treating the transfer differently from a normal EP0 OUT transaction.

For DEV0 and DEV1, the endpoint data manager accesses the selected Endpoint
RAM. For the Hub, the endpoint data manager accesses dedicated hardware
resources through the Hub function path.

The endpoint data manager also updates endpoint state after a transfer,
including active state, byte count, toggle-related state, interrupt state,
buffer selection, and skip state.

When a buffer descriptor has `TR = 1`, the DMA resets the toggle to DATA0.
On a periodic word (`T = 1`), `TR = 1` also selects interrupt behavior,
because isochronous endpoints have no data toggle. See
<https://github.com/chipsalliance/usb2/issues/168> and
<https://github.com/chipsalliance/usb2/issues/202>.

---

### `usb_mux_1` - USB DMA Path Mux

**Entity:** `usb_mux`  
**Source:** `RTL/usb_mux.m.vhdl`  
**Implementation:** combinational

`usb_mux_1` routes each shared endpoint access generated by `usb_dma_1`
toward one of two mutually exclusive paths:

- the Hub function path;
- the DEV0/DEV1 Endpoint RAM path.

The path is selected using `dma_ahb_selected`, which is derived from the
function selected by the PIE:

- Hub selected: route the access to `upd_dma_*`;
- DEV0 or DEV1 selected: route the access to `ahb_dma_*`.

The block distributes address, write control, and write data to both paths,
but asserts the request only on the selected path. Grant and read data from
the selected path are multiplexed back to `usb_dma_1`.

The block contains no registers, FSM, or arbitration policy.

---

### Selected-Function Context, Event, and RAM Routing

**Implementation:** top-level combinational and sequential logic  
**Clock domain:** primarily `hclk`

This top-level logic uses `sync_pie_dev_selected` to select and route the
state associated with the function currently being serviced.

The function-index mapping is:

```text
0: Embedded Hub
1: DEV0
2: DEV1
```

The logic selects the function context presented to `usb_dma_1`, including:

- Endpoint List base;
- data-buffer base;
- endpoint skip state;
- current buffer selection;
- endpoint toggle state;
- software SETUP-pending state.

For DEV0 and DEV1, these values are selected from the corresponding
`usb_reg_if` instance.

For the Hub, the logic supplies predefined address-mapping values that allow
the endpoint data manager to access the dedicated hardware regions:

```text
00: Hub EP0 data and response path
01: Hub Status Change EP1 IN payload
10: Unimplemented
11: Hub endpoint context
```

The same selected-function index also controls:

- Hub versus software-device DMA-path selection;
- DEV0 versus DEV1 Endpoint RAM selection;
- SETUP-event destination;
- DMA endpoint-state update destination;
- grant and read-data response selection.

This logic provides the central connection between the function selected by
the PIE and the physical register or memory resources that implement the
selected endpoint.

For DEV0, the SETUP-pending state and the SETUP event pass through the DEV0
EP0 arbiter described in [DEV0 OCP Recovery](#dev0-ocp-recovery) on their way
to `usb_dma_1` and `usb_reg_if_1`.

---

## DEV0 OCP Recovery

DEV0 EP0 carries a second, hardware-serviced control-transfer path that
implements the USB form of the OCP Secure Firmware Recovery interface. The
path lets a USB Recovery Agent (the host) push a firmware image into the
device while Caliptra consumes it. The OCP "streaming boot" use case is the
firmware-download part of that specification.

This section describes the hardware mechanisms: how a Recovery request is
recognized and claimed, how its stages are serviced, how the image FIFO and
registers behave, and where the implementation differs from a standard.
Software procedures, descriptor installation, host batching, and the use of the
diagnostic registers are in the
[USB2 Programmer's Guide](USB2_Programmers_Guide.md#ocp-recovery-programming).
Register and field layouts are in `systemrdl/usb_ocp_recovery_reg.rdl` and the
generated [register reference](https://chipsalliance.github.io/caliptra-ss/main/regs/?p=).
The command-level flow between the actors is in the
[Caliptra SS USB Recovery Diagram](https://github.com/chipsalliance/caliptra-ss/blob/main/docs/CaliptraSSUSBRecoveryDiagram.md).

**Terms used in this section.**

- *Standard* means a requirement of the USB 2.0 specification or of the OCP
  Secure Firmware Recovery v1.1 specification ("OCP Recovery v1.1"). Section
  numbers are given where a standard is cited.
- *Local behavior* means an implementation or integration choice of this IP
  that the standards do not specify.
- The *claim* is the arbiter state in which DEV0 EP0 later stages are owned by
  the Recovery hardware instead of the endpoint DMA.
- *EXT* means access from the system through the Combo AXI interface, as
  opposed to a USB command from the Recovery Agent.

### Scope and Use Model

Two use models share the same DEV0 and EP0:

- **Legacy USB.** Standard enumeration and every control transfer that is not
  a Recovery request use the endpoint DMA, `usb_reg_if_1`, and the DEV0
  Endpoint RAM, and are serviced by the software that owns DEV0.
- **OCP Streaming Boot.** Recovery-class EP0 control transfers are claimed by
  the Recovery hardware (`usb_ocp_recovery_top`) and serviced without
  per-command software intervention. Image DWORDs are placed in an on-chip
  FIFO that Caliptra drains over AXI. Caliptra firmware owns recovery
  progress and the status that the Recovery Agent reads.

Both models are available at the same time. The
ordinary path is never removed: standard enumeration and every non-Recovery EP0
transfer use the ordinary DMA and register path, and the Recovery path is
active by default (see [Classification and Routing](#classification-and-routing)
for the global disable).

Streaming Boot is available only on DEV0. The function-selection values are
Hub `0`, DEV0 `1`, and DEV1 `2`. Hub, DEV1, and non-EP0 traffic always use
the ordinary path, even while DEV0 holds a claim.

**Standard: request encoding (OCP Recovery v1.1 section 8.5.1).** The device
presents a recovery interface through its USB descriptors; the descriptor
contents and their installation are in the Programmer's Guide. Each OCP command
is exactly one EP0 control transfer, encoded as:

| SETUP field | Value |
|---|---|
| `bmRequestType[6:5]` | `01` (Class) |
| `bmRequestType[4:0]` | `00001` (Interface) |
| `bRequest` | `0x00` (OCP Recovery transfer) |
| `wValue[7:0]` | OCP command code |
| `wIndex[7:0]` | Recovery interface number |

**Local behavior.** The advertised `wMaxWrTransferSize` and
`wMaxRdTransferSize` are both 64 bytes, so each OCP DATA stage fits in one
64-byte maximum packet and an image is streamed as many `INDIRECT_FIFO_DATA`
transfers. The interface number the arbiter accepts is its generic
`C_REC_IFACE_NUM`, which the compound structure sets to `0`. The descriptors
that firmware installs must use the same number.

### Recovery Connection Map

The functional, RTL, and detailed diagrams show the arbiter, the Recovery
stack, the image FIFO, and the Recovery register path. The following table
accounts for each connection of the Recovery path, including those that the
diagrams draw only functionally.

| Connection | Description |
|---|---|
| USB bus -> PHY -> `usb_pie_1` -> `usb_synchronizer_1` -> function selection | Ordinary front end. `usb_synchronizer_1` is the clock-domain crossing (`pie_clk` to `hclk`) for the Recovery data path. |
| Function selection -> DEV0 EP0 arbiter | The arbiter is inserted on the `hclk` side, between `usb_synchronizer_1` and the shared consumers `usb_dma_1` and `usb_reg_if_1`. Only DEV0 EP0 requests are affected. |
| Arbiter -> `usb_dma_1` | Every DEV0 EP0 SETUP (the physical SETUP), and all Hub, DEV1, non-EP0, and unclaimed traffic. |
| Arbiter -> Recovery stack | The SETUP bytes with a qualified valid pulse for each claimed SETUP, then the claimed DATA, STATUS, and PING stages, through the `rec_setup_*` and `rec_ctrl_*` interface. The arbiter itself captures the bytes of every DEV0 EP0 SETUP for classification. |
| `usb_dma_1` -> `usb_reg_if_1` -> DEV0 CSR | Ordinary DEV0 register path, reached by Combo AXI at `0x0000-0x003F`. |
| Control decoder (A2) -> hardware endpoint, and A2 -> CMS FIFO (A4) | A2 validates the claimed command and converts DATA into a word stream. Non-FIFO commands go to the hardware endpoint. `INDIRECT_FIFO_*` commands go to A4. |
| Hardware endpoint <-> register block, and A4 <-> register block | USB commands reach register storage directly. They do not pass through the CPU interface adapter. |
| Register block <-> A3 adapter <-> Recovery AHB slave interface | EXT-only path. A3 turns a held AHB request into one register-block request. |
| DEV0 CSR decode and Recovery AHB target -> device AXI-to-AHB bridge -> system AXI fabric | The Combo AXI-to-AHB bridge checks the access, then the internal AHB decoder selects DEV0 CSR, Recovery, or the Hub register file. See [Recovery Register Aperture and Access Paths](#recovery-register-aperture-and-access-paths). |

### Recovery Clock, Reset, and Teardown

**Clock domains.**

| Domain | Frequency | Blocks |
|---|---|---|
| `pie_clk` (`utmi_clk` or `ulpi_clk`) | 60 MHz | USB PHY interface, `usb_pie_1` |
| `usb_axi_aclk`, connected to `hclk` | At least 60 MHz; maximum is integration-specific | `usb_synchronizer_1` system side, the DEV0 EP0 arbiter, `usb_dma_1`, `usb_reg_if_1`, all of `usb_ocp_recovery_top`, and the AXI bridges |

`usb_synchronizer_1` is the only clock-domain crossing in the Recovery data
path. All Recovery logic after it runs on `usb_axi_aclk`, so the Recovery
register and FIFO paths are single-domain and need no additional data-path
synchronizer. The `OCP_PATH_DISABLE` and claim-abort controls are registers in
the same domain and drive the arbiter directly without a synchronizer. Other
crossings in the IP, such as reset and wake-up synchronization, are not part of
the Recovery data path.

**Resets.** `usb_ocp_recovery_top`, A2, A3, A4, and the arbiter use the
active-low `usb_axi_aresetn` as a synchronous reset. The generated register block declares an
active-low `rst_ni`, and `usb_ocp_recovery_top` drives it from its own
`rst_ni`. The FIFO storage has a separate synchronous clear for FIFO reset and
for USB or DEV0 local reset. Handwritten assertion blocks are disabled while
their reset is asserted.

**Teardown events.** A reset or abort returns the arbiter to `T_IDLE` and
overrides every other transition.

| Event | Effect on the claim and transfer state | Effect on CMS contents and `payload_available` | Effect on history and diagnostics |
|---|---|---|---|
| Global reset (`usb_axi_aresetn`) | Everything cleared | Cleared | `BATCH_ABORTED`, `REGION_RESET`, and the SETUP debug words cleared |
| USB bus reset, DEV0 port reset, or DEV0 disconnect (DEV0 local reset) | Claim, packet staging, reservations, response snapshots, and SETUP success-mask tracking cleared | Cleared, including image progress. `INDIRECT_FIFO_CTRL.CMS` and `IMAGE_SIZE` are kept. A held disconnect keeps the FIFO clear | `BATCH_ABORTED` and `REGION_RESET` preserved; no history bit is set. `OVERFLOW`, `IMAGE_DONE`, and SETUP debug words cleared. `RECOVERY_CTRL`, `DEVICE_RESET`, and `PROT_ERROR` unchanged. A reset wins over a SETUP accepted on the same edge |
| Firmware `OCP_CLAIM_ABORT` | Claim, protocol STALL, packet staging, reservation, and response-transmit store cleared. SETUP-pending and success-mask tracking are left unchanged | DWORDs already published to CMS are kept. Accepted data still being drained is discarded | Sets `BATCH_ABORTED` when it cancels an incomplete FIFO command or a pending accepted-packet drain. Debug words are not reset |
| Explicit FIFO reset (`INDIRECT_FIFO_CTRL.RESET`) | Not a claim event | FIFO state cleared | Clears `BATCH_ABORTED`; sets `REGION_RESET`. A reset coincident with an abort wins |

The shared compound DMA follows the USB controller reset lifecycle, which
[Clock, Reset, and Power-Control Logic](#clock-reset-and-power-control-logic)
describes. After a DEV0 reconnect, the host performs a USB bus reset before new
endpoint traffic. That reset flushes the shared DMA state, and the Recovery-local
claim, staging, reservation, success-mask, response-tracking, CMS FIFO
contents, and image progress are cleared at the local reset boundary.
Procedures that follow a reconnect are in
the Programmer's Guide.

### Post-Synchronizer Arbiter

**Entity:** `usb_ocp_recovery_post_sync_arb` (instance `usb_ocp_recovery_post_sync_arb_1`), source `RTL/usb_ocp_recovery_post_sync_arb.m.vhdl`, clock domain `hclk`.

The arbiter splices into the `hclk` side of `usb_synchronizer_1`, between the
synchronizer and the shared consumers `usb_dma_1` and `usb_reg_if_1`. It has
five functions:

- **Forward and mirror every DEV0 EP0 SETUP.** The real SETUP request, its
  eight data bytes, completion, and `setup_received` event stay on the physical
  DMA path. The arbiter captures the same bytes for classification. It never
  fabricates or replays a SETUP. Only a claimed SETUP is presented to the
  Recovery stack, through `setup_pkt_vld`.
- **Classify a completed SETUP.** Only a successfully completed eight-byte
  SETUP is classified. A valid Recovery envelope claims DEV0 EP0 for the later
  DATA, STATUS, and PING stages. A valid SETUP that is not a Recovery request
  releases the claim.
- **Mask the success of a claimed SETUP.** The matching DMA transaction still
  stores the SETUP and produces the normal effects, but its successful
  completion is withheld from ordinary endpoint interrupt and dispatch
  publication.
- **Route each later transaction by identity.**
- **Snapshot response metadata** for the active transaction.

#### Classification and Routing

The arbiter claims a SETUP only when all of these hold:

| Condition | Source |
|---|---|
| The SETUP is for DEV0 EP0, completed successfully, and is exactly eight bytes | Local behavior |
| `bmRequestType[6:5] = 01` and `bmRequestType[4:0] = 00001` | Standard (OCP Recovery v1.1 section 8.5.1) |
| `bRequest = 0x00` | Standard |
| `wIndex[7:0] = C_REC_IFACE_NUM` and `wIndex[15:8] = 0` | Standard (interface number) with the local generic |
| The path is not disabled (`ocp_path_disable_i = 0`) | Local behavior |

The arbiter does not check `wValue`. Whether the command code is supported, and
the `wValue[15:8]` reserved byte, are checked by the control decoder after the
claim (see [Command Legality and Protocol STALL](#command-legality-and-protocol-stall)).

The claim is set when a claimed SETUP completes successfully. It is cleared
when a valid, unclaimed SETUP completes, and by reset or claim abort. A SETUP
that does not complete successfully leaves the previous claim unchanged. The
claim stays in place after the transfer returns to `T_IDLE`, until one of these
clearing events occurs.

There is no per-transfer enable: valid Recovery-class SETUPs are claimed
automatically. The arbiter does not check the USB device state (for example,
Configured) or the descriptors that firmware installed.
`CALIPTRA_CTRL.OCP_PATH_DISABLE` (reset value `0`) is an
EXT-only global override. While it is set, a new DEV0 EP0 SETUP is not claimed
and is classified as ordinary, and only a subsequent accepted SETUP updates
`OWNER_OCP` to the ordinary owner. Changing the bit alone leaves a retained
claim and the debug word unchanged; a claim abort releases the claim.

| Transaction | Destination |
|---|---|
| Any DEV0 EP0 SETUP, claimed or not | Physical path to `usb_dma_1`; bytes also captured by the arbiter. `setup_received` is forwarded unconditionally |
| DEV0 EP0 non-SETUP request while claimed | Recovery stack only. It is not forwarded to `usb_dma_1` |
| DEV0 EP0 non-SETUP request while not claimed | `usb_dma_1` |
| Hub, DEV1, or any non-EP0 request | `usb_dma_1`, regardless of the claim or protocol-STALL state |

The Recovery path validates its own copy of the SETUP, keeps its own control
data toggles, and isolates the claimed DATA, STATUS, and PING stages and their
NAK reporting from the ordinary DMA.

Response metadata is selected by the identity of the current transaction. The
arbiter captures the endpoint validity, active, disabled, and STALL state,
toggle, byte count, maximum-packet value, and isochronous and rate-feedback
attributes at the request edge of a claimed non-SETUP request. It holds them
stable until wire completion and clears them on end of transfer, reset, or
abort. Late register or error changes affect a later request, not the
transaction already on the wire.

**SETUP success masking.** Forwarding a valid `setup_received` preserves the
ordinary effects of the SETUP: the software SETUP flag, the address update
(applied to every valid SETUP, including a claimed one), the SETUP SRAM
contents, and the ordinary toggle effects. A claimed SETUP can overwrite the
SETUP SRAM. `dma_success_c` drops only the success indication of the DMA
transaction that matches the claimed SETUP, so the real PIE result is not
changed. The matching test uses the DEV0 SETUP transaction owner and EP0
identity. The mask is retained until the DMA response-valid interval of that
transaction has risen and fallen. A raw next `epinfo_req` is not treated as
proof that the DMA has finished. Bus reset and DEV0 local reset clear the mask
and its tracking without waiting for the DMA to finish. A claim abort does not
clear it. All other success indications, responses, and interrupts are
selected by current transaction identity and are not suppressed by a retained
claim or stall.

**SETUP-pending gate.** The usual SETUP-pending gate in `usb_dma_1` (see
[`usb_reg_if_1/2`](#usb_reg_if_12---dev0dev1-usb-register-controllers))
reports EP0 inactive until software clears the flag. For DEV0, the arbiter
masks the pending input to `usb_dma_1` while a new SETUP is requested and until
that SETUP's matched DMA response-valid rises after being low, so a pending flag
left by an earlier SETUP does not gate the new SETUP's context lookup. Claimed
DEV0 EP0 DATA, STATUS, and PING requests never reach `usb_dma_1`, so the gate
does not apply to them, and the Recovery stack answers them whether or not
`DEVCMDSTAT.SETUP` is set. `usbreg_setup` is a sticky level, not a counter:
another SETUP leaves it set. Response preparation that arrives late for the
ordinary path cannot drive the wire while the Recovery path owns DEV0 EP0. The
next ordinary SETUP gate governs later ordinary service. The mirrored SETUP
write to SRAM can complete after the arbiter has classified the SETUP.

**Interface to the Recovery stack.** The arbiter and `usb_ocp_recovery_top`
exchange these groups of signals:

| Signals | Direction | Purpose |
|---|---|---|
| `rec_setup_pkt`, `rec_setup_pkt_vld` | Arbiter to top | SETUP bytes, and a pulse once for each claimed SETUP (class, interface, request, size, and successful-completion criteria met). Unclaimed SETUPs produce no pulse |
| `rec_setup_generation`, `rec_setup_owner_ocp` | Arbiter to top | Accepted-SETUP generation and owner class for `CALIPTRA_SETUP_DEBUG` |
| `rec_post_sync_arb_state` | Arbiter to top | Live arbiter state for `CALIPTRA_STATUS` |
| `rec_ctrl_out_*`, `rec_ctrl_in_*` | Both | DATA stream to and from the decoder, including response length and known flag |
| `rec_ctrl_set_stall` | Top to arbiter | STALL request from the decoder that moves the arbiter to `T_PROT_STALL` |
| `rec_ctrl_length_error`, `rec_ctrl_crc_error` | Arbiter to top | Receive-length and DATA CRC error events for the error latch |
| `rec_ctrl_xfer_done`, `rec_ctrl_xfer_abort` | Arbiter to top | Transfer completion and abort |
| `rec_ctrl_fifo_batch_abort`, `rec_ctrl_fifo_batch_reset` | Arbiter to top | Batch cancellation and FIFO clear on reset |
| `rec_fifo_reservation_active` | Arbiter to top | FIFO reservation state |
| `rec_fifo_free_dwords`, `rec_fifo_payload_available` | Top to arbiter | FIFO admission inputs |
| `rec_ocp_path_disable`, `rec_ocp_claim_abort`, `rec_fw_protocol_error_req` | Top to arbiter | Firmware controls from `CALIPTRA_CTRL` |

#### Arbiter Transfer State Machine

```mermaid
stateDiagram-v2
    [*] --> T_IDLE

    T_IDLE --> T_MIRROR: Device0 EP0 SETUP request
    T_MIRROR --> T_MIRROR: newer Device0 EP0 SETUP request
    T_META_WAIT --> T_MIRROR: replacement Device0 EP0 SETUP
    T_DATA --> T_MIRROR: replacement Device0 EP0 SETUP
    T_STATUS --> T_MIRROR: replacement Device0 EP0 SETUP
    T_PROT_STALL --> T_MIRROR: replacement Device0 EP0 SETUP

    T_MIRROR --> T_META_WAIT: valid completed OCP SETUP
    T_MIRROR --> T_IDLE: valid completed non-OCP SETUP
    T_MIRROR --> T_IDLE: unsuccessful SETUP, no prior stall
    T_MIRROR --> T_PROT_STALL: unsuccessful replacement SETUP while stalled

    T_META_WAIT --> T_PROT_STALL: decode or SETUP length error
    T_META_WAIT --> T_STATUS: accepted command, wLength = 0
    T_META_WAIT --> T_DATA: accepted command, wLength != 0

    T_DATA --> T_DATA: OUT packet validated and draining
    T_DATA --> T_DATA: IN terminating ZLP still owed
    T_DATA --> T_STATUS: OUT drain complete or IN data complete
    T_DATA --> T_PROT_STALL: protocol or final byte-count error

    T_STATUS --> T_IDLE: successful status stage
    T_STATUS --> T_PROT_STALL: protocol error
    T_PROT_STALL --> T_PROT_STALL: non-SETUP Device0 EP0 request

    note right of T_MIRROR
        SETUP is physical-DMA-owned.
        Recovery mirrors and classifies
        only after successful completion.
    end note

    note right of T_PROT_STALL
        A corrupted or unsuccessful
        replacement SETUP does not
        release the prior stall.
    end note

    note right of T_IDLE
        From every state, hardware reset,
        USB bus reset, Device0 local reset,
        or firmware OCP_CLAIM_ABORT
        returns to T_IDLE.
    end note
```

`POST_SYNC_ARB_STATE` reports the registered state with this encoding. Values 6
and 7 are not produced.

| Value | State | Meaning |
|---|---|---|
| 0 | `T_IDLE` | No Recovery transfer in progress |
| 1 | `T_MIRROR` | The physical SETUP is serviced by the shared DMA while the arbiter captures its bytes. Classification happens when it completes successfully |
| 2 | `T_META_WAIT` | Waits for the command response metadata before the DATA stage |
| 3 | `T_DATA` | Owns claimed data transfer, complete-packet validation, and FIFO drain |
| 4 | `T_STATUS` | Owns the claimed status stage |
| 5 | `T_PROT_STALL` | Returns protocol STALL to every non-SETUP DEV0 EP0 request |

The diagram does not show these details:

- The SETUP length error that leaves `T_META_WAIT` is an OUT `wLength` above 64.
- `T_STATUS` returns to `T_IDLE` only for a successful status stage in the
  direction opposite to DATA.

**Transition priority.** In every state:

1. Hardware reset, USB bus reset, DEV0 local reset, or firmware claim abort
   returns to `T_IDLE`. This overrides every other transition.
2. A DEV0 EP0 SETUP request enters `T_MIRROR`.
3. An accepted firmware general-error request (see
   [Protocol Error Publication](#protocol-error-publication)) while a claim
   is active enters `T_PROT_STALL`. The diagram does not draw this
   transition.
4. Otherwise the transition of the current state applies.

A protocol STALL ends only with a successfully completed replacement SETUP, a
bus reset, a DEV0 local reset, or a claim abort. A replacement SETUP supersedes
the preceding EP0 operation (USB 2.0 section 5.5.5). Obsolete requests are not
queued for later execution, and the hardware gives no atomic cancellation of a
software handler that is already running.

**Data toggles.** The IN and OUT data toggles start at DATA1 after a SETUP.

**IN responses.** A complete single-packet response (up to 64 bytes) is
captured before it is launched. A zero-length terminator is owed when the
response is exactly 64 bytes and `wLength` is larger.

**Batch events.** The arbiter asserts the batch-abort event when a new SETUP
arrives while a batch is pending, and when a claim abort arrives while a batch
is pending or while a reservation exists with a validated receive packet. The
event is suppressed while a reset is active. The batch-reset event is asserted
by bus reset or local reset.

### OCP Recovery Service Stack

**Module:** `usb_ocp_recovery_top` (instance `u_ocp_recovery` in `ip_xxx_3511_hs_mem_compound_wrapper.sv`), source `src/integration/rtl/usb_ocp_recovery_top.sv`, clock domain `usb_axi_aclk`.

| Block | Role |
|---|---|
| A2 control decoder (`usb_ocp_recovery_ctrl_decode`) | Validates the command, direction, and length of the claimed SETUP and converts DATA into a word-wide command stream. |
| USB hardware endpoint | Services non-FIFO Recovery Agent commands directly from the generated register storage and hardware interfaces. Host writes to read-only commands are rejected here as defense in depth. |
| A3 adapter (`usb_ocp_recovery_rb_adapter`) and register block (`usb_ocp_recovery_reg`) | A3 converts a held EXT request into one register-block request. USB command traffic does not use it. |
| A4 CMS FIFO (`usb_ocp_recovery_cms_fifo`) | Owns `INDIRECT_FIFO_*`: a 64-DWORD synchronous FIFO for the image payload, with indices, full and empty status, and batch notification. |

#### Command Legality and Protocol STALL

The USB controller ACKs the SETUP transaction itself. A claimed command with an
unsupported command code, an illegal direction, an invalid envelope, a length
that is not allowed, or a command that the capabilities disable, enters
persistent protocol STALL before any command side effect.

The decoder checks, in this order, and the first failure decides the error:

1. A malformed envelope reports `0xFF`. The decoder repeats the envelope
   checks; because the arbiter already requires the class, interface,
   `bRequest`, and `wIndex[15:8]` values, the `wValue[15:8]` reserved byte is
   the only one of these checks that a claimed SETUP can still fail.
2. A command code outside `0x22` to `0x2F`, an unsupported or disabled command,
   or an illegal direction reports `0x01`.
3. An illegal length reports `0x03` for an OUT transfer and `0xFF` for an IN
   transfer.

| Command | Code | Direction | OUT `wLength` | IN response length (bytes) | Enabled by |
|---|---|---|---|---|---|
| `PROT_CAP` | `0x22` | IN | - | 15 | Always |
| `DEVICE_ID` | `0x23` | IN | - | 24 | Identification capability bit of `AGENT_CAPS` |
| `DEVICE_STATUS` | `0x24` | IN | - | 7 | Always |
| `DEVICE_RESET` | `0x25` | IN or OUT | 3 | 3 | Any of the Forced Recovery, Management Reset, Device Reset, Interface Isolation, or Flashless Boot capability bits |
| `RECOVERY_CTRL` | `0x26` | IN or OUT | 3 | 3 | Always |
| `RECOVERY_STATUS` | `0x27` | IN | - | 2 | Always |
| `HW_STATUS` | `0x28` | IN | - | 4 | Always |
| `INDIRECT_CTRL`, `INDIRECT_STATUS`, `INDIRECT_DATA` | `0x29` to `0x2B` | - | - | - | Not implemented; report `0x01` |
| `VENDOR` | `0x2C` | IN or OUT | 1 | 1 | Vendor-command capability bit of `AGENT_CAPS` |
| `INDIRECT_FIFO_CTRL` | `0x2D` | IN or OUT | 6 | 6 | Always |
| `INDIRECT_FIFO_STATUS` | `0x2E` | IN | - | 20 | Always |
| `INDIRECT_FIFO_DATA` | `0x2F` | OUT | 1 to 64, and the rounded-up DWORD count must not exceed the image remainder | - | Always |

**Standard (OCP Recovery v1.1 section 8.5.1).** Every USB IN request sets
`wLength` to `wMaxRdTransferSize`. The decoder therefore accepts an IN
request only when `wLength` equals exactly 64, and the device returns the
response length in the table, which is shorter than 64 for every command. An IN
`DEVICE_RESET` is accepted only while the command is enabled. An OUT request
has the command-specific length of OCP Recovery v1.1 section 9.2.

**Scalar parameter validation.** The decoder checks the parameters of
`DEVICE_RESET` and `RECOVERY_CTRL` with the same capability fields that
`PROT_CAP` returns (OCP Recovery v1.1 sections 9.1 and 9.2). CMS bounds are
checked for memory-window image selection. Local-image selection requires
advertised local support. Device reset, management reset, forced recovery, and
flashless boot each require their advertised capability. Interface mastering
enable (`0x01`) requires the advertised interface-isolation capability; zero
is legal for a supported `DEVICE_RESET` without it. Reserved scalar encodings
are rejected.

An unsupported scalar parameter commits all three writable bytes before error
`0x02` and the persistent STATUS STALL are published. The final OUT-drain
completion pulse cannot cancel this publication, but an abort keeps priority.
There is no rollback of the scalar writes. Firmware still owns the policy for
executing control actions. A wholly unsupported command reports `0x01` before
any DATA is accepted and commits no scalar. This check does not add
parameter-error enforcement for the FIFO `CMS` selector.

The write-length and parameter rules above are local decode behavior built on
the standard command definitions. Which capabilities are advertised is a
system policy ([capability policy](https://github.com/chipsalliance/caliptra-ss/blob/main/docs/CaliptraSSIntegrationSpecification.md#usb-recovery-bring-up-and-error-handling)).

#### Protocol Error Codes

`DEVICE_STATUS.PROT_ERROR` uses these encodings:

| Value | Meaning |
|---|---|
| `0x00` | No error |
| `0x01` | Unsupported command, or a host write to a read-only command |
| `0x02` | Unsupported `RECOVERY_CTRL` parameter, or unsupported parameter of a supported `DEVICE_RESET` |
| `0x03` | OUT or write length error, FIFO image overrun, or an accepted OUT whose final byte count is wrong |
| `0x04` | CRC error on DATA of a claimed USB Recovery write |
| `0xFF` | Invalid IN framing or length, or a firmware general error |

A failed DATA completion of a claimed write latches `0x04` only when the PIE
reports `ERROR_DATA_CRC` (`0101`). This includes DATA retransmissions while the
write awaits STATUS. The failed attempt is discarded without a handshake and
without a payload commit, so normal USB retry behavior is unchanged. A UTMI
`RxError` that is asserted with `RxActive` and `RxValid` aborts reception
before the CRC16 check and does not itself produce a DATA CRC error report. A
SETUP CRC5 error, any other link error that is not reported as
`ERROR_DATA_CRC`, a control-read STATUS stage, and non-Recovery traffic do not
set `0x04`.

#### Protocol Error Publication

`PROT_ERROR` is a sticky hardware latch. It keeps the first nonzero error that
is selected for storage. It is not a complete error history and does not
guarantee the most specific diagnosis.

When several producers act on the same clock edge, the latch applies this
order:

1. A completed Recovery Agent `DEVICE_STATUS` read clears the latch. The clear
   wins over a coincident set.
2. Otherwise, a decoder protocol error (the registered decoder output).
3. Otherwise, a receive-length error (`0x03`).
4. Otherwise, a DATA CRC error (`0x04`).
5. Otherwise, an unsupported-command error (`0x01`) from the USB hardware
   endpoint.
6. Otherwise, an accepted firmware general error (`0xFF`).

Each producer stores only when the latch currently holds no error. USB errors
therefore win over the firmware general error on the same edge. This order is
local integration policy. The OCP standard does not define an arbitration among
internal producers.

The decoder error is registered, so a firmware general error can fill an empty
latch on the edge where the decoder detects its error, before that error is
published. The later USB error does not replace the first stored error. The
firmware general-error injection is independent of USB error-detection timing.
No transaction-wide priority of USB errors over firmware is guaranteed, and
`0xFF` can be reported when the hardware also detects a more specific error.

Only a completed Recovery Agent `DEVICE_STATUS` read of at least 7 bytes
clears `PROT_ERROR`. Reads by firmware or other EXT readers do not clear it.

**Firmware general error.** A write that sets `CALIPTRA_CTRL.OCP_PROTOCOL_ERROR_GENERAL`
creates a request. The hardware accepts it only while no FIFO DATA reservation
is active, which protects data capture and the drain of an accepted packet. The
request bit self-clears after one cycle, even when it is blocked, and there is
no replay. An accepted request fills an empty `PROT_ERROR` latch under the
order above. If a claim is active, the arbiter also enters persistent protocol
STALL (transition 3 above). A successful register write and the self-clearing
of the bit do not show that the hardware accepted the request or that `0xFF`
was recorded; only the latch contents show that. `BATCH_ABORTED` is
cancellation history and is not a prerequisite for the request.

### CMS Image FIFO

The image data path is exposed through `INDIRECT_FIFO_*` and backed by a
synchronous FIFO of 64 DWORDs (`caliptra_prim_fifo_sync`, 32 bits wide, one
clock, so there is no pointer synchronizer lag). `FIFO_SIZE` and
`MAX_TRANSFER_SIZE` both report 64 DWORDs.

**Indices and occupancy.** `WRITE_INDEX` and `READ_INDEX` wrap modulo 64 and
are debug fields. `WRITE_INDEX` advances only on an accepted push. `READ_INDEX`
is derived from the write index and the occupancy. The two indices are equal
when the FIFO is empty and when it is full, so `FULL` and `EMPTY` are the
authoritative occupancy indicators. All 64 physical entries are usable. This is
the basis of the deviation [USB-OCP-FIFO-001](#usb-ocp-fifo-001).

**Region selection.** `INDIRECT_FIFO_CTRL.CMS` selects the region that
`INDIRECT_FIFO_STATUS.REGION_TYPE` reports (OCP Recovery v1.1 section 9.2). The
local decode reports Code Space for Recovery, Write Only (`000`) when `CMS` is
below `PROT_CAP.NUM_OF_CMS_REGIONS` and Unsupported Region (`111`) otherwise.
USB status snapshots and EXT live status use the same decode. Selecting an
unsupported region does not by itself cause a protocol error or STALL, and
this IP does not reject writes to an unsupported selector or isolate their
data. There is only one FIFO. All `CMS` values share its storage and image
progress. `NUM_OF_CMS_REGIONS` adds no storage. In the FIFO, it changes only
the reported region type.

**Image size.** `IMAGE_SIZE` is programmed and reported in DWORDs. A value of
zero admits no data, and a write is a length error. The USB command writes the
32-bit value in two 16-bit halves. A byte-exact final image length, if needed,
comes from the image format or a higher-level firmware contract. The FIFO tracks
`image_complete` (the accepted push count has reached `IMAGE_SIZE`),
`IMAGE_DONE` (sticky), and the remaining DWORDs of the image, saturated at 64.
The free space that admission uses is the lesser of the physical free space and
the image remainder.

**Whole-packet reservation.** Before the arbiter accepts a FIFO DATA packet, it
reserves capacity for the whole packet. Admission requires
`free DWORDs >= ceil(wLength / 4)` and that no published batch is pending (see
the published-batch interlock below). The reservation is made before the DATA
ACK or PING acceptance, so an accepted packet cannot later fail because
firmware consumed data or changed capacity. It persists across PING and
retry. It is released by a receive-length error, a new SETUP, completed drain,
reset, or abort. Insufficient capacity produces a NAK before the packet is
accepted. At high speed, an accepted packet that consumes the last reserved
capacity can complete with NYET. Capacity pressure is flow control, not an OCP
protocol error. `OVERFLOW` (sticky) is set only when a push to a full FIFO is
dropped before the image is complete.

**Staging, validation, and drain.** Claimed OUT data is staged in a 64-byte
packet buffer (8 beats of 64 bits). The staged bytes are invisible to the FIFO
until the packet completes successfully, has exactly the expected final byte
count and beat count, and passes link-level validation. A byte-count mismatch
found after the end of packet ACKs the DATA transaction, commits no FIFO data,
sets error `0x03`, and STALLs the following STATUS stage. A packet that fails
link validation is discarded without committing data. A validated 64-byte
packet drains as 16 consecutive DWORD transfers while STATUS stays NAK. A final
partial DWORD is written with byte enables, and bytes that are not enabled are
zero. Full DATA acceptance establishes the commitment: a replacement SETUP
preserves an accepted packet and its drain into CMS, and only a reset or claim
abort stops that drain. A replacement SETUP cancels a command whose packet was
not accepted: it discards the staging, releases the reservation, and sets
`BATCH_ABORTED`.

**Batch publication.** `payload_available` is asserted when the FIFO becomes
full, or when the final image push arrives. It stays asserted until the FIFO is
empty. Caliptra waits for this level before reading `INDIRECT_FIFO_DATA`, and
each accepted EXT read pops one DWORD. Because it also asserts when the terminal
image push arrives, a final batch shorter than 256 bytes is published.
`payload_available` depends on FIFO occupancy and on progress toward the
programmed image size, not on host readiness queries such as PING, so a PING
cannot force a drain. The DMA status bits are common with I3C streaming boot,
but publication of a final partial batch can differ: in the I3C receiver it
can depend on image activation (`recovery_receiver.sv`), whereas here the
terminal image push publishes it. The host-side batching steps and examples are
in the
[Programmer's Guide](USB2_Programmers_Guide.md#ocp-recovery-programming).

**Published-batch interlock.** While `payload_available` is asserted, every
otherwise legal later `INDIRECT_FIFO_DATA` OUT request receives NAK, including
after Caliptra has partly drained the batch and physical space has reopened. The
arbiter input `rec_fifo_payload_available` is the dedicated admission
interlock, and both the free-space check and the packet reservation are gated
by it, so a partial drain cannot reopen host admission. A batch holds up to 256
bytes. Admission reopens when the FIFO is empty.

**Batch history.** `BATCH_ABORTED` records that an incomplete FIFO command or a
pending accepted-packet drain was cancelled. DWORDs already published to CMS
stay committed. It is cleared only by an explicit FIFO reset or by global
reset. Bus reset and DEV0 local reset do not clear it. The explicit FIFO reset
is a registered pulse that a write of 1 to the `RESET` byte of
`INDIRECT_FIFO_CTRL` creates, whether from USB or from EXT. The pulse
clears the storage, the write index, the push count, `OVERFLOW`, `IMAGE_DONE`,
`payload_available`, and `BATCH_ABORTED`, and sets `REGION_RESET`.

### Recovery Register Aperture and Access Paths

#### Address Decode

The Recovery registers are at Combo offset `0x0800` to `0x0FFF`, as shown in
the map in [Combo Control AXI Interface](#combo-control-axi-interface). The
internal AHB decoder (`usb_compound_ahb_decoder`) decodes the DEV0 control and
status registers from a four-bit word address, so only offsets `0x0000` to
`0x003F` reach DEV0. The decoder does not map the whole lower 2 KiB to DEV0.
The Recovery target receives the address minus `0x0800` as an 11-bit
aperture-relative address (`0x000` to `0x7FF`). Recovery register offsets in
this section are aperture-relative; add `0x0800` for the Combo offset.

The decoder answers an address that hits no region (including `0x0040` to
`0x07FF`), hits more than one region, or contains an unknown value with a
default error responder, which holds `HREADYOUT` low for one cycle and then
returns an error response. The bridge converts the error to `SLVERR`. The
decoder asserts that its regions do not overlap, and an error from an endpoint
passes through unchanged.

#### Access Checks Before the Internal AHB

The Combo AXI-to-AHB bridge (`axi_to_ahb`) applies the
[AXI Access Restrictions](#axi-access-restrictions) before any internal AHB
transfer starts. It evaluates the aligned-DWORD and `AxSIZE` requirements, and
the USER filter when it is enabled, once when the AR or AW request is accepted,
and the decision covers the whole burst. The aligned-DWORD requirement applies
even when the USER filter is bypassed. A rejected burst leaves the internal
address and transfer idle, so the target does not see the access. Every
accepted beat is presented to the internal AHB as an aligned, DWORD-sized,
`SINGLE` transfer. The bridge does not honor `WSTRB` and ignores `WUSER`.

The consequences for the Recovery stack are:

- The Recovery AHB slave interface (`ahb_slv_sif`) captures the selected
  transaction and holds it until the internal owner responds.
- A3 converts the held request into one register-block request and forces the
  CPU-interface address bits `[1:0]` to zero. This normalization is internal.
  It cannot be reached from AXI, because the bridge has already rejected a
  misaligned address. It does not relax the AXI alignment requirement.
- Every accepted EXT write updates the whole DWORD, because the bridge does not
  honor `WSTRB` and A3 drives all write bit-enables. A field with a
  write-one-clear or other write side effect acts on the value written for each
  of its bits. A write to such a register must therefore set those bits
  deliberately, and a read-back value is not a safe default for them (see the
  [register reference](https://chipsalliance.github.io/caliptra-ss/main/regs/?p=)).
- Sub-word EXT reads and writes are rejected at the bridge.
- Register side effects occur exactly once for each accepted access.

#### EXT and USB Arbitration

USB non-FIFO commands use the direct hardware endpoint, and USB FIFO commands
use A4 directly. A3 admits a new EXT request when no USB command is
requesting. An admitted EXT request remains in flight until it is acknowledged.

An EXT access is held while:

- any USB register access is active; or
- the access falls in the FIFO control through data range of the aperture while
  a USB FIFO request, an active USB FIFO packet, a FIFO reservation, a FIFO
  control reset, or the start of a batch reset owns the FIFO.

An EXT read of `INDIRECT_FIFO_DATA` also waits for `payload_available`. The
FIFO-owned hold applies only through the explicit-reset flush and the entry to
a physical reset. A sustained bus reset or DEV0 disconnect therefore does not
block firmware access to FIFO control and status after the reset has been
entered. An EXT write completes one cycle after the request is admitted. An EXT
read returns the register-block response in the same cycle as the acknowledge.
These holds have no timeout. A held access stalls the shared Combo AHB, so every
other Combo access, including DEV0 CSR and Hub accesses, also waits. An EXT read
of `INDIRECT_FIFO_DATA` issued while `payload_available` is low waits until a
batch is published or a global reset occurs. A USB bus reset, DEV0 port reset,
or DEV0 disconnect clears `payload_available`. A read that is waiting at that
time can therefore wait until a global reset (see the
[Programmer's Guide](USB2_Programmers_Guide.md#axi-access-and-diagnostics)).

**Status reads.** Each EXT read of `INDIRECT_FIFO_STATUS_0` to
`INDIRECT_FIFO_STATUS_4` returns the live value of that access, so separate
reads are independent samples and not an atomic multiword snapshot. The USB
`INDIRECT_FIFO_STATUS` command takes a coherent five-word snapshot at the word
0 read and serves words 1 to 4 from it when they are read in sequence. Word 0
is always live and refreshes the snapshot, even if an earlier read was
interrupted and the CMS selector changed without a reset. EXT reads do not
capture or retain a snapshot. The USB command is read-only.

**Data reads.** An accepted EXT read of `INDIRECT_FIFO_DATA` returns the head of
the FIFO and pops exactly one DWORD. Image data from USB does not use
the EXT write path.

**Heartbeat.** `DEVICE_STATUS_1.HEARTBEAT` stores EXT writes and supplies bytes
4 and 5 of the USB `DEVICE_STATUS` response. Firmware owns the counter and its
advertised timing. The hardware adds no heartbeat counter.

### Firmware-Owned Recovery State

Caliptra firmware owns these values, which it writes through the EXT path:
`DEVICE_STATUS.DEV_STATUS`, `DEVICE_STATUS.REC_REASON_CODE`,
`DEVICE_STATUS_1.HEARTBEAT`, `RECOVERY_STATUS`, the firmware-programmable
hardware status, and the identity and capability storage (`PROT_CAP`,
`DEVICE_ID`). The Recovery Agent can read them but cannot write fields that
are read-only to the host. `DEVICE_STATUS.PROT_ERROR` is owned by hardware.

OCP Recovery v1.1 section 9.2 defines two request bytes that the device clears.
A USB Recovery Agent write stores the supplied byte, including zero; it is
not a clear mask. On the firmware EXT (CPUif) path, the request byte in each
word is write-one-to-clear (W1C): each `1` clears its stored bit, each `0`
leaves its bit unchanged, and an EXT write cannot set the request.

| Register | W1C byte on EXT | Ordinary RW neighbors |
|---|---|---|
| `DEVICE_RESET` | `RESET_CTRL[7:0]` | `FORCED_RECOVERY[15:8]`, `IF_CTRL[23:16]` |
| `RECOVERY_CTRL` | `ACTIVATE_REC_IMG[23:16]` | `CMS[7:0]`, `REC_IMG_SEL[15:8]` |

`recovery_image_activated` (`ocp_firmware_activated` at the IP boundary) is
high exactly while the stored activation byte equals `0x0F`. A host can
replace `0x0F` with zero; firmware acknowledges `0x0F` by writing `0x0F`
to that byte, preserving the neighboring RW fields in the DWORD. In contrast,
`INDIRECT_FIFO_CTRL.RESET` is a self-clearing FIFO reset request from either
source (see [CMS Image FIFO](#cms-image-fifo)), not a W1C request byte.

The firmware controls in `CALIPTRA_CTRL` are reachable only through EXT. They
are outside the OCP command aperture and cannot be written by a USB host:

| Field | Behavior |
|---|---|
| `OCP_PATH_DISABLE` (bit 0) | Prevents new claims; see [Classification and Routing](#classification-and-routing). Read/write for software, reset value 0 |
| `OCP_CLAIM_ABORT` (bit 1) | A write of 1 aborts the claim. It is registered and self-clearing and takes priority over packet acceptance and drain |
| `OCP_PROTOCOL_ERROR_GENERAL` (bit 2) | Requests a general error. See [Protocol Error Publication](#protocol-error-publication) |

The effects of a claim abort, a FIFO reset, and a replacement SETUP are in
[Recovery Clock, Reset, and Teardown](#recovery-clock-reset-and-teardown) and
[CMS Image FIFO](#cms-image-fifo). A bit-level read or clear that the OCP
standard defines for the Recovery Agent, such as clear-on-read of `PROT_ERROR`,
is the contract with the Recovery Agent. It is not necessarily the contract for
firmware EXT accesses. `REGION_RESET` is write-one-clear by firmware, and a new
FIFO reset event wins over a simultaneous clear. Firmware procedures are in the
[Programmer's Guide](USB2_Programmers_Guide.md#ocp-recovery-programming).

### Caliptra Diagnostic Registers

`CALIPTRA_CTRL` (offset `0x200`), `CALIPTRA_STATUS` (`0x204`), and
`CALIPTRA_SETUP_DEBUG` (`0x208`) are Caliptra-only words. Offsets are relative
to the Recovery aperture; add `0x0800` for the Combo offset. They are outside
the USB command set and reach only the EXT path. They sit in the same clock
domain as the arbiter, and reads are non-destructive. The generated register
reference gives the full field list.

| Register | Fields |
|---|---|
| `CALIPTRA_STATUS` | `REGION_RESET[0]` (write-one-clear by firmware; set by the explicit FIFO reset pulse, which wins a simultaneous clear); `OVERFLOW[1]`, `IMAGE_DONE[2]`, and `BATCH_ABORTED[3]` (sticky); live `POST_SYNC_ARB_STATE[6:4]`; upper bits zero |
| `CALIPTRA_SETUP_DEBUG` | `GENERATION[11:0]`; `OWNER_OCP[12]`; upper bits zero. Read-only |

**`GENERATION`** advances modulo 4096 once for each accepted, complete,
successful, eight-byte DEV0 EP0 SETUP, for both ordinary and Recovery owners.
Accepted retries count separately, including valid requests whose command later
STALLs. SETUPs with a bad CRC, incomplete or wrong-length SETUPs, and DATA and
STATUS packets do not advance it.

**`OWNER_OCP`** updates in the same step as `GENERATION`. It is 1 for the
current accepted Recovery classification and 0 for an ordinary SETUP, including
the path-disabled case. It is not the previously retained owner.

Both fields reset to zero on global reset, USB bus reset, DEV0 port reset, or
DEV0 disconnect, and a reset wins over a SETUP accepted on the same edge. A
claim abort, a protocol error, a path-disable write, and Hub or DEV1 activity
do not reset them.

**Limits of these words.** `POST_SYNC_ARB_STATE` follows the registered state
of the arbiter with no separate retention. The status word and the SETUP debug
word are separate reads and are not an atomic cross-register snapshot. Neither
word shows that the SETUP SRAM contents are valid or complete, because the
mirror write drain can finish later, and neither changes notification timing.
How firmware may use them is in the
[Programmer's Guide](USB2_Programmers_Guide.md#ocp-recovery-programming).

### Documented Deviations from the Standards

The two deviations in this section support the batching model and the existing
firmware interface: the FIFO is shared by the USB interface and Caliptra
firmware, and firmware reads a complete batch before the USB interface accepts
the next. They are Caliptra-specific behavior that host software must account
for. Each states the standard requirement, an example, the actual behavior and
its rationale, the limits, and the conditions for reassessment.

#### USB-OCP-FIFO-001

**Full-capacity FIFO with equal indices.**

**Standard requirement.** OCP Recovery v1.1 section 8.2.5 requires a NACK for
a transfer that would advance `WRITE_INDEX` so that it equals `READ_INDEX`.
The indices identify the next FIFO locations to write and to read. Keeping one
entry unused lets software read equal indices as an empty FIFO.

**Example.** The FIFO has 64 DWORDs, `READ_INDEX = 0`, and `WRITE_INDEX = 48`.
Accepting 16 more DWORDs wraps `WRITE_INDEX` to 0. The standard requires a
NACK for that transfer, because it would make the indices equal.

**Caliptra behavior and rationale.** Caliptra accepts the transfer. It uses
all 64 DWORD entries to hold a complete 256-byte batch, and the `FULL` and
`EMPTY` flags tell a full FIFO from an empty one when the indices are equal.
The choice is backward compatible with the I3C implementation in Caliptra and
supports host software portability. A request that does not fit receives NAK
without adding data to the FIFO.

**Limits and requirements.** Use `FULL` and `EMPTY` to tell equal-index states
apart. The reserved-entry calculation of the standard does not describe the
usable capacity here. The device checks the available capacity before it
accepts a write. After `payload_available` is asserted, new FIFO data is
blocked until firmware has read the whole batch, even if some space becomes free
during the read.

**Verification.** `OCP_FIFO_011_FLOW_CTRL_INDICES`
(`caliptra_ss_usb_ocp_fifo_flow_indices`) is a strict reserved-slot conformance
test that requires NAK on equality. It detects this deviation and is recorded
as Executed-Fail in the
[integration test plan](https://github.com/chipsalliance/caliptra-ss/blob/main/docs/Caliptra_SS_USB_Integration_Test_Plan.csv).
The local-behavior tests do not enforce the reserved entry.

#### USB-PING-001

**Request-qualified near-full PING ACK.**

**Standard requirement.** A USB host uses PING to ask whether an endpoint can
accept OUT data. USB 2.0 section 8.5.1 requires an ACK only when there is space
for the maximum packet size of the endpoint (`wMaxPacketSize`), which is 64
bytes for a high-speed control endpoint such as EP0. This applies even when the
pending control write is shorter. The OCP `wMaxWrTransferSize` limits the size
of an OCP write separately. Both limits are 64 bytes in the current
configuration.

**Example.** A 256-byte image is programmed and 252 bytes are committed, which
leaves four FIFO bytes free and four image bytes remaining. After an accepted
`INDIRECT_FIFO_DATA` SETUP with `wLength = 4`, the host sends PING before the
OUT DATA. The standard requires NAK, because less than one maximum packet fits.

**Caliptra behavior and rationale.** For an OCP FIFO write, Caliptra uses the
length from the preceding SETUP (`wLength`) to decide whether the write fits,
and it uses the same decision when it answers PING. In the example it can return
ACK, because the four requested bytes fit and firmware has not yet been told to
drain the FIFO. This request-sized readiness decision, instead of a
maximum-packet readiness decision, is the deviation USB-PING-001.

The SETUP identifies the OCP command and the write length before the data stage
begins. Because supported writes fit in one control DATA packet, a host that
sends the declared amount can finish this four-byte write without overflowing
the FIFO. In the example it also completes the final image batch. Keeping the
request-sized decision avoids a change to the shared USB packet engine and to
non-OCP transfer handling.

**Limits and requirements.** A PING ACK does not authorize the host to exceed
the write length that the SETUP declared. Host software must honor that length
and should use the 64-byte batching pattern described in the
[Programmer's Guide](USB2_Programmers_Guide.md#ocp-recovery-programming). The
device must still check the request
against both the physical free space and the remaining image size, so a FIFO
that is not full is not enough for an ACK. If the declared write length, rounded
up to DWORDs, exceeds the image remainder, the SETUP is ACKed, error `0x03` is
latched, and the device STALLs the following DATA stage, so no DATA is
accepted. The same applies before a nonzero image size is programmed and after
the image is complete. The STALL takes priority over a capacity NAK. A new
SETUP clears the protocol STALL, not the latched error. The device also blocks
otherwise legal writes while firmware drains a published batch and reserves
space for an admitted write. These protections are essential to the rationale
for this deviation.

**Conditions for reassessment.** The deviation applies to claimed OCP
transfers. It must be reassessed if writes that span several DATA packets are
introduced.

**Verification.** LOCAL4 of `caliptra_ss_usb_ocp_fifo_local_behavior` is the
strict USB maximum-packet check. It is enabled only with
`+USB_OCP_CHECK_NEAR_FULL_PING`. Without the plusarg it is omitted and an
`OCP_LOCAL_WAIVER` message identifies the waiver, which is not a pass. See the
[integration test plan](https://github.com/chipsalliance/caliptra-ss/blob/main/docs/Caliptra_SS_USB_Integration_Test_Plan.csv).

**Separate known finding.** The advertised capability set of the current
validation firmware includes Push C-image without the `INDIRECT_CTRL`
dependency required by OCP Recovery v1.1 section 9.2. This is a platform
capability finding, not one of the two deviations above. It is described in the
[Caliptra SS Integration Specification](https://github.com/chipsalliance/caliptra-ss/blob/main/docs/CaliptraSSIntegrationSpecification.md#usb-recovery-bring-up-and-error-handling).

### Verification Boundary

Simulation checks the behavior that is visible outside the IP: USB handshakes,
response bytes, request stages, timing, and register values read over AXI.
Internal behavior, such as arbiter states, SETUP forwarding, DMA and interrupt
effects, and SRAM mirroring, is not shown by those checks alone and requires
separate implementation checks. A coverage hit shows that a state was
exercised, not that it is correct. Results, blocked or unqualified scenarios,
optional strict checks, and waivers are recorded in the
[integration test plan](https://github.com/chipsalliance/caliptra-ss/blob/main/docs/Caliptra_SS_USB_Integration_Test_Plan.csv).

---

## Embedded Hub Subsystem

### `hub_ep0_handler_1` - Hub EP0 Request Handler

**Entity:** `usb_ep0_handler`  
**Source:** `RTL/usb_ep0_handler.m.vhdl`  
**Clock domain:** `hclk`

`hub_ep0_handler_1` implements the control-endpoint processing for the
embedded Hub function. It does not process EP0 transactions for DEV0 or DEV1.

The eight-byte SETUP packet received through the endpoint data manager is
stored internally in `setup_bytes[63:0]`.

After the Hub SETUP-decode trigger is received, the handler:

1. reads the Hub device-link entry from the internal control and descriptor register file;
2. locates the associated SETUP decode table;
3. compares the stored SETUP packet against table patterns and masks;
4. obtains the internal request code and response-buffer selection;
5. prepares the context for the subsequent EP0 DATA or STATUS stage.

The handler directly processes supported USB standard requests and 
USB Hub class requests, including:

- `SET_ADDRESS`;
- `SET_CONFIGURATION`;
- `GET_CONFIGURATION`;
- `GET_INTERFACE`;
- Device, Interface, and Endpoint `GET_STATUS`;
- Device and Endpoint `SET_FEATURE`;
- Device and Endpoint `CLEAR_FEATURE`.

Short standard-request responses are generated internally from current
device or endpoint state and protocol-defined constant fields. The generated
response is stored as a snapshot when SETUP decoding completes.

Longer stored responses, particularly USB descriptors, are read from the
internal Hub control and descriptor register file.

Requests belonging to the USB Hub Class are dispatched to
`usb_app_hw_hub_1` using the decoded request code, `wValue`, and `wIndex`.

The handler also selects the source of EP0 response data:

```text
Standard-request response
Hub Class response
Descriptor or stored response data
```

During SETUP-table decoding, the handler reads the required information from
the internal Hub control and descriptor register file. During a subsequent
EP0 IN data stage, the endpoint data manager initiates the read and the
handler acts as the EP0 response gateway and response-source multiplexer.

---

### `usb_ep_config_handler_1` - Hub Endpoint Context Manager

**Entity:** `usb_ep_config_handler`  
**Source:** `RTL/usb_ep_config_handler.m.vhdl`  
**Clock domain:** `hclk`

`usb_ep_config_handler_1` maintains the runtime context of the register-based
Hub endpoints:

- Hub EP0 OUT;
- Hub EP0 IN;
- Hub Status Change EP1 IN.

After the EP0 handler completes SETUP decoding, the context manager captures:

- EP0 IN and OUT active state;
- transfer direction;
- transfer byte count;
- response or data-buffer selection.

For Hub EP1 IN, the context manager receives buffer availability, clear,
size, and stall information from the Hub controller.

The block stores current endpoint runtime information, including:

- active state;
- disabled state;
- stall state;
- byte count;
- buffer state;
- toggle-reset-related state.

The stored information is formatted into the common endpoint-context
representation expected by `usb_dma_1`.

When the endpoint data manager reads Hub address region `11`, the block
returns the addressed endpoint-context entry. The endpoint data manager then
decodes that entry into the individual `epinfo_*` signals returned to the
PIE.

The same interface supports writes from `usb_dma_1`, allowing the endpoint
data manager to update the Hub endpoint state as a transfer progresses.

Architecturally, this block adapts the register-based Hub endpoint
implementation to the same endpoint-context model used by the RAM-based
software devices.

---

### `usb_app_hw_hub_1` - Two-Port Hub Controller

**Entity:** `usb_app_hw_hub`  
**Source:** `RTL/usb_app_hw_hub.m.vhdl`  
**Clock domain:** `hclk`  
**Configuration:** two downstream ports

`usb_app_hw_hub_1` implements the USB Hub Class behavior and the operational
control of the two downstream ports.

The port mapping is:

```text
Hub Port 1: DEV0
Hub Port 2: DEV1
```

For Hub Class requests received through EP0, the controller:

- interprets Hub and Port class requests;
- selects the target port using `wIndex`;
- reads or updates Hub and port state;
- generates Hub or Port status response data;
- applies port feature set and clear operations;
- generates downstream port-reset pulses.

The controller receives the downstream soft-connect indication of each
software device. It maintains independent state for each port, including:

- connection status;
- connection-change indication;
- enable state;
- reset-change indication.

A port reset generates a pulse toward the corresponding software-device
reset path and places the port in the enabled state.

The controller also implements the Hub Status Change Interrupt endpoint,
Hub EP1 IN. When a port status-change condition is pending, the controller:

- marks the EP1 IN report as available;
- communicates EP1 IN context updates to the Hub Endpoint Context Manager;
- generates the status-change bitmap returned to the endpoint data manager.

The controller therefore has two independent USB data roles:

- generation of Hub Class response data for EP0 IN;
- direct generation of the Hub Status Change payload for EP1 IN.

---

### Hub Function Resource Decoder and Response Mux

**Implementation:** top-level combinational logic

The Hub function access path is divided into address regions using
`upd_dma_addr[16:15]`:

```text
00: Hub EP0 data and response access
01: Hub Status Change EP1 IN payload access
10: Unimplemented
11: Hub endpoint context access
```

The logic demultiplexes the request toward:

- `hub_ep0_handler_1`;
- `usb_app_hw_hub_1`;
- `usb_ep_config_handler_1`.

Address, write control, and write data remain common where required. Only the
appropriate regional request is asserted.

Grant and read-data responses from the three implemented destinations are
multiplexed back onto the common `upd_dma_*` response path.

The decoder contains no state or arbitration.

---

### Hub Control and Descriptor Register File

The internal Hub Control and Descriptor Register File contains the
software-controlled Hub enable and upstream-connect state together with the
information required by the hardware-managed Hub EP0 implementation.

Its contents include:

- Hub function enable and upstream-connect control;
- USB descriptors and other stored EP0 response data;
- the Hub SETUP request decode table;
- request comparison patterns and masks;
- internal request identifiers;
- response and data-buffer references.

The register file is accessible through the Combo AXI interface and is used
internally by the Hub EP0 request handler for SETUP decoding and descriptor
or stored-response retrieval.

The Hub EP0 and EP1 IN runtime contexts remain maintained separately by
`usb_ep_config_handler_1`. The received eight-byte SETUP packet is stored
internally within `hub_ep0_handler_1`.

---

## Software-Device Control Subsystems

### `usb_reg_if_1/2` - DEV0/DEV1 USB Register Controllers

**Entity:** `usb_reg_if`  
**Source:** `RTL/usb_reg_if.m.vhdl`  
**Clock domain:** `hclk`

`usb_reg_if_1` and `usb_reg_if_2` implement independent software-visible
control and status registers for DEV0 and DEV1.

Each instance maintains:

- current and temporary USB address;
- local function-enable state;
- downstream soft-connect state;
- hardware-set, software-cleared SETUP-pending state;
- Endpoint List base address;
- data-buffer base address;
- endpoint skip state;
- current buffer selection;
- endpoint data-toggle state;
- device, endpoint, frame, error, and bus-event status;
- interrupt status, enable, and routing;
- independent IRQ and FIQ outputs.

`EPSKIP` (offset `0x14`) has one skip bit per physical endpoint. A write
loads all bits. When the DMA is idle, it skips each endpoint whose bit is
set. It writes `A = 0` in the endpoint word of the buffer in use, then
clears the bit. If `A` was 1, the endpoint interrupt status is set. If `A`
is already 0, the skip makes no change. USB endpoint accesses have priority
over skips. See <https://github.com/chipsalliance/usb2/issues/173>.

`INFO.ERR_CODE` is a debug field. The PIE drops a corrupted or unexpected
packet without a response. `ERR_CODE` shows the last error type that the
PIE reports. DEV0 and DEV1 both get each report, also for a packet to the
Hub, to the other device, or to another USB device. For example, an EXT
token to another USB address sets `ERROR_TR_EOP` (`1000`). No hardware
function uses `ERR_CODE`. OCP Recovery uses only the PIE `ERROR_DATA_CRC`
report; see [Protocol Error Codes](#protocol-error-codes).

When a SETUP packet is received for the selected software device, the
corresponding register controller:

- sets its SETUP-pending state;
- captures the USB address used for the transaction;
- initializes the temporary address to the same value;
- initializes the EP0 IN and OUT toggle state.

The SETUP-pending state remains asserted until cleared by software. While the
flag is set, `usb_dma_1` reports EP0 as inactive and not stalled, causing the
PIE to return NAK to subsequent EP0 transactions other than SETUP. A new SETUP
is still accepted. For DEV1, `usb_dma_1` holds its eight bytes and writes them
to the Endpoint RAM only after the SETUP completes successfully. The NAK gate
allows software time to read and decode the SETUP packet, configure the
response buffer, and prepare the next control-transfer stage.

These effects occur for every valid DEV0 SETUP, including one that the
[post-synchronizer arbiter](#post-synchronizer-arbiter) claims for OCP
Recovery. For a claimed transfer, the NAK gate does not apply to the following
DATA, STATUS, and PING requests, because they are answered by the Recovery
stack and do not reach `usb_dma_1` (see
[Classification and Routing](#classification-and-routing)).

The current and temporary addresses are supplied to the PIE for function
address matching. During `SET_ADDRESS`, the temporary address can differ from
the current address so that the protocol engine can support the address
transition.

The register controllers do not contain the complete endpoint context. They
maintain compact endpoint-control state, while the detailed endpoint entries
and payload data reside in the corresponding Endpoint RAM.

The shared PIE link and PHY controls come from these sources:

| Control | Source |
|---|---|
| PHY register access (`PHY_ADDR`, `PHY_WDATA`, `PHY_RW`, `PHY_ACCESS`), `PHY_MODE`, forced Full-Speed | Hub Control register block (`usb_ep0_hub_descr_1`), always |
| Upstream connect, `LPM_SUP`, PHY test mode | Hub when `HUB_EN = 1`; DEV0 (`usb_reg_if_1`) when the Hub is bypassed |
| PLL-on request | OR of the Hub, DEV0, and DEV1 `PLL_ON` bits |
| VBUS comparator, charge, and discharge | Tied low; not software controlled |

DEV1 (`usb_reg_if_2`) connect and remote-wake outputs drive Hub downstream
port 2 logic only. Its PHY, test-mode, and VBUS outputs exist because the same
entity is instantiated but are left unconnected; the corresponding DEV0 PHY
and VBUS outputs are also unconnected.

---

### `usb_ahb_slave_1/2` - DEV0/DEV1 AHB-to-Register Adapters

**Entity:** `usb_ahb_slave`  
**Source:** `RTL/usb_ahb_slave.m.vhdl`  
**Clock domain:** `hclk`

`usb_ahb_slave_1` and `usb_ahb_slave_2` convert the internal AHB accesses
generated by the AXI system-access logic into the register-file interface
used by the corresponding `usb_reg_if` instance.

Each adapter performs:

- AHB transfer qualification;
- register read-address generation;
- register write-address generation;
- register write dispatch;
- register read-data return;
- fixed AHB `OKAY` response generation.

The register path operates without inserted wait states.

These adapters provide access only to the software-visible USB control
registers. Endpoint RAM access is provided through the dedicated DEV0 and
DEV1 Endpoint Memory AXI interfaces.

---

### `ahb_dma_slave_1/2` - DEV0/DEV1 Endpoint RAM Access Adapters

**Entity:** `ahb_dma_slave`  
**Source:** `RTL/ahb_dma_slave.m.vhdl`  
**Clock domain:** `hclk`

`ahb_dma_slave_1` and `ahb_dma_slave_2` connect the DEV0 and DEV1 Endpoint
RAMs to:

- the internal shared Endpoint Data Manager;
- the internal system-access path associated with the corresponding Endpoint
  Memory AXI interface.

The adapters arbitrate between internal USB access and system access.
Internal USB requests have priority. A system transaction may be delayed
when the RAM is being used by the internal endpoint data path.

Each adapter performs:

- arbitration between internal USB and system accesses;
- system-access wait-state generation;
- byte-address to native RAM-address conversion;
- write-data alignment;
- DWORD and byte-lane selection;
- native RAM chip-select and write-enable generation;
- read-data return.

The adapter's byte and halfword lane-selection logic is not reachable from
the system side. The Endpoint Memory AXI interfaces accept only aligned
32-bit DWORD accesses and do not honor `WSTRB` (see
[AXI Access Restrictions](#axi-access-restrictions)), so every system write
updates a complete 32-bit half of the 64-bit RAM word. The internal USB path
also selects only complete 32-bit portions of the RAM word, so byte-level
write selection is never used in practice.

The adapter always returns an AHB `OKAY` response. Address bits above the
native RAM address range are ignored, so those accesses alias into the RAM
address space instead of returning an error.

The selected-function routing logic asserts only one of the DEV0 or DEV1
internal RAM requests. Address, write control, and write data can be
distributed to both adapters, while the request signal determines the active
target. Grant and read data are selected from the active adapter and returned
to `usb_dma_1`.

---

### DEV0/DEV1 Endpoint RAMs

DEV0 and DEV1 use two independent external Endpoint RAM instances.

Each RAM stores:

- the Endpoint List;
- detailed endpoint transfer contexts;
- endpoint buffer addresses and transfer parameters;
- TX payload buffers;
- RX payload buffers.

The internal endpoint data manager reads endpoint context and TX data from
the selected RAM and writes received RX data and endpoint-state updates back
to that RAM.

The DEV0 and DEV1 Endpoint Memory AXI interfaces allow the system to:

- initialize EP0 and the other endpoint entries;
- configure endpoint type, active state, packet size, and buffer location;
- write TX payload data;
- read received RX payload data;
- inspect endpoint state during debug.

---

## Hub Control Subsystem

### `usb_ahb_slave_0` - Hub AHB-to-Register Adapter

**Entity:** `usb_ahb_slave`  
**Source:** `RTL/usb_ahb_slave.m.vhdl`  
**Clock domain:** `hclk`

`usb_ahb_slave_0` converts the internal system access into the
`hub_reg_*` register-access interface.

The adapter provides:

- AHB transfer qualification;
- register address generation;
- register write dispatch;
- register read-data return;
- zero-wait-state operation;
- fixed AHB `OKAY` response generation.

The adapter does not contain the Hub control register itself. The register is
implemented by top-level sequential and combinational logic.

---

### Hub Control Register

**Entity:** `usb_ep0_hub_descr`  
**Source:** `RTL/usb_ep0_hub_descr.m.vhdl`  
**Clock domain:** `hclk`

The Hub contains 3 register to control the operation of the hub and the UTMI/ULPI PHY
It can control the following functions :
- Enable or bypass the hub function
- Control connect/disconnect of the hub
- Program the LPM L1 support on the hub (L1 is not supported; keep it disabled)
- Control the PHY mode and access the registers inside the ULPI or UTMI PHY

The register is accessed through `usb_ahb_slave_0` and the internal
`hub_reg_*` interface.

The effective Hub-mode enable is the software Hub-enable bit. While the
synchronized external `USB_EnableHub` input is high, hardware forces both
`HUB_EN` and `HUB_DCON` to 1.

The effective Hub upstream connection is qualified by the debounced VBUS
state.

The resulting Hub control state is used to:

- enable the Hub function context presented to the PIE;
- select the Hub upstream connect path;
- enable Hub-mode qualification of DEV0 and DEV1;
- select Hub port-reset routing;
- select Hub or non-Hub operating behavior.

Architecturally, the register and the associated connection logic form the
Hub equivalent of the local enable and soft-connect controls present in the
DEV0 and DEV1 register controllers.

---

## Clock, Reset, and Power-Control Logic

**Implementation:** top-level logic  
**Clock domains:** `hclk`, UTMI/ULPI clocks, and `pie_clk`

The Clock, Reset, and Power-Control logic manages the integration of the USB
protocol and system clock domains.

Its responsibilities include:

- UTMI or ULPI clock selection for `pie_clk`;
- synchronous resets, with an async-assert, sync-release PIE reset
  synchronizer and a UTMI clock gate held open during PIE reset;
- UTMI reset and suspend control;
- VBUS debounce;
- low-power and clock-stop handling;
- USB clock-request generation;
- suspend, resume, and wake-up coordination.

The logic receives system reset, UTMI and ULPI clock/status information, VBUS
state, PIE low-power state, and system wake-up control.

It provides:

- `pie_clk` and the synchronized PIE reset;
- debounced VBUS status;
- UTMI reset and suspend controls;
- USB clock and wake-up requests toward the SoC.

The USB bus reset detected by the PIE is separately transferred into the
`hclk` domain by `usb_synchronizer_1`. The synchronized bus-reset event
clears the Hub and device USB addresses, data toggles, Hub port enable and
suspend state, and Hub configuration state. It also returns the endpoint data
manager and the OCP recovery arbiter to idle. It does not modify Endpoint RAM;
firmware must reinitialize endpoint entries. The Recovery-local state that a
bus reset clears is listed in
[Recovery Clock, Reset, and Teardown](#recovery-clock-reset-and-teardown). See
[USB Bus Reset and SetConfiguration](USB2_Programmers_Guide.md#5-usb-bus-reset-and-setconfiguration).

---

## Architectural Notes

- The PIE selects one USB function for each accepted transaction.
- Hub, DEV0, and DEV1 share the PIE, synchronizer, and endpoint data manager.
- The Hub uses register-based endpoint context and hardware-generated
  responses.
- DEV0 and DEV1 use independent RAM-based endpoint contexts and payload
  buffers.
- The Hub EP0 handler processes only the embedded Hub control endpoint.
- Hub EP1 IN is implemented directly by the Hub controller and does not use a
  dedicated payload RAM.
- The Hub Control register block owns PHY access, `PHY_MODE`, and forced
  Full-Speed. DEV0 supplies connect, `LPM_SUP`, and PHY test mode only when
  the Hub is bypassed.
- Function selection, context selection, SETUP routing, Endpoint RAM
  selection, and DMA update routing are implemented in top-level logic.
- Only DEV0 EP0 traffic can be claimed by the Recovery path. A claim isolates
  the claimed DATA, STATUS, and PING stages from the ordinary DMA while Hub,
  DEV1, and non-EP0 traffic stay on the ordinary path (see
  [Classification and Routing](#classification-and-routing)).
- Internal USB accesses have priority over system accesses through the DEV0
  and DEV1 Endpoint Memory AXI interfaces.
- The architecture diagram intentionally represents some top-level signal
  paths as functional connections rather than reproducing every intermediate
  RTL net.

---

## Functional Interfaces

This section describes the main functional interfaces shown in the
architecture diagram.

The interfaces are presented following the main operating flow:

```text
PIE
  -> Clock-Domain Bridge
  -> Endpoint Data Manager
  -> Hub or software-device path
  -> Endpoint context, response logic, or Endpoint RAM
```

Signal names follow the convention used in the architecture diagram. When a
prefix is shown once in bold, the following names beginning with an
underscore inherit the same prefix.

The following notation is used:

```text
signal_name
  Single-bit signal

signal_name[MSB:LSB]
  Fixed-width vector

signal_name[GENERIC-1:0]
  Generic-dependent vector

signal_name
  Type: integer, range ...
  VHDL integer signal
```

Some connections are represented functionally rather than reproducing every
intermediate top-level net. These simplifications are identified explicitly
where relevant.

---

### USB Function Selection Context

**Direction:** Top-level function-context logic to `usb_pie_1`

This interface provides the PIE with the enable and address state of the
three USB functions.

```text
usbreg_deviceenabled[C_NBDEV+1:0]
pie_dev_addr[(C_NBDEV+2)*7-1:0]
pie_dev_addr_tmp[(C_NBDEV+2)*7-1:0]
```

At the `usb_pie_1` component boundary, the address vectors are connected to:

```text
usbreg_usbaddress[(C_NBDEV+2)*7-1:0]
usbreg_usbaddress_tmp[(C_NBDEV+2)*7-1:0]
```

In the current integration, three functions are exposed to the PIE:

```text
Index 0: Embedded Hub
Index 1: DEV0
Index 2: DEV1
```

The resulting address vectors contain three seven-bit fields:

```text
pie_dev_addr[6:0]
  Hub current address

pie_dev_addr[13:7]
  DEV0 current address

pie_dev_addr[20:14]
  DEV1 current address
```

The same mapping applies to `pie_dev_addr_tmp`.

- `usbreg_deviceenabled` indicates which USB functions are currently
  eligible for PIE address matching and selection.
- `pie_dev_addr` contains the current seven-bit USB address of each function.
- `pie_dev_addr_tmp` contains the corresponding temporary address used
  during `SET_ADDRESS` processing.

In Hub mode, the effective software-device enables are generated by
top-level logic:

```text
DEV0 effective enable =
  DEV0 local function enable AND hub_port_enable[0]

DEV1 effective enable =
  DEV1 local function enable AND hub_port_enable[1]
```

The Hub entry is derived from the Hub connection and operating-mode state.

---

### Selected USB Function

**Direction:** `usb_pie_1` to top-level selected-function routing  
**CDC path:** through `usb_synchronizer_1`

```text
pie_dev_selected
Type: integer, range 0 to C_NBDEV+1

sync_pie_dev_selected
Type: integer, range 0 to C_NBDEV+1
```

- `pie_dev_selected` identifies the USB function selected by the PIE after
  effective-enable and address matching.
- `sync_pie_dev_selected` is the corresponding function index transferred
  into the `hclk` domain.

The current encoding is:

```text
0: Embedded Hub
1: DEV0
2: DEV1
```

`sync_pie_dev_selected` controls:

- Hub versus software-device DMA-path selection;
- DEV0 versus DEV1 Endpoint RAM selection;
- function-context selection for `usb_dma_1`;
- SETUP-event routing;
- DMA endpoint-state update routing;
- grant and read-data response selection.

The architecture diagram may show this connection as a direct functional
input to the top-level routing block. In the RTL, `pie_dev_selected` crosses
`usb_synchronizer_1` before being used by the `hclk`-domain routing logic.

---

### PIE Transaction and Transfer Interface

**Connection:** `usb_pie_1` and `usb_dma_1`  
**CDC path:** through `usb_synchronizer_1`

This bidirectional interface carries endpoint requests, endpoint context,
payload data, and transfer results between the PIE and the Endpoint Data
Manager.

#### PIE to Endpoint Data Manager

```text
sync_sieint_epinfo_req
sync_sieint_epinfo_epnr[3:0]
sync_sieint_epinfo_epdir
sync_sieint_epinfo_setup

sync_sieint_txdatafetched

sync_sieint_rx_nbytes[11:0]
sync_sieint_rxdata[USB_DATAWIDTH-1:0]
sync_sieint_rxdatavalid

sync_sieint_endtransfer
sync_sieint_success
sync_sieint_sentNAK

sync_busreset
sync_pie_speed[1:0]
```

- `sync_sieint_epinfo_req` requests the context of the endpoint involved in
  the current transaction.
- `sync_sieint_epinfo_epnr[3:0]` identifies the endpoint number.
- `sync_sieint_epinfo_epdir` identifies the endpoint direction.
- `sync_sieint_epinfo_setup` distinguishes a SETUP transaction from a normal
  EP0 OUT transaction.
- `sync_sieint_txdatafetched` indicates that the PIE has consumed transmitted
  data supplied by the Endpoint Data Manager.
- `sync_sieint_rx_nbytes[11:0]` reports the number of bytes received from the
  USB bus.
- `sync_sieint_rxdata[USB_DATAWIDTH-1:0]` carries received payload data.
- `sync_sieint_rxdatavalid` qualifies the received payload data.
- `sync_sieint_endtransfer` identifies the end of the current transfer.
- `sync_sieint_success` reports successful transfer completion.
- `sync_sieint_sentNAK` reports that the PIE generated a NAK response.
- `sync_busreset` reports a USB bus-reset event in the `hclk` domain.
- `sync_pie_speed[1:0]` reports the current USB operating speed.

#### Endpoint Data Manager to PIE

```text
epinfo_sync_valid
epinfo_sync_active
epinfo_sync_disabled
epinfo_sync_toggle
epinfo_sync_stall
epinfo_sync_iso
epinfo_sync_ratefeedbackmode
epinfo_sync_nbytes[14:0]
epinfo_sync_maxpacket[1:0]
epinfo_sync_txdata[USB_DATAWIDTH-1:0]
epinfo_sync_txdata_valid
```

- `epinfo_sync_valid` indicates that the requested endpoint context is
  available.
- `epinfo_sync_active` indicates that the endpoint is ready for the requested
  transaction.
- `epinfo_sync_disabled` indicates that the endpoint is disabled.
- `epinfo_sync_toggle` provides the current DATA0/DATA1 state.
- `epinfo_sync_stall` requests a STALL response for the endpoint.
- `epinfo_sync_iso` identifies isochronous endpoint behavior.
- `epinfo_sync_ratefeedbackmode` identifies rate-feedback endpoint behavior.
- `epinfo_sync_nbytes[14:0]` reports the number of bytes available or
  expected for the transfer.
- `epinfo_sync_maxpacket[1:0]` provides encoded maximum-packet information.
- `epinfo_sync_txdata[USB_DATAWIDTH-1:0]` carries data to be transmitted by
  the PIE.
- `epinfo_sync_txdata_valid` qualifies the transmitted data.

After crossing `usb_synchronizer_1`, the `epinfo_sync_*` signals are
presented to `usb_pie_1` through the corresponding `epinfo_*` ports.

For a SETUP transaction, `sync_sieint_epinfo_setup` causes `usb_dma_1` to
apply special EP0 handling, including an eight-byte transfer size and SETUP
buffer selection.

---

### SETUP Packet Received Event

**Direction:** `usb_pie_1` to selected-function routing  
**CDC path:** through `usb_synchronizer_1`

```text
pie_epinfo_setup_received
sync_sieint_setup_received
```

- `pie_epinfo_setup_received` indicates that a valid eight-byte SETUP packet
  has been received and accepted.
- `sync_sieint_setup_received` is the corresponding single-cycle event in the
  `hclk` domain.

This event is distinct from `epinfo_setup`:

```text
epinfo_setup
  Identifies the current transaction as SETUP and controls the DMA data path.

setup_received
  Indicates that the complete eight-byte SETUP packet is available for
  processing by the selected USB function.
```

Top-level logic routes the event according to `sync_pie_dev_selected`:

```text
Hub selected:
  SETUP-decode trigger to hub_ep0_handler_1

DEV0 selected:
  dev0_setup_received to usb_reg_if_1

DEV1 selected:
  dev1_setup_received to usb_reg_if_2
```

For the Hub, the RTL converts the event into:

```text
usbreg_setup_to_decode[C_NBDEV-1:0]
```

In the current integration, only:

```text
usbreg_setup_to_decode[0]
```

is used because the Hub is the only hardware-controlled USB function.

The pending indication remains asserted until:

```text
ep0_setupdone[0]
```

is returned by the Hub EP0 handler.

The architecture diagram may show a simplified direct SETUP trigger into the
Hub EP0 handler. This represents the functional behavior while omitting the
top-level pending-flag round trip.

For DEV0, the event is forwarded for every valid SETUP, including one that the
Recovery path claims. A claim does not suppress `dev0_setup_received`; it
masks only the matching successful-completion publication (see
[Classification and Routing](#classification-and-routing)).

---

### Selected Function Context

**Direction:** top-level selected-function routing to `usb_dma_1`

```text
dma_ep_list_start[23:0]
dma_data_buffer_start[31:C_DALB]
dma_ep_skip_selected[C_NBPHYSEP_ARM+1:0]
dma_ep_bufinuse_selected[C_NBPHYSEP_ARM+1:0]
dma_epinfo_toggle[C_NBPHYSEP_ARM+1:0]
usbreg_setup_to_dma
```

The signals connect to the following `usb_dma_1` ports:

```text
dma_ep_list_start[23:0]
  -> usbreg_ep_list_start[31:8]

dma_ep_list_start[23:0]
  -> usbreg_ep_skip_list_start[31:8]

dma_data_buffer_start[31:C_DALB]
  -> usbreg_data_buffer_start[31:C_DALB]

dma_ep_skip_selected[C_NBPHYSEP_ARM+1:0]
  -> usbreg_ep_skip[C_NBPHYSEP+1:0]

dma_ep_bufinuse_selected[C_NBPHYSEP_ARM+1:0]
  -> usbreg_ep_bufinuse[C_NBPHYSEP+1:0]

dma_epinfo_toggle[C_NBPHYSEP_ARM+1:0]
  -> usbreg_epinfo_toggle[C_NBPHYSEP+1:0]

usbreg_setup_to_dma
  -> usbreg_setup
```

- `dma_ep_list_start[23:0]` supplies the upper address portion of the selected
  Endpoint List.
- The same value supplies the Endpoint Skip List base in the current
  integration.
- `dma_data_buffer_start[31:C_DALB]` supplies the high-order data-buffer base
  address.
- `dma_ep_skip_selected` provides the endpoint skip state of the selected
  function.
- `dma_ep_bufinuse_selected` identifies the active buffer for each endpoint.
- `dma_epinfo_toggle` provides the current data-toggle state.
- `usbreg_setup_to_dma` reports whether a software-controlled SETUP request
  remains pending.

For DEV0 and DEV1, these values are selected from the corresponding
`usb_reg_if` instance.

For the Hub, top-level logic supplies predefined mapping values that allow
`usb_dma_1` to reach the dedicated Hub resources. The actual Hub endpoint
runtime state is subsequently read from `usb_ep_config_handler_1`.

While a selected software device has an uncleared SETUP request,
`usb_dma_1` reports EP0 as inactive and not stalled. This causes the PIE to
return NAK to EP0 transactions other than SETUP until software has prepared
the next control-transfer stage. A claimed DEV0 EP0 DATA, STATUS, or PING
request is answered by the Recovery
stack and does not reach `usb_dma_1`, so this gate does not apply to it (see
[Classification and Routing](#classification-and-routing)).

---

### Endpoint Memory and State Context

**Direction:** `usb_reg_if_1/2` to top-level selected-function routing

#### DEV0 component-level outputs

```text
usbreg_ep_list_start[31:0]
usbreg_data_buffer_start[31:0]
usbreg_ep_skip[C_NBPHYSEP+1:0]
usbreg_ep_bufinuse[C_NBPHYSEP+1:0]
usbreg_epinfo_toggle[C_NBPHYSEP+1:0]
usbreg_setup
```

#### DEV1 top-level signals

```text
dev1_usbreg_ep_list_start[31:0]
dev1_usbreg_data_buffer_start[31:0]
dev1_usbreg_ep_skip[C_NBPHYSEP_ARM+1:0]
dev1_usbreg_ep_bufinuse[C_NBPHYSEP_ARM+1:0]
dev1_usbreg_epinfo_toggle[C_NBPHYSEP_ARM+1:0]
dev1_usbreg_setup
```

- `usbreg_ep_list_start[31:0]` supplies the Endpoint List base address.
- `usbreg_data_buffer_start[31:0]` supplies the payload-buffer base address.
- `usbreg_ep_skip` supplies the per-endpoint skip state.
- `usbreg_ep_bufinuse` selects the current buffer for each endpoint.
- `usbreg_epinfo_toggle` supplies the current endpoint toggle state.
- `usbreg_setup` indicates that the received SETUP packet remains pending for
  software processing.

The top-level context mux selects the appropriate fields and produces the
Selected Function Context presented to `usb_dma_1`.

There is no directly equivalent Hub interface from a Hub register
controller. Hub-specific address mapping is generated by top-level logic,
while the actual Hub endpoint context is maintained by
`usb_ep_config_handler_1`.

---

### DMA Endpoint-State Update Interface

**Direction:** `usb_dma_1` to selected `usb_reg_if`

```text
dma_clear_toggle
dma_set_toggle
dma_sent_NAK
dma_set_int

dma_physepnr
Type: integer, range 0 to C_NBPHYSEP+1

dma_clear_skip

dma_skip_ep
Type: integer, range 0 to C_NBPHYSEP+1
```

- `dma_clear_toggle` clears the toggle state of the addressed endpoint.
- `dma_set_toggle` sets the toggle state of the addressed endpoint.
- `dma_sent_NAK` reports a NAK associated with the transfer.
- `dma_set_int` sets the interrupt state of the addressed endpoint.
- `dma_physepnr` identifies the physical endpoint affected by the update.
- `dma_clear_skip` clears an endpoint skip indication.
- `dma_skip_ep` identifies the endpoint whose skip state is updated.

Top-level logic qualifies the update strobes separately for DEV0 and DEV1:

```text
dev0_dma_clear_toggle
dev0_dma_set_toggle
dev0_dma_sent_nak
dev0_dma_set_int
dev0_dma_clear_skip
```

```text
dev1_dma_clear_toggle
dev1_dma_set_toggle
dev1_dma_sent_nak
dev1_dma_set_int
dev1_dma_clear_skip
```

`dma_physepnr` and `dma_skip_ep` remain common endpoint indices.

Hub endpoint updates do not use this dedicated interface. The Hub uses
memory-mapped writes through the Hub Endpoint Context Access interface to
update `usb_ep_config_handler_1`.

---

### Shared Endpoint Access

**Connection:** `usb_dma_1` and `usb_fs_mux_1`

```text
dma_dma_addr[31:0]
dma_dma_req
dma_dma_write
dma_dma_wdata[RAM_DATAWIDTH-1:0]

dma_dma_gnt
dma_dma_rdata[RAM_DATAWIDTH-1:0]
```

#### Endpoint Data Manager to Path Mux

- `dma_dma_addr[31:0]` identifies the endpoint-context or payload resource.
- `dma_dma_req` requests the access.
- `dma_dma_write` distinguishes a write from a read.
- `dma_dma_wdata[RAM_DATAWIDTH-1:0]` carries write data.

#### Path Mux to Endpoint Data Manager

- `dma_dma_gnt` acknowledges or completes the selected access.
- `dma_dma_rdata[RAM_DATAWIDTH-1:0]` returns data from the selected resource.

At the `usb_dma_1` boundary, the equivalent ports are:

```text
dma_addr[31:0]
dma_req
dma_write
dma_wdata[RAM_DATAWIDTH-1:0]
dma_word_enable[RAM_DATAWIDTH/32-1:0]

dma_gnt
dma_rdata[RAM_DATAWIDTH-1:0]
```

`dma_word_enable` is carried separately toward the software-device RAM
adapters and identifies the valid 32-bit portions of the RAM transfer.

`usb_fs_mux_1` routes the request toward the Hub path or the
software-device RAM path. The two request paths are mutually exclusive.

---

### Hub versus Software-Device Path Select

**Direction:** selected-function logic to `usb_fs_mux_1`

```text
dma_ahb_selected
```

- `dma_ahb_selected = 0` selects the Hub function path, `upd_dma_*`.
- `dma_ahb_selected = 1` selects the software-device RAM path, `ahb_dma_*`.

The signal is derived from `sync_pie_dev_selected`. It is not independently
generated by `usb_fs_mux_1`.

---

### Hub Function Access

**Connection:** `usb_fs_mux_1` and the Hub resource decoder

```text
upd_dma_addr[31:0]
upd_dma_req
upd_dma_write
upd_dma_wdata[RAM_DATAWIDTH-1:0]

upd_dma_gnt
upd_dma_rdata[RAM_DATAWIDTH-1:0]
```

#### Path Mux to Hub Resources

- `upd_dma_addr[31:0]` selects the Hub resource and the location within that
  resource.
- `upd_dma_req` requests a Hub access.
- `upd_dma_write` indicates a Hub-side write operation.
- `upd_dma_wdata[RAM_DATAWIDTH-1:0]` carries write data.

#### Hub Resources to Path Mux

- `upd_dma_gnt` acknowledges or completes the access.
- `upd_dma_rdata[RAM_DATAWIDTH-1:0]` returns endpoint context or payload data.

The Hub address-region bits select:

```text
upd_dma_addr[16:15]

00: Hub EP0 data and response access
01: Hub Status Change EP1 IN payload access
10: Unimplemented
11: Hub endpoint context access
```

`upd_dma_write` and `upd_dma_wdata` are used for:

- storage of the eight-byte SETUP packet in `hub_ep0_handler_1`;
- runtime Hub endpoint-context updates in `usb_ep_config_handler_1`.

The Hub EP1 IN payload path is read-only.

---

### Hub EP0 Data Access

**Connection:** Hub resource decoder and `hub_ep0_handler_1`

#### Toward `hub_ep0_handler_1`

```text
upd_dma_addr[14:0]
upd_dma_req_ep0
upd_dma_write
upd_dma_wdata[RAM_DATAWIDTH-1:0]
```

#### From `hub_ep0_handler_1`

```text
upd_dma_gnt_ep0
upd_dma_rdata_ep0[RAM_DATAWIDTH-1:0]
```

- `upd_dma_req_ep0` qualifies an access to Hub address region `00`.
- `upd_dma_addr[14:0]` identifies the selected EP0 storage or response
  location.
- `upd_dma_write` and `upd_dma_wdata` store the received SETUP packet when
  the address identifies the SETUP storage area.
- `upd_dma_gnt_ep0` acknowledges the access.
- `upd_dma_rdata_ep0` returns the selected EP0 response data.

Within the Hub EP0 region:

```text
upd_dma_addr[14]
```

qualifies the internal SETUP-packet storage area for DMA writes.

For EP0 response reads, address bits `[13:12]` select:

```text
00: Standard-request response generated by the EP0 handler
01: Hub Class response generated by the Hub controller
1x: Descriptor or stored response read from the internal Hub control and descriptor register file
```

The response sources are selected exclusively. Data from different sources
is not combined within one response.

---

### Hub SETUP Decode Trigger

**Direction:** selected-function SETUP routing to `hub_ep0_handler_1`

```text
usbreg_setup_to_decode[C_NBDEV-1:0]
```

Current integration:

```text
usbreg_setup_to_decode[0]
```

- `usbreg_setup_to_decode[0]` indicates that the stored SETUP packet for the
  embedded Hub is pending decoding.

The vector form exists because the source RTL supports an array of
hardware-controlled functions. The current integration contains only one
such function, the embedded Hub.

The pending indication remains asserted until:

```text
ep0_setupdone[0]
```

is returned by `hub_ep0_handler_1`.

The architecture diagram may represent this as a simplified direct
SETUP-received trigger into the Hub EP0 handler.

---

### Hub Descriptor and Response Read

**Connection:** `hub_ep0_handler_1` and the internal Hub control and descriptor register file

##### EP0 handler to internal register file

```text
ep0_mem_req
ep0_mem_addr[11:0]
```

##### Internal register file to EP0 handler

```text
ep0_mem_gnt
ep0_mem_rdata[RAM_DATAWIDTH-1:0]
```

- `ep0_mem_req` requests a read from the internal Hub control and descriptor register file.
- `ep0_mem_addr[11:0]` provides the DWORD address.
- `ep0_mem_gnt` indicates that the requested data is available.
- `ep0_mem_rdata[RAM_DATAWIDTH-1:0]` returns the selected register-file word.

The interface is read-only from the perspective of `hub_ep0_handler_1`.

The handler uses this interface in two operating modes:

1. autonomous SETUP decode-table access;
2. DMA-initiated descriptor or stored-response access.

During SETUP decoding, the handler autonomously reads the required information
from the internal register file. During an EP0 IN data stage, the DMA initiates
the read and the handler acts as the gateway between the Hub function path and
the internal control and descriptor register file.

---

### Decoded EP0 Transfer Context

**Connection:** `hub_ep0_handler_1` and `usb_ep_config_handler_1`

#### EP0 handler to Context Manager

```text
ep0_setupdone[C_NBDEV-1:0]
ep0_out_active
ep0_in_active
ep0_outin_nbytes[C_EPNBYTEWIDTH-1:0]
ep0_setup_dir
ep0_data_buffer[7:0]
ep0_device_config[C_NBDEV-1:0]
ep_set_stall[C_NBPHYSEP-1:0]
ep_clear_stall[C_NBPHYSEP-1:0]
```

Current Hub completion indication:

```text
ep0_setupdone[0]
```

- `ep0_setupdone` qualifies the completion of SETUP request decoding.
- `ep0_out_active` marks Hub EP0 OUT as active for the prepared transfer.
- `ep0_in_active` marks Hub EP0 IN as active for the prepared transfer.
- `ep0_outin_nbytes` supplies the data-stage length.
- `ep0_setup_dir` supplies the control-transfer direction.
- `ep0_data_buffer[7:0]` identifies the selected response or data source.
- `ep0_device_config` supplies the current Hub configuration state.
- `ep_set_stall` requests that an addressed Hub endpoint be stalled.
- `ep_clear_stall` clears endpoint stall state and resets related toggle
  state.

#### Context Manager to EP0 handler

```text
epconfig_stall[C_NBPHYSEP-1:0]
```

- `epconfig_stall` returns the current Hub endpoint stall state, allowing the
  EP0 handler to generate responses such as `GET_STATUS(Endpoint)`.

When `ep0_setupdone[0]` is asserted, `usb_ep_config_handler_1` captures the
prepared EP0 context into its runtime-state registers.

This event does not directly activate `usb_dma_1`. The DMA accesses the
updated context after the PIE receives the token for the next DATA or STATUS
stage.

---

### Hub Endpoint Context Access

**Connection:** Hub resource decoder and `usb_ep_config_handler_1`

#### Toward the Context Manager

```text
upd_dma_addr[14:0]
upd_dma_req_config
upd_dma_write
upd_dma_wdata[RAM_DATAWIDTH-1:0]
```

#### From the Context Manager

```text
upd_dma_gnt_config
upd_dma_rdata_config[RAM_DATAWIDTH-1:0]
```

- `upd_dma_req_config` qualifies an access to Hub address region `11`.
- `upd_dma_addr[14:0]` identifies the Hub function, endpoint, direction, and
  context entry.
- `upd_dma_write` identifies a runtime-state update.
- `upd_dma_wdata` carries the updated endpoint state.
- `upd_dma_gnt_config` acknowledges the access.
- `upd_dma_rdata_config` returns the encoded endpoint-context entry.

The interface supports:

- reads of Hub EP0 OUT, EP0 IN, and EP1 IN context;
- writes that update endpoint runtime state after a transfer.

The returned context is decoded by `usb_dma_1` into the `epinfo_*` signals
required by the PIE.

---

### Hub Class Request and Response

**Connection:** `hub_ep0_handler_1` and `usb_app_hw_hub_1`

#### EP0 handler to Hub Controller

```text
ep0_setupdone
ep0_request[6:0]
ep0_wvalue[15:0]
ep0_windex[15:0]
```

At the top-level connection, the single Hub completion input is driven by:

```text
ep0_setupdone[0]
```

- `ep0_setupdone` qualifies the decoded request information.
- `ep0_request[6:0]` contains the internal request identifier obtained from
  the SETUP decode table.
- `ep0_wvalue[15:0]` carries the original SETUP `wValue`.
- `ep0_windex[15:0]` carries the original SETUP `wIndex` and identifies the
  target downstream port for port requests.

#### Hub Controller to EP0 handler

```text
ep0_class_rdata[RAM_DATAWIDTH-1:0]
```

- `ep0_class_rdata` provides the complete single-word response for supported
  Hub Class read requests.

The Hub controller receives each qualified decoded request but performs a
Hub operation only when `ep0_request` identifies a supported Hub or Port
class request.

`ep0_class_rdata` is not stored by the EP0 handler. The EP0 handler selects
the response combinationally when `usb_dma_1` later requests the EP0 IN data.

The EP0 handler also defines:

```text
ep0_class_addr[3:0]
```

but this output is left unconnected in the current top-level integration.
Consequently, the connected Hub Class response mechanism is effectively
single-word.

---

### Hub EP1 IN Context Control

**Direction:** `usb_app_hw_hub_1` to `usb_ep_config_handler_1`

#### Hub Controller outputs

```text
hub_epin_stall
hub_epin_clear_buffer
hub_epin_enable_buffer
hub_epin_buffer_size[6:0]
```

#### Corresponding Context Manager inputs

```text
ep_stall[0]
ep_clear_buffer[0]
ep_enable_buffer[0]
ep_buffer_size[6:0]
```

- `hub_epin_stall` supplies the STALL state of Hub EP1 IN.
- `hub_epin_enable_buffer` indicates that a new Hub Status Change report is
  available.
- `hub_epin_clear_buffer` indicates that the current report is consumed or
  must be released.
- `hub_epin_buffer_size[6:0]` supplies the number of valid bytes in the
  report.

The top-level maps the signals to endpoint-context entry `0`, which
represents the single non-control hardware endpoint, Hub EP1 IN.

This interface is functionally similar to the EP0 transfer context supplied
by the EP0 handler. Both interfaces update register-based endpoint state
maintained by `usb_ep_config_handler_1`.

---

### Hub Status Change EP1 IN Access

**Connection:** Hub resource decoder and `usb_app_hw_hub_1`

#### Top-level request toward the Hub Controller

```text
upd_dma_req_ep_hub
upd_dma_addr[4:2]
```

#### Component-level inputs

```text
hub_epin_req
hub_epin_addr[2:0]
```

#### Component-level outputs

```text
hub_epin_gnt
hub_epin_rdata[RAM_DATAWIDTH-1:0]
```

#### Top-level response signals

```text
upd_dma_gnt_ep_noram
upd_dma_rdata_ep_noram[RAM_DATAWIDTH-1:0]
```

- `upd_dma_req_ep_hub` is generated when Hub address region `01` is selected.
- `upd_dma_addr[4:2]` selects the required word or data position.
- `hub_epin_gnt` acknowledges the read.
- `hub_epin_rdata` contains the Hub Status Change bitmap.

This path does not pass through `hub_ep0_handler_1` and does not use a
dedicated payload RAM.

The operation is distinct from an EP0 Hub Class response:

```text
Hub Class status response:
  EP0 IN through ep0_class_rdata and hub_ep0_handler_1

Hub Status Change notification:
  EP1 IN directly through hub_epin_rdata
```

---

### Hub Downstream-Port Control and Status

**Connection:** `usb_app_hw_hub_1`, DEV0, DEV1, and top-level routing

```text
hub_port_connect


# Operational Flows

The previous sections describe the compound-device architecture from a structural
perspective: RTL blocks, clock domains, functional interfaces, endpoint
contexts, external memories, and top-level routing.

This final section describes how those elements cooperate during
representative USB transactions.

The objective is not limited to reproducing the protocol sequence observed
by the USB host. Each flow also identifies:

- the block that recognizes and initiates each operation;
- the function-selection and endpoint-context lookup sequence;
- the control and payload paths used by the transaction;
- the location in which request, context, and payload information is stored;
- the block responsible for request-specific processing;
- the mechanism used to prepare the next USB transfer stage;
- the endpoint-state updates performed after transaction completion;
- the principal RTL signals and states useful during simulation debug.

These flows are intended to support:

- architectural understanding;
- RTL navigation;
- directed verification development;
- waveform analysis and debug;
- integration of the external RAMs and AXI system-access paths;
- future modification or extension of the IP.

## Common Transaction Model

All USB transactions enter the IP through the shared USB Protocol and
Interface Engine.

At a high level, each transaction follows this sequence:

```text
USB token and packet reception
  -> function address matching
  -> selected-function identification
  -> endpoint-context lookup
  -> function-specific context or memory access
  -> payload transfer or request processing
  -> USB response generation
  -> endpoint runtime-state update
```

The PIE receives the effective enable, current address, and temporary address
of all three USB functions:

```text
Function 0: Embedded Hub
Function 1: DEV0
Function 2: DEV1
```

After accepting a token, the PIE generates `pie_dev_selected` to identify the
target function.

The selected-function indication crosses `usb_synchronizer_1` and becomes
`sync_pie_dev_selected` in the `hclk` domain.

Top-level selected-function logic then controls:

- Hub versus software-device access selection;
- DEV0 versus DEV1 Endpoint RAM selection;
- the function context presented to `usb_dma_1`;
- SETUP-event routing;
- DMA endpoint-state update routing;
- grant and read-data response selection.

The PIE and Endpoint Data Manager use a common transaction and endpoint
interface for all three USB functions. The implementation behind that
interface is function-dependent.

```text
Embedded Hub

Endpoint runtime context:
  usb_ep_config_handler_1

EP0 SETUP storage and request decode:
  hub_ep0_handler_1

Hub and port class behavior:
  usb_app_hw_hub_1

Hub control, descriptors, decode tables, and stored responses:
  Internal Hub control and descriptor register file

Hub Status Change EP1 IN payload:
  usb_app_hw_hub_1
```

```text
DEV0 and DEV1

Device control and compact endpoint state:
  usb_reg_if_1 / usb_reg_if_2

Detailed endpoint context:
  DEV0 / DEV1 Endpoint RAM

SETUP, TX, and RX payload storage:
  DEV0 / DEV1 Endpoint RAM

Control-request interpretation and response preparation:
  External software or control agent through the AXI system-access interfaces
```

The operational descriptions therefore distinguish between:

- processing common to all USB functions;
- hardware-managed Hub operations;
- software-managed DEV0 and DEV1 operations;
- endpoint-context reads and runtime-state updates;
- control paths and payload paths.

## Flow Description Convention

Each operational flow follows this sequence whenever applicable:

```text
1. USB request acceptance
2. Function and endpoint selection
3. Endpoint-context lookup
4. Request or payload transfer
5. Function-specific processing
6. Preparation of the next USB stage
7. USB response or data transfer
8. Completion and runtime-state update
```

Signal names refer to the RTL names described in the architecture and
functional-interface sections.

Some top-level glue logic is represented functionally:

- SETUP-event routing may be shown as a direct function-specific notification
  even when the RTL uses an intermediate pending flag;
- Hub connection may be shown as a functional PIE input even though it
  contributes to both the function-enable vector and the synchronized
  upstream-connect path;
- selected-function context and RAM routing may be described as one
  architectural operation even when several combinational assignments and
  muxes implement the path.

These simplifications preserve the implemented behavior while avoiding
unnecessary repetition of intermediate top-level nets.

## Covered Operational Flows

The representative flows described below are:

1. the common Hub EP0 SETUP reception and decoding flow;
2. a standard control request to Hub EP0;
3. a descriptor request to Hub EP0;
4. a Hub Class request to Hub EP0;
5. a Hub Status Change Interrupt IN transfer on Hub EP1;
6. a control transfer to DEV0 or DEV1;
7. a Bulk IN transfer to DEV0 or DEV1;
8. a Bulk OUT transfer to DEV0 or DEV1.

---

# Common Hub EP0 SETUP Reception and Decode

The embedded Hub implements EP0 entirely in hardware.

All Hub standard, descriptor, and Hub Class requests initially use the same
SETUP reception and decoding sequence.

The flow is divided into four phases:

```text
1. Hub EP0 context lookup
2. Eight-byte SETUP packet reception and storage
3. Autonomous Setup Decode Table lookup
4. EP0 request and transfer-context preparation
```

The main blocks involved are:

```text
usb_pie_1
  USB token, packet, and handshake processing

usb_dma_1
  EP0 context lookup and SETUP payload transfer

hub_ep0_handler_1
  SETUP storage and request decoding

usb_ep_config_handler_1
  Hub EP0 runtime-context storage

Hub Control and Descriptor Register File
  Hub control, descriptor, stored-response, and Setup Decode Table storage
```

## Hub EP0 Context Lookup

When the host sends a SETUP token to the current or temporary Hub address:

1. `usb_pie_1` decodes the token address and endpoint number.
2. The PIE compares the token address with the current and temporary address
   of every enabled USB function.
3. The Hub is selected as function index `0`.
4. The PIE identifies endpoint `0` and a SETUP transaction.
5. The PIE generates the endpoint-context request:

```text
pie_epinfo_req
pie_epinfo_epnr[3:0] = 0
pie_epinfo_epdir
pie_epinfo_setup = 1
pie_dev_selected = 0
```

6. The endpoint request and selected-function index cross
   `usb_synchronizer_1`.
7. Top-level selected-function logic supplies the predefined Hub context
   mapping to `usb_dma_1`.
8. `usb_dma_1` generates a context read through Hub address region `11`.
9. The Hub Function Resource Decoder routes the request to
   `usb_ep_config_handler_1`.
10. `usb_ep_config_handler_1` returns the encoded Hub EP0 OUT context.
11. `usb_dma_1` decodes the returned context.
12. The corresponding `epinfo_*` information crosses back to the PIE.

The returned information includes:

```text
Endpoint valid
Endpoint active
Endpoint disabled
Endpoint STALL state
Endpoint toggle
Transfer byte count
Maximum-packet information
Endpoint attributes
```

The PIE uses this context to determine whether the SETUP transaction can be
accepted.

## SETUP Packet Reception

After the SETUP token is accepted, the host transmits the eight-byte SETUP
data packet.

The payload path is:

```text
USB Host
  -> USB PHY
  -> usb_pie_1
  -> usb_synchronizer_1
  -> usb_dma_1
  -> usb_fs_mux_1
  -> Hub Function Resource Decoder
  -> hub_ep0_handler_1
```

The sequence is:

1. `usb_pie_1` receives the DATA0 packet.
2. The PIE validates the packet PID, length, and CRC.
3. The payload, byte count, and receive-valid information cross
   `usb_synchronizer_1`.
4. `usb_dma_1` recognizes the transaction as SETUP through:

```text
sync_sieint_epinfo_setup = 1
```

5. The Endpoint Data Manager applies SETUP-specific handling:
   - the transfer size is forced to eight bytes;
   - the SETUP storage location is selected;
   - the transaction is distinguished from a normal EP0 OUT transaction.
6. `usb_dma_1` generates a write through the Shared Endpoint Access
   interface.
7. `usb_fs_mux_1` selects the Hub function path.
8. The Hub Function Resource Decoder selects address region `00`.
9. The request is presented to `hub_ep0_handler_1`.
10. `upd_dma_addr[14]` qualifies the internal SETUP storage area.

## SETUP Packet Storage

`hub_ep0_handler_1` stores the received packet in:

```text
setup_bytes[63:0]
```

The SETUP packet is stored inside the EP0 handler.

It is stored separately from the internal Hub control and descriptor register file.

The operation can be summarized as:

```text
usb_dma_1
  -> upd_dma_req_ep0
  -> upd_dma_write
  -> upd_dma_wdata
  -> setup_bytes[63:0]
```

For a 64-bit internal data path, the complete SETUP packet can be written in
one transfer.

For a 32-bit internal data path, the packet is written as two 32-bit words.

After the packet has been accepted and validated, the PIE transmits the USB
ACK and generates:

```text
pie_epinfo_setup_received
```

The event crosses into the `hclk` domain as:

```text
sync_sieint_setup_received
```

## Hub SETUP Decode Activation

In the implemented RTL, `sync_sieint_setup_received` does not directly drive
the Setup Decode FSM.

Top-level logic converts the single-cycle event into the persistent pending
indication:

```text
usbreg_setup_to_decode[0]
```

The request-completion mechanism is:

```text
SETUP packet received
  -> usbreg_setup_to_decode[0] set

SETUP decode completed
  -> ep0_setupdone[0] asserted
  -> usbreg_setup_to_decode[0] cleared
```

The index `[0]` identifies the only hardware-controlled USB function in the
current integration, the embedded Hub.

The architecture diagram may intentionally represent this mechanism as:

```text
SETUP received
  -> Hub EP0 Request Handler
```

This representation is a functional simplification. The RTL implements a
pending flag and completion acknowledgement around the EP0 handler.

When `hub_ep0_handler_1` is idle and observes:

```text
usbreg_setup_to_decode[0] = 1
```

the handler begins the autonomous Hub Setup Decode Table lookup.

## Internal Hub Control and Descriptor Register File Access

During SETUP decoding, `hub_ep0_handler_1` reads the required information
from the internal Hub control and descriptor register file.

The interface is:

```text
ep0_mem_req
ep0_mem_addr[11:0]
ep0_mem_gnt
ep0_mem_rdata[RAM_DATAWIDTH-1:0]
```

```text
The path is:

```text
hub_ep0_handler_1
  -> ep0_mem_*
  -> Internal Hub Control and Descriptor Register File
```

The handler's access is read-only.

The Setup Decode FSM uses the following main states:

```text
IDLE
READ_DEV_LINK
READ_SETUP_LSB
READ_SETUP_MASK_LSB
READ_SETUP_MSB
READ_SETUP_MASK_MSB
SETUP_DONE
```

## Device-Link Lookup

The first register-file lookup is performed in:

```text
READ_DEV_LINK
```

The handler reads the device-link entry associated with the selected
hardware-controlled function:

```text
C_DEV_LINK_START + device index
```

In the current integration:

```text
device index = 0
```

The returned word contains a reference to the first entry in the Hub Setup
Decode Table.

The handler obtains the next address from:

```text
ep0_mem_rdata[11:0]
```

and proceeds to the first Setup Decode Table entry.

The start address of the decode table is therefore defined by the internal
Hub control and descriptor register-file contents rather than being hardcoded
in the EP0 handler.

## Lower SETUP Comparison

In:

```text
READ_SETUP_LSB
```

the handler reads the first comparison word of the current table entry.

The handler:

1. stores the comparison value;
2. compares the lower portion of the received SETUP packet with the table
   pattern;
3. retains the partial match result;
4. advances to `READ_SETUP_MASK_LSB`.

In:

```text
READ_SETUP_MASK_LSB
```

the handler reads the associated mask and request metadata.

Conceptually, the comparison is:

```text
received SETUP field AND table mask
  compared with
table comparison value
```

The table entry also supplies:

```text
setup_request[6:0]
setup_last
setup_data_buffer[7:0]
```

- `setup_request[6:0]` identifies the internal operation represented by the
  entry.
- `setup_last` identifies the final entry in the current decode list.
- `setup_data_buffer[7:0]` identifies the response or data-buffer reference.

If the lower comparisons succeed, the FSM continues with the upper part of
the SETUP packet.

If the comparison fails:

- the handler advances to the next table entry when `setup_last = 0`;
- the handler terminates the lookup with no valid request when
  `setup_last = 1`.

The next-entry operation updates the register-file address according to the
table-entry layout and restarts the comparison sequence.

## Upper SETUP Comparison

In:

```text
READ_SETUP_MSB
```

the handler reads the upper comparison information.

This phase also determines the effective response length.

If the table entry specifies a response length smaller than the `wLength`
received from the host, the smaller value is selected.

Conceptually:

```text
effective response length =
  minimum(received wLength, table-defined maximum response length)
```

The selected length is retained for the subsequent EP0 context generation.

The FSM then enters:

```text
READ_SETUP_MASK_MSB
```

where the upper SETUP fields are compared using the table-defined mask.

If the lower and upper comparisons both succeed, the request is considered
decoded.

The handler then:

```text
retains setup_request[6:0]
retains setup_data_buffer[7:0]
prepares the transfer direction
prepares the transfer byte count
asserts ep0_in_active when required
asserts ep0_out_active when required
asserts ep0_setupdone[0]
```

If the upper comparison fails:

- the handler advances to the next entry when another entry is available;
- the handler clears the request code and completes the lookup when the
  current entry is the last entry.

The FSM enters `SETUP_DONE` and then returns to `IDLE`.

## Decode Result

A successful lookup produces two groups of information.

### Request-Semantic Information

```text
setup_request[6:0]
ep0_wvalue[15:0]
ep0_windex[15:0]
```

These values identify:

- the internal request to be executed;
- the original SETUP `wValue`;
- the original SETUP `wIndex`.

They are consumed by:

- the standard-request logic inside `hub_ep0_handler_1`;
- `usb_app_hw_hub_1` for Hub and Port class requests.

### EP0 Transfer-Context Information

```text
ep0_setupdone[0]
ep0_out_active
ep0_in_active
ep0_outin_nbytes[C_EPNBYTEWIDTH-1:0]
ep0_setup_dir
ep0_data_buffer[7:0]
```

These signals define the EP0 state required for the subsequent DATA or
STATUS stage.

When `ep0_setupdone[0]` is asserted,
`usb_ep_config_handler_1` captures the prepared information into its Hub EP0
runtime-context registers.

The Endpoint Data Manager does not receive `ep0_setupdone[0]` directly.

SETUP decode completion therefore does not cause `usb_dma_1` to start the
next transfer.

The next operation begins only when the host sends the next USB token and the
PIE requests the updated EP0 context.

## Hub EP0 Response-Source Selection

During a subsequent DMA-initiated EP0 response read,
`upd_dma_addr[13:12]` selects one of three mutually exclusive response
sources:

```text
00:
  Standard-request response generated by hub_ep0_handler_1

01:
  Hub Class response generated by usb_app_hw_hub_1

1x:
  Descriptor or stored response read from the internal Hub control and descriptor register file
```

The EP0 handler therefore performs two distinct roles:

```text
During SETUP decoding:
  Active reader of the internal Hub control and descriptor register file

During an EP0 IN data stage:
  Passive EP0 response gateway and response-source mux
```

## Primary Debug Observability

The principal signals and states for the common Hub SETUP flow are:

```text
PIE:
  pie_dev_selected
  pie_epinfo_req
  pie_epinfo_epnr
  pie_epinfo_epdir
  pie_epinfo_setup
  pie_epinfo_setup_received

Clock-Domain Bridge:
  sync_pie_dev_selected
  sync_sieint_epinfo_req
  sync_sieint_epinfo_setup
  sync_sieint_setup_received

Endpoint Data Manager:
  dma_state
  dma_dma_req
  dma_dma_write
  dma_dma_addr
  dma_dma_wdata
  dma_dma_gnt
  dma_dma_rdata

Hub EP0 Request Handler:
  setup_bytes
  usbreg_setup_to_decode
  ep0_mem_access_state
  setup_decode_state
  ep0_mem_req
  ep0_mem_addr
  ep0_mem_gnt
  ep0_mem_rdata
  setup_request
  setup_data_buffer
  ep0_setupdone
  ep0_in_active
  ep0_out_active
  ep0_outin_nbytes
```

A valid common Hub SETUP flow should show:

```text
Function 0 selected
  -> Hub EP0 OUT context read
  -> eight-byte SETUP packet written
  -> SETUP-received event
  -> decode pending set
  -> device-link read
  -> Setup Decode Table browsing
  -> request match
  -> EP0 context prepared
  -> ep0_setupdone asserted
```

---

# Standard Control Request to Hub EP0

After a successful Setup Decode Table lookup, `hub_ep0_handler_1` evaluates
`setup_request[6:0]`.

Supported standard requests handled by the EP0 handler include:

```text
SET_ADDRESS
SET_CONFIGURATION
GET_CONFIGURATION
GET_INTERFACE
GET_STATUS for Device
GET_STATUS for Interface
GET_STATUS for Endpoint
SET_FEATURE for Device
SET_FEATURE for Endpoint
CLEAR_FEATURE for Device
CLEAR_FEATURE for Endpoint
```

The handler uses the original SETUP fields stored in `setup_bytes[63:0]`
together with current device and endpoint state.

Relevant state sources include:

```text
Current Hub configuration state
Remote-wakeup enable state
Endpoint STALL state from usb_ep_config_handler_1
USB_self_powered
Original wValue and wIndex fields
```

The handler does not use the Hub configuration state to decode standard
requests. In the Address state, the Hub completes `GET_STATUS` for
interface 0 and endpoint `81h`. It also completes `SET_FEATURE` and
`CLEAR_FEATURE` (ENDPOINT_HALT) for endpoint `81h`. See
<https://github.com/chipsalliance/usb2/issues/185>.

## State-Changing Standard Requests

For state-changing standard requests, the handler generates the corresponding
control effects.

Examples include:

```text
SET_ADDRESS
  -> assert ep0_new_address
  -> provide ep0_address[6:0]

SET_CONFIGURATION
  -> update the Hub configured state
  -> update the corresponding endpoint configuration state

SET_FEATURE(Device)
  -> enable remote wake-up
  -> apply supported test-mode behavior where applicable

CLEAR_FEATURE(Device)
  -> disable remote wake-up

SET_FEATURE(Endpoint)
  -> set endpoint STALL

CLEAR_FEATURE(Endpoint)
  -> clear endpoint STALL
  -> request endpoint toggle reset
```

These effects are generated when SETUP decoding completes.

## Short Standard-Request Response Generation

For a standard request requiring a short IN response, the EP0 handler builds
the complete response internally.

The response is constructed combinationally in:

```text
setup_data[31:0]
```

The response can combine:

- current dynamic state;
- static integration configuration;
- protocol-defined constant values;
- reserved fields hardcoded to zero.

For example:

```text
GET_STATUS(Endpoint)

bit 0:
  Current endpoint STALL state

bits 15:1:
  Zero
```

At SETUP decode completion, the generated value is stored in:

```text
setup_bytes[31:0]
```

The lower portion of the original SETUP storage is therefore reused as the
registered standard-response container.

The stored response is exposed to the Endpoint Data Manager as:

```text
std_req_data[31:0]
```

The value is a snapshot of the state evaluated when the request was decoded.

The response is not reconstructed when `usb_dma_1` later reads it.

Although the response container is 32 bits wide, the currently supported
short standard responses normally contain one or two meaningful bytes.

## Standard Control Read Data Stage

When the host sends the subsequent IN token:

1. The PIE selects the Hub and requests the EP0 IN context.
2. `usb_dma_1` reads the updated context through Hub region `11`.
3. `usb_ep_config_handler_1` returns the registered EP0 IN context.
4. The context identifies:
   - EP0 IN as active;
   - the transfer byte count;
   - the standard-response source.
5. `usb_dma_1` generates a response-data read through Hub region `00`.
6. Inside `hub_ep0_handler_1`, address bits `[13:12] = 00` select:

```text
std_req_data[31:0]
```

7. The response is returned through `upd_dma_rdata_ep0`.
8. The Endpoint Data Manager transfers the response through
   `usb_synchronizer_1`.
9. The PIE transmits the DATA packet.
10. The host returns the handshake.
11. The PIE reports transaction completion and success.
12. `usb_dma_1` updates the Hub EP0 runtime context.

During this data read, `hub_ep0_handler_1` is passive with respect to
transaction initiation.

`usb_dma_1` is the active requester.

## Standard Control Write Without a Data Stage

For requests whose complete meaning is contained in the SETUP packet, no
separate DATA OUT payload is required.

Examples include:

```text
SET_ADDRESS
SET_CONFIGURATION
SET_FEATURE
CLEAR_FEATURE
```

The EP0 handler:

1. decodes the request;
2. applies or initiates the required state update;
3. prepares EP0 IN for a zero-length status stage;
4. transfers the updated EP0 context to
   `usb_ep_config_handler_1`.

When the host sends the status-stage IN token:

1. The PIE requests the updated Hub EP0 IN context.
2. `usb_dma_1` reads the context through Hub region `11`.
3. The context indicates an active zero-length EP0 IN transaction.
4. The PIE transmits the zero-length DATA packet.
5. Transfer completion updates the Hub EP0 runtime state.

The EP0 handler prepares the status-stage context.

The PIE executes the actual USB status-stage transaction.

No supported Hub request requiring a separate DATA OUT payload has been
identified in the current implementation.

## Standard Request Debug Sequence

A valid standard-request flow should show:

```text
Common Hub SETUP flow
  -> standard request identified
  -> current state evaluated
  -> action or short response prepared
  -> ep0_setupdone asserted
  -> EP0 context captured
  -> next host token
  -> standard response or zero-length status transaction
  -> EP0 state updated
```

---

# Descriptor Request to Hub EP0

`GET_DESCRIPTOR` uses the common Hub SETUP reception and decode-table lookup.

The descriptor response is not stored in the 32-bit standard-response
container.

The descriptor is stored in the internal Hub control and descriptor register file.

The matching Setup Decode Table entry supplies the response or data-buffer
reference used to locate the descriptor.

After identifying the descriptor request, `hub_ep0_handler_1`:

1. retains the descriptor request code;
2. retains the descriptor data-buffer reference;
3. limits the effective response length using:
   - the received `wLength`;
   - the length defined by the table entry;
4. marks EP0 IN active;
5. supplies the effective transfer byte count;
6. supplies the descriptor data-buffer selection;
7. asserts `ep0_setupdone[0]`.

`usb_ep_config_handler_1` captures the resulting EP0 IN context.

## Descriptor Data Read

When the host sends the first descriptor IN token:

1. The PIE selects the Hub.
2. The PIE requests the Hub EP0 IN context.
3. `usb_dma_1` reads the context through Hub region `11`.
4. The context indicates that the payload resides in the descriptor or
   stored-response region of the internal Hub control and descriptor register file.
5. `usb_dma_1` generates a payload read through Hub region `00`.
6. Inside `hub_ep0_handler_1`, address bits `[13:12] = 1x` select the
   internal Hub control and descriptor register-file response path..
7. The handler translates the DMA payload address into:

```text
ep0_mem_addr[11:0]
```

8. The handler asserts `ep0_mem_req`.
9. The internal Hub control and descriptor register file returns the selected
   word through `ep0_mem_rdata`.
10. The EP0 handler forwards the word through `upd_dma_rdata_ep0`.
11. `usb_dma_1` selects the required bytes.
12. The data crosses `usb_synchronizer_1`.
13. The PIE transmits the descriptor DATA packet.
14. The host returns the handshake.
15. The PIE reports completion.
16. `usb_dma_1` updates the remaining byte count and payload position.

For a descriptor larger than one maximum-size packet, the endpoint remains
active and the same context and payload-read sequence repeats for each
subsequent IN token.

If a Hub descriptor response is exactly 64 bytes and `wLength` is more than
64, the Hub sends one 64-byte packet. The Hub then STALLs the next IN. It
does not send a zero-length packet. A response of 63 bytes or fewer ends with a
short packet. A 64-byte Hub descriptor needs a hardware change that sends
the zero-length packet. See
<https://github.com/chipsalliance/usb2/issues/176>.

The operational ownership during the descriptor data stage is:

```text
usb_dma_1
  Initiates each descriptor-data read

hub_ep0_handler_1
  Performs address adaptation, request forwarding,
  and response-source selection

Internal Hub Control and Descriptor Register File
  Stores and provides the descriptor payload
```

This differs from the SETUP decode phase:

```text
SETUP decode:
  hub_ep0_handler_1 autonomously reads the internal register file

Descriptor DATA stage:
  usb_dma_1 initiates the register-file reads
  hub_ep0_handler_1 acts as a passive gateway
```

## Descriptor Status Stage

After the final descriptor DATA packet:

1. The host sends the zero-length OUT status transaction.
2. The PIE requests the Hub EP0 OUT context.
3. `usb_dma_1` returns the prepared endpoint state.
4. The PIE accepts and validates the zero-length OUT packet.
5. Transfer completion updates the Hub EP0 context.
6. The control transfer terminates.

## Primary Debug Observability

The principal signals for a descriptor transfer are:

```text
SETUP decode:
  setup_bytes
  setup_decode_state
  setup_request
  setup_data_buffer
  ep0_outin_nbytes
  ep0_setupdone

Descriptor payload access:
  dma_dma_addr
  dma_dma_req
  upd_dma_addr
  upd_dma_req_ep0
  ep0_mem_access_state
  ep0_mem_req
  ep0_mem_addr
  ep0_mem_gnt
  ep0_mem_rdata
  upd_dma_rdata_ep0

PIE transmit path:
  epinfo_sync_txdata
  epinfo_sync_txdata_valid
  sync_sieint_txdatafetched
  sync_sieint_endtransfer
  sync_sieint_success
```

A valid descriptor flow should show:

```text
Common Hub SETUP flow
  -> descriptor request matched
  -> descriptor buffer selected
  -> EP0 IN context activated
  -> host IN token
  -> DMA context read
  -> DMA-driven read from the internal Hub control and descriptor register file
  -> descriptor DATA packet
  -> byte-count and payload-position update
  -> final zero-length OUT status stage
```

---

# Hub Class Request to Hub EP0

Hub and Port class requests use the common Hub SETUP storage and decode-table
lookup flow.

The Setup Decode Table identifies the request as a Hub Class operation and
provides the internal request code.

At decode completion, `hub_ep0_handler_1` exports:

```text
ep0_setupdone
ep0_request[6:0]
ep0_wvalue[15:0]
ep0_windex[15:0]
```

These signals are consumed by `usb_app_hw_hub_1`.

The Hub controller:

1. checks whether `ep0_request[6:0]` identifies a supported Hub or Port class
   request;
2. interprets `ep0_wvalue[15:0]`;
3. selects the target downstream port using `ep0_windex[15:0]`;
4. reads or updates the selected Hub or port state;
5. generates a state change or response as required.

The downstream-port mapping is:

```text
wIndex = 1
  -> Hub Port 1
  -> DEV0

wIndex = 2
  -> Hub Port 2
  -> DEV1
```

## Hub Class State-Changing Requests

Representative state-changing operations include:

```text
SET_FEATURE(PORT_RESET)
  -> assert hub_port_reset for the selected port
  -> set the selected port enable state
  -> update the corresponding reset-change state

CLEAR_FEATURE(PORT_ENABLE)
  -> clear the selected port enable state

CLEAR_FEATURE(C_PORT_CONNECTION)
  -> clear the selected connection-change indication

CLEAR_FEATURE(C_PORT_RESET)
  -> clear the selected reset-change indication
```

The decoded Hub or Port operation is executed by `usb_app_hw_hub_1`, not by
the EP0 handler.

The EP0 handler remains responsible for preparing the control-transfer
context, including the subsequent status stage.

SET_FEATURE(PORT_ENABLE) sets the selected port enable state without a port
reset. The embedded device keeps its address, configuration, and data
toggles. This request is for debug use. SET_FEATURE(PORT_RESET) resets the
device and enables the port. See
<https://github.com/chipsalliance/usb2/issues/186>.

SET_FEATURE(PORT_SUSPEND) sets the selected port suspend state and the
`DSUS` status of the device on that port. The Hub does not block
downstream traffic to a suspended port. The device continues to receive
and answer packets addressed to it. See
<https://github.com/chipsalliance/usb2/issues/182>.

The Hub has no downstream port test modes. For a valid port in any port
state, it completes SET_FEATURE(PORT_TEST) and makes no change.
`wPortStatus.PORT_TEST` always reads 0. Upstream PHY test mode uses the
standard `SET_FEATURE(TEST_MODE)` request and is separate. See
<https://github.com/chipsalliance/usb2/issues/179>.

The ports are always powered and have no Powered-off state. The Hub
completes SET_FEATURE(PORT_POWER) and CLEAR_FEATURE(PORT_POWER) and makes
no change. `wPortStatus.PORT_POWER` always reads 1. `SET_CONFIGURATION`
does not change port power. CLEAR_FEATURE(PORT_ENABLE) stops traffic to a
port, and SET_FEATURE(PORT_RESET) resets it. See
<https://github.com/chipsalliance/usb2/issues/181>.

SetAndTestPortFeature(PORT_L1) to an enabled port loads its Remote Wake
Enable bit (`wIndex[15]`) and HIRD (`wIndex[7:4]`) into the device on that
port. The device `LPM_REWP` and `HIRD_HW` fields show these values. The
load occurs also when the Hub returns a STALL or NYET completion code, and
the values stay until the next such request. In hub mode, an upstream LPM
token that enables remote wake also sets `LPM_REWP`, but does not change
`HIRD_HW`. In bypass mode, these fields change only
when the device ACKs an LPM token. L1 is not supported; see
[Architecture Overview](#architecture-overview). See
<https://github.com/chipsalliance/usb2/issues/172>.

## Hub Class Read Requests

For Hub or Port status reads, `usb_app_hw_hub_1` constructs:

```text
ep0_class_rdata[RAM_DATAWIDTH-1:0]
```

The response is derived from the current Hub and downstream-port state.

When the host sends the subsequent EP0 IN token:

1. The PIE requests the updated Hub EP0 IN context.
2. `usb_dma_1` reads the context through Hub region `11`.
3. The context identifies the Hub Class response source.
4. `usb_dma_1` requests the response through Hub region `00`.
5. Inside `hub_ep0_handler_1`, address bits `[13:12] = 01` select:

```text
ep0_class_rdata
```

6. The EP0 handler forwards the selected response combinationally.
7. `usb_dma_1` transfers the response through the Clock-Domain Bridge.
8. The PIE transmits the Hub EP0 IN DATA packet.
9. The host returns the handshake.
10. Transfer completion updates the Hub EP0 context.

`ep0_class_rdata` is not stored by `hub_ep0_handler_1`.

The Hub controller owns the state from which the response is generated.

The EP0 handler acts as the response-source selector during the DMA read.

The connected implementation supports one response word.
`ep0_class_addr[3:0]` is not connected in the current top-level integration.

## Hub Class Debug Sequence

The principal signals are:

```text
Hub EP0 Request Handler:
  setup_bytes
  setup_request
  ep0_setupdone
  ep0_request
  ep0_wvalue
  ep0_windex
  ep0_data_buffer

Hub Controller:
  ep0_setupdone
  ep0_request
  ep0_wvalue
  ep0_windex
  ep0_class_rdata
  hub_port_connect
  hub_port_enable
  hub_port_reset

Response path:
  upd_dma_req_ep0
  upd_dma_addr[13:12]
  upd_dma_rdata_ep0
```

A valid Hub Class flow should show:

```text
Common Hub SETUP flow
  -> Hub Class request identified
  -> ep0_setupdone
  -> request dispatched to usb_app_hw_hub_1
  -> Hub or port state evaluated or updated
  -> EP0 context activated
  -> Hub Class response or zero-length status stage
```

---

# Hub Status Change EP1 IN Transfer

Hub EP1 IN is an Interrupt IN endpoint.

Hub EP1 does not receive USB control requests.

The host periodically polls the endpoint to determine whether Hub or
downstream-port status has changed.

The report payload is generated directly by `usb_app_hw_hub_1`.

## Status-Change Detection

The Hub controller monitors state associated with the two downstream ports,
including:

```text
Connection state and connection change
Port enable state
Suspend state and suspend change
Reset state and reset change
```

When a reportable condition becomes pending, the Hub controller:

1. updates its internal Hub or port change state;
2. updates the Hub Status Change bitmap;
3. asserts `hub_epin_enable_buffer`;
4. supplies `hub_epin_buffer_size[6:0]`;
5. provides the related EP1 IN control signals to
   `usb_ep_config_handler_1`.

The Context Control interface is:

```text
hub_epin_stall
hub_epin_clear_buffer
hub_epin_enable_buffer
hub_epin_buffer_size[6:0]
```

Top-level logic maps these signals to the single non-control hardware
endpoint entry:

```text
ep_stall[0]
ep_clear_buffer[0]
ep_enable_buffer[0]
ep_buffer_size[6:0]
```

`usb_ep_config_handler_1` consequently records Hub EP1 IN as active when a
status-change report is available.

The Hub controller arms EP1 IN at each (micro)frame start while a change bit
is set. An armed report stays armed until the host reads it. The report
contains the change bits at the time of the read. If the host clears the
last change bit before the read, EP1 IN returns a one-byte `00h` bitmap. A
`00h` bitmap has the same meaning as a NAK: no hub or port change. After
this report, EP1 IN returns NAK until the next change. See
<https://github.com/chipsalliance/usb2/issues/187>.

## Host Poll of Hub EP1 IN

When the host sends an IN token to Hub endpoint 1:

1. The PIE matches the Hub address.
2. The PIE selects function index `0`.
3. The PIE identifies endpoint `1`, direction IN.
4. The PIE generates an endpoint-context request.
5. The request crosses `usb_synchronizer_1`.
6. `usb_dma_1` reads Hub EP1 IN context through Hub region `11`.
7. `usb_ep_config_handler_1` returns:
   - active state;
   - disabled state;
   - STALL state;
   - byte count;
   - toggle-related state;
   - endpoint attributes.
8. `usb_dma_1` returns the decoded context to the PIE.

The PIE selects the USB response according to that context:

```text
Endpoint inactive:
  NAK

Endpoint stalled:
  STALL

Endpoint active:
  Continue with the Interrupt IN DATA transaction
```

## Hub EP1 IN Payload Read

If the endpoint is active:

1. `usb_dma_1` generates a payload read through Hub region `01`.
2. The Hub Function Resource Decoder asserts:

```text
upd_dma_req_ep_hub
```

3. `upd_dma_addr[4:2]` is presented as:

```text
hub_epin_addr[2:0]
```

4. `usb_app_hw_hub_1` returns:

```text
hub_epin_gnt
hub_epin_rdata[RAM_DATAWIDTH-1:0]
```

5. The top-level response is returned as:

```text
upd_dma_gnt_ep_noram
upd_dma_rdata_ep_noram[RAM_DATAWIDTH-1:0]
```

6. `usb_dma_1` selects the required status-change data.
7. The payload crosses `usb_synchronizer_1`.
8. The PIE transmits the Interrupt IN DATA packet.
9. The host acknowledges the packet.
10. The PIE reports transfer completion.
11. `usb_dma_1` updates the Hub EP1 IN context through Hub region `11`.
12. The Hub controller and Context Manager release or rearm the current
    report through the EP1 IN Context Control interface.

This payload path bypasses `hub_ep0_handler_1`.

It does not use a payload RAM.

The two response paths generated by `usb_app_hw_hub_1` are therefore
distinct:

```text
Hub Class response on EP0 IN:
  usb_app_hw_hub_1
  -> ep0_class_rdata
  -> hub_ep0_handler_1
  -> usb_dma_1
  -> usb_pie_1

Hub Status Change report on EP1 IN:
  usb_app_hw_hub_1
  -> hub_epin_rdata
  -> usb_dma_1
  -> usb_pie_1
```

## Primary Debug Observability

The principal signals for Hub EP1 IN are:

```text
Port state:
  hub_port_connect
  hub_port_enable
  hub_port_reset
  hub_port_status_change

EP1 IN Context Control:
  hub_epin_stall
  hub_epin_clear_buffer
  hub_epin_enable_buffer
  hub_epin_buffer_size

Context lookup:
  sync_sieint_epinfo_epnr
  sync_sieint_epinfo_epdir
  upd_dma_req_config
  upd_dma_rdata_config
  epinfo_sync_active
  epinfo_sync_stall
  epinfo_sync_nbytes

Payload access:
  upd_dma_req_ep_hub
  hub_epin_req
  hub_epin_addr
  hub_epin_gnt
  hub_epin_rdata
  upd_dma_gnt_ep_noram
  upd_dma_rdata_ep_noram
```

A valid Hub Status Change flow should show:

```text
Port change detected
  -> Hub status-change bitmap updated
  -> EP1 IN context activated
  -> host polls EP1 IN
  -> context lookup
  -> direct Hub-controller payload read
  -> Interrupt IN DATA packet
  -> report and endpoint context updated
```

---

# Control Transfer to DEV0 or DEV1

DEV0 and DEV1 implement EP0 through software-visible registers and their
respective Endpoint RAMs.

The hardware transfers the SETUP packet into the selected Endpoint RAM and
reports the event through the corresponding `usb_reg_if`.

For software-owned requests, software or an external control agent interprets
and services the request through the AXI system-access interfaces. DEV0 also
has a hardware OCP recovery EP0 responder. When a SETUP matches the recovery
classifier, the post-synchronizer arbiter claims the transfer and services its
subsequent EP0 stages instead of endpoint DMA. A claimed SETUP still writes the
SETUP SRAM, sets the sticky SETUP-pending flag, forwards `setup_received`, and
updates the address and toggle state. Only the matching successful legacy EP0
OUT completion notification is masked. The sticky SETUP flag and
`setup_received` therefore occur for both owners, and neither shows that
software owns the response. The shared SETUP SRAM copy can also be overwritten
by the next SETUP before software reads it. Firmware must not also service a
hardware-owned OCP transfer. This ownership path is specific to DEV0 and is
described in [DEV0 OCP Recovery](#dev0-ocp-recovery).

The following description uses `DEVx` for software-owned transfers on DEV0
or DEV1. Unless a step says otherwise, it also applies to the SETUP stage of a
claimed DEV0 transfer; the later stages of a claimed transfer are described in
[Claimed DEV0 OCP Recovery Control Transfer](#claimed-dev0-ocp-recovery-control-transfer).

## Initial Device Conditions

After a downstream port reset or a USB bus reset:

1. `hub_port_reset[0]` or `hub_port_reset[1]` is routed to the corresponding
   software-device reset path.
2. The selected `usb_reg_if` receives the reset event.
3. The current and temporary USB addresses return to zero.
4. Reset status and change information is recorded.
5. EP0 and the Endpoint RAM must contain valid initialization before the
   device can complete enumeration.

The effective enable supplied to the PIE is:

```text
DEVx effective enable =
  DEVx local function enable
  AND
  corresponding Hub port enable
```

The downstream soft-connect state is separate from the local function
enable:

```text
DEV0 soft connect
  -> hub_port_connect[0]

DEV1 soft connect
  -> hub_port_connect[1]
```

For DEV1, soft connect allows the Hub to report downstream connection before
the software-device function becomes eligible for PIE selection. For DEV0,
firmware must set soft connect (`DCON`) and local function enable (`DEV_EN`)
together and clear them together; DEV0 must never have soft connect set while
local function enable is clear.

## DEVx EP0 Context Lookup

When the host sends a SETUP token to DEVx EP0:

1. The PIE compares the token address with the DEVx current and temporary
   addresses.
2. The PIE verifies the effective DEVx enable.
3. The PIE selects:
   - function index `1` for DEV0;
   - function index `2` for DEV1.
4. The selected-function indication crosses `usb_synchronizer_1`.
5. Top-level logic selects the corresponding DEVx Function Context:
   - Endpoint List base;
   - data-buffer base;
   - endpoint skip state;
   - buffer-in-use state;
   - endpoint toggle state;
   - SETUP-pending state.
6. The PIE requests the EP0 OUT context.
7. `usb_dma_1` calculates the EP0 context address.
8. `usb_fs_mux_1` selects the software-device RAM path.
9. Top-level RAM routing selects:
   - `ahb_dma_slave_1` for DEV0;
   - `ahb_dma_slave_2` for DEV1.
10. The selected adapter reads EP0 context from the corresponding Endpoint
    RAM.
11. `usb_dma_1` decodes the context.
12. The context crosses back to the PIE.
13. The PIE determines whether the SETUP transaction can be accepted.

## DEVx SETUP Packet Storage

After the SETUP token is accepted:

1. The host transmits the eight-byte DATA0 packet.
2. The PIE validates the packet.
3. The received data and byte count cross `usb_synchronizer_1`.
4. `usb_dma_1` recognizes the SETUP transaction.
5. The DMA selects the SETUP buffer described by the DEVx EP0 context.
6. The RAM write passes through:
   - `usb_fs_mux_1`;
   - DEV0/DEV1 RAM routing;
   - the selected `ahb_dma_slave`.
7. The eight-byte SETUP packet is written into the selected DEVx Endpoint
   RAM.
8. The PIE sends the ACK.
9. The SETUP-received event crosses the Clock-Domain Bridge.
10. Top-level logic routes the event to:
    - `usb_reg_if_1` for DEV0;
    - `usb_reg_if_2` for DEV1.

The selected Register Controller then:

```text
sets usbreg_setup
captures sieint_usbaddress[6:0]
copies the received address into current and temporary address state
initializes EP0 OUT and EP0 IN toggle state
updates the related event and interrupt state
```

Unlike the embedded Hub, DEV0 and DEV1 do not execute a hardware Setup Decode
Table lookup.

The request remains stored in the Endpoint RAM until software reads and
interprets it. For a DEV0 SETUP claimed by the Recovery path, these steps
still occur; only the matching successful-completion publication is masked.

## Software SETUP-Pending Protection

`usbreg_setup` remains asserted until software clears the flag.

Top-level logic selects the pending indication of the current function and
presents it to `usb_dma_1` as:

```text
usbreg_setup_to_dma
```

While the selected software device has an uncleared SETUP request,
`usb_dma_1` modifies the EP0 context returned to the PIE:

```text
epinfo_active = 0
epinfo_stall  = 0
```

The PIE consequently returns NAK to subsequent EP0 transactions other than
SETUP; a new SETUP is not gated (see
[`usb_reg_if_1/2`](#usb_reg_if_12---dev0dev1-usb-register-controllers)).
This gate
applies to ordinary DEVx requests. A claimed DEV0 EP0 DATA, STATUS, or PING
request is answered by the Recovery stack and does not reach `usb_dma_1`, so
the gate does not apply to it.

This prevents the host from advancing the control transfer before software
has:

- read the SETUP packet;
- decoded the request;
- prepared any response payload;
- updated the EP0 context;
- applied any required state change;
- cleared the SETUP-pending indication.

## Software Request Processing

The external control agent uses the AXI system-access interfaces to service a
software-owned request:

1. detect the matching successful legacy EP0 OUT completion notification for
   the SETUP (the sticky SETUP-pending flag and `setup_received` also occur
   for a claimed DEV0 SETUP, so they do not replace it);
2. read the eight-byte SETUP packet from the DEVx Endpoint RAM before the next
   SETUP overwrites the shared copy;
3. decode:
   - `bmRequestType`;
   - `bRequest`;
   - `wValue`;
   - `wIndex`;
   - `wLength`;
4. determine the required DATA or STATUS stage;
5. apply required register changes;
6. write a response payload when required;
7. update EP0 IN or EP0 OUT context;
8. clear the SETUP-pending bit.

The control and memory paths are distinct:

```text
DEV0 control and status access
  -> Combo Control AXI Interface
  -> usb_reg_if_1

DEV1 control and status access
  -> DEV1 Control and Status AXI Interface
  -> usb_reg_if_2

DEVx endpoint memory access
  -> Corresponding Endpoint Memory AXI Interface
  -> DEVx Endpoint RAM
```

Software-visible device state is controlled through `usb_reg_if_x`.

The SETUP packet, detailed endpoint context, and response payload are stored
in the DEVx Endpoint RAM.

## DEVx Control Read

For a control request with an IN data stage, software:

1. reads and decodes the SETUP packet;
2. determines the response length;
3. writes the response payload into the DEVx Endpoint RAM;
4. programs the EP0 IN context with:
   - active state;
   - byte count;
   - response-buffer address;
   - maximum-packet information;
   - required endpoint attributes;
5. clears the SETUP-pending flag.

When the host sends the next IN token:

1. The PIE selects DEVx.
2. The PIE requests the EP0 IN context.
3. `usb_dma_1` reads the context from the selected Endpoint RAM.
4. The DMA returns the context to the PIE.
5. If EP0 IN is active, the DMA calculates the response-buffer address.
6. `usb_dma_1` reads the response payload from the selected Endpoint RAM.
7. The payload crosses `usb_synchronizer_1`.
8. The PIE transmits the DATA packet.
9. The host returns the handshake.
10. The PIE reports completion and success.
11. `usb_dma_1` updates:
    - the remaining byte count;
    - endpoint active state;
    - payload-buffer position;
    - buffer selection;
    - endpoint toggle;
    - endpoint interrupt state.

For a multi-packet control response, the same context and payload flow
repeats for each subsequent IN token.

After the final data packet, the host sends the zero-length OUT status
transaction through the same PIE, DMA, and selected Endpoint RAM path.

## DEVx Control Write Without a Data Stage

For a control write whose complete meaning is contained in the SETUP packet:

1. Software reads and decodes the SETUP packet.
2. Software applies the requested state change.
3. Software configures EP0 IN for the zero-length status stage.
4. Software clears the SETUP-pending flag.
5. The host sends the status-stage IN token.
6. The PIE requests EP0 IN context.
7. `usb_dma_1` returns the prepared zero-length active context.
8. The PIE transmits the zero-length DATA packet.
9. Transfer completion updates the EP0 state.

## DEVx Control Write With a DATA OUT Stage

The DEV0 and DEV1 RAM-based endpoint model can support a control transfer
with a separate DATA OUT payload.

In that case:

1. Software reads and decodes the SETUP packet.
2. Software allocates a receive buffer in the DEVx Endpoint RAM.
3. Software programs EP0 OUT with:
   - active state;
   - expected byte count;
   - receive-buffer address;
   - required endpoint attributes.
4. Software clears the SETUP-pending flag.
5. The host sends an OUT token and DATA packet.
6. The PIE requests and evaluates EP0 OUT context.
7. The PIE receives and validates the DATA packet.
8. `usb_dma_1` stores the payload in the selected Endpoint RAM.
9. Transfer-completion state and endpoint interrupt state notify software.
10. Software reads and processes the received payload.
11. Software prepares EP0 IN for the zero-length status stage.
12. The PIE executes the final status transaction.

This general control-OUT storage path is possible for DEV0 and DEV1 because
their endpoint contexts and control payloads are RAM based.

No equivalent Hub control-OUT payload use case has been identified in the
hardware Hub implementation.

## DEVx `SET_ADDRESS`

Each DEVx Register Controller maintains:

```text
Current USB address
Temporary USB address
```

During `SET_ADDRESS`:

1. The SETUP packet is received at the current address.
2. Software writes the assigned address into the temporary-address field.
3. The PIE receives both current and temporary addresses.
4. The temporary address allows the PIE to recognize the function during the
   address transition.
5. The next valid SETUP transaction causes `usb_reg_if_x` to copy that
   SETUP's address into both current and temporary address state. For DEV0,
   this includes a SETUP that the Recovery path claims.

Until that SETUP arrives, the function responds to both the old and the new
address, with no time limit. The address is not committed when the status
stage completes, and the old address is not dropped after the 2 ms
`SET_ADDRESS` recovery interval required by USB 2.0 section 9.2.6.3. A SETUP
sent to the old address commits the function back to the old address. This is
intentional: a lost host ACK of the status-stage ZLP can leave the device
unaware the status stage completed. Standard hosts send the next SETUP to the
new address within the recovery interval. The Hub EP0 path follows the same
commit-on-next-SETUP behavior. See
<https://github.com/chipsalliance/usb2/issues/159>.

## Claimed DEV0 OCP Recovery Control Transfer

For a DEV0 EP0 SETUP that the arbiter claims, the SETUP stage in the sections
above is unchanged. The later stages differ:

1. The arbiter presents the mirrored SETUP bytes to the Recovery stack with a
   qualified pulse and enters `T_META_WAIT`.
2. The DATA, STATUS, and PING requests of the claimed transfer are answered by
   the Recovery stack. They do not reach `usb_dma_1`, and no EP0 context is
   prepared for them in the Endpoint RAM.
3. The SETUP-pending flag set by the claimed SETUP does not gate those
   stages. It stays set until software clears it.
4. A successful STATUS stage returns the arbiter to `T_IDLE`. A replacement
   SETUP, a protocol error, a bus reset, a DEV0 local reset, or a claim abort
   changes the state or the claim as described in
   [Arbiter Transfer State Machine](#arbiter-transfer-state-machine) and
   [Recovery Clock, Reset, and Teardown](#recovery-clock-reset-and-teardown).

The command decoding, FIFO handling, and firmware procedures are in
[DEV0 OCP Recovery](#dev0-ocp-recovery) and the
[Programmer's Guide](USB2_Programmers_Guide.md#ocp-recovery-programming).

## Primary Debug Observability

The principal signals for a DEVx control transfer are:

```text
Function selection:
  pie_dev_selected
  sync_pie_dev_selected
  usbreg_deviceenabled
  pie_dev_addr
  pie_dev_addr_tmp

Selected Function Context:
  dma_ep_list_start
  dma_data_buffer_start
  dma_ep_skip_selected
  dma_ep_bufinuse_selected
  dma_epinfo_toggle
  usbreg_setup_to_dma

Endpoint RAM path:
  ahb_dma_addr
  ahb_dma_req
  ahb_dma_write
  ahb_dma_wdata
  dev0_dma_req / dev1_dma_req
  dev0_dma_gnt / dev1_dma_gnt
  dev0_dma_rdata / dev1_dma_rdata

Register state:
  usbreg_setup / dev1_usbreg_setup
  usbreg_usbaddress / dev1_usbreg_usbaddress
  usbreg_usbaddress_tmp / dev1_usbreg_usbaddress_tmp

DMA endpoint-state updates:
  dma_clear_toggle
  dma_set_toggle
  dma_set_int
  dma_clear_skip
  dma_physepnr
  dma_skip_ep
```

A valid DEVx control flow should show:

```text
DEVx selected
  -> EP0 OUT context read from DEVx Endpoint RAM
  -> SETUP packet written to DEVx Endpoint RAM
  -> setup_received routed to usb_reg_if_x
  -> SETUP-pending state asserted
  -> EP0 returns NAK while software processes the request
  -> software prepares the next EP0 stage
  -> software clears SETUP pending
  -> next host token uses the updated Endpoint RAM context
```

For a claimed DEV0 OCP Recovery transfer, the SETUP stage above is the same.
The later stages do not use Endpoint RAM context, so the NAK assumption
applies only to the SETUP-pending gate for ordinary requests. The additional
signals are:

```text
Arbiter and Recovery interface:
  rec_post_sync_arb_state
  rec_setup_generation
  rec_setup_owner_ocp
  rec_setup_pkt_vld
  rec_ctrl_set_stall
  rec_ctrl_xfer_done
  rec_ctrl_xfer_abort
```

The meaning of these signals and of the matching `CALIPTRA_STATUS` and
`CALIPTRA_SETUP_DEBUG` fields is in
[Post-Synchronizer Arbiter](#post-synchronizer-arbiter) and
[Caliptra Diagnostic Registers](#caliptra-diagnostic-registers).

---

# DEV0 or DEV1 Bulk Transfer

Bulk transfers use non-control endpoint contexts and payload buffers stored
entirely in the selected DEV0 or DEV1 Endpoint RAM.

The shared PIE and Endpoint Data Manager execute the USB transaction.

The external control agent prepares or consumes the payload using the
corresponding DEVx Endpoint Memory AXI interface.

Before Bulk traffic begins, the external control agent must configure an
endpoint context containing the required fields, including:

```text
Endpoint active state
Endpoint type
Endpoint direction
Maximum packet size
Transfer byte count
Payload-buffer address
Data-toggle state
Buffer-selection state
Interrupt control
```

The flows below assume that:

- the selected software-device function is enabled;
- the corresponding Hub downstream port is enabled;
- the endpoint context is initialized;
- the payload buffer is allocated.

## Common Bulk Endpoint Context Lookup

For every Bulk IN or Bulk OUT token:

1. The PIE matches the DEVx address.
2. The PIE selects DEV0 or DEV1.
3. The PIE decodes the endpoint number and direction.
4. `pie_dev_selected` crosses `usb_synchronizer_1`.
5. Top-level logic selects the DEVx Function Context.
6. The PIE generates the endpoint-context request.
7. `usb_dma_1` calculates the addressed Endpoint List entry.
8. `usb_fs_mux_1` selects the software-device RAM path.
9. DEV0/DEV1 RAM routing selects the corresponding `ahb_dma_slave`.
10. The selected adapter reads the endpoint context.
11. `usb_dma_1` decodes the returned context.
12. The endpoint information crosses the Clock-Domain Bridge.
13. The PIE determines the resulting USB behavior.

The returned context includes:

```text
active
disabled
STALL state
data toggle
endpoint attributes
available or expected byte count
maximum-packet information
payload-buffer reference
```

---

# Bulk IN Transfer to DEV0 or DEV1

A Bulk IN transfer moves data from the selected DEVx Endpoint RAM to the USB
host.

## Software Preparation

Before the host sends the IN token, the external control agent:

1. allocates a TX buffer in the DEVx Endpoint RAM;
2. writes the TX payload into the buffer;
3. programs the Bulk IN endpoint context;
4. writes the payload-buffer address;
5. writes the transfer byte count;
6. configures maximum-packet and endpoint attributes;
7. marks the endpoint active;
8. enables endpoint-completion interrupts if required.

## Host IN Token

When the host sends the IN token:

1. The PIE matches the DEVx address.
2. The PIE selects the target software device.
3. The PIE identifies the endpoint number and IN direction.
4. The PIE requests the endpoint context.
5. `usb_dma_1` reads the context from the selected Endpoint RAM.
6. The context is returned to the PIE.

The PIE evaluates the returned state:

```text
Endpoint inactive:
  NAK

Endpoint stalled:
  STALL

Endpoint disabled:
  Endpoint-disabled behavior

Endpoint active:
  Continue with TX payload fetch
```

## TX Payload Address Generation

For an active endpoint, `usb_dma_1` obtains the payload reference from the
endpoint context.

The DMA generates the effective payload address using:

```text
Selected data-buffer base
  +
Endpoint buffer reference
  +
Current transfer offset
```

The selected data-buffer base originates from the corresponding
`usb_reg_if`.

The payload reference and current transfer state originate from the endpoint
context stored in the DEVx Endpoint RAM.

## TX Payload Fetch

The payload-fetch sequence is:

1. `usb_dma_1` generates a RAM read.
2. `usb_fs_mux_1` selects the software-device RAM path.
3. Top-level DEV0/DEV1 RAM routing selects the correct adapter.
4. The selected `ahb_dma_slave` drives the native Endpoint RAM interface.
5. The selected Endpoint RAM returns the payload word.
6. `usb_dma_1` selects the required bytes.
7. The DMA provides:

```text
epinfo_sync_txdata[USB_DATAWIDTH-1:0]
epinfo_sync_txdata_valid
```

8. The payload crosses `usb_synchronizer_1`.
9. The PIE transmits the DATA packet using:
   - the selected data toggle;
   - the available byte count;
   - the maximum-packet information.
10. The PIE reports each consumed data word through the TX-data-fetched
    indication.

## Completion and Runtime-State Update

After the host handshake:

1. The PIE reports transfer completion and success.
2. `usb_dma_1` updates the endpoint context in the DEVx Endpoint RAM.
3. The update can include:
   - remaining byte count;
   - payload-buffer position;
   - endpoint active state;
   - buffer-selection state.
4. The DMA generates the required compact-state updates:
   - toggle set or clear;
   - endpoint interrupt set;
   - skip-state update;
   - buffer-in-use update.
5. Top-level logic routes the update strobes to the selected `usb_reg_if`.
6. The selected Register Controller updates its compact endpoint state.
7. DEV0 or DEV1 IRQ/FIQ can be asserted according to the programmed
   interrupt-enable and routing state.

For a transfer larger than one maximum-size packet, the endpoint remains
active and the procedure repeats on subsequent IN tokens until the byte
count is exhausted.

## Primary Debug Observability

The principal Bulk IN signals are:

```text
PIE:
  pie_dev_selected
  pie_epinfo_req
  pie_epinfo_epnr
  pie_epinfo_epdir
  pie_txdata_fetched
  pie_endtransfer
  pie_success

Selected Function Context:
  dma_ep_list_start
  dma_data_buffer_start
  dma_epinfo_toggle
  dma_ep_bufinuse_selected
  dma_ep_skip_selected

Endpoint Data Manager:
  dma_state
  epinfo_sync_active
  epinfo_sync_stall
  epinfo_sync_nbytes
  epinfo_sync_maxpacket
  epinfo_sync_txdata
  epinfo_sync_txdata_valid

Endpoint RAM path:
  ahb_dma_addr
  ahb_dma_req
  dev0_dma_req / dev1_dma_req
  dev0_dma_gnt / dev1_dma_gnt
  dev0_dma_rdata / dev1_dma_rdata

State updates:
  dma_set_toggle
  dma_clear_toggle
  dma_set_int
  dma_clear_skip
  dma_physepnr
```

A valid Bulk IN flow should show:

```text
DEVx and IN endpoint selected
  -> endpoint context read
  -> endpoint active
  -> TX payload read from selected Endpoint RAM
  -> DATA packet transmitted
  -> host handshake
  -> context, toggle, buffer, and interrupt state updated
```

---

# Bulk OUT Transfer to DEV0 or DEV1

A Bulk OUT transfer moves data from the USB host into the selected DEVx
Endpoint RAM.

## Software Preparation

Before the host sends the OUT transaction, the external control agent:

1. allocates an RX buffer in the DEVx Endpoint RAM;
2. programs the Bulk OUT endpoint context;
3. writes the receive-buffer address;
4. writes the expected byte count or available buffer size;
5. configures maximum-packet and endpoint attributes;
6. marks the endpoint active;
7. enables endpoint-completion interrupts if required.

## Host OUT Token

When the host sends the OUT token:

1. The PIE matches the DEVx address.
2. The PIE selects DEV0 or DEV1.
3. The PIE identifies the endpoint number and OUT direction.
4. The PIE requests endpoint context.
5. `usb_dma_1` reads the context from the selected Endpoint RAM.
6. The context is returned to the PIE.
7. The PIE determines whether the endpoint can accept the transaction.

The resulting behavior is:

```text
Endpoint inactive:
  NAK

Endpoint stalled:
  STALL

Endpoint disabled:
  Endpoint-disabled behavior

Endpoint active:
  Accept the DATA packet
```

## RX Payload Reception

For an active endpoint:

1. The host transmits the DATA packet.
2. The PIE receives the packet.
3. The PIE validates PID, length, and CRC.
4. The received payload crosses `usb_synchronizer_1` as:

```text
sync_sieint_rxdata[USB_DATAWIDTH-1:0]
sync_sieint_rxdatavalid
sync_sieint_rx_nbytes[11:0]
```

5. `usb_dma_1` obtains the RX buffer reference from the endpoint context.

## RX Payload Address Generation

The DMA generates the effective RX address using:

```text
Selected data-buffer base
  +
Endpoint receive-buffer reference
  +
Current receive offset
```

The selected function determines whether DEV0 or DEV1 memory information is
used.

## RX Payload Store

The payload-store sequence is:

1. `usb_dma_1` generates a RAM write.
2. `usb_fs_mux_1` selects the software-device RAM path.
3. Top-level routing selects the DEV0 or DEV1 RAM adapter.
4. The DMA supplies:
   - RAM address;
   - write data;
   - write indication;
   - DWORD selection.
5. The selected `ahb_dma_slave` generates:
   - native RAM chip select;
   - native RAM address;
   - write enable;
   - write-data mask.
6. The payload is written into the selected Endpoint RAM.
7. The PIE sends the required USB handshake.

## Completion and Runtime-State Update

After the received packet has been stored:

1. The PIE reports transfer completion and success.
2. `usb_dma_1` updates the endpoint context in the DEVx Endpoint RAM.
3. The update can include:
   - remaining or received byte count;
   - receive-buffer position;
   - endpoint active state;
   - buffer-selection state.
4. The DMA updates the selected `usb_reg_if`:
   - endpoint toggle;
   - endpoint interrupt state;
   - buffer-in-use state;
   - skip state;
   - NAK-related state where applicable.
5. The corresponding IRQ or FIQ can notify the external control agent.
6. The external control agent reads the received payload through the
   corresponding DEVx Endpoint Memory AXI interface.
8. Software or the external agent rearms the endpoint when another receive
   buffer is available.

For a multi-packet transfer, the buffer position and remaining byte count are
updated after every accepted packet.

## Primary Debug Observability

The principal Bulk OUT signals are:

```text
PIE:
  pie_dev_selected
  pie_epinfo_req
  pie_epinfo_epnr
  pie_epinfo_epdir
  pie_rxdata
  pie_rxdatavalid
  pie_rx_nbytes
  pie_endtransfer
  pie_success

Clock-Domain Bridge:
  sync_sieint_rxdata
  sync_sieint_rxdatavalid
  sync_sieint_rx_nbytes
  sync_sieint_endtransfer
  sync_sieint_success

Endpoint Data Manager:
  dma_state
  epinfo_sync_active
  epinfo_sync_stall
  epinfo_sync_nbytes
  dma_dma_addr
  dma_dma_req
  dma_dma_write
  dma_dma_wdata
  dma_word_enable

Endpoint RAM path:
  ahb_dma_addr
  ahb_dma_write
  ahb_dma_wdata
  usb_dma_dword_selection_int
  dev0_dma_req / dev1_dma_req
  dev0_mem_cs / dev1_mem_cs
  dev0_mem_a / dev1_mem_a
  dev0_mem_d / dev1_mem_d
  dev0_mem_web_out / dev1_mem_web_out
  dev0_mem_bsel / dev1_mem_bsel

State updates:
  dma_set_toggle
  dma_clear_toggle
  dma_set_int
  dma_clear_skip
  dma_physepnr
```

A valid Bulk OUT flow should show:

```text
DEVx and OUT endpoint selected
  -> endpoint context read
  -> endpoint active
  -> DATA packet received and validated
  -> payload written into selected Endpoint RAM
  -> USB handshake
  -> context, toggle, buffer, and interrupt state updated
```

---

# Architectural Perspective

From the perspective of the shared USB front end, every transaction follows
the same high-level sequence:

```text
USB PIE
  -> USB Clock-Domain Bridge
  -> Endpoint Data Manager
  -> Selected Function
  -> Endpoint Context
  -> Payload or Response Resource
  -> USB PIE
```

The selected function determines how endpoint state and payload data are
obtained.

```text
Embedded Hub

Endpoint runtime context:
  usb_ep_config_handler_1

EP0 SETUP storage and standard-request processing:
  hub_ep0_handler_1

Hub and downstream-port class behavior:
  usb_app_hw_hub_1

Hub control, descriptors, and stored responses:
  Internal Hub control and descriptor register file

Hub Status Change EP1 IN payload:
  usb_app_hw_hub_1
```

```text
DEV0

Device control and compact endpoint state:
  usb_reg_if_1

Detailed endpoint context and payload:
  DEV0 Endpoint RAM

External request and payload management:
  Combo Control AXI and DEV0 Endpoint Memory AXI interfaces
```

```text
DEV1

Device control and compact endpoint state:
  usb_reg_if_2

Detailed endpoint context and payload:
  DEV1 Endpoint RAM

External request and payload management:
  DEV1 Control and Status AXI and DEV1 Endpoint Memory AXI interfaces
```

The shared PIE and Endpoint Data Manager remain largely independent of these
implementation differences.

Function-selection and top-level routing logic direct each:

- endpoint-context lookup;
- SETUP event;
- payload access;
- runtime-state update;
- RAM request and response;

toward the resource associated with the selected USB function.

This separation allows the architecture to combine:

- one hardware-managed Hub;
- two software-managed downstream devices;
- one shared USB Protocol and Interface Engine;
- one shared Endpoint Data Manager;

while preserving independent address state, endpoint state, memory contents,
interrupts, and downstream-port behavior for DEV0 and DEV1.


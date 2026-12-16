# USB 2.0 Compound Device Programmers Guide

**Status:** Draft for review  
**Target repository:** USB2 repository  
**Applies to:** Caliptra Subsystem USB compound device  
**Intended consumers:** MCU ROM, MCU runtime firmware, SoC firmware, SoC integration, and verification teams

> Register and memory base addresses are integration-defined unless an offset is explicitly stated. Firmware must use the final generated register definitions and linker/memory-map definitions.

## 1. Scope

This document defines the software programming requirements for a USB 2.0 compound device containing:

- one USB 2.0 hub controller with hub register interface and one dedicated HUB FF;
- USBD0, a USB device-controller instance owned by the Caliptra Subsystem MCU, featuring a dedicated register interface and dedicated RAM for the Endpoint Control List (ECL) and associated endpoint data buffers;
- USBD1, a USB device-controller instance owned by the SoC-uC controller, featuring a dedicated register interface and dedicated RAM for the Endpoint Control List (ECL) and associated endpoint data buffers;

The requirements cover cold boot, hub and device enumeration, endpoint-list initialization, controlled disconnect and reconnect, SoC reset, hitless firmware update, USB bus reset, and recovery.

The hub, USBD0, and USBD1 do not support LPM L1 (Sleep). This also applies in hub-bypass mode. Firmware MUST NOT advertise or enable L1. In every BOS USB 2.0 Extension descriptor, `bmAttributes` bits 4:1 (LPM and BESL) MUST be `0`.

The hub, USBD0, and USBD1 do not support remote wakeup from L2 (USB Suspend). Host-initiated resume from L2 is supported. Configuration and Other Speed Configuration descriptors MUST set `bmAttributes` bit 5 (Remote Wakeup) to `0`. While `DSUS = 1`, firmware MUST NOT write `0` to `DSUS`, because this write requests remote wakeup.

The LPM and remote-wakeup registers and requests in this document show hardware behavior only, not supported use.

### 1.1 Document Version


| Date            |   Document Version | Description       |
|-----------------|--------------------|-------------------|
| Oct 23th, 2026  |   v0p2             | Register update   |
| Aug 4th, 2026   |   v0p1             | Work in progress  |


### 1.2. Normative Language

The terms **MUST**, **MUST NOT**, **SHALL**, **SHOULD**, **SHOULD NOT**, and **MAY** are normative.

### 1.3. Terminology

| Term | Definition |
|---|---|
| Upstream host | The external BMC or platform host controlling the USB bus. |
| Hub | The integrated USB 2.0 hub presented to the upstream host. |
| MCU device | The USB device-controller instance owned by the Caliptra Subsystem MCU. |
| SoC-uC device | The USB device-controller instance owned by the non-Caliptra SoC-uC controller. |
| Function reset | Reset of USB device-controller state without necessarily resetting the hub. |
| Controller reset | Reset of the processor or controller that owns a USB device instance. |
| Disconnect | Removal of a downstream device from the host-visible USB topology. |
| Reconnect | Reattachment of a downstream device, followed by host-driven enumeration. |
| DCON | Logical device-connect control. The final register and bit name is documented in RDL. |
| ROM | Caliptra Subsystem MCU boot ROM unless otherwise stated. |
| EVH | Embedded Virtual USB Hub. |
| ECL | Endpoint Control List. |

## 2. Architecture 

### 2.1 System View

The SoC with caliptra-ss containing USB module exposes one physical USB connection to the BMC host through a single USB PHY. Behind this physical connection, the device enumerates as a USB compound device containing:

1. Virtual USB Hub with two embedded downstream ports.
2. Downstream Port 0 connected to USBDC0 managed by MCU.
3. Downstream Port 1 connected to USBDC1 managed by SoC-uC.

This guide numbers the downstream ports from 0. A USB host addresses them in
`wIndex` from 1: Port 0 (USBDC0) is hub port 1, and Port 1 (USBDC1) is hub
port 2.

The external USB host observes a topology equivalent to:

```text

       PLATFORM / SYSTEM                    SoC with claiptra-ss
┌─────────────────────────┐        ┌──────────────────────────────────────┐
│                         │        │                                      │
│        USB Host         │        │         USB2 compound device         │
│                         │        │      ┌─────────────────────┐         │
│  BMC, host processor,   │ Single │      │ Embedded Virtual USB|         │
│  service processor, or  ├──USB───┼─────►│    Hub (EVH)        │         │
│  validation host        │ Link   │      └──────────┬──────────┘         │
│                         │        │                 │                    │
└─────────────────────────┘        │         ┌───────┴───────┐            │
                                   │         │               │            │
                                   │         ▼               ▼            │
                                   │ ┌──────────────┐ ┌──────────────┐    │
                                   │ │    USBD0     │ │    USBD1     │    │
                                   │ │              │ │              │    │
                                   │ │ Caliptra-ss  │ │ SoC-uC       │    │
                                   │ │ MCU-owned    │ │ owned        │    │
                                   │ │ device       │ │ device       │    │
                                   │ └──────────────┘ └──────────────┘    │
                                   │                                      │
                                   └──────────────────────────────────────┘
                                              SoC boundary
```

### 2.2 Programmer View

![](module_view.png)

#### 2.2.1. Software-visible resources

| Resource | Function | Primary owner |
|---|---|---|
| Hub control registers | Selects hub bypass/enable mode and controls upstream hub connection | MCU ROM / MCU firmware |
| HUB FF | Stores hub descriptors, SETUP-request match entries, and response metadata | MCU ROM / MCU firmware |
| Device 0 register bank | Controls MCU owned USB device instance, including DCON | MCU ROM / MCU firmware |
| Device 0 EP-list RAM | Stores USBDC0 endpoint command/status entries | MCU ROM / MCU firmware |
| Device 0 data-buffer RAM | Stores USBDC0 SETUP, control, interrupt, and bulk-transfer data | MCU ROM / MCU firmware |
| Device 0 IRQ | IRQ associated with USBDC0 instance. | MCU ROM / MCU firmware |
| Device 0 OCP Recovery registers and FIFO | Holds Recovery configuration, status, and image batches | Caliptra firmware; MCU initializes platform-owned fields |
| Device 1 register bank | Controls SoC-uC owned USBDC1 instance, including DCON | SoC-uC firmware |
| Device 1 EP-list RAM | Stores USBDC1 endpoint command/status entries | SoC-uC firmware |
| Device 1 data-buffer RAM | Stores USBDC1 SETUP, control, interrupt, and bulk-transfer data | SoC-uC firmware |
| Device 1 IRQ | IRQ associated with USBDC1 instance. | SoC-uC firmware |

The SoC integration MUST prevent unintended cross-access between the MCU-owned and SoC-owned device-controller resources. The integration MUST also provide an authorized path for the MCU or reset-control logic to force Device 1 to disconnect while the SoC controller is unavailable.

### 2.3 Operating modes

The USB module ooperate in two modes.
- **Single device mode**: When `HUB_EN = 0`, the hub is bypassed and USBDC0 connects directly to the upstream USB interface.
- **Virtual HUB mode**: When `HUB_EN = 1`, the hub is present in the USB tree and USBDC0 and USBDC1 appear as its two embedded downstream devices.
    - USBDC0 and USBDC1 connection states are independently controlled by the `DCON` field in the corresponding device-controller register bank.

*Figure: USB Subsystem Block Diagram*

![](highlevel_view.png)

### 2.4 Activity Flow Diagrams
#### 2.4.1 Compound Device Enumeration Sequence

The compound device shall enumerate in the following conceptual order:

1. Firmware running on MCU does:
     1. Initializes USB PHY and clocks.
     2. Initializes HUB_FF.
     3. Sets HUB_EN and HUB_DCON control bits. 
2. EVH presents device attach to the USB host.
3. Host enumerates the EVH as a virtual hub.
5. EVH reports downstream Port 0 connection.
6. Host enumerates Port 0 device through USBDC0.
7. EVH reports downstream Port 1 connection.
8. Host enumerates Port 1 device through USBDC1.
9. EVH enters all-ports-enumerated state.

The highlighted notes define the compound device as enumerating as an embedded virtual hub with two ports, where Port 0 is connected to one USBDC instance and Port 1 is connected to a second USBDC instance.

```mermaid
sequenceDiagram
    title EVH Staged Enumeration Sequence

    actor Host as BMC USB Host
    participant EVH as Embedded Virtual USB Hub
    participant MCUU as Caliptra-ss USBDC0
    participant CM55U as SOC-uC USBDC1
    participant SOC as SoC HW
    participant MCU_FW as MCU ROM
    participant DMA as Caliptra DMA
    participant CP_FW as Caliptra FW
    participant CM55_FW as SOC-uC FW

    
    Note over EVH,MCU_FW: Hub Enumeration

    MCU_FW->>SOC: Initialize USB clock & PHY
    MCU_FW->>EVH: Initialize HUB_FF and set HUB_EN & HUB_DCON control bits.
    EVH-->>Host: Enable DP+ pull-up
    Host->>EVH: Detect USB attach
    Host->>EVH: Chirp sequence
    Host->>EVH: Enumerate Hub

    EVH-->>Host: Hub Enumerated<br/>Port0=Disconnected<br/>Port1=Disconnected

    Note over EVH: No downstream devices<br/>are currently exposed
    

    Note over MCUU,MCU_FW: MCU brings up Device 0

    MCU_FW->>MCUU: USBDC initialize
    MCUU->>EVH: USBDC0 connected

    EVH--)Host: Port0 Status Change
    Host->>EVH: Get Port0 Status
    EVH-->>Host: Port0 Connected

    Host->>MCUU: Enumerate Device
    MCUU-->>Host: Device Enumerated

    Note over MCUU: USBDC0 now operational<br/>and visible on USB

    Host->>MCUU: OCP Recovery commands on EP0
    MCUU-->>Host: Hardware Recovery responses
    MCUU-->>DMA: Published batch available
    CP_FW->>DMA: Check selected payload status and drain batch
    DMA->>MCUU: Read FIFO data
    CP_FW->>DMA: Use DMA to publish Recovery status
    DMA->>MCUU: Write Recovery status

    Note over CM55U,CM55_FW: SoC-uC boots to runtime FW

    CM55_FW->>CM55U: USBDC initialize
    CM55U->>EVH: Device Ready

    EVH--)Host: Port1 Status Change
    Host->>EVH: Get Port1 Status
    EVH-->>Host: Port1 Connected

    Host->>CM55U: Enumerate Device
    CM55U-->>Host: Device Enumerated

    Note over CM55U: USBDC1 now operational<br/>and visible on USB

    Note over Host,CM55_FW: Final State
    Note over CM55_FW: SoC-uC FW can implement composite USB device<br/>with multiple interfaces and endpoints
    EVH--)Host: Hub Operational<br/>Port0 Enumerated<br/>Port1 Enumerated
```
--------------------
##### 2.4.1.1 HUB Enumeration

```mermaid
sequenceDiagram
    title HUB Enumeration Sequence

    actor Host as BMC USB Host
    participant EVH as EVH Hub FSM
    participant HUB_FF as HUB memory
    participant MCU_FW as MCU ROM
      
    MCU_FW->>HUB_FF: Initialize HUB descriptors & setup-match region
    MCU_FW->>EVH: Set HUB_EN and HUB_DCON

    Note over Host,EVH: Hub Enumeration
    Host->>EVH: SOF tokens to initialize
    Host->>EVH: Addr 0 GET_DESC DEVICE_type
    EVH<<->>HUB_FF: Find SETUP-match record
    EVH<<->>HUB_FF: Read descriptor
    EVH-->>Host: Return descriptor & ACK
    Host->>EVH: Chirp sequence
    Host->>EVH: SOF tokens to initialize
    Host->>EVH: Addr 0 SET_ADDR hub_addr
    EVH<<->>HUB_FF: Find SETUP-match record
    EVH->>EVH: Return Standard response
    EVH-->>Host: ACK
    Host->>EVH: Addr 0 GET_DESC DEVICE_type
    EVH<<->>HUB_FF: Find SETUP-match record
    EVH<<->>HUB_FF: Read descriptor
    EVH-->>Host: Return descriptor & ACK
    Host->>EVH: Addr hub_addr GET_DESC DEVICE_type
    EVH<<->>HUB_FF: Find SETUP-match record
    EVH<<->>HUB_FF: Read descriptor
    EVH-->>Host: Return descriptor & ACK
    Host->>EVH: Addr hub_addr GET_DESC config_type
    EVH<<->>HUB_FF: Find SETUP-match record
    EVH<<->>HUB_FF: Read descriptor
    EVH-->>Host: Return descriptor & ACK
    Host->>EVH: Addr hub_addr GET_DESC config_type full
    EVH<<->>HUB_FF: Find SETUP-match record
    EVH<<->>HUB_FF: Read descriptor
    EVH-->>Host: Return descriptor & ACK
    Host->>EVH: Addr hub_addr GET_STR_DESC
    EVH<<->>HUB_FF: Find SETUP-match record
    EVH<<->>HUB_FF: Read descriptor
    EVH-->>Host: Return descriptor & ACK
    Host->>EVH: Addr hub_addr SET_CONFIG cfg_id
    EVH<<->>HUB_FF: Find SETUP-match record
    EVH->>EVH: Return Standard response
    EVH-->>Host: ACK

```

#### 2.4.2 SoC-uC Reset and Re-enumeration
This use case describes the behavior when the SoC-uC subsystem experiences an independent reset due to hitless update or system recovery scenario.

The SoC-uC owned USBDC1 becomes temporarily unavailable. The Embedded Virtual USB Hub (EVH) shall report the corresponding downstream port disconnect to the BMC USB Host. Once the SoC-uC subsystem reboots and reinitializes USBDC1, the EVH shall report a new Port1 connection event, causing the host to perform device re-enumeration.
The Caliptra MCU device attached to Port0 remains operational throughout this sequence.

This mechanism provides:

* Isolation between MCU and SoC-uC USB functions.
* Independent recovery of the SoC-uC subsystem.
* Standard USB hub behavior visible to the host.
* Host-driven re-enumeration after subsystem recovery.
* No reset or disruption of the EVH or Port0 device.

```mermaid
sequenceDiagram
    title SoC-uC USBDC Re-enumeration Sequence

    actor Host as BMC USB Host
    participant EVH as Embedded Virtual USB Hub
    participant CM55U as SOC-uC USBDC
    participant soc as SoC HW
    participant MCU_FW as MCU Runtime
    participant CM55_FW as SOC-uC FW


    Note over Host,CM55_FW: Hitless update of SoC-uC
    Host ->> MCU_FW : Request SoC-uC hitless update through platform coordination
    Note over Host,MCU_FW: DEV0 OCP Recovery commands are serviced by hardware
    MCU_FW ->> CM55_FW : Reset_Req
    CM55_FW ->> CM55U : Clear DCON
    CM55U ->> EVH : Device disconnected
    CM55_FW -->>MCU_FW : Reset_ACK
    MCU_FW ->> soc : Reset SoC-uC for update

    EVH --) Host : Port1 Status Change
    Host ->> EVH : Get Port1 Status
    EVH -->> Host : Port1 dis-connected

    note over soc,CM55_FW: SoC-uC boots boot the updated runtime FW.

    soc ->> CM55_FW : Boot updated FW
    CM55_FW ->> CM55U : USBDC re-initialize ECL & set DCON
    CM55U ->> EVH : Device Ready

    EVH --) Host : Port1 Status Change
    Host ->> EVH : Get Port1 Status
    EVH -->> Host : Port1 Connected

    Host ->> CM55U : Enumerate Device
    CM55U -->> Host : Device Enumerated

    note over CM55U,CM55_FW: USBDC1 now operational and visible on USB.

```

#### 2.4.3 Common Cold-Boot Sequence

```text
Keep HUB_DCON, USBDC0.DCON, and USBDC1.DCON cleared
    -> enable clocks and release resets in integration-defined order
    -> initialize and validate HUB FF
    -> set HUB_EN
    -> initialize USBDC0 registers, EP list, buffers, and Recovery descriptors
    -> initialize USBDC1 only if its owner and memory are ready
    -> set HUB_DCON after VBUS is valid
    -> set USBDC0.DCON and USBDC0.DEV_EN together
    -> set USBDC1.DCON only when SoC firmware is ready
    -> allow host enumeration
```

## 3. Hub Control 
### 3.1 HUB Registers

Hub registers are in the Hub aperture of the Combo AXI interface. Offsets are relative to the start of the Hub aperture. See the Combo Control AXI Interface section of [USB2_uArch_Description.md](USB2_uArch_Description.md#combo-control-axi-interface).
| Offset | Register Name | Access | Description |
|--------|---------------|--------|-------------|
| 0x30 | HUB Control Register | RW | Contains bitfields which control HUB behavior. |
| 0x34 | HUB LPM Register | RW | Contains status flags for controlling LPM L1 state of the hub. L1 is not supported (section 1). |
| 0x3C | UTMI+/ULPI PHY debug Register | RW | Contains control flag to select the PHY mode and access PHY registers. |

#### 3.1.1 HUB Control register bitfields
| Bit | Field | Access | Reset | Description |
|---:|---|---|---|---|
| 0 | `HUB_EN` | RW | 0 | `0`: hub disabled and bypassed; Device 0 interfaces directly to the upstream UTMI path. <br>`1`: hub enabled in the USB tree. |
| 9 | `PLL_ON` | RW | 0 | `0`: USB PHY clock can be turned off if hub is in suspend or disconnect mode. <br>`1`: USB PHY clock remains on. |
| 10 | `FORCE_VBUS` | RW | 0 | `0`: hub will enable pull-up resistor to connect when VBUS is detected and HUB_DCON is set. <br>`1`: hub will enable pull-up resistor to connect when HUB_DCON is set. |
| 11 | `LPM_SUP` | RW | 1 | Firmware MUST clear this bit (3.1.4, rule 8). <br>`0`: LPM L1 not supported. For a valid addressed LPM transaction, hardware returns STALL unless the preceding NYET condition applies (`BESL_SW` exceeds the received BESL/HIRD value, or the internal LPM NYET request is asserted). <br>`1`: LPM L1 support enabled; the response still depends on the remaining NYET and link-state acceptance conditions. |
| 16 | `HUB_DCON` | RW | 0 | `0`: disconnect the hub; when `HUB_EN = 1`, both embedded devices are also disconnected from the host-visible topology. <br>`1`: connect the hub when VBUS is detected. |
| 18 | `SELF_POWERED` | RW | 0 | `0`: hub reports bus powered only if the `USB_self_powered` input is also low. <br>`1`: hub reports self powered. <br>The effective power status is this bit OR the synchronized `USB_self_powered` input. |
| 21 | `PFSC` | RW | 0 | `0`: Port supports HS and FS. Speed will be negotiated during USB Reset sequence. <br>`1`: Port Force Full-speed. The hub will indicate that it can support only FS mode during USB bus reset |
| 23 - 22 | `Speed` | RO | 0 | `01`: Hub operates in full-speed mode <br>`10`: Hub operates in high-speed mode. |
| 28 | `VbusDebounced` | RO | 0 | `0`: VBUS is not detected. <br>`1`: VBUS is detected. |
| Other | Reserved | RW | 0 | Reads as zero. Firmware MUST preserve reserved bits as zero. |

#### 3.1.2 HUB Link Power Management bitfields
| Bit | Field | Access | Reset | Description |
|---:|---|---|---|---|
| 3 - 0 | `BESL_HW` | RO | 0 | BESL value from the last LPM token accepted with ACK (L1 entry). Tokens answered with NYET or STALL do not update this field. |
| 7 - 4 | `BESL_SW` | RW | 0 | Time required by the USB hub subsystem to come out of LPM initiated suspend after receiving the host initiated LPM resume. |
| Other | Reserved | RW | 0 | Reads as zero. Firmware MUST preserve reserved bits as zero. |

Note: L1 is not supported (section 1). If `LPM_SUP = 1`, the hub does not NYET an LPM token because hub or port status-change data is pending. It ACKs and enters L1 with the change unread. This is intentional: implementing that NYET would make the hub fail the USBCV Chapter 9 hub compliance test. See <https://github.com/chipsalliance/usb2/issues/163>.

#### 3.1.3 UTMI+/ULPI PHY debug register bitfields
| Bit | Field | Access | Reset | Description |
|---:|---|---|---|---|
| 7 - 0 | `PHY_ADDR` | RW | 0 | UTMI+ mode : Bits 3:0 are used to control VControl signal on Vendor Interface of UTMI+; ULPI mode : Bits 7:0 are used as the address when doing a register access over the ULPI interface. |
| 15 - 8 | `PHY_WDATA` | RW | 0 | UTMI+ mode : Reserved. This field is not used. ULPI mode : This field is used for the write data when writing a value to a ULPI PHY register |
| 23 - 16 | `PHY_RDATA` | RW | 0 | UTMI+ mode : Bits 7:0 contains the value returned by the VStatus signal on Vendor Interface of UTMI+. ULPI mode : Bits 7:0 are used for the read data when reading a value to a ULPI PHY register. |
| 24 | `PHY_RW` | RW | 0 | UTMI+ mode : Reserved. This field is not used. ULPI mode : This bit indicates if a read or write operation must be done. `0` : Read operation; `1` : Write operation.  |
| 25 | `PHY_ACCESS` | RW | 0 | Software writes this bit to one to start a read or write operation. HW clears the bit when the operation is finished. SW is not allowed to clear the bit.  |
| 31 | `PHY_MODE` | RW | 0 | This bit indicates if the interface between the controller is UTMI+ or ULPI. `0` : UTMI+; `1` : ULPI. Static configuration; see 3.1.4. |
| Other | Reserved | RW | 0 | Reads as zero. Firmware MUST preserve reserved bits as zero. |

#### 3.1.4 Hub register programming rules

1. Firmware MUST clear `HUB_DCON` before changing `HUB_EN`.
2. Firmware MUST program and validate the complete HUB memory image before setting `HUB_EN`.
3. Firmware MUST NOT modify hub descriptor/SETUP-match storage or `ptrSetupTable` while `HUB_EN = 1`; the HUB Control, HUB LPM, and PHY debug registers remain available for their documented control operations.
4. In hub mode, firmware MUST set `HUB_DCON` only after the hub register state and HUB memory contents are valid.
5. Firmware MUST configure each device-controller instance and its EP-list RAM before setting that instance's `DCON` bit.
6. Clearing `HUB_DCON` disconnects the complete compound device. It MUST NOT be used for a Device 1-only reset or hitless update when Device 0 must remain available.
7. `PHY_MODE` is a static configuration. Firmware MUST program it once after reset, before it sets `HUB_DCON`, and MUST NOT change it after that.
8. Firmware MUST clear `LPM_SUP` before it sets `HUB_DCON`. The reset value of `LPM_SUP` is `1`. If `USB_EnableHub` is high, firmware cannot change the HUB FF descriptors, and the hub advertises L1. To advertise no L1, `USB_EnableHub` MUST be low; see [Hub and Device Configuration Interface](USB2_uArch_Description.md#hub-and-device-configuration-interface).

### 3.2 HUB Descriptor Programming Model

HUB FF is a dedicated memory region used to store USB hub configuration and descriptor data used by the RTL lookup logic. While the hub configuration is largely static in nature, storing it in FF rather than implementing it as fixed hardware registers provides flexibility for firmware to program or update the configuration prior to USB enumeration. This design choice enables late binding of hub attributes and descriptors without requiring RTL changes, while maintaining a fixed operational configuration during normal runtime.

#### 3.2.1 Capacity and access window

The HUB FF size is set by the `C_HUB_FIFO_SIZE` parameter in 32-bit words; the default is 196 words (784 bytes). See [Combo Control AXI Interface](USB2_uArch_Description.md#combo-control-axi-interface) for the supported range. The HUB FF is mapped starting from hub register offset `0x000`. The reset values are pre-defined and guaranteed that the USB hub can pass USB compliance tests with these values.

Firmware MUST observe the following rules:

1. HUB FF MUST be programmed before `HUB_EN` is set to `1`.
2. Hub descriptor and SETUP-match words MUST be treated as immutable while `HUB_EN = 1`; the HUB Control, HUB LPM, and PHY debug registers remain available for their documented control operations.
3. The complete HUB FF image SHOULD be built in ordinary memory, validated, and then copied into HUB FF while the hub is disabled.
4. Firmware SHOULD read back the programmed words before enabling the hub.
5. The hub controller supports descriptors with a maximum length of 64 bytes. Each hub descriptor response (`DataPhase_Length`) MUST be 63 bytes or shorter; see [Descriptor Data Read](USB2_uArch_Description.md#descriptor-data-read).
6. The first descriptor stored in HUB FF is limited to 48 bytes. Storing the hub Device Descriptor first is recommended.
7. The number of descriptors and request-match entries is configurable within the HUB FF size. Note, software can include multiple 64-byte descriptor data structures in memory. The value programmed into the `ptrSetupTable` field determines the boundary between the descriptor array and the SETUP-match entry array. Descriptors are located before this address, while the SETUP-match entries begin at this address.

> The offsets in the remainder of this section are HUB FF-local offsets.

#### 3.2.2 Logical organization

HUB FF contains three logical regions:

1. **Descriptor/response data region**: This region is divided in to 64 byte records. Each record can contain a descriptor or response data byte sequences returned during control-read transfers.
2. **SETUP-match region**: This region is divided in to 16 byte entries. HUB FSM uses these fixed-format entries to match requests and select a response or internal hub operation.

Below table shows the recommended HUB FF layout:
| Byte Offset  | Length in bytes | Fieldname    | Description                                            |
|---------|--------|--------------|--------------------------------------------------------|
| 0x0000  | 48     | `Descriptor0`  | Contains first descriptor padded to 48 bytes. Recommended to place **Device descriptor** of the HUB. |
| 0x0030  |  4     | `HUB Control register`| This contains the Hub Control register values. Must not be used for anything else |
| 0x0034  |  4     | `HUB LPM Register`| This contains the Hub LPM register values. Must not be used for anything else |
| 0x0038  |  4     | `ptrSetupTable`| Pointer to the first SETUP-match entry. |
| 0x003C  |  4     | `UTMI+/ULPI PHY debug Register`| This contains the Hub UTMI+/ULPI PHY debug register. Must not be used for anything else |
| 0x0040  | 64     | `Descriptor1`  | Contains second descriptor padded to 64 bytes. <br>Recommended to place **Configuration descriptor** containing *interface* and *endpoint* descriptors. |
| 0x0080  | 64     | `Descriptor2`  | Contains third descriptor padded to 64 bytes. <br>Recommended to place **HUB class descriptor**.|
| 0x00C0  | 64     | `Descriptor3`  | Contains fourth descriptor padded to 64 bytes. <br>Recommended to place **Device Qualifier descriptor**.|
| 0x0100  | 64     | `Descriptor4`  | Contains fifth descriptor padded to 64 bytes. <br>Recommended to place **Other Speed Configuration descriptor**.|
| 0x0140  | 64     | `Descriptor5`  | Contains sixt descriptor padded to 64 bytes. <br>Recommended to place **BOS descriptor**.|
| 0x0180  | 16     | SETUP-match 0| Contains first SETUP-match record. <br>Recommended to place **GetDeviceDescriptor**.|
| 0x0190  | 16     | SETUP-match 1| Contains second SETUP-match record. <br>Recommended to place **GetConfigurationDescriptor**.|
| 0x01A0  | 16     | SETUP-match 2| Contains third SETUP-match record. <br>Recommended to place **SetAddress**.|
| 0x01B0  | 16     | SETUP-match 3| Contains fourth SETUP-match record. <br>Recommended to place **SetConfiguration**.|
| 0x01C0  | 16     | SETUP-match 4| Contains fifth SETUP-match record. <br>Recommended to place **SetDeviceFeature**.|
| 0x01D0  | 16     | SETUP-match 5| Contains sixth SETUP-match record. <br>Recommended to place **SetEndpointFeature**.|
| 0x01E0  | 16     | SETUP-match 6| Contains seventh SETUP-match record. <br>Recommended to place **SetInterface**.|
| 0x01F0  | 16     | SETUP-match 7| Contains eight SETUP-match record. <br>Recommended to place **GetConfiguration**.|
| 0x0200  | 16     | SETUP-match 8| Contains nineth SETUP-match record. <br>Recommended to place **GetInterface**.|
| 0x0210  | 16     | SETUP-match 9| Contains tenth SETUP-match record. <br>Recommended to place **GetDeviceStatus**.|
| 0x0220  | 16     | SETUP-match 10| Contains eleventh SETUP-match record. <br>Recommended to place **GetInterfaceStatus**.|
| 0x0230  | 16     | SETUP-match 11| Contains twelfth SETUP-match record. <br>Recommended to place **GetEndpointStatus**.|
| 0x0240  | 16     | SETUP-match 12| Contains tenth SETUP-match record. <br>Recommended to place **ClearDeviceFeature**.|
| 0x0250  | 16     | SETUP-match 13| Contains eleventh SETUP-match record. <br>Recommended to place **ClearEndpointFeature**.|
| 0x0260  | 16     | SETUP-match 14| Contains twelfth SETUP-match record. <br>Recommended to place **GetHubDescriptor**.|
| 0x0270  | 16     | SETUP-match 15| Contains eleventh SETUP-match record. <br>Recommended to place **GetHubStatus**.|
| 0x0280  | 16     | SETUP-match 16| Contains twelfth SETUP-match record. <br>Recommended to place **GetHubPortStatus**.|
| 0x0290  | 16     | SETUP-match 17| Contains tenth SETUP-match record. <br>Recommended to place **ClearHubFeature**.|
| 0x02A0  | 16     | SETUP-match 18| Contains eleventh SETUP-match record. <br>Recommended to place **ClearHubPortFeature**.|
| 0x02B0  | 16     | SETUP-match 19| Contains twelfth SETUP-match record. <br>Recommended to place **SetHubFeature**.|
| 0x02C0  | 16     | SETUP-match 20| Contains eleventh SETUP-match record. <br>Recommended to place **SetHubPortFeature**.|
| 0x02D0  | 16     | SETUP-match 21| Contains twelfth SETUP-match record. <br>Recommended to place **GetDeviceQualifierDescriptor**.|
| 0x02E0  | 16     | SETUP-match 22| Contains tenth SETUP-match record. <br>Recommended to place **GetOtherSpeedConfigurationDescriptor**.|
| 0x02F0  | 16     | SETUP-match 23| Contains eleventh SETUP-match record. <br>Recommended to place **GetBOSDescriptor**.|
| 0x0300  | 16     | SETUP-match 24| Contains twelfth SETUP-match record. <br>Recommended to place **SetandTestHubPortFeature**.|

#### 3.2.3 Descriptor region 

1. Descriptor and fixed response data MUST be stored before their associated request-match entries are activated. 
    - The design supports HUB descriptors with a maximum length of 64 bytes. The maximum size of the first descriptor stored in the USB HUB FF is limited to be 48 bytes. 
    - It is recommended (but not required) that the descriptor stored in the first location is the DeviceDescriptor of the hub.
    - The number of descriptors and requests that can be stored in the USB HUB FF is configurable.

2. HUB FF local byte offset `0x0038` MUST contain the 12-bit DWORD address of the first SETUP-match entry (`0x60` for the recommended byte offset `0x0180`).
3. The first SETUP-match entry MUST begin directly at that address; no additional link word is stored there.
4. Every descriptor selected by a SETUP-match entry MUST fit completely within HUB FF.
5. Firmware MUST ensure that descriptor-response lengths do not exceed the stored object or the 64-byte descriptor limit.

#### 3.2.4 SETUP-match region

When endpoint zero receives a SETUP packet, the hub FSM searches the programmed match entries in order. An entry matches only when all of the following are true:

```text
received.bmRequestType == entry.bmRequestType
received.bRequest      == entry.bRequest
(received.wValue & entry.wValue_mask) == entry.wValue
(received.wIndex & entry.wIndex_mask) == entry.wIndex
```

If an entry does not match, the FSM advances to the next entry. The final entry in the table MUST set `L = 1` to terminate the search.

Firmware MUST:

- provide an explicit final entry with `L = 1`;
- prevent the search chain from pointing outside HUB FF;
- ensure masks do not accidentally match unsupported requests; and
- order more-specific entries before broader masked entries when overlap is possible.

#### 3.2.5 SETUP-match entry fields

Each request-match entry contains 16 bytes:

| Byte Offset  | Length in bits | Field | Description |
|--------------|----------------|-------|-------------------------|
| 0x00  | 8  | `bmRequestType` | Exact value to compare against the received SETUP packet. |
| 0x01  | 8  | `bRequest` | Exact value to compare against the received SETUP packet. |
| 0x02  | 16 | `wValue` | Expected masked value. |
| 0x04  | 8  | `Request` | <table><tr><th>Bits</th><th>Field</th><th>Description</th></tr><tr><td>6:0</td><td>`Request`</td><td>Encoded operation performed by the hub FSM.</td></tr><tr><td>7</td><td>`L`</td><td>Set on the final match entry.</td></tr></table> |
| 0x05  | 8  | `DataPhase_Buffer` | Selects descriptor data, standard-request handling, or hub-class handling. |
| 0x06  | 16  | `wValue_mask` | Mask applied to received `wValue`. |
| 0x08  | 16  | `wIndex` | Expected masked value. |
| 0x0A  | 16  | `DataPhase_Length` | Number of bytes returned during the control-transfer data phase. |
| 0x0C  | 16  | `wIndex_mask` | Mask applied to received `wIndex`. |
| 0x0E  | 16  | `Reserved` | Reserved. |

##### 3.2.5.1 Request field encodings

| `bRequest` | Encoding | Required hub behavior |
|---|---:|---|
| GetDescriptor / descriptor-only response | `0x00` | Return programmed response data; no additional state action. |
| SetAddress | `0x01` | Update the hub address after successful request completion. |
| SetConfiguration | `0x02` | Set hub configuration to `0` or `1`. |
| SetDeviceFeature | `0x03` | Set supported hub-device feature, including Remote Wake or PHY Test Mode as applicable. |
| SetEndpointFeature | `0x04` | Halt the selected hub endpoint. |
| GetConfiguration | `0x05` | Return the active configuration value. |
| GetInterface | `0x06` | Return interface value `0`; the hub implements one interface. |
| GetDeviceStatus | `0x07` | Return Remote Wake and Self-Powered status. |
| GetInterfaceStatus | `0x08` | Return `0x00`. |
| GetEndpointStatus | `0x09` | Return hub endpoint-halt status. |
| ClearDeviceFeature | `0x0A` | Clear Remote Wake. |
| ClearEndpointFeature | `0x0B` | Clear endpoint halt. |
| ClearHubFeature, class | `0x40` | Clear a hub feature. |
| SetHubFeature, class | `0x41` | Set a hub feature. |
| GetHubStatus, class | `0x42` | Return hub status. |
| SetandTestHubPortFeature, class | `0x43` | Return LPM L1 status. L1 is not supported (section 1). |
| ClearPortFeature, class | `0x44` | Clear a downstream-port feature. |
| SetPortFeature, class | `0x45` | Set a downstream-port feature. |
| GetPortStatus, class | `0x46` | Return downstream-port status. |

Note: Program `0x40`-`0x42` only in hub-recipient entries and `0x44`-`0x46` only in port-recipient entries; any other combination returns unspecified status and does not update port state. Port requests to port `0`, to a port above `bNbrPorts`, or with an unsupported feature selector are STALLed. For ClearPortFeature(`PORT_L1`), `wIndex[7:4]` carries the HIRD (LPM ECN Table 4-8), so the entry's `wIndex_mask` MUST NOT mask those bits.

Note: L1 is not supported (section 1). SetandTestHubPortFeature(PORT_L1) is STALLed only for an invalid port number or feature selector; `wLength` is not checked. LPM ECN 4.10.3 requires a STALL when `wLength` is not 1. With `wLength = 0`, the port enters L1 and no completion code is returned. This is intentional: USB 2.0 section 9.3.5 defines `wLength = 0` as a request with no data stage. See <https://github.com/chipsalliance/usb2/issues/162>.

Firmware MUST program only operations supported by the implemented hub FSM and the advertised hub descriptors.

##### 3.2.5.2 DataPhase_Buffer encoding

`DataPhase_Buffer` selects the block that services the matched request. There are 3 servicers:

|Servicer | Encoding | Meaning |
|---------|----------|---------|
| HUB_FF descriptor region | Bit 7 = `1` | Return descriptor/response data from HUB_FF. |
|                           | Bits `[6:0]`| Selects the descriptor data buffer: <br>`0` selects `Descriptor0`,<br>`2` selects `Descriptor2`, and so on. |
| HUB_FSM Standard resp buffer| Bits `[7:6]` = `00` | Return dynamic response data generated by the RTL EP0 standard request handler. |
|                             | Bits `[5:0]` | MUST be zero. |
| HUB_FSM Class resp buffer| Bits `[7:6]` = `01` | Return dynamic response data generated by the RTL hub/class request handler|
|                             | Bits `[5:0]` | MUST be zero. |

`DataPhase_Length` MUST contain the number of bytes returned in the data phase. For no-data requests it MUST be zero.

#### 3.2.6 Required hub descriptors

The HUB FF image for the two-port compound device SHOULD provide the descriptors required by the selected operating speed and advertised capability, including:

- Device Descriptor;
- Configuration Descriptor, including the hub interface and interrupt IN endpoint;
- Hub Descriptor identifying two embedded downstream ports;
- Device Qualifier Descriptor, when applicable; and
- Other-Speed Configuration Descriptor, when applicable.

The Hub Descriptor MUST remain consistent with the hardware topology. In particular, it must advertise two downstream ports and mark the embedded devices as non-removable when that is the implemented configuration.

The hub image SHOULD NOT advertise per-port power switching (`wHubCharacteristics[1:0] = 01b`). See [Hub Class State-Changing Requests](USB2_uArch_Description.md#hub-class-state-changing-requests).

The default HUB FF BOS descriptor sets USB 2.0 Extension `bmAttributes` to `00000006h`. Firmware MUST change it to `00000000h` (section 1).

#### 3.2.7 HUB FF construction and enable sequence

Firmware SHALL use the following sequence:

```text
1. Clear HUB_DCON.
2. Clear HUB_EN.
3. Build the descriptor and fixed-response byte arrays.
4. Place descriptor data in HUB FF within size and boundary limits.
5. Program HUB FF[0x0038] with the pointer to the location after descriptor data.
6. Program all SETUP-match entries, masks, operation codes, response selectors, and lengths.
7. Set L = 1 in the final entry.
8. Validate that all pointers, selected buffers, lengths, and entries are within the size of HUB FF (i.e. 784 bytes using the default configuration).
9. Read back and compare the descriptor/SETUP-match words and writable control fields, masking out hardware-updated fields such as Speed, VbusDebounced, BESL_HW, and PHY completion/read-data fields.
10. Set HUB_EN = 1 with LPM_SUP = 0.
11. Set HUB_DCON = 1 after VBUS and the remaining integration prerequisites are valid.
```

If validation or readback fails, firmware MUST leave `HUB_EN = 0` and `HUB_DCON = 0` and report a boot error.

#### 3.2.8 Updating HUB FF after enable

To update descriptors or request patterns after the hub has been enabled, firmware MUST:

```text
1. Disconnect Device 0 and Device 1, or otherwise quiesce them as required by system policy.
2. Clear HUB_DCON.
3. Clear HUB_EN.
4. Confirm that the hub is inactive.
5. Program and validate the replacement  image.
6. Set HUB_EN with LPM_SUP = 0.
7. Set HUB_DCON.
8. Reconnect each ready downstream device by setting its DCON bit (for Device 0, together with DEV_EN; see 4.1).
```

This operation causes host-visible disconnection and re-enumeration of the hub topology and SHOULD therefore be restricted to boot, explicit recovery, or controlled update flows.

## 4. USBDC Device Controller Programming Model

USBDC0 and USBDC1 each expose an independent device register bank and dedicated memory containing the endpoint command/status list and endpoint data buffers.

### 4.1 USBDC Registers Overview

This section gives an overview of the register set used to control the hardware functionalities of the USB Device Controller. All register addresses listed below are offsets. The base address of this IP block is system-dependent and must be defined by the integrator.

| Offset | Register Name | Access | Description |
|--------|---------------|--------|-------------|
| 0x00 | USB Device Command/Status Register | RW(C) | Contains all fields used to control USB device behavior. |
| 0x04 | USB Info Register | RO; `ERR_CODE` RW | Contains the frame number of the last received SOF, Chip ID, and error code. |
| 0x08 | USB Endpoint List Start Address | RW | Contains the start address of the Endpoint List stored in memory. |
| 0x0C | USB Data Buffer Start Address | RW | Contains the start address of the endpoint data buffers in memory. |
| 0x10 | LPM | RW | Contains fields for Link Power Management support. L1 is not supported (section 1). |
| 0x14 | USB EP Skip | RW | Used to indicate to hardware that the corresponding endpoint must be deactivated (Active bit cleared). A write loads every SKIP bit; it is not write-1-to-set. Hardware clears a bit when that endpoint's skip completes. |
| 0x18 | USB EP Buffer In Use | RW | Used for double buffering. Indicates which buffer is currently in use for each endpoint. |
| 0x1C | USB EP Buffer Config | RW | Indicates whether each endpoint uses single buffering or double buffering. |
| 0x20 | USB Interrupt Status Register | RWC | Contains interrupt status bits for the various USB interrupts. |
| 0x24 | USB Interrupt Enable Register | RW | Contains interrupt enable bits. If enabled and the corresponding interrupt status bit is set, a hardware interrupt is generated. |
| 0x28 | USB Set Interrupt Status Register | RW | Writing a 1 sets the corresponding interrupt status bit. Reading returns the same value as the USB Interrupt Status Register. |
| 0x2C | USB Interrupt Routing Register | RW | Selects whether each interrupt is routed to IRQ or FIQ. |
| 0x30 | USB Configuration | RO | Contains configuration values defined in Section 5. |
| 0x34 | USB EP Toggle | RO | Debug register indicating the current data toggle value for each endpoint. |
| 0x38 | Reserved | RO | Reserved. |
| 0x3C | Reserved | RO | Reserved. |

### 4.1 Per-device initialization

For each device instance, the owning firmware MUST:

1. Clear `DCON`, `DEV_EN`, and `LPM_SUP` (bit 11 of the USB Device Command/Status Register), and keep the device disconnected.
2. Mask interrupts and clear pending status.
3. Program the Endpoint Command/Status List Start register to the instance's dedicated EP-list RAM.
4. Initialize endpoint-zero OUT, SETUP storage, and endpoint-zero IN entries.
5. Initialize all generic endpoint entries and their data-buffer address offsets.
6. Set unused endpoints to Disabled.
7. Initialize buffer ownership, byte counts, active state, stall state, and toggle state.
8. Enable the required interrupts.
9. Set `DCON` and `DEV_EN` only after the complete register, EP-list, and buffer state is valid.

For USBD0, firmware MUST set `DCON` and `DEV_EN` together and clear them together, in the same write to the USB Device Command/Status Register. Firmware MUST NOT have `DCON = 1` while `DEV_EN = 0`.

If Device 0 is attached while Device 1 firmware is available, firmware MUST NOT repeat this initialization for Device 0 (see [7.1](#71-device-0-attachment-and-address-continuity)).

For Device 0 Streaming Boot, the MCU MUST also complete the descriptor and Recovery
initialization in [OCP Recovery Programming](#ocp-recovery-programming) before
connection.

### 4.2 Endpoint Control List (ECL)

The endpoint control list contains fixed-order entries beginning with EP0 OUT, SETUP storage, and EP0 IN, followed by OUT and IN entries for generic endpoints. Generic endpoints may use single or double buffering according to the IP configuration.

Firmware MUST obey the endpoint-entry ownership rules:

- It may set `Active` to `1`; hardware clears it when the buffer completes, a short packet is received, `NBytes` reaches zero, or a skip operation completes.
- Firmware MUST NOT modify a command/status word while its `Active` bit is `1`.
- Firmware may modify `Disabled` or `Stall` only while `Active = 0`.
- To deactivate an active buffer, firmware MUST set the endpoint bit in `EPSKIP` with a read-modify-write. This keeps other pending skip bits set. Firmware must not modify the endpoint word until hardware clears the bit. See [`usb_reg_if_1/2`](USB2_uArch_Description.md#usb_reg_if_12---dev0dev1-usb-register-controllers). 
   - Firmware MUST NOT have more than one EPSKIP writer at a time. Either keep at most one skip request outstanding per device, or write the full set of endpoints that still need a skip; a write with a zero cancels a pending skip on that endpoint.
- Buffer address and `NBytes` fields MUST remain within the device instance's assigned RAM region.

The Endpoint Command/Status List start register points to the start of the list containing all endpoint information in memory. Endpoint ordering is fixed.

#### 4.2.1 Endpoint Control List Layout

| Offset | Endpoint Entry |
|-----:|----------------|
| 0x00 | EP0 OUT Buffer descriptor.|
| 0x04 | SETUP Buffer descriptor. |
| 0x08 | EP0 IN Buffer descriptor |
| 0x0C | RESERVED |
| 0x10 | EP1 OUT Buffer 0 - Generic Buffer descriptor |
| 0x14 | EP1 OUT Buffer 1 - Generic Buffer descriptor |
| 0x18 | EP1 IN Buffer 0 - Generic Buffer descriptor |
| 0x1C | EP1 IN Buffer 1 - Generic Buffer descriptor |
| 0x20 | EP2 OUT Buffer 0 - Generic Buffer descriptor |
| 0x24 | EP2 OUT Buffer 1 - Generic Buffer descriptor |
| 0x28 | EP2 IN Buffer 0 - Generic Buffer descriptor |
| 0x2C | EP2 IN Buffer 1 - Generic Buffer descriptor |
| ... | Repeated for EP3 through EP13 |
| 0xE0 | EP14 OUT Buffer 0 - Generic Buffer descriptor  |
| 0xE4 | EP14 OUT Buffer 1 - Generic Buffer descriptor  |
| 0xE8 | EP14 IN Buffer 0 - Generic Buffer descriptor  |
| 0xEC | EP14 IN Buffer 1 - Generic Buffer descriptor  |
| 0xF0 | EP15 OUT Buffer 0 - Generic Buffer descriptor  |
| 0xF4 | EP15 OUT Buffer 1 - Generic Buffer descriptor  |
| 0xF8 | EP15 IN Buffer 0 - Generic Buffer descriptor  |
| 0xFC | EP15 IN Buffer 1 - Generic Buffer descriptor  |

#### 4.2.2 EP0 Buffer Descriptors

EP0 OUT Buffer Descriptor
| Bits | Field | Description      |
|------|-------|------------------|
|10:0 | addr_offset | EP0 OUT Buffer Address Offset.|
|25:11| length |EP0 OUT Buffer NBytes.|
|26   | R | Reserved |
|27   | R | Reserved |
|28   | TR | Toggle reset When software sets this bit to one, the HW will reset the toggle value to 0b. <br>For the control endpoint 0, this is not needed to be used because the hardware resets the endpoint toggle to one for both directions when a setup token is received.|
|29   | S | Stall. <br>0: The selected endpoint is not stalled. <br>1: The selected endpoint is stalled.<br>The active bit has always higher priority than the Stall bit. This means that a Stall handshake is only sent when the active bit is 0 and the stall bit is one. Software can only modify this bit when the active bit is 0. |
|30   | R | Reserved |
|31   | A | Active. The buffer is enabled. HW can use the buffer to store received OUT data or to transmit data on the IN endpoint. Software can only set this bit to 1. As long as this bit is set to one, software is not allowed to update any of the values in this 32-bit word. In case software wants to deactivate the buffer, it must set the corresponding “skip” bit in the USB endpoint skip register (section 4.2). Hardware can only write this bit to 0. It will do this when it receives a short packet or when the NBytes field transitions to 0 or when software has written a one to the “skip” bit. If hardware receives a token for an endpoint that is not active, it will return the following handshake or data: <br>- Non-isochronous endpoint: NAK handshake is sent. <br>- Isochronous IN endpoint: no data packet is sent, also when `S = 1`. To send data or a zero-length packet, firmware MUST set `A = 1` before the IN token (see [`usb_pie_1`](USB2_uArch_Description.md#usb_pie_1---usb-protocol-and-interface-engine)). <br>- Isochronous OUT endpoint: received data is ignored and no handshake is sent. |

EP0 IN Buffer Descriptor
| Bits | Field | Description      |
|------|-------|------------------|
|10:0 | addr_offset | EP0 IN Buffer Address Offset.|
|25:11| length |EP0 IN Buffer NBytes.|
|26   | R | Reserved |
|27   | R | Reserved |
|28   | TR | Toggle reset. Check above table.|
|29   | S | Stall. Check above table.|
|30   | R | Reserved |
|31   | A | Active. Check above table.|

EP0 SETUP Buffer Descriptor
| Bits | Field | Description      |
|------|-------|------------------|
|10:0 | addr_offset | SETUP bytes Buffer Address Offset.|
|31:11| R | Reserved. |

> When receiving a SETUP token for endpoint zero, hardware uses only the SETUP Bytes Buffer Address Offset. A compliant SETUP stage contains 8 bytes.

#### 4.2.3 Generic EP Buffer descriptor

| Bits | Field | Description      |
|------|-------|------------------|
|10:0 | addr_offset | IN/OUT Buffer Address Offset. Bits 16 through 6 of the buffer start address. Hardware updates the offset after successful packet reception or transmission.|
|25:11| length | IN/OUT Buffer NBytes. For OUT endpoints, the maximum bytes that can be received. For IN endpoints, the bytes to transmit. Hardware decrements the value after each successful packet.|
|26   | T | **Endpoint Type.** <br>`0`: generic endpoint. <br>`1`: periodic endpoint. |
|27   | RF | **Rate Feedback Mode.** For non-control endpoints, it works with `T` to select endpoint behavior.|
|28   | TR | **Toggle Reset.** When firmware sets this bit, hardware reset the toggle to the value 0b.|
|29   | S | **Stall.** <br>`0`: endpoint not stalled. <br>`1`: endpoint stalled. Active has priority over Stall, so STALL is sent only when `A = 0`.|
|30   | D | **Disabled.** <br>`0`: endpoint enabled. <br>`1`: endpoint disabled. Firmware can modify this bit only when `A = 0`. |
|31   | A | **Active.** Enables the buffer. Hardware can use it to receive OUT data or transmit IN data. Firmware sets it to `1`; hardware clears it when a short packet is received, `NBytes` reaches zero, or the corresponding endpoint skip bit is set.|

> **Isochronous OUT buffer length.** For an isochronous OUT endpoint, firmware MUST program the Generic EP Buffer descriptor `length` field to the maximum number of payload bytes the endpoint can receive in one frame (full speed) or microframe (high speed). This is the decoded byte count, not the raw `wMaxPacketSize` value: bits 12..11 of `wMaxPacketSize` encode additional transactions, not bytes (USB 2.0 Table 9-13).
>
> - Full speed, or high speed with `wMaxPacketSize[12:11] = 0`: program `length = wMaxPacketSize[10:0]`.
> - High-speed high-bandwidth (`wMaxPacketSize[12:11] != 0`): program `length = (wMaxPacketSize[12:11] + 1) x 1024`, independent of `wMaxPacketSize[10:0]`. Hardware derives the transaction count from `length` and assumes each non-final transaction carries 1024 bytes, so this value can never be smaller than the bytes received in a packet.
>
> At high speed with `wMaxPacketSize[12:11] = 0`, hardware accepts a packet of up to 1024 bytes even when `length` is smaller, and does not report `ERROR_OVERRUN`. Firmware MUST reserve 1024 bytes of packet RAM, starting at the buffer address, for each buffer of such an endpoint (both buffers in [double-buffer mode](#424-generic-endpoint-buffer-management)). Because hardware advances `addr_offset` after each packet, firmware MUST program `addr_offset` again each time it re-arms the buffer. If a packet is longer than `length`, hardware sets `length` to 0 and clears `A`; firmware MUST ignore the bytes after the programmed `length`.
>
> In all other cases, if a received packet is longer than `length` allows, hardware reports `ERROR_OVERRUN` and returns no handshake (USB 2.0 section 8.5.5).

#### 4.2.4 Generic Endpoint Buffer Management

Generic endpoints support single-buffer and double-buffer modes for managing USB IN and OUT data transfers. The buffering mode is configured independently for each endpoint direction using the corresponding `BUF_SB` bit in the USB EP Buffer Configuration register.
Each generic endpoint has two buffer descriptor entries in the Endpoint Control List (ECL), identified as Buffer 0 and Buffer 1. Each descriptor contains the buffer address offset, transfer byte count (`NBytes`), and command/status bits used to control the transfer.
The USB EP Buffer In Use register identifies which buffer is selected for the next USB transaction. Depending on the configured buffering mode, hardware either continues using the selected buffer or switches between the two buffers upon transfer completion.
Software is responsible for initializing buffer descriptors, programming transfer parameters, and activating buffers. Hardware manages packet transmission or reception, updates the transfer state, and clears the `Active` bit when the buffer transfer completes or is terminated.
Software MUST NOT modify an endpoint buffer descriptor while its `Active` bit is set. This ensures that software updates do not conflict with hardware updates to the descriptor.

The following subsections describe the supported buffering modes.

##### 4.2.4.1 Single-Buffer Mode

In single-buffer mode, hardware uses one selected buffer for endpoint data transfers.
To enable single-buffer mode, software MUST clear the corresponding `BUF_SB` bit (set to `0`) in the USB EP Buffer Configuration register.
Software can select the buffer to be used by configuring the corresponding bit in the USB EP Buffer In Use register.
To initiate a transfer, software programs the endpoint buffer descriptor with the required transfer parameters, including the buffer address and `NBytes`, and sets the `Active` bit.
Once activated, hardware transmits or receives successive USB packets using the selected buffer. Hardware updates the buffer address offset and decrements `NBytes` as packets are successfully processed.

When `NBytes` reaches zero, hardware:
- Clears the `Active` bit in the buffer descriptor.
- Sets the corresponding endpoint interrupt status bit in the USB Interrupt Status register (`INTSTAT`).

A transfer may also complete when a short packet is received, as described by the endpoint descriptor's `Active` bit behavior.
Software MUST wait until hardware clears the `Active` bit before modifying the endpoint buffer descriptor. This prevents hardware from overwriting newly programmed values with stale values retained in its internal cache.
If software needs to terminate an active transfer before completion, it MUST set the corresponding endpoint `SKIP` bit in the USB Endpoint Skip register (`EPSKIP`).
Software MUST wait for hardware to clear the `Active` bit before reprogramming the buffer descriptor.

##### 4.2.4.2 Double-Buffer Mode

In double-buffer mode, an endpoint uses two buffer descriptors, Buffer 0 and Buffer 1, allowing software and hardware to operate on alternate buffers.
This enables software to prepare a buffer for a subsequent transfer while hardware processes the currently selected buffer.
To enable double-buffer mode, software MUST set the corresponding `BUF_SB` bit (set to `1`) in the USB EP Buffer Configuration register.
The USB EP Buffer In Use register identifies which buffer hardware will use when the next USB token is received.
Software programs the buffer descriptors with their respective buffer addresses, transfer byte counts, and command/status information.
When hardware completes a transfer and clears the `Active` bit of the currently selected buffer, it automatically switches the buffer selection to the alternate buffer.
Software can also explicitly select the buffer to be used by writing the corresponding bit in the USB EP Buffer In Use register.
Software MUST NOT modify a buffer descriptor while its `Active` bit is set. A buffer may be reprogrammed only after hardware has cleared its `Active` bit.
Software SHOULD prepare and activate the alternate buffer before it is selected by hardware to minimize interruptions between successive transfers.
Double buffering does not guarantee uninterrupted transfers. Software remains responsible for ensuring that a valid, active buffer is available when hardware attempts to process the next USB transaction.


#### 4.2.5 Generic Endpoint Special Cases

The following subsections describe special endpoint handling requirements related to buffer activation, STALL generation, endpoint halt recovery, and USB configuration changes.

##### 4.2.5.1 Active Bit Usage

The `Active` bit controls whether hardware can access an endpoint buffer for USB data transfers.
Its usage differs between OUT and IN endpoints:

- **OUT endpoint:** Software programs `NBytes` with the maximum number of bytes the buffer can receive and sets the `Active` bit to `1`.
- **IN endpoint:** Software programs `NBytes` with the   number of bytes to be transmitted and sets the `Active` bit to `1`.

While `Active` is set, hardware owns the buffer descriptor and may update its address offset and remaining byte count.
- Software MUST NOT modify the descriptor until hardware clears the `Active` bit.
- Software MUST use the corresponding `EPSKIP` bit to request deactivation of an active buffer before transfer completion.

##### 4.2.5.2 STALL Handshake Generation

A STALL handshake is generated only when all the following conditions are satisfied:

- The endpoint is enabled (`Disabled = 0`).
- The endpoint buffer is inactive (`Active = 0`).
- The endpoint STALL bit is set (`S = 1`).

The `Active` bit has priority over the STALL bit. Therefore, setting `S = 1` while `Active = 1` does not immediately cause hardware to return a STALL handshake.
Software MUST ensure that the endpoint buffer is inactive before relying on the STALL bit to reject subsequent transactions.
If an active transfer must be terminated before generating STALL, software MUST first request buffer deactivation using the corresponding `EPSKIP` bit and wait until hardware clears the `Active` bit.

##### 4.2.5.3 Clear Feature (Endpoint Halt)

When a non-control endpoint is halted, the USB host can issue a standard `CLEAR_FEATURE(ENDPOINT_HALT)` request to restore normal endpoint operation.
Upon accepting this request, device firmware MUST clear the endpoint STALL condition and reset its data toggle to DATA0.
The required programming sequence depends on the endpoint buffering mode.

**Single-buffer mode:**

1. Ensure the endpoint buffer is inactive.
2. Clear the STALL bit (`S = 0`).
3. Set the Toggle Reset bit (`TR = 1`) to reset the endpoint data toggle to DATA0.

**Double-buffer mode:**

1. Ensure the endpoint buffers are inactive before modifying their command/status entries.
2. Clear the STALL bit (`S = 0`) in both Buffer 0 and Buffer 1.
3. Read the corresponding bit in the USB EP Buffer In Use register to determine the currently selected buffer.
4. Set the Toggle Reset bit (`TR = 1`) in the descriptor of the selected buffer to reset the endpoint data toggle    to DATA0.

Software MUST complete the required endpoint state updates before resuming normal data transfers.

##### 4.2.5.4 Set Configuration

When the USB device receives a `SET_CONFIGURATION` request with a non-zero configuration value, firmware MUST configure the endpoints required by the selected USB configuration.

For each endpoint used by the selected configuration, firmware MUST:

1. Enable the endpoint by clearing its `Disabled` bit    (`D = 0`).
2. Clear any existing endpoint STALL condition. 
3. For bulk and interrupt endpoints, reset the endpoint data toggle to DATA0 using the procedure described in Section 4.2.5.3. Isochronous endpoints do not use data toggles and MUST keep `TR = 0`.
4. Initialize the endpoint buffer descriptors as required by the selected configuration.

For endpoints that are not used by the selected configuration, firmware MUST set the `Disabled` bit (`D = 1`).

Software MUST ensure that endpoint configuration changes do not modify active buffer descriptors.


<a name="ocp-recovery-programming"></a>

### 4.3 OCP Recovery Programming

This procedure applies to Device 0 EP0 in both hub and single-device mode.
The Recovery Agent is the USB host. The MCU initializes the device and
services notified legacy requests; Device 0 Recovery hardware services
claimed OCP commands without an MCU handler for each command. Caliptra
firmware consumes image batches and owns Recovery progress and activation.
Hub, Device 1, non-EP0 traffic, and non-Recovery Device 0 requests retain
their normal paths. For the hardware mechanism, see
[DEV0 OCP Recovery](USB2_uArch_Description.md#dev0-ocp-recovery). For
platform prerequisites, ownership, capability policy, and error handling, see
the [Caliptra Subsystem Integration Specification](https://github.com/chipsalliance/caliptra-ss/blob/main/docs/CaliptraSSIntegrationSpecification.md#usb-recovery-bring-up-and-error-handling).
The [command-level flow](https://github.com/chipsalliance/caliptra-ss/blob/main/docs/CaliptraSSUSBRecoveryDiagram.md)
is a companion, not a replacement for the access and batching rules below.

<a name="mcu-prepare-and-enumerate-device-0"></a>

#### 4.3.1 MCU: prepare and enumerate Device 0

1. Keep Device 0 disconnected while applying the controller initialization
   in Section 4.1. Install the device and configuration descriptors and
   exactly one Recovery interface and functional descriptor before connection.
   The device descriptor uses zero device class, subclass, and protocol. The
   Recovery interface has alternate setting zero, no endpoints other than
   EP0, `bInterfaceClass=0xEF`, `bInterfaceSubClass=0x08`, and
   `bInterfaceProtocol=0x01`. Firmware MUST set `bInterfaceNumber=0` for
   this implementation; the host still discovers the interface number from
   the descriptor. OCP Recovery v1.1 Sections 8.5.2 and 8.5.4 specify the
   interface descriptor, including `iInterface` as the index of the string
   "OCP Secure Firmware Recovery".
2. Provide the 10-byte OCP Recovery functional descriptor in this order:
   length `0x0A`, type `0x24`, subtype `0x01`, reserved byte `0x00`,
   `wMaxWrTransferSize`, `wMaxRdTransferSize`, and `bcdOCPRecVersion`.
   The last three fields are two-byte little-endian values. This
   implementation advertises 64 bytes for each maximum and `0x0110` for
   version 1.1 (OCP Recovery v1.1 Section 8.5.3).
   The [validation `usb_get_config_descriptor()` example](https://github.com/chipsalliance/caliptra-ss/blob/main/src/integration/test_suites/libs/usb/usb_ocp_recovery.c)
   provides these descriptors. It uses `iInterface=0` (no string), so it
   does not demonstrate the string entry specified in Section 8.5.2.
3. Apply the platform's capability and identity policy before connection.
   Coordinate initial `PROT_CAP`, `DEVICE_ID`, and `DEVICE_STATUS` with
   Caliptra firmware. If Caliptra is not ready, publish status pending until
   it can supply the actual state. Advertise only actions the platform can
   carry out and validate dependencies between capabilities. The host must
   discover the live values rather than assume defaults.
4. Initialize EP0 OUT, SETUP storage, EP0 IN, buffers, and interrupts as in
   Sections 4.1 and 4.2. Connect Device 0 and service standard enumeration
   through the legacy path. After reset, clear the device address and selected
   configuration, reinitialize EP0, and let the host enumerate and select
   the configuration.

The Recovery path needs no per-command firmware enable when
`CALIPTRA_CTRL.OCP_PATH_DISABLE` is clear. Setting this firmware-only
fallback prevents new Recovery claims but is not a claim-abort request;
OCP-shaped requests then reach the legacy path and a notified unsupported
request must receive the normal STALL response. The hardware does not check
whether Device 0 is configured. It also claims a valid OCP class request in
the Default or Address state. The host must configure Device 0 before it
sends OCP requests.

<a name="mcu-service-only-notified-legacy-setup-requests"></a>

#### 4.3.2 MCU: service only notified legacy SETUP requests

Every real Device 0 EP0 SETUP can update the legacy SETUP buffer and
`DEVCMDSTAT.SETUP`, including a SETUP claimed by Recovery hardware. Hardware
suppresses the matching successful legacy interrupt for a claimed request.
Therefore:

1. Dispatch a legacy SETUP only from the corresponding EP0 OUT new-transfer
   interrupt or preserved ISR-mailbox notification. Distinguish it from
   DATA/STATUS completion and stale interrupt status. Do not treat the
   `DEVCMDSTAT.SETUP` level alone as new work. If it is set without the
   corresponding notification, do not dispatch, clear it, or rearm EP0
   solely for that level; wait for a later notified legacy SETUP.
2. For the current notified request, prepare its response payload and both
   EP0 OUT and IN descriptors, including addresses, byte counts, ACTIVE and
   STALL. Set an unused direction intentionally inactive or stalled as
   appropriate. Preserve the SETUP descriptor and its buffer pointer at ECL
   offset `0x04`; EP0 OUT and IN are at `0x00` and `0x08`. Follow the
   ownership and skip rules in Section 4.2.
3. Complete and order all preparation before the first write to
   `DEVCMDSTAT` that clears its write-one-to-clear SETUP bit. A helper
   read-modify-write can echo a set bit and release it before the validation
   firmware's explicit `usb_clear_setup_bit()` call. Preserve the owning
   controller's staged device-address shadow on every `DEVCMDSTAT` write or
   read-modify-write: address reads return the
   live address, not the staged address. Keep logging, sleeps, and other slow
   work outside this time-critical preparation and release.

A new SETUP supersedes the previous control transfer (USB 2.0 Section
5.5.5); obsolete work is not a queue of requests to execute later. Discard
obsolete work when replacement is detected and prepare the current response.
The sticky SETUP bit is not a generation counter: another SETUP can overwrite
the buffer while it remains set. Notification forwarding does not make two
SRAM word reads atomic, detect every replacement, or cancel a handler already
running. Firmware must not assume those guarantees. While SETUP is pending,
the legacy DATA/STATUS path NAKs; a claimed Recovery response does not use
legacy descriptors. Each later notified legacy request needs fresh preparation
of both directions before release.

<a name="recovery-agent-discover-and-transfer"></a>

#### 4.3.3 Recovery Agent: discover and transfer

1. Reset and enumerate Device 0, select its configuration, and discover the
   Recovery interface number and transfer limits from its descriptors. Poll
   `DEVICE_STATUS`, read `PROT_CAP` and `DEVICE_ID`, and proceed only when
   the advertised capabilities and device state permit the intended action.
   Check `RECOVERY_STATUS` and the image index for the current stage. In the
   image-push flow, wait for Recovery mode and Awaiting recovery image
   (`DEVICE_STATUS.DEV_STATUS=0x03`, `RECOVERY_STATUS` low nibble `0x1`).
   Compare the device status field in byte 0, not the complete `DEVICE_STATUS`
   response.
2. Use one EP0 control transfer per OCP command (OCP Recovery v1.1 Section
   8.5.1). Set `bmRequestType` to `0x21` for a Class/Interface write or
   `0xA1` for a read, `bRequest=0x00` (`OCP_RECOVERY_TRANSFER`),
   `wValue[7:0]` to the command ID, and
   `wIndex[7:0]` to the discovered interface number; the upper bytes of
   `wValue` and `wIndex` are zero. For reads set `wLength` to the advertised
   `wMaxRdTransferSize`; for writes use the command payload length no larger
   than `wMaxWrTransferSize`.
3. Use `RECOVERY_CTRL` (`0x26`) to select a supported recovery code CMS and
   memory-window image mode (`REC_IMG_SEL=0x01`), with activation `0x00`.
   Program `INDIRECT_FIFO_CTRL` (`0x2D`) with the CMS, FIFO reset, and
   complete `IMAGE_SIZE` in DWORDs. Read `INDIRECT_FIFO_STATUS` (`0x2E`)
   and confirm a supported write-only recovery code region; record FIFO size
   and maximum transfer size in DWORDs. An unsupported CMS reports an
   unsupported region; selecting it does not itself guarantee a STALL or
   isolation of subsequent writes.
4. Send the image in `INDIRECT_FIFO_DATA` (`0x2F`) writes of 1 to 64 bytes, bounded
   also by the advertised write limit, FIFO maximum transfer size, and
   remaining image size. Use 64-byte writes for each full 256-byte batch and
   a shorter final write if necessary. Only the final partial DWORD may
   contain padding; exact byte length comes from the image format or the
   higher-level contract. The programmed image size is in DWORDs.
5. Finish each nonfinal batch before waiting for it to drain. For example,
   252 bytes of a longer image do not publish a batch; a PING cannot force
   publication. The device publishes a batch when the FIFO is full or the
   nonempty final batch is complete. After publication, wait for the FIFO
   to become empty before the next batch; follow USB retries for a NAKed
   transfer. A partial drain does not admit the next batch. NAK/NYET from
   capacity pressure is flow control, not a Recovery protocol error. After
   replacement or reset, reconcile uncertain acceptance and image progress
   before reissuing data rather than blindly replaying it.
6. Track status and errors. When the complete image is waiting for activation,
   `DEVICE_STATUS.DEV_STATUS` reports Recovery Pending (`0x04`). Request
   activation with a `RECOVERY_CTRL` write containing the selected CMS and
   image mode and `ACTIVATE_REC_IMG=0x0F`. Poll `DEVICE_STATUS` and
   `RECOVERY_STATUS` for progress, success, failure, or another image stage.
   Firmware clears `ACTIVATE_REC_IMG` before it publishes the result, so a
   cleared request does not show that the device finished the image.
   In `RECOVERY_STATUS`, low nibble `0x2` means booting, `0x3` success, and
   `0xC`, `0xD`, or `0xF` indicates failure. Awaiting recovery image
   (`0x1`) with a new image index requests another stage. Repeat the transfer
   for each required stage; stop on boot or fatal failure.

Use FIFO `FULL` and `EMPTY`, not equality of read and write indices, to
distinguish full from empty. All 64 DWORD entries are usable; see
[USB-OCP-FIFO-001](USB2_uArch_Description.md#usb-ocp-fifo-001). A PING ACK
applies to the length declared in the current SETUP, not permission to send
more bytes; see [USB-PING-001](USB2_uArch_Description.md#usb-ping-001).
These implementation-specific behaviors qualify OCP Recovery v1.1 Section
8.2.5 and USB 2.0 Section 8.5.1 respectively.

<a name="caliptra-firmware-drain-and-process-the-image"></a>

#### 4.3.4 Caliptra firmware: drain and process the image

1. Publish the firmware-owned `DEVICE_STATUS.DEV_STATUS`, recovery reason,
   `RECOVERY_STATUS`, and applicable hardware status. Firmware also owns
   progression of `DEVICE_STATUS.HEARTBEAT`; the register does not increment
   autonomously. Coordinate updates to the initial capabilities and identity
   with the MCU and platform policy.
2. Poll `CLP_AXI_DMA_REG_STATUS0.PAYLOAD_AVAILABLE`, read and retain the
   programmed `INDIRECT_FIFO_CTRL.IMAGE_SIZE`, and inspect FIFO status. The
   DMA status reflects the selected recovery transport; platform selection
   and USB sideband wiring are covered by the integration specification.
   Drain each entire published batch using the DMA to read
   `INDIRECT_FIFO_DATA` in DWORDs. Each accepted read pops one DWORD, and
   the availability indication stays asserted until the FIFO is empty.
   Repeat for later batches while accounting for total image progress.
3. Receiving and draining the complete image can happen before activation.
   Protect the received image against modification as required by the
   platform and publish the appropriate progress or failure status.
   Draining a batch is not an activation request.
4. Wait for the host's `ACTIVATE_REC_IMG=0x0F` request by polling the selected
   `CLP_AXI_DMA_REG_STATUS0.IMAGE_ACTIVATED` indication. It reflects the
   stored request; it does not itself authenticate or activate an image.
   Hardware sets it for any stored `0x0F`, including one written by a
   `RECOVERY_CTRL` command that STALLed with an unsupported parameter. It
   does not check that the image is complete. Treat it as an untrusted
   request. Before you process the image, confirm that drain of all
   `IMAGE_SIZE` DWORDs retained in step 2 is complete, and that
   `RECOVERY_CTRL.CMS` and `REC_IMG_SEL` select a supported image.
   After the request, process the complete image and perform the integrity,
   authentication, anti-rollback, and placement checks required by platform
   policy before launching it. Then acknowledge the request through DMA:
   write `0x0F` to the `ACTIVATE_REC_IMG` byte of `RECOVERY_CTRL` while
   preserving `CMS` and `REC_IMG_SEL`. The firmware EXT write is bitwise
   write-one-to-clear (W1C); writing zero leaves the request asserted.
   Coordinate with host writes so the acknowledgment cannot consume a new
   request or overwrite a new selection. After the acknowledgment, publish
   the result in `RECOVERY_STATUS` and `DEVICE_STATUS`. Then perform the
   platform activation or restart through the immutable trust anchor as
   required by OCP Recovery v1.1 Section 7.6.

<a name="errors-aborts-and-reset"></a>

#### 4.3.5 Errors, aborts, and reset

The host must handle all OCP-defined protocol errors. Use the command
definitions in OCP Recovery v1.1 Sections 9.1 and 9.2 and the
[Recovery architecture](USB2_uArch_Description.md#dev0-ocp-recovery) for
error meanings and hardware behavior. Fixed-size writes require their exact
command length. Reads can return fewer bytes than requested. An unsupported
scalar parameter can commit all three writable command bytes before STATUS
STALL, so firmware must not assume that STALL rolled back the write. A final
byte-count mismatch can ACK DATA, commit no FIFO data, and STALL STATUS.
Scalar legality, including `DEVICE_RESET` support, depends on the advertised
capabilities.

For `DEVICE_RESET.RESET_CTRL` and `RECOVERY_CTRL.ACTIVATE_REC_IMG` (OCP
Recovery v1.1 Section 9.2), a USB host write replaces the request byte; an
EXT write cannot set it. To acknowledge a handled `RESET_CTRL` request,
write ones only for the bits to clear, keeping the desired `FORCED_RECOVERY`
and `IF_CTRL` values in the same DWORD. To update ordinary RW fields without
acknowledging a request, write zero in the W1C byte, not its readback value.
`INDIRECT_FIFO_CTRL.RESET` is different: writing one through USB or EXT
requests a FIFO reset and the field self-clears.

`DEVICE_STATUS.PROT_ERROR` retains the first nonzero error, not a complete
history or necessarily the most specific error. A completed host
`DEVICE_STATUS` read returns and clears it; firmware AXI reads do not.
Capture the value when polling. A successful replacement SETUP releases
persistent protocol STALL but does not clear the latched error; a corrupt
replacement does not release STALL. On STALL the host follows OCP Recovery
v1.1 Section 8.5.5: attempt `CLEAR_FEATURE(ENDPOINT_HALT)`, then escalate
to port or bus reset if necessary, and re-enumerate after reset.

A replacement SETUP cancels an incomplete FIFO write, discards unaccepted
packet staging, releases its reservation, and records
`CALIPTRA_STATUS.BATCH_ABORTED`. Fully accepted DATA and its remaining drain
into the FIFO survive replacement. Firmware may instead write one to
`CALIPTRA_CTRL.OCP_CLAIM_ABORT` to release a retained claim and STALL; the
request self-clears. This also discards pending staging or drain, including
an accepted packet's unpublished remainder. DWORDs already committed to the
FIFO survive claim abort. Reconcile retained data and image progress before
deciding whether to resume or reset; do not assume an aborted batch is
complete.

Firmware may request GENERAL (`0xFF`) with a write-one to
`CALIPTRA_CTRL.OCP_PROTOCOL_ERROR_GENERAL`, whether or not `BATCH_ABORTED`
is set. An active FIFO DATA reservation blocks admission; the request
self-clears even when blocked and is not replayed. A successful register
write or self-clear is not confirmation. Read `DEVICE_STATUS.PROT_ERROR`
through AXI to check publication and retry later if appropriate, accounting
for an existing first error, a concurrent host clear, and concurrent USB
error publication. A pre-existing `0xFF` does not prove that the new request
was admitted. An accepted GENERAL request also causes persistent STALL if a
Device 0 OCP claim is active. The
[Recovery architecture](USB2_uArch_Description.md#dev0-ocp-recovery) describes
error arbitration and publication timing.
When writing either `CALIPTRA_CTRL` request, preserve `OCP_PATH_DISABLE` and
do not inadvertently write one to the other request bit.

An explicit `INDIRECT_FIFO_CTRL.RESET` flushes FIFO contents, indices, image
progress, notification, and status snapshot; it clears `BATCH_ABORTED`, sets
`CALIPTRA_STATUS.REGION_RESET`, and self-clears. Firmware clears
`REGION_RESET` by writing one to that status bit; this acknowledgment does
not reset the FIFO. A simultaneous new region reset wins the clear. USB bus
reset, Device 0 port reset, or disconnect clears Recovery-local state and
FIFO contents but preserves `BATCH_ABORTED` and `REGION_RESET` history.
It also clears image progress, `OVERFLOW`, and `IMAGE_DONE`, and sets no
history bit. It keeps `INDIRECT_FIFO_CTRL.CMS` and `IMAGE_SIZE`, and it does
not change `RECOVERY_CTRL`, `DEVICE_RESET`, or `DEVICE_STATUS`. A pending
`ACTIVATE_REC_IMG` request and a latched `PROT_ERROR` remain. After such a
reset, the host must restart the image with an `INDIRECT_FIFO_CTRL` write
that sets `RESET`.
After reconnection, the host must perform USB bus reset before new endpoint
traffic, then enumerate again. Core reset also clears the history.

<a name="axi-access-and-diagnostics"></a>

#### 4.3.6 AXI access and diagnostics

Use the [generated register reference](https://chipsalliance.github.io/caliptra-ss/main/regs/?p=)
and platform address map for field definitions and addresses. Firmware
EXT/AXI accesses must be DWORD-aligned 32-bit transactions. Firmware must
not rely on `WSTRB` or partial-byte writes to preserve other fields; supply
the intended full DWORD. See the
[Combo Control AXI Interface](USB2_uArch_Description.md#combo-control-axi-interface)
for the address map and access restrictions.
Some FIFO accesses wait while a USB command or reservation owns the FIFO;
DATA reads also wait for a published batch. These waits have no hardware
timeout, and software cannot cancel a waiting access. A waiting access also
stalls every other Combo access, including MCU access to the Device 0 CSRs
and the Hub. Read `INDIRECT_FIFO_DATA` only while `payload_available` is set.
Do not read more DWORDs than the published batch holds: 64, or fewer for the
last batch of the image. Use bounded timeouts to detect a stall, and do not
interpret a delayed access as an empty read.

A USB bus reset, Device 0 port reset, or disconnect clears the FIFO and
`payload_available`. If a Caliptra DMA read of `INDIRECT_FIFO_DATA` is not
complete at that time, it waits until the host publishes a new batch. A
standard host first enumerates Device 0 again, and MCU cannot service that
enumeration while the read blocks the Combo interface. In this case, Caliptra
Subsystem must detect and report the timeout condition. Only a
Caliptra Subsystem reset releases the Combo interface.

A host `INDIRECT_FIFO_STATUS` command uses a coherent response snapshot.
Separate AXI reads of `INDIRECT_FIFO_STATUS_0` through `_4` are live,
independent samples, not one atomic multiword snapshot. Interpret changes
accordingly. Host and AXI `DEVICE_STATUS` reads have the different
`PROT_ERROR` clear behavior described above.

`CALIPTRA_STATUS` and `CALIPTRA_SETUP_DEBUG` are firmware-only diagnostics,
not OCP host commands. Reads are non-destructive. `REGION_RESET` is the
write-one-clear exception described above; the other status fields and
SETUP debug fields are read-only. Sticky `OVERFLOW` records a genuine FIFO-full
overflow drop during an incomplete image; sticky `IMAGE_DONE` records that the
pushed DWORD count reached the programmed image size, not that firmware
drained or authenticated it. `BATCH_ABORTED` is sticky cancellation history,
not a GENERAL prerequisite or a complete record of committed data.

`CALIPTRA_SETUP_DEBUG.GENERATION` advances modulo 4096 for each accepted
complete, successful eight-byte Device 0 EP0 SETUP, including both owners,
accepted retries, and commands that later STALL. Invalid or incomplete
SETUPs and DATA/STATUS packets do not advance it. `OWNER_OCP` updates
atomically with that generation and describes the newly accepted
classification, not the previous retained owner. Both clear on core reset,
USB bus reset, Device 0 port reset, or disconnect; claim abort, protocol error,
path-disable writes, and unrelated Hub/Device 1 activity do not reset them.
`CALIPTRA_STATUS.POST_SYNC_ARB_STATE` is the live registered arbiter state;
its encoding is described in the
[Recovery architecture](USB2_uArch_Description.md#dev0-ocp-recovery). It is
not atomic with the SETUP debug word. Neither diagnostic certifies
SETUP SRAM validity or coherency, firmware readiness, or permission to
dispatch; the mirrored SRAM write can finish later. They do not replace the
notification-qualified procedure above.

## 5. USB Bus Reset and SetConfiguration

On USB bus reset, each device owner MUST:

1. clear software state associated with the previous address and configuration;
2. set `Disabled = 1` for all generic endpoints;
3. reinitialize endpoint-zero state; and
4. leave generic endpoints disabled until the host selects a configuration.

For Device 0 Streaming Boot, also follow the reset, history, and reconnect rules in
[OCP Recovery Programming](#ocp-recovery-programming).

When a non-zero SetConfiguration value is accepted, firmware MUST:

1. enable every endpoint used by that configuration;
2. reset its data toggle using the defined endpoint-halt-clear procedure; and
3. keep all unused endpoints disabled.

## 6. Interrupt and Error Handling

1. Hub and device interrupt status MUST be cleared using the access semantics defined by their register specifications.
2. All polling loops MUST have bounded timeouts.
3. A per-device error SHOULD be recovered by disconnecting and resetting only that device, except Device 0 while Device 1 firmware is available (see [7.1](#71-device-0-attachment-and-address-continuity)).
4. A hub or PHY failure MAY require `HUB_DCON = 0` and complete re-enumeration.
5. Firmware MUST leave the hub disconnected if  validation fails.

Device 0 Streaming Boot protocol errors and firmware-originated error requests use
the procedures in [OCP Recovery Programming](#ocp-recovery-programming);
endpoint interrupt status is not a substitute for Recovery status.

## 7. Memory Safety and Security

1. Only authorized masters may write the hub registers, hub descriptor/SETUP-match storage, device register banks, EP lists, and data buffers.
2. Hub descriptor and SETUP-match contents MUST be immutable while `HUB_EN = 1`.
3. Device 0 and Device 1 EP lists and data buffers MUST occupy non-overlapping protected regions.
4. Reset or disconnect of a device MUST prevent further DMA or endpoint-engine access to memory whose ownership has been revoked.
5. Firmware MUST validate all endpoint buffer addresses, offsets, lengths, and ownership before activation.
6. Host-provided SETUP packets, lengths, indexes, and payloads are untrusted inputs.
7. Unsupported requests MUST be rejected without exposing uninitialized or stale RAM.

### 7.1 Device 0 Attachment and Address Continuity

This spec assumes that Device 0 firmware has higher privilege than Device 1 firmware, because Device 0 firmware is the root of trust of the system.

1. Device 0 firmware MUST NOT clear Device 0 `DCON` or `DEV_EN` while Device 1 firmware is available, except on VBUS loss.
   1. While Device 1 firmware is available, the only allowed Device 0 descriptor update is through a hub port 1 reset (`wIndex = 1`; downstream Port 0 in [2.1](#21-system-view)) and the enumeration that follows.
2. Device 0 firmware MUST write the new `DEV_ADDR` within 2 ms after the SetAddress status stage (USB 2.0 section 9.2.6.3).
   1. To meet this limit, on each Device 0 bus or port reset (`DRES_C`) and each Device 0 attach, Device 0 firmware SHOULD raise the USB interrupt priority until it writes `DEV_ADDR`, then restore the normal priority. If no SetAddress arrives, Device 0 firmware SHOULD restore the priority when Device 0 is configured or after a timeout.

## 8. Verification Requirements

Verification SHALL include:

1. hub-bypass mode with USBDC0 directly connected;
2. hub mode with both embedded devices enumerated;
3. HUB FF descriptor and SETUP-match readback before enable;
4. attempted descriptor or SETUP-match write while `HUB_EN = 1` and `HUB_DCON = 1`, which hardware must ignore;
5. exact and masked SETUP-match cases;
6. no-match traversal ending at `L = 1`;
7. malformed pointer, response-buffer, and length cases;
8. each supported Request encoding;
9. USBDC1 reset and reconnect while USBDC0 remains operational;
10. clearing `HUB_DCON` and re-enumerating the whole topology;
11. USB bus reset followed by endpoint disable and EP0 recovery;
12. SetConfiguration enabling only the selected endpoints; and
13. attempted cross-access between USBDC0 and USBDC1 RAM regions.

## 9. Open Items

| ID | Open item |
|---|---|
| USB2-PRG-001 | Confirm the mechanism available to MCU firmware or reset control to force Device 1 `DCON = 0` during unexpected SoC failure. |

## 14. References

1. *Universal Serial Bus Specification, Revision 2.0*.
2. *USB 2.0 Link Power Management Addendum*.
3. *NXP USB2.0 HS/FS/LS USB Device and Host IP Integration Guide*.
4. Caliptra Subsystem Hardware Specification.
5. Caliptra Subsystem Integration Specification.
6. *OCP Secure Firmware Recovery Specification, Version 1.1*, Sections 8.2.5,
   8.5.1-8.5.5, 9.1, and 9.2.

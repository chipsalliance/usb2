# **Release Notes** #

## USB2 1.0.0 Release Notes
_*Release Date: 2026/12/15*_

USB 2.0 compound device with an embedded hub, two downstream devices, and DEV0 OCP Recovery for streaming boot.

### 1. Hub and Devices
- Based on NXP USB 2.0 hub compound IP release 2.6: one embedded hub with two downstream ports
- DEV0 (MCU-owned) and DEV1 (SoC-owned) software devices; hub-bypass mode connects DEV0 directly upstream
- High-Speed and Full-Speed operation
- Hub registers in a separate hub register map; BOS descriptor support
- LPM L1 and remote wakeup from L1 or L2 are not supported; host-initiated resume from L2 is supported

### 2. DEV0 OCP Recovery
- OCP Recovery registers and datapath on DEV0 EP0, with an Indirect FIFO that Caliptra reads over AXI
- Register offsets and DEVICE_RESET/RECOVERY_CTRL behavior aligned with I3C
- Diagnostic registers for Recovery flow debug
- Protocol error reporting for unsupported commands, length errors, FIFO overrun, and write CRC errors

### 3. PHY Interfaces
- UTMI+ and ULPI PHY support
- ULPI Low Power Mode entry and exit
- UTMI clock gated on PLL lock loss

### 4. SoC Integration
- AXI subordinate interfaces for Combo control, DEV1 control/status, and DEV0/DEV1 endpoint memory
- AXI USER filtering for DEV0, DEV1, and Hub; unaligned transactions and AxSIZE != 2 rejected
- DEV1 isolated from DEV0 OCP Recovery logic and Device 0 resources
- Replaceable technology cells for synchronizers and clock muxes
- DFT controls for reset mux, clock gate, and clock mux
- CDC and RDC constraints and waivers (tools/cdc, tools/rdc)

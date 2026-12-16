# **Release Notes** #

## USB 2.0 Compound Device for Caliptra Subsystem 2.2.0 Release Notes
_*Status: Not tagged; content of main used by Caliptra Subsystem 2.2.0.*_
_*Prepared: 2026/12/15*_

USB 2.0 compound device with an embedded hub, two downstream devices, and DEV0 OCP Recovery for streaming boot.

### 1. Hub and Devices
- NXP USB 2.0 hub compound IP up to hub release 2.6: one embedded hub with two downstream ports
- DEV0 (MCU-owned) and DEV1 (SoC-owned) software devices; hub-bypass mode connects DEV0 directly upstream
- High-Speed and Full-Speed operation
- Hub registers in a separate hub register map; BOS descriptor support
- LPM L1 and remote wakeup from L1 or L2 are not supported; host-initiated resume from L2 is supported

### 2. DEV0 OCP Recovery
- OCP Recovery registers and datapath on DEV0 EP0, with an Indirect FIFO that Caliptra reads over AXI
- Register offsets and DEVICE_RESET/RECOVERY_CTRL behavior aligned with I3C
- Diagnostic registers for Recovery flow debug
- Fixes for FIFO overrun, write CRC error reporting, reset/abort handling, lost final IN ACK, and CMS region type reporting

### 3. PHY Interfaces
- UTMI+ and ULPI PHY support
- ULPI low-power fixes: registered STP, LineState held across Low Power Mode exit, PHY wake on remote wakeup, clock start on PHY mode change
- UTMI clock gated asynchronously on PLL lock loss in functional mode

### 4. SoC Integration
- AXI subordinate interfaces for Combo control, DEV1 control/status, and DEV0/DEV1 endpoint memory
- AXI USER filtering for DEV0, DEV1, and Hub; unaligned transactions and AxSIZE != 2 rejected
- DEV1 isolated from DEV0 OCP Recovery logic and Device 0 resources
- Replaceable technology cells for synchronizers and clock muxes
- DFT controls for reset mux, clock gate, and clock mux

### 5. Protocol Fixes
- Security: a SETUP to a non-zero endpoint no longer corrupts the buffer; SoC-owned DEV1 can no longer interfere with DEV0
- Data toggle: separate directional EP0 toggles, ACK on toggle mismatch with no buffer armed, interrupt endpoint toggle reset
- No handshake after OUT data overrun; truncated EXT token no longer drops the next packet
- HS isochronous IN of 1024 bytes uses DATA0 and one packet
- Hub requests: PORT_L1 port number width, SetAndTestPortFeature(PORT_L1) no-op in L1, C_PORT_L1 and C_PORT_SUSPEND set only on exit, PHY test mode applied after Status stage, no empty EP1 status report
- NAK on fast SETUP retry to DEV1

### Spec updates
- New architecture, integration, and operational guide (docs/USB2_uArch_Description.md) with OCP Recovery content and diagrams
- Programmers Guide: compound device programming model, endpoint buffer management, HS isochronous OUT buffer reservation, Device 0 attachment and address continuity
- Specified hub and device behavior, supported power states, EPSKIP, PIE packet handling, and `INFO.ERR_CODE`
- SystemRDL register maps aligned with the RTL

### Validation updates
- CDC and RDC constraints and waivers (tools/cdc, tools/rdc)
- Pull request checks for RDL, Apache headers, and lint attestation; lint fixes
- Validation of this IP is in Caliptra Subsystem (src/usb)

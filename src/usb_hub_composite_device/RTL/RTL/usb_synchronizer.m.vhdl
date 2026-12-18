--  SPDX-License-Identifier: Apache-2.0
-- 
--  Licensed under the Apache License, Version 2.0 (the "License");
--  you may not use this file except in compliance with the License.
--  You may obtain a copy of the License at
-- 
--  http://www.apache.org/licenses/LICENSE-2.0
-- 
--  Unless required by applicable law or agreed to in writing, software
--  distributed under the License is distributed on an "AS IS" BASIS,
--  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
--  See the License for the specific language governing permissions and
--  limitations under the License.
-- 
-- ----------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

entity  usb_synchronizer is
  generic(C_ULPI_SUPPORT   : boolean := FALSE;
          C_UTMI_SUPPORT   : boolean := TRUE;
          USB_DATAWIDTH    : integer := 8;
          TXNBYTES_BITS    : integer := 10;
          RXNBYTES_BITS    : integer := 11;
          C_NBDEV          : integer := 1);
  port  (
          ----- To/From usb clock domain ------------------------
          sieint_epinfo_req      : in  std_logic; --sync signal
          sieint_epinfo_epnr     : in  std_logic_vector(3 downto 0);
          sieint_epinfo_epdir    : in  std_logic;
          sieint_epinfo_setup    : in  std_logic;
          epinfo_valid           : out std_logic; --sync signal
          sieint_epinfo_setup_received    : in  std_logic;

          epinfo_active          : out std_logic;
          epinfo_disabled        : out std_logic;
          epinfo_toggle          : out std_logic;
          epinfo_stall           : out std_logic;
          epinfo_iso             : out std_logic;
          epinfo_ratefeedbackmode: out std_logic;
          epinfo_nbytes          : out std_logic_vector(TXNBYTES_BITS-1 downto 0);
          epinfo_maxpacket       : out std_logic_vector(1 downto 0);

          sieint_txdatafetched   : in  std_logic; --sync signal
          epinfo_txdata          : out std_logic_vector(USB_DATAWIDTH-1 downto 0);
          epinfo_txdata_valid    : out std_logic; --sync signal

          sieint_rx_nbytes       : in  std_logic_vector(RXNBYTES_BITS-1 downto 0);
          sieint_rxdata          : in  std_logic_vector(USB_DATAWIDTH-1 downto 0);
          sieint_rxdatavalid     : in  std_logic; --sync signal

          sieint_endtransfer     : in  std_logic; --sync signal
          sieint_success         : in  std_logic; -- can this be combined with error ?
          sieint_error           : in  std_logic;
          sieint_errortype       : in  std_logic_vector(3 downto 0);
          sieint_sentNAK         : in  std_logic;
          VBusDebounced          : in  std_logic;
          pie_lowpower_n         : in  std_logic;
          vbuscomp_on            : out std_logic; -- Enable Analog Vbus comparators
          chrg_vbus              : out std_logic;
          dischrg_vbus           : out std_logic;
          avalid                 : in  std_logic; -- ADPPROBE
          sessend                : in  std_logic; -- ADPSENSE

          TM_IsoToggle           : in  integer range 0 to 1;
          RG_BUSReset            : in  boolean;
          TM_Suspend             : in  boolean;
          LPM_TM_Suspend         : in  boolean;
          LPM_RW                 : in  boolean;

          phy_addr               : out std_logic_vector(7 downto 0);
          phy_wdata              : out std_logic_vector(7 downto 0);
          phy_rdata              : in  std_logic_vector(7 downto 0);
          phy_write              : out std_logic;
          phy_start              : out std_logic;
          phy_mode               : out std_logic;
          phy_endtoggle          : in  std_logic;

          sync_usbreg_phy_test_mode_change  : out std_logic;
          sync_usbreg_dev_connect     : out std_logic;
          sync_usbreg_remotewakeup    : out std_logic;
          sync_usbreg_lpmremotewakeup : out std_logic;

          --
          sync_usbreg_pll_on         : out std_logic; 
          sync_usbreg_lpm_sup        : out std_logic; 
          sync_usbreg_lpm_hird_sw    : out std_logic_vector(3 downto 0);
          sync_usbreg_lpm_nyet       : out std_logic;

          pie_speed                  : in std_logic_vector(1 downto 0);
          sieint_lpm_hird_hw         : in std_logic_vector( 3 downto 0);
          usbreg_frame_number_toggle : in std_logic;
          usbreg_frame_number        : in std_logic_vector(10 downto 0);
          pie_dev_selected           : in integer range 0 to C_NBDEV - 1;

          ----- To/From ahb clock domain ------------------------
          sync_sieint_epinfo_req     : out std_logic; --sync signal
          sync_sieint_epinfo_epnr    : out std_logic_vector(3 downto 0);
          sync_sieint_epinfo_epdir   : out std_logic;
          sync_sieint_epinfo_setup   : out std_logic;
          sync_sieint_setup_received : out std_logic; -- single pulse
          sync_VBusDebounced         : out std_logic; -- sync signal
          usbreg_vbuscomp_on         : in  std_logic; -- Enable Analog Vbus comparators
          usbreg_chrg_vbus           : in  std_logic;
          usbreg_dischrg_vbus        : in  std_logic;
          sync_avalid                : out std_logic; -- ADPPROBE
          sync_sessend               : out std_logic; -- ADPSENSE

          epinfo_sync_valid          : in  std_logic; --sync signal
          epinfo_sync_active         : in  std_logic;
          epinfo_sync_disabled       : in  std_logic;
          epinfo_sync_toggle         : in  std_logic;
          epinfo_sync_stall          : in  std_logic;
          epinfo_sync_iso            : in  std_logic;
          epinfo_sync_ratefeedbackmode:in  std_logic;
          epinfo_sync_nbytes         : in  std_logic_vector(TXNBYTES_BITS-1 downto 0);
          epinfo_sync_maxpacket      : in  std_logic_vector(1 downto 0);

          sync_sieint_txdatafetched  : out std_logic; --sync signal
          epinfo_sync_txdata         : in  std_logic_vector(USB_DATAWIDTH-1 downto 0);
          epinfo_sync_txdata_valid   : in  std_logic; --sync signal

          sync_sieint_rx_nbytes      : out std_logic_vector(RXNBYTES_BITS-1 downto 0);
          sync_sieint_rxdata         : out std_logic_vector(USB_DATAWIDTH-1 downto 0);
          sync_sieint_rxdatavalid    : out std_logic; --sync signal

          sync_sieint_endtransfer    : out std_logic; --sync signal
          sync_sieint_success        : out std_logic; --can this be combined with error ?
          sync_sieint_error          : out std_logic;
          sync_sieint_errortype      : out std_logic_vector(3 downto 0);
          sync_sieint_sentNAK        : out std_logic;

          sync_set_frameint          : out std_logic;
          sync_busreset              : out std_logic;
          sync_suspend               : out std_logic;
          sync_lpm_suspend           : out std_logic;
          sync_lpm_rw                : out std_logic;

          usbreg_phy_addr            : in  std_logic_vector(7 downto 0);
          usbreg_phy_wdata           : in  std_logic_vector(7 downto 0);
          sync_phy_rdata             : out std_logic_vector(7 downto 0);
          usbreg_phy_write           : in  std_logic;
          usbreg_phy_start           : in  std_logic;
          usbreg_phy_mode            : in  std_logic;
          sync_phy_endtoggle         : out std_logic;

          usbreg_phy_test_mode       : in  std_logic_vector(2 downto 0);
          usbreg_dev_connect         : in  std_logic;
          usbreg_remotewakeup        : in  std_logic;
          usbreg_lpmremotewakeup     : in  std_logic;

          -- 
          usbreg_pll_on              : in std_logic; 
          usbreg_lpm_sup             : in std_logic; 
          usbreg_lpm_hird_sw         : in std_logic_vector(3 downto 0);
          usbreg_lpm_nyet            : in std_logic;

          sync_pie_speed             : out std_logic_vector(1 downto 0);
          sync_sieint_lpm_hird_hw    : out std_logic_vector( 3 downto 0);
          sync_usbreg_frame_number   : out std_logic_vector(10 downto 0);
          sync_pie_dev_selected      : out integer range 0 to C_NBDEV - 1;

          ------ System ---------------------
          FsClk                      : in  std_logic; -- Recovered Clock
          Reset_N                    : in  std_logic; -- Global Reset
          hclk                       : in  std_logic;
          hrstn                      : in  std_logic

        );
end usb_synchronizer;

architecture RTL of usb_synchronizer is

function owner_width(count : positive) return positive is
  variable top_index : natural := count - 1;
  variable width : positive := 1;
begin
  while top_index > 1 loop
    top_index := top_index / 2;
    width := width + 1;
  end loop;
  return width;
end function;

constant REQ_OWNER_BITS : positive := owner_width(C_NBDEV);
signal req_payload_pie, req_payload_hclk : std_logic_vector(REQ_OWNER_BITS + 5 downto 0);
signal sieint_txdatafetched_toggle                                 : std_logic;
signal epinfo_metadata_in, epinfo_metadata_q : std_logic_vector(TXNBYTES_BITS+5 downto 0);
signal epinfo_txdata_valid_ss                                      : std_logic;
signal sync_sieint_txdatafetched_ss                                : std_logic;
signal sync_sieint_txdatafetched_sss                               : std_logic;
signal endtransfer_launch, endtransfer_valid                     : std_logic;
signal endtransfer_payload_pie, endtransfer_payload_hclk         : std_logic_vector(RXNBYTES_BITS+1 downto 0);
signal sync_sieint_setup_received_ss                               : std_logic;
signal sync_sieint_setup_received_sss                              : std_logic;
signal sync_sieint_error_ss                                        : std_logic;
signal isotoggle_bit, sync_isotoggle_ss                            : std_logic;
signal sync_isotoggle_sss                                          : std_logic;
signal busreset_bit, sync_busreset_ss                              : std_logic;
signal sync_busreset_sss                                           : std_logic;
signal suspend_bit, sync_suspend_ss                                : std_logic;
signal lpm_suspend_bit, sync_lpm_suspend_ss                        : std_logic;
signal lpm_rw_bit, sync_lpm_rw_ss                                  : std_logic;
signal sync_phy_start_ss, sync_phy_start_sss                       : std_logic;
signal sync_phy_mode_ss                                            : std_logic;
signal sync_phy_endtoggle_ss, sync_phy_endtoggle_sss               : std_logic;
signal sync_VBusDebounced_ss                            : std_logic;
signal sync_avalid_s, sync_avalid_ss      : std_logic;
signal sync_sessend_s, sync_sessend_ss      : std_logic;
signal usbreg_dev_connect_ss : std_logic;
signal usbreg_remotewakeup_ss : std_logic;
signal usbreg_lpmremotewakeup_ss : std_logic;
signal usbreg_phy_test_mode_s : std_logic_vector(2 downto 0);
signal usbreg_phy_test_mode_toggle_ss,usbreg_phy_test_mode_toggle_sss : std_logic;
signal usbreg_phy_test_mode_toggle : std_logic;
signal sync_pie_lowpower_n_ss : std_logic;
signal sync_vbuscomp_on_ss : std_logic;
signal usbreg_frame_number_toggle_ss, usbreg_frame_number_toggle_sss: std_logic;

signal LPM_TM_Suspend_s  : boolean;
signal TM_Suspend_s      : boolean;
signal pie_lowpower_n_s  : std_logic;

component caliptra_prim_flop_2sync is
  generic (Width : positive := 1;
           ResetValue : bit_vector(0 downto 0) := "0");
  port (
    clk_i  : in  std_logic;
    rst_ni : in  std_logic;
    d_i    : in  std_logic_vector(Width-1 downto 0);
    q_o    : out std_logic_vector(Width-1 downto 0)
  );
end component;

component usb_pulse_synchronizer is
  generic (DATA_WIDTH : positive := 1);
  port (
    dst_clk   : in  std_logic;
    dst_rst_n : in  std_logic;
    ctrl_i    : in  std_logic;
    data_i    : in  std_logic_vector(DATA_WIDTH-1 downto 0);
    data_o    : out std_logic_vector(DATA_WIDTH-1 downto 0);
    valid_o   : out std_logic;
    valid_pulse_o : out std_logic
  );
end component;

component caliptra_prim_fifo_async is
  generic (Width : positive := 16;
           Depth : positive := 4;
           OutputZeroIfEmpty : bit := '0';
           OutputZeroIfInvalid : bit := '0');
  port (
    clk_wr_i  : in  std_logic;
    rst_wr_ni : in  std_logic;
    wvalid_i  : in  std_logic;
    wready_o  : out std_logic;
    wdata_i   : in  std_logic_vector(Width-1 downto 0);
    wdepth_o  : out std_logic_vector(2 downto 0);
    clk_rd_i  : in  std_logic;
    rst_rd_ni : in  std_logic;
    rvalid_o  : out std_logic;
    rready_i  : in  std_logic;
    rdata_o   : out std_logic_vector(Width-1 downto 0);
    rdepth_o  : out std_logic_vector(2 downto 0)
  );
end component;

component usb_toggle_bus_synchronizer is
  generic (DATA_WIDTH : positive := 1;
           SRC_RISE_ONLY : bit := '0');
  port (
    src_clk       : in  std_logic;
    src_rst_n     : in  std_logic;
    src_valid_i   : in  std_logic;
    src_data_i    : in  std_logic_vector(DATA_WIDTH-1 downto 0);
    dst_clk       : in  std_logic;
    dst_rst_n     : in  std_logic;
    valid_pulse_o : out std_logic;
    dst_data_o    : out std_logic_vector(DATA_WIDTH-1 downto 0);
    src_launch_o  : out std_logic
  );
end component;

begin

  u_epinfo_txdata_valid_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => FsClk, rst_ni => Reset_N, d_i(0) => epinfo_sync_txdata_valid, q_o(0) => epinfo_txdata_valid_ss);

  u_dev_connect_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => FsClk, rst_ni => Reset_N, d_i(0) => usbreg_dev_connect, q_o(0) => usbreg_dev_connect_ss);

  u_remotewakeup_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => FsClk, rst_ni => Reset_N, d_i(0) => usbreg_remotewakeup, q_o(0) => usbreg_remotewakeup_ss);

  u_lpmremotewakeup_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => FsClk, rst_ni => Reset_N, d_i(0) => usbreg_lpmremotewakeup, q_o(0) => usbreg_lpmremotewakeup_ss);

  u_phy_test_mode_toggle_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => FsClk, rst_ni => Reset_N, d_i(0) => usbreg_phy_test_mode_toggle, q_o(0) => usbreg_phy_test_mode_toggle_ss);

  u_vbuscomp_on_sync : caliptra_prim_flop_2sync
    generic map (Width => 1, ResetValue => "1")
    port map (clk_i => FsClk, rst_ni => Reset_N, d_i(0) => usbreg_vbuscomp_on, q_o(0) => sync_vbuscomp_on_ss);

  gen_phy_sync : if C_ULPI_SUPPORT or C_UTMI_SUPPORT generate
    u_phy_start_sync : caliptra_prim_flop_2sync
      generic map (Width => 1)
      port map (clk_i => FsClk, rst_ni => Reset_N, d_i(0) => usbreg_phy_start, q_o(0) => sync_phy_start_ss);

    u_phy_mode_sync : caliptra_prim_flop_2sync
      generic map (Width => 1)
      port map (clk_i => FsClk, rst_ni => Reset_N, d_i(0) => usbreg_phy_mode, q_o(0) => sync_phy_mode_ss);

    u_phy_endtoggle_sync : caliptra_prim_flop_2sync
      generic map (Width => 1)
      port map (clk_i => hclk, rst_ni => hrstn, d_i(0) => phy_endtoggle, q_o(0) => sync_phy_endtoggle_ss);
  end generate;

  proc_sync_usb : process (FsClk)
  begin
    if FsClk'event and FsClk = '1' then
    if Reset_N = '0' then

      sieint_txdatafetched_toggle <= '0';
      endtransfer_payload_pie    <= (others => '0');

      if (C_ULPI_SUPPORT or C_UTMI_SUPPORT) then
        sync_phy_start_sss   <= '0';
      end if;

      usbreg_phy_test_mode_toggle_sss <= '0';
      
      LPM_TM_Suspend_s     <= false;
      TM_Suspend_s         <= false;
      pie_lowpower_n_s     <= '1';


    else
      if sieint_txdatafetched = '1' then
        sieint_txdatafetched_toggle <= not(sieint_txdatafetched_toggle);
      end if;

      if endtransfer_launch = '1' then
        endtransfer_payload_pie <= sieint_success & sieint_sentNAK & sieint_rx_nbytes;
      end if;

      if (C_ULPI_SUPPORT or C_UTMI_SUPPORT) then
        sync_phy_start_sss   <= sync_phy_start_ss;
      end if;

      usbreg_phy_test_mode_toggle_sss <= usbreg_phy_test_mode_toggle_ss;
      
      LPM_TM_Suspend_s     <= LPM_TM_Suspend;
      TM_Suspend_s         <= TM_Suspend;
      pie_lowpower_n_s     <= pie_lowpower_n;

    end if;
    end if;
  end process proc_sync_usb;

-- extend sieint_txdatafetched by one FsClk
-- to be sure that rising edge can be detected in hclk clock domain
--  sieint_txdatafetched_extended <= sieint_txdatafetched or sieint_txdatafetched_s;

  isotoggle_bit    <= '1' when TM_ISOToggle /= 0 else '0';
  busreset_bit     <= '1' when RG_BUSReset else '0';
  suspend_bit      <= '1' when TM_Suspend_s else '0';
  lpm_suspend_bit  <= '1' when LPM_TM_Suspend_s else '0';
  lpm_rw_bit       <= '1' when LPM_RW else '0';

  u_vbus_debounced_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => hclk, rst_ni => hrstn, d_i(0) => VBusDebounced, q_o(0) => sync_VBusDebounced_ss);

  u_pie_lowpower_n_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => hclk, rst_ni => hrstn, d_i(0) => pie_lowpower_n_s, q_o(0) => sync_pie_lowpower_n_ss);

  u_txdatafetched_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => hclk, rst_ni => hrstn, d_i(0) => sieint_txdatafetched_toggle, q_o(0) => sync_sieint_txdatafetched_ss);

  u_setup_received_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => hclk, rst_ni => hrstn, d_i(0) => sieint_epinfo_setup_received, q_o(0) => sync_sieint_setup_received_ss);

  u_sieint_error_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => hclk, rst_ni => hrstn, d_i(0) => sieint_error, q_o(0) => sync_sieint_error_ss);

  u_isotoggle_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => hclk, rst_ni => hrstn, d_i(0) => isotoggle_bit, q_o(0) => sync_isotoggle_ss);

  u_busreset_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => hclk, rst_ni => hrstn, d_i(0) => busreset_bit, q_o(0) => sync_busreset_ss);

  u_suspend_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => hclk, rst_ni => hrstn, d_i(0) => suspend_bit, q_o(0) => sync_suspend_ss);

  u_lpm_suspend_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => hclk, rst_ni => hrstn, d_i(0) => lpm_suspend_bit, q_o(0) => sync_lpm_suspend_ss);

  u_lpm_rw_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => hclk, rst_ni => hrstn, d_i(0) => lpm_rw_bit, q_o(0) => sync_lpm_rw_ss);

  u_frame_number_toggle_sync : caliptra_prim_flop_2sync
    generic map (Width => 1)
    port map (clk_i => hclk, rst_ni => hrstn, d_i(0) => usbreg_frame_number_toggle, q_o(0) => usbreg_frame_number_toggle_ss);

  proc_sync_ahb : process (hclk)
  begin
    if hclk'event and hclk = '1' then
    if hrstn = '0' then
      sync_sieint_txdatafetched_sss <= '0';

      sync_sieint_setup_received_sss<= '0';

      sync_isotoggle_sss            <= '0';

      sync_busreset_sss             <= '0';

      sync_avalid_s          <= '0';
      sync_avalid_ss         <= '0';
      sync_sessend_s         <= '0';
      sync_sessend_ss        <= '0';

      if (C_ULPI_SUPPORT or C_UTMI_SUPPORT) then
        sync_phy_endtoggle_sss <= '0';
      end if;

      usbreg_phy_test_mode_s <= (others => '0');
      usbreg_phy_test_mode_toggle <= '0';
      
      usbreg_frame_number_toggle_sss <= '0';
      sync_usbreg_frame_number       <= (others => '0');

    else

      if sync_pie_lowpower_n_ss = '1' then
      -- vbus comparator signals are not available while phy is put into suspend. These signals need to be masked
         sync_avalid_s   <= avalid;
         sync_avalid_ss  <= sync_avalid_s;
         sync_sessend_s  <= sessend;
         sync_sessend_ss <= sync_sessend_s;
      end if;

      sync_sieint_txdatafetched_sss <= sync_sieint_txdatafetched_ss;

      sync_sieint_setup_received_sss<= sync_sieint_setup_received_ss;

      sync_isotoggle_sss            <= sync_isotoggle_ss;

      sync_busreset_sss             <= sync_busreset_ss;

      if (C_ULPI_SUPPORT or C_UTMI_SUPPORT) then
        sync_phy_endtoggle_sss      <= sync_phy_endtoggle_ss;
      end if;

      usbreg_phy_test_mode_s <= usbreg_phy_test_mode;
      if usbreg_phy_test_mode_s /= usbreg_phy_test_mode then -- phy_test_mode has changed
         usbreg_phy_test_mode_toggle <= not usbreg_phy_test_mode_toggle;
      end if;

      usbreg_frame_number_toggle_sss <= usbreg_frame_number_toggle_ss;
      
      if usbreg_frame_number_toggle_ss /= usbreg_frame_number_toggle_sss then
        sync_usbreg_frame_number <= usbreg_frame_number;
      end if;

    end if;
    end if;
  end process proc_sync_ahb;

  -- Capture only the metadata held for the transaction; toggle and TX data
  -- have separate update rules. PIE may consult the valid level after capture.
  epinfo_metadata_in <= epinfo_sync_nbytes & epinfo_sync_maxpacket & epinfo_sync_iso &
                        epinfo_sync_stall & epinfo_sync_disabled & epinfo_sync_active;

  u_epinfo_capture : usb_pulse_synchronizer
    generic map (DATA_WIDTH => epinfo_metadata_in'length)
    port map (
      dst_clk   => FsClk,
      dst_rst_n => Reset_N,
      ctrl_i    => epinfo_sync_valid,
      data_i    => epinfo_metadata_in,
      data_o    => epinfo_metadata_q,
      valid_o   => epinfo_valid,
      valid_pulse_o => open
    );


  -- The HCLK pulse and the snapshot of the accepted token are registered together.
  req_payload_pie <= std_logic_vector(to_unsigned(pie_dev_selected, REQ_OWNER_BITS)) &
                     sieint_epinfo_epnr & sieint_epinfo_epdir & sieint_epinfo_setup;
  u_epinfo_req_capture : usb_pulse_synchronizer
    generic map (DATA_WIDTH => req_payload_pie'length)
    port map (
      dst_clk   => hclk,
      dst_rst_n => hrstn,
      ctrl_i    => sieint_epinfo_req,
      data_i    => req_payload_pie,
      data_o    => req_payload_hclk,
      valid_o   => open,
      valid_pulse_o => sync_sieint_epinfo_req
    );

  epinfo_txdata_valid      <= epinfo_txdata_valid_ss;
  sync_sieint_txdatafetched<= '1' when (sync_sieint_txdatafetched_ss /=
                                        sync_sieint_txdatafetched_sss     ) else
                              '0';

  u_rx_fifo : caliptra_prim_fifo_async
    generic map (Width => USB_DATAWIDTH, Depth => 4, OutputZeroIfEmpty => '0', OutputZeroIfInvalid => '1')
    port map (
      clk_wr_i  => FsClk,
      rst_wr_ni => Reset_N,
      wvalid_i  => sieint_rxdatavalid,
      wready_o  => open,
      wdata_i   => sieint_rxdata,
      wdepth_o  => open,
      clk_rd_i  => hclk,
      rst_rd_ni => hrstn,
      rvalid_o  => sync_sieint_rxdatavalid,
      rready_i  => '1',
      rdata_o   => sync_sieint_rxdata,
      rdepth_o  => open
    );

  u_endtransfer_capture : usb_toggle_bus_synchronizer
    generic map (DATA_WIDTH => endtransfer_payload_pie'length, SRC_RISE_ONLY => '1')
    port map (
      src_clk       => FsClk,
      src_rst_n     => Reset_N,
      src_valid_i   => sieint_endtransfer,
      src_data_i    => endtransfer_payload_pie,
      dst_clk       => hclk,
      dst_rst_n     => hrstn,
      valid_pulse_o => endtransfer_valid,
      dst_data_o    => endtransfer_payload_hclk,
      src_launch_o  => endtransfer_launch
    );

  sync_sieint_endtransfer <= endtransfer_valid;
  sync_sieint_success     <= endtransfer_payload_hclk(RXNBYTES_BITS+1);
  sync_sieint_sentNAK     <= endtransfer_valid and endtransfer_payload_hclk(RXNBYTES_BITS);
  sync_sieint_rx_nbytes   <= endtransfer_payload_hclk(RXNBYTES_BITS-1 downto 0);

  sync_pie_dev_selected    <= to_integer(unsigned(req_payload_hclk(req_payload_hclk'high downto 6)));
  sync_sieint_epinfo_epnr  <= req_payload_hclk(5 downto 2);
  sync_sieint_epinfo_epdir <= req_payload_hclk(1);
  sync_sieint_epinfo_setup <= req_payload_hclk(0);

  sync_sieint_setup_received <= '1' when (sync_sieint_setup_received_ss  = '1') and
                                         (sync_sieint_setup_received_sss = '0') else
                                '0';

  epinfo_active            <= epinfo_metadata_q(0);
  epinfo_disabled          <= epinfo_metadata_q(1);
  epinfo_toggle            <= epinfo_sync_toggle;
  epinfo_stall             <= epinfo_metadata_q(2);
  epinfo_iso               <= epinfo_metadata_q(3);
  epinfo_ratefeedbackmode  <= epinfo_sync_ratefeedbackmode;
  epinfo_nbytes            <= epinfo_metadata_q(epinfo_metadata_q'high downto 6);
  epinfo_maxpacket         <= epinfo_metadata_q(5 downto 4);

  epinfo_txdata            <= epinfo_sync_txdata;

  sync_VBusDebounced       <= sync_VBusDebounced_ss;
  sync_avalid              <= sync_avalid_ss;
  sync_sessend             <= sync_sessend_ss;
  vbuscomp_on              <= sync_vbuscomp_on_ss; 
  chrg_vbus                <= usbreg_chrg_vbus; -- no needed resynchronization as almost static signal.
  dischrg_vbus             <= usbreg_dischrg_vbus; -- no needed resynchronization as almost static signal.

  sync_sieint_error     <= sync_sieint_error_ss;
  -- hrstn stays low until the PIE has been reset; mask the unregistered
  -- PIE passthroughs to their PIE reset values until then.
  sync_sieint_errortype <= sieint_errortype when hrstn = '1' else (others => '0');

  sync_set_frameint     <= '1' when sync_isotoggle_ss  /=
                                    sync_isotoggle_sss else
                           '0';
  sync_busreset         <= '1' when (sync_busreset_ss  = '1') and
                                    (sync_busreset_sss = '0') else
                           '0';
  sync_suspend          <= sync_suspend_ss;
  sync_lpm_suspend      <= sync_lpm_suspend_ss;
  sync_lpm_rw           <= sync_lpm_rw_ss;

  phy_addr              <= usbreg_phy_addr;
  phy_wdata             <= usbreg_phy_wdata;
  sync_phy_rdata        <= phy_rdata when hrstn = '1' else (others => '0');
  phy_write             <= usbreg_phy_write;
  phy_start             <= '1' when (C_ULPI_SUPPORT or C_UTMI_SUPPORT) and
                                    (sync_phy_start_ss  = '1')         and
                                       (sync_phy_start_sss = '0') else
                           '0';
  phy_mode              <= sync_phy_mode_ss;
  sync_phy_endtoggle    <= '1' when (C_ULPI_SUPPORT or C_UTMI_SUPPORT) and
                                       (sync_phy_endtoggle_ss  /=
                                        sync_phy_endtoggle_sss) else
                              '0';
  sync_usbreg_dev_connect  <= usbreg_dev_connect_ss;
  sync_usbreg_remotewakeup <= usbreg_remotewakeup_ss;
  sync_usbreg_lpmremotewakeup <= usbreg_lpmremotewakeup_ss;

  sync_usbreg_phy_test_mode_change <= '1' when usbreg_phy_test_mode_toggle_ss /= usbreg_phy_test_mode_toggle_sss else '0';

  sync_usbreg_pll_on      <= usbreg_pll_on;
  sync_usbreg_lpm_sup     <= usbreg_lpm_sup;
  sync_usbreg_lpm_hird_sw <= usbreg_lpm_hird_sw;
  sync_usbreg_lpm_nyet    <= usbreg_lpm_nyet; 

  sync_pie_speed          <= pie_speed when hrstn = '1' else "01"; -- FULL_SPEED
  sync_sieint_lpm_hird_hw <= sieint_lpm_hird_hw when hrstn = '1' else (others => '0');

end RTL;

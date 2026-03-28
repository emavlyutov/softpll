--------------------------------------------------------------------------------
-- ref_phase_gen.vhd  —  Turn a *slow* reference clock into a *phase* stream
--------------------------------------------------------------------------------
-- soft_pll expects reference_phase and ref_phase_valid as parallel inputs.
-- Many boards provide only a digital ref_clk (e.g. 10 kHz). This block:
--   1) Synchronizes ref_clk into the system clk domain (2 flops — metastability).
--   2) Detects a rising edge on the synchronized ref_clk.
--   3) On each detected edge, adds G_PHASE_INC_PER_EDGE to ref_phase.
--   4) Pulses ref_valid for **one** system clock (marks "new reference sample").
--
-- Choosing G_PHASE_INC_PER_EDGE:
--   You want the reference phase to advance at the same *rate* as your PLL's
--   nominal NCO increment when locked for a given ref frequency.  Relationship:
--     edges_per_sec = f_ref
--     phase_growth_per_sec = f_ref * G_PHASE_INC_PER_EDGE (in phase LSBs/sec)
--   Match that to your desired locked phase_inc * f_clk / 2^N (see nco.vhd).
--
-- Latency (student mental model):
--   ref_clk edge → 2 sync stages → edge detect → phase register:
--   Typically **three** system clocks from an asynchronous ref edge until
--   ref_valid and ref_phase update.  Fine when ref is kHz and system is MHz.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ref_phase_gen is
  generic (
    G_PHASE_WIDTH           : natural := 32;
    G_PHASE_INC_PER_EDGE    : unsigned(31 downto 0) := x"FFFFFFFF"
  );
  port (
    clk                     : in  std_logic;
    rst                     : in  std_logic;
    ref_clk                 : in  std_logic;
    ref_phase               : out unsigned(G_PHASE_WIDTH-1 downto 0);
    ref_valid               : out std_logic
  );
end entity ref_phase_gen;

architecture rtl of ref_phase_gen is

  -- Two-stage synchronizer: NEVER use async ref_clk directly in logic.
  signal s_ref_clk_d1       : std_logic := '0';
  signal s_ref_clk_d2       : std_logic := '0';

  -- One-cycle-wide pulse when synchronized ref goes 0→1.
  signal s_edge_det         : std_logic;

  -- Phase accumulator (same role as testbench reference accumulator).
  signal s_phase_acc        : unsigned(G_PHASE_WIDTH-1 downto 0) := (others => '0');

begin

  ---------------------------------------------------------------------------
  -- prc_edge_sync: classic 2-FF synchronizer + edge detector.
  -- s_edge_det = '1' only when d1=1 and d2=0 (rising edge captured this cycle).
  ---------------------------------------------------------------------------
  prc_edge_sync : process (clk)
  begin
    if rising_edge(clk) then
      s_ref_clk_d1 <= ref_clk;
      s_ref_clk_d2 <= s_ref_clk_d1;
      s_edge_det   <= s_ref_clk_d1 and not s_ref_clk_d2;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- prc_phase_acc: on each ref edge, bump phase and flag ref_valid.
  ---------------------------------------------------------------------------
  prc_phase_acc : process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        s_phase_acc <= (others => '0');
        ref_valid   <= '0';
      elsif s_edge_det = '1' then
        -- Slice upper generic if G_PHASE_WIDTH < 32 on the constant literal.
        s_phase_acc <= s_phase_acc + G_PHASE_INC_PER_EDGE(G_PHASE_WIDTH-1 downto 0);
        ref_valid   <= '1';
      else
        -- Default: single-cycle pulse; not held high between ref edges.
        ref_valid   <= '0';
      end if;
    end if;
  end process;

  ref_phase <= s_phase_acc;

end architecture rtl;

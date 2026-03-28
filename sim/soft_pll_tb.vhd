--------------------------------------------------------------------------------
-- soft_pll_tb.vhd  —  Self-checking testbench for soft_pll
--------------------------------------------------------------------------------
-- What this bench does (study order):
--   1) Hold reset, release, let PLL lock with reference = nominal rate.
--   2) Step reference frequency slightly (bigger phase_inc on TB reference gen).
--   3) Expect unlock then relock (exercises PI + pipeline delay).
--   4) Stop asserting ref_phase_valid to trigger watchdog unlock.
--   5) Re-enable reference and check PLL re-acquires lock.
--
-- Reference generator in this bench (not ref_phase_gen.vhd):
--   Each clk we add s_ref_phase_inc to an accumulator; reference_phase is exposed
--   *ahead* by one increment so it stays time-aligned with the PLL NCO phase
--   update (same tick convention as inside nco/acc chain).
--
-- IMPORTANT generic lesson:
--   G_ERROR_WIDTH = phase width avoids PD saturation on big steps.
--   G_KP_SHIFT/G_KI_SHIFT must be tame enough for ~3 cycle loop delay.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity soft_pll_tb is
end entity soft_pll_tb;

architecture sim of soft_pll_tb is

  constant C_CLK_PERIOD     : time    := 10 ns;  -- 1 / 100 MHz
  constant C_PHASE_WIDTH    : natural := 32;
  constant C_SINE_WIDTH     : natural := 12;
  -- Lock = |error| < threshold for this many *consecutive* valid samples.
  constant C_LOCK_CYCLES    : natural := 256;
  constant C_LOCK_THRESHOLD : natural := 256;
  -- PI gains: smaller shift → stronger gain; must stay stable with pipeline.
  constant C_KP_SHIFT       : natural := 4;
  constant C_KI_SHIFT       : natural := 8;
  constant C_DEAD_ZONE      : natural := 16;
  constant C_REF_TIMEOUT    : natural := 500;

  signal s_clk             : std_logic := '0';
  signal s_rst             : std_logic := '1';
  signal s_reference_phase : unsigned(C_PHASE_WIDTH-1 downto 0) := (others => '0');
  signal s_ref_phase_valid : std_logic := '0';
  signal s_locked          : std_logic;
  signal s_phase_out       : unsigned(C_PHASE_WIDTH-1 downto 0);
  signal s_sine_out        : signed(C_SINE_WIDTH-1 downto 0);
  signal s_square_out      : std_logic;

  -- Must match UUT G_NOMINAL_INC so TB reference and PLL center frequency align.
  constant C_NOMINAL_INC : unsigned(C_PHASE_WIDTH-1 downto 0) := x"0CCCCCCC";
  -- Small fractional bump to ref rate; large steps need stronger loop or smaller error.
  constant C_STEP_OFFSET : unsigned(C_PHASE_WIDTH-1 downto 0) := x"00040000";

  -- Current reference phase increment (starts at nominal; stepped in Phase 3).
  signal s_ref_phase_inc : unsigned(C_PHASE_WIDTH-1 downto 0) := C_NOMINAL_INC;
  -- Running sum of reference phase (wraps modulo 2^N like NCO).
  signal s_ref_phase_acc : unsigned(C_PHASE_WIDTH-1 downto 0) := (others => '0');
  -- Low = pretend reference missing (ref_phase_valid stuck 0 tests watchdog).
  signal s_ref_enable    : std_logic := '1';

begin

  ---------------------------------------------------------------------------
  -- Device under test: same numeric widths as constants above.
  ---------------------------------------------------------------------------
  uut : entity work.soft_pll
    generic map (
      G_PHASE_WIDTH          => C_PHASE_WIDTH,
      G_ERROR_WIDTH          => C_PHASE_WIDTH,
      G_SINE_WIDTH           => C_SINE_WIDTH,
      G_NOMINAL_INC          => C_NOMINAL_INC,
      G_KP_SHIFT             => C_KP_SHIFT,
      G_KI_SHIFT             => C_KI_SHIFT,
      G_USE_SINE_NCO         => true,
      G_PD_DEAD_ZONE_MAX_ABS => C_DEAD_ZONE,
      G_LOCK_THRESHOLD       => C_LOCK_THRESHOLD,
      G_LOCK_CYCLES          => C_LOCK_CYCLES,
      G_REF_TIMEOUT          => C_REF_TIMEOUT
    )
    port map (
      clk                   => s_clk,
      rst                   => s_rst,
      reference_phase       => s_reference_phase,
      ref_phase_valid       => s_ref_phase_valid,
      locked                => s_locked,
      phase_out             => s_phase_out,
      sine_out              => s_sine_out,
      square_out            => s_square_out
    );

  -- Free-running clock waveform: toggles half-period each assignment.
  s_clk <= not s_clk after C_CLK_PERIOD / 2;

  ---------------------------------------------------------------------------
  -- Reference phase: digital imitation of ref_phase_gen + valid semantics.
  ---------------------------------------------------------------------------
  prc_ref_phase : process (s_clk)
  begin
    if rising_edge(s_clk) then
      if s_rst = '1' then
        s_ref_phase_acc   <= (others => '0');
        s_reference_phase <= (others => '0');
        s_ref_phase_valid <= '0';
      elsif s_ref_enable = '1' then
        -- acc_next = acc + inc; present reference as acc_next to match NCO tick.
        s_ref_phase_acc   <= s_ref_phase_acc + s_ref_phase_inc;
        s_reference_phase <= s_ref_phase_acc + s_ref_phase_inc;
        -- Every clk with enable: valid high (continuous reference stream).
        s_ref_phase_valid <= '1';
      else
        s_ref_phase_valid <= '0';
      end if;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- prc_stimulus: sequential test script (not synthesizable — simulation only).
  ---------------------------------------------------------------------------
  prc_stimulus : process
    variable v_pass : boolean := true;
  begin
    ------------------------------------------------------------------
    -- Phase 1: Reset — initialize all registers in DUT + TB.
    ------------------------------------------------------------------
    report "=== Phase 1: Reset ===" severity note;
    s_rst <= '1';
    wait for 200 ns;
    s_rst <= '0';

    ------------------------------------------------------------------
    -- Phase 2: Acquisition — wait, then expect locked = '1'.
    ------------------------------------------------------------------
    report "=== Phase 2: Acquisition ===" severity note;
    wait for 15 us;
    assert s_locked = '1'
      report "FAIL [Phase 2]: PLL did not lock within 15 us"
      severity error;
    if s_locked /= '1' then v_pass := false; end if;

    ------------------------------------------------------------------
    -- Phase 3: Frequency step — reference runs slightly faster than before.
    ------------------------------------------------------------------
    report "=== Phase 3: Frequency step ===" severity note;
    s_ref_phase_inc <= C_NOMINAL_INC + C_STEP_OFFSET;
    wait for 3 us;
    assert s_locked = '0'
      report "NOTE [Phase 3]: Lock did not break after frequency step (may be OK with fast gains)"
      severity warning;

    ------------------------------------------------------------------
    -- Phase 4: Relock — allow time for PI to track new rate.
    ------------------------------------------------------------------
    report "=== Phase 4: Relock ===" severity note;
    wait for 50 us;
    assert s_locked = '1'
      report "FAIL [Phase 4]: PLL did not relock within 50 us"
      severity error;
    if s_locked /= '1' then v_pass := false; end if;

    ------------------------------------------------------------------
    -- Phase 5: Reference loss — watchdog should clear locked eventually.
    ------------------------------------------------------------------
    report "=== Phase 5: Reference loss ===" severity note;
    s_ref_enable <= '0';
    wait for (C_REF_TIMEOUT + 100) * C_CLK_PERIOD;
    assert s_locked = '0'
      report "FAIL [Phase 5]: PLL did not unlock after reference loss"
      severity error;
    if s_locked /= '0' then v_pass := false; end if;

    ------------------------------------------------------------------
    -- Phase 6: Restore reference — large phase slip possible; PLL must recover.
    ------------------------------------------------------------------
    report "=== Phase 6: Restore reference ===" severity note;
    s_ref_enable <= '1';
    wait for 50 us;
    assert s_locked = '1'
      report "FAIL [Phase 6]: PLL did not relock after reference restored"
      severity error;
    if s_locked /= '1' then v_pass := false; end if;

    ------------------------------------------------------------------
    -- Summary — failure severity stops some tools; we still print pass/fail.
    ------------------------------------------------------------------
    if v_pass then
      report "=== TEST PASSED: all checks OK ===" severity note;
    else
      report "=== TEST FAILED ===" severity failure;
    end if;

    wait;  -- Halt forever — avoids re-running stimulus in an endless loop.
  end process;

end architecture sim;

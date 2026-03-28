--------------------------------------------------------------------------------
-- soft_pll.vhd  —  Top-level *all-digital* Phase-Locked Loop (PLL)
--------------------------------------------------------------------------------
-- What is a PLL?
--   A PLL tries to make its *output* follow a *reference* in phase and often
--   in frequency.  Analog PLLs use VCOs and analog filters; here everything is
--   numbers in registers (phase accumulators, signed errors, PI filter).
--
-- Signal flow (read this like a block diagram):
--   reference_phase ──► [Phase detector] ──► phase_error (signed)
--                              ▲
--                              │ feedback_phase from NCO
--   phase_error ──► [Loop filter = PI controller] ──► correction (signed)
--   correction is *added* to G_NOMINAL_INC ──► phase_inc ──► [NCO]
--   NCO produces phase_out (and optional sine / square).  phase_out is fed
--   back to the phase detector, closing the loop.
--
-- Why "soft"?
--   No analog VCO — the NCO is a phase accumulator: each clock adds phase_inc.
--   Frequency is proportional to phase_inc (see nco.vhd header).
--
-- Pipeline note (important for tuning KP/KI):
--   Error is registered in the PD, then in the loop filter, then in phase_inc.
--   That is ~3 clocks from "new error" to "NCO actually uses new increment".
--   Too-large gains can oscillate or diverge because of this delay.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;   -- std_logic, rising_edge, etc.
use ieee.numeric_std.all;      -- unsigned, signed, resize, to_signed, ...

--------------------------------------------------------------------------------
entity soft_pll is
--------------------------------------------------------------------------------
-- Generics tune the loop *without* changing port wiring.  Think "compile-time
-- constants" that the testbench or top-level sets to match your application.
--------------------------------------------------------------------------------
  generic (
    -- Bit width of phase words (reference, feedback, NCO accumulator).
    -- Larger N → finer frequency resolution: f_step = f_clk / 2^G_PHASE_WIDTH.
    G_PHASE_WIDTH           : natural := 32;

    -- Bit width of phase *error* inside the PD and loop filter.
    -- If narrower than phase, large phase slips *saturate* the error (nonlinear).
    -- Matching G_PHASE_WIDTH keeps the loop linear for big transients.
    G_ERROR_WIDTH           : natural := 16;

    -- Bit width of sine_out (square_out is always 1 bit).
    G_SINE_WIDTH            : natural := 12;

    -- "Center" NCO frequency when loop correction is zero: phase_inc = this
    -- after reset (until the PI filter moves it).  Must match your reference
    -- phase increment if you want lock at the same underlying rate.
    G_NOMINAL_INC           : unsigned(31 downto 0) := x"0CCCCCCC";

    -- Proportional gain: Kp = 2^(-G_KP_SHIFT).  Bigger shift → *smaller* Kp.
    G_KP_SHIFT              : natural := 4;

    -- Integral gain:    Ki = 2^(-G_KI_SHIFT).  Integrator fixes static freq offset.
    G_KI_SHIFT              : natural := 8;

    -- When true: sine ROM in NCO; when false: sine_out reflects square approximation.
    G_USE_SINE_NCO          : boolean := true;

    -- Phase detector dead zone: |error| ≤ this many *phase LSBs* → error forced 0.
    -- Reduces chatter near lock; too large → static phase offset.
    G_PD_DEAD_ZONE_MAX_ABS  : natural := 0;

    -- Lock detector: |phase_error| must stay strictly inside ±G_LOCK_THRESHOLD ...
    G_LOCK_THRESHOLD        : natural := 256;
    -- ... for G_LOCK_CYCLES consecutive clocks (with valid ref+PD) to assert locked.
    G_LOCK_CYCLES           : natural := 1024;

    -- Watchdog: if 0, disabled. If >0, locked clears when ref_phase_valid is 0
    -- for this many system clocks (lost reference).
    G_REF_TIMEOUT           : natural := 0;

    -- Integrator clamp in loop filter; 0 = only overflow protection (wide clamp).
    G_INTEGRATOR_LIMIT      : natural := 0
  );

  port (
    clk                     : in  std_logic;  -- System clock: everything is synchronous here
    rst                     : in  std_logic;  -- Synchronous high reset (common style)

    reference_phase : in  unsigned(G_PHASE_WIDTH-1 downto 0);
    -- Reference phase angle [0 .. 2^N-1) wrapping like a circle.  Usually from
    -- another accumulator or ref_phase_gen.vhd.

    ref_phase_valid         : in  std_logic;
    -- When '0', we stop updating the loop filter integrator (via error_valid)
    -- and can eventually declare unlock via G_REF_TIMEOUT.

    locked                  : out std_logic;  -- '1' when lock detector says we are in lock

    phase_out               : out unsigned(G_PHASE_WIDTH-1 downto 0);  -- NCO phase
    sine_out                : out signed(G_SINE_WIDTH-1 downto 0);     -- sin(phase), optional
    square_out              : out std_logic                              -- MSB of phase (digital clock)
  );
end entity soft_pll;

architecture rtl of soft_pll is

  -- Signed copy of G_LOCK_THRESHOLD for comparing against signed s_pd_error.
  constant C_LOCK_THRESHOLD : signed(G_ERROR_WIDTH-1 downto 0) :=
    to_signed(G_LOCK_THRESHOLD, G_ERROR_WIDTH);

  -- Counts how many cycles in a row |error| was small enough; needs G_LOCK_CYCLES to set locked.
  signal s_lock_counter     : natural range 0 to G_LOCK_CYCLES := 0;

  -- Counts clocks without ref_phase_valid when watchdog enabled.
  signal s_ref_timeout      : natural range 0 to G_REF_TIMEOUT := 0;

  -- Internal registered lock flag (drives port locked at bottom of architecture).
  signal s_locked_i         : std_logic := '0';

  -- Phase error from PD (registered each clock in phase_detector).
  signal s_pd_error         : signed(G_ERROR_WIDTH-1 downto 0);
  signal s_pd_valid         : std_logic;  -- PD has produced at least one valid sample after reset

  -- Loop filter should only integrate when *both* PD output is valid *and* user
  -- says reference is valid — avoids "locking" to nonsense when ref disappears.
  signal s_lf_error_valid   : std_logic;

  -- PI filter output: correction added to G_NOMINAL_INC for NCO phase_inc.
  signal s_lf_output        : signed(G_PHASE_WIDTH-1 downto 0);
  signal s_lf_valid         : std_logic;

  -- Actual phase increment fed to NCO each cycle (unsigned).
  signal s_phase_inc        : unsigned(G_PHASE_WIDTH-1 downto 0);

  -- NCO phase accumulator output — also feedback_phase into PD.
  signal s_nco_phase        : unsigned(G_PHASE_WIDTH-1 downto 0);

begin

  -- Concurrent statement (combinational): both must be true for integrator to advance.
  s_lf_error_valid <= s_pd_valid and ref_phase_valid;

  ---------------------------------------------------------------------------
  -- Phase detector: reference_phase minus feedback_phase (mod 2^N), signed.
  ---------------------------------------------------------------------------
  u_phase_detector : entity work.phase_detector
    generic map (
      G_PHASE_WIDTH         => G_PHASE_WIDTH,
      G_ERROR_WIDTH         => G_ERROR_WIDTH,
      G_DEAD_ZONE_MAX_ABS   => G_PD_DEAD_ZONE_MAX_ABS
    )
    port map (
      clk                   => clk,
      rst                   => rst,
      reference_phase       => reference_phase,
      feedback_phase        => s_nco_phase,      -- closes the loop
      phase_error           => s_pd_error,
      phase_error_valid     => s_pd_valid
    );

  ---------------------------------------------------------------------------
  -- Loop filter: PI controller — proportional path + integral of error.
  ---------------------------------------------------------------------------
  u_loop_filter : entity work.loop_filter
    generic map (
      G_ERROR_WIDTH         => G_ERROR_WIDTH,
      G_INTEGRATOR_WIDTH    => 32,
      G_OUTPUT_WIDTH        => G_PHASE_WIDTH,
      G_KP_SHIFT            => G_KP_SHIFT,
      G_KI_SHIFT            => G_KI_SHIFT,
      G_INTEGRATOR_LIMIT    => G_INTEGRATOR_LIMIT
    )
    port map (
      clk                   => clk,
      rst                   => rst,
      error                 => s_pd_error,
      error_valid           => s_lf_error_valid,
      output                => s_lf_output,
      output_valid          => s_lf_valid
    );

  ---------------------------------------------------------------------------
  -- Combine nominal frequency with PI correction to get NCO phase_inc.
  -- Uses extra bit (33) in v_inc_sum to catch overflow on the signed sum.
  ---------------------------------------------------------------------------
  prc_nco_phase_increment : process (clk)
    variable v_inc_sum      : signed(G_PHASE_WIDTH downto 0);
  begin
    if rising_edge(clk) then
      if rst = '1' then
        -- Start at open-loop nominal; PI will wrap correction around this.
        s_phase_inc <= G_NOMINAL_INC(G_PHASE_WIDTH-1 downto 0);
      elsif s_lf_valid = '1' then
        -- Unsigned nominal extended with leading 0 → non-negative signed.
        v_inc_sum := signed('0' & G_NOMINAL_INC(G_PHASE_WIDTH-1 downto 0)) +
                     resize(s_lf_output, G_PHASE_WIDTH+1);
        if v_inc_sum < 0 then
          -- Design choice: do not allow negative total increment (stops NCO going "backwards"
          -- when correction is very negative).  Phase still wraps modulo 2^N inside NCO.
          s_phase_inc <= (others => '0');
        else
          s_phase_inc <= unsigned(v_inc_sum(G_PHASE_WIDTH-1 downto 0));
        end if;
      end if;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- NCO: integrates phase_inc → phase; sine/square are derived from phase.
  ---------------------------------------------------------------------------
  u_nco : entity work.nco
    generic map (
      G_PHASE_WIDTH         => G_PHASE_WIDTH,
      G_OUTPUT_WIDTH        => G_SINE_WIDTH,
      G_USE_SINE_ROM        => G_USE_SINE_NCO
    )
    port map (
      clk                   => clk,
      rst                   => rst,
      phase_inc             => s_phase_inc,
      phase_out             => s_nco_phase,
      sine_out              => sine_out,
      square_out            => square_out
    );

  -- Top-level port is just the internal NCO phase (could add registering if desired).
  phase_out <= s_nco_phase;

  ---------------------------------------------------------------------------
  -- Lock detector + optional reference watchdog
  -- "Locked" means: small error for long enough, while reference+PD are valid,
  -- and (if enabled) reference has not timed out.
  ---------------------------------------------------------------------------
  prc_lock_detect : process (clk)
    variable v_ref_lost     : boolean;  -- combinational flag evaluated each cycle
  begin
    if rising_edge(clk) then
      if rst = '1' then
        s_lock_counter <= 0;
        s_locked_i     <= '0';
        s_ref_timeout  <= 0;
      else
        v_ref_lost := false;

        -- Watchdog counts how long ref_phase_valid has been '0'.
        if G_REF_TIMEOUT > 0 then
          if ref_phase_valid = '1' then
            s_ref_timeout <= 0;  -- heartbeat seen → reset counter
          elsif s_ref_timeout < G_REF_TIMEOUT then
            s_ref_timeout <= s_ref_timeout + 1;
          else
            v_ref_lost := true;  -- stuck low too long → force unlock
          end if;
        end if;

        if v_ref_lost then
          s_lock_counter <= 0;
          s_locked_i     <= '0';
        elsif ref_phase_valid = '1' and s_pd_valid = '1' then
          -- Strict inequalities so error exactly ±threshold does *not* count "in lock band".
          if s_pd_error > -C_LOCK_THRESHOLD and s_pd_error < C_LOCK_THRESHOLD then
            if s_lock_counter < G_LOCK_CYCLES then
              s_lock_counter <= s_lock_counter + 1;
            else
              s_locked_i <= '1';
            end if;
          else
            -- Error too big: reset progress toward lock.
            s_lock_counter <= 0;
            s_locked_i     <= '0';
          end if;
        end if;
      end if;
    end if;
  end process;

  locked <= s_locked_i;

end architecture rtl;

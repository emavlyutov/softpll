--------------------------------------------------------------------------------
-- nco.vhd  —  Numerically Controlled Oscillator (NCO)
--------------------------------------------------------------------------------
-- The NCO is a phase accumulator:
--     phase <- phase + phase_inc   (each rising_edge(clk), wrapping modulo 2^N)
--
-- Frequency (average output toggling rate of MSB) is:
--     f_out ≈ (phase_inc / 2^G_PHASE_WIDTH) * f_clk
-- Because the MSB of phase completes one 0→1→0 cycle when phase advances 2^N.
--
-- So: *bigger* phase_inc → *faster* "digital VCO".
--
-- Outputs:
--   phase_out   — raw phase counter (what PLL phase detector uses as feedback).
--   square_out  — MSB of phase (simple square wave at ~f_out/2 transition style).
--   sine_out    — optional quarter-wave ROM + symmetry (sine approximation).
--
-- Sine ROM note:
--   Samples use a half-sample offset in the LUT index so sin(0) and quadrant
--   boundaries are not "exact zeros" in a way that creates visible seams.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;  -- MATH_PI, sin, real math for elaboration-time LUT fill

entity nco is
  generic (
    G_PHASE_WIDTH         : natural := 32;
    G_OUTPUT_WIDTH        : natural := 12;
    G_USE_SINE_ROM        : boolean := true
  );
  port (
    clk                   : in  std_logic;
    rst                   : in  std_logic;
    phase_inc             : in  unsigned(G_PHASE_WIDTH-1 downto 0);
    phase_out             : out unsigned(G_PHASE_WIDTH-1 downto 0);
    sine_out              : out signed(G_OUTPUT_WIDTH-1 downto 0);
    square_out            : out std_logic
  );
end entity nco;

architecture rtl of nco is

  -- Top C_ADDR_BITS of phase (below MSB) index one quadrant of sine[0 .. pi/2].
  constant C_ADDR_BITS    : natural := 10;
  constant C_LUT_SIZE     : natural := 2**C_ADDR_BITS;

  type t_sine_lut is array (0 to C_LUT_SIZE-1) of signed(G_OUTPUT_WIDTH-1 downto 0);

  ---------------------------------------------------------------------------
  -- Elaboration-time: fill ROM with quarter-sine, scaled to signed amplitude.
  ---------------------------------------------------------------------------
  function f_init_sine_lut return t_sine_lut is
    variable v_lut        : t_sine_lut;
    variable v_val        : real;
  begin
    for i in 0 to C_LUT_SIZE-1 loop
      -- Angle at cell center in first quadrant (avoids endpoint duplication).
      v_val := sin(MATH_PI * 0.5 * (2.0 * real(i) + 1.0) / (2.0 * real(C_LUT_SIZE)));
      v_lut(i) := to_signed(integer(v_val * (2.0**(G_OUTPUT_WIDTH-1) - 1.0)), G_OUTPUT_WIDTH);
    end loop;
    return v_lut;
  end function f_init_sine_lut;

  constant C_SINE_LUT : t_sine_lut := f_init_sine_lut;

  -- Core phase register; wraps naturally on unsigned overflow (mod 2^N).
  signal s_phase_acc : unsigned(G_PHASE_WIDTH-1 downto 0) := (others => '0');

  -- MSB of phase: cheapest "digital tone" output + quadrant bit for sine path.
  signal s_phase_msb : std_logic;

begin

  ---------------------------------------------------------------------------
  -- prc_phase_acc: the actual oscillator. One add per clock.
  ---------------------------------------------------------------------------
  prc_phase_acc : process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        s_phase_acc <= (others => '0');
      else
        s_phase_acc <= s_phase_acc + phase_inc;
      end if;
    end if;
  end process;

  -- Full phase available to outside world (PLL feedback).
  phase_out <= s_phase_acc;

  -- MSB acts as /2 frequency square-ish wave (duty only exact at pow-of-2 wraps).
  s_phase_msb <= s_phase_acc(G_PHASE_WIDTH-1);
  square_out  <= s_phase_msb;

  ---------------------------------------------------------------------------
  -- Sine path: use two top bits as quadrant; map phase into first quadrant
  -- and possibly negate / reverse address for cos-like symmetry.
  ---------------------------------------------------------------------------
  gen_sine : if G_USE_SINE_ROM generate
    signal s_lut_addr    : unsigned(C_ADDR_BITS-1 downto 0);
    signal s_lut_addr_q  : unsigned(C_ADDR_BITS-1 downto 0);
    signal s_quadrant    : std_logic_vector(1 downto 0);
    signal s_quadrant_q  : std_logic_vector(1 downto 0);
    signal s_quadrant_qq : std_logic_vector(1 downto 0);
    signal s_sine_val    : signed(G_OUTPUT_WIDTH-1 downto 0);
    signal s_sine_result : signed(G_OUTPUT_WIDTH-1 downto 0);
  begin
    -- Slice below MSB → LUT row; MSB pair selects quadrant.
    s_lut_addr <= s_phase_acc(G_PHASE_WIDTH-2 downto G_PHASE_WIDTH-1-C_ADDR_BITS);
    s_quadrant <= std_logic_vector(s_phase_acc(G_PHASE_WIDTH-1 downto G_PHASE_WIDTH-2));

    prc_sine_lut : process (clk)
    begin
      if rising_edge(clk) then
        if rst = '1' then
          s_lut_addr_q  <= (others => '0');
          s_quadrant_q  <= "00";
          s_quadrant_qq <= "00";
          s_sine_val    <= (others => '0');
          s_sine_result <= (others => '0');
        else
          -- Pipeline registers: ROM has 2-cycle latency from phase to sine_out.
          s_lut_addr_q  <= s_lut_addr;
          s_quadrant_q  <= s_quadrant;
          s_quadrant_qq <= s_quadrant_q;

          ----------------------------------------------------------------
          -- Within quadrant 0 / 1: read forward or reversed quarter-wave.
          ----------------------------------------------------------------
          if s_quadrant_q(0) = '0' then
            s_sine_val <= C_SINE_LUT(to_integer(s_lut_addr_q));
          else
            s_sine_val <= C_SINE_LUT(to_integer(C_LUT_SIZE - 1 - s_lut_addr_q));
          end if;

          ----------------------------------------------------------------
          -- Quadrant MSB: flip sign for third/fourth quadrants (sin symmetry).
          ----------------------------------------------------------------
          case s_quadrant_qq(1) is
            when '0'    => s_sine_result <= s_sine_val;
            when others => s_sine_result <= -s_sine_val;
          end case;
        end if;
      end if;
    end process;

    sine_out <= s_sine_result;
  end generate gen_sine;

  ---------------------------------------------------------------------------
  -- No ROM: drive sine_out as a crude square in signed full-scale (optional).
  ---------------------------------------------------------------------------
  gen_square_only : if not G_USE_SINE_ROM generate
    sine_out <= (others => '0') when s_phase_msb = '0' else
                to_signed(2**(G_OUTPUT_WIDTH-1)-1, G_OUTPUT_WIDTH);
  end generate gen_square_only;

end architecture rtl;

--------------------------------------------------------------------------------
-- phase_detector.vhd  —  Phase comparator for an all-digital PLL
--------------------------------------------------------------------------------
-- Classical PLL: phase detector outputs something like sin(phase_ref - phase_fb).
-- Here we use a *wrapping* linear phase error (good for small-to-moderate errors).
--
-- Core idea:
--   v_diff = reference_phase - feedback_phase   (unsigned subtract, modulo 2^N)
--   Then interpret v_diff as signed in two's complement over N bits.
--   That gives the *shortest* signed difference on the circle:
--     Example: ref just a bit ahead of fb → small positive error.
--              ref almost a full turn behind fb → large negative corresponds to
--              the short path the loop should take.
--
-- Optional dead zone:
--   If |error| ≤ G_DEAD_ZONE_MAX_ABS (in phase LSBs), output 0.
--   Stops tiny limit cycles from dithering the loop near lock.
--
-- Optional saturation:
--   If G_ERROR_WIDTH < G_PHASE_WIDTH, the signed difference might not fit in
--   ERROR_WIDTH bits → clamp to max/min signed value.  When widths match, we skip
--   clamp math that uses 2**(G_ERROR_WIDTH-1) because 2**31 overflows VHDL
--   integer in some tools; also saturation is unnecessary when error fits in phase.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity phase_detector is
  generic (
    G_PHASE_WIDTH             : natural := 32;
    G_ERROR_WIDTH             : natural := 16;
    G_DEAD_ZONE_MAX_ABS       : natural := 0
  );
  port (
    clk                       : in  std_logic;
    rst                       : in  std_logic;
    reference_phase           : in  unsigned(G_PHASE_WIDTH-1 downto 0);
    feedback_phase            : in  unsigned(G_PHASE_WIDTH-1 downto 0);
    phase_error               : out signed(G_ERROR_WIDTH-1 downto 0);
    phase_error_valid         : out std_logic
  );
end entity phase_detector;

architecture rtl of phase_detector is

  -- Registered error (output appears stable between clock edges).
  signal s_error_reg : signed(G_ERROR_WIDTH-1 downto 0);

begin

  prc_phase_diff : process (clk)
    variable v_diff           : unsigned(G_PHASE_WIDTH-1 downto 0);
    variable v_diff_signed    : signed(G_PHASE_WIDTH-1 downto 0);
  begin
    if rising_edge(clk) then
      if rst = '1' then
        s_error_reg       <= (others => '0');
        phase_error_valid <= '0';
      else
        --------------------------------------------------------------------
        -- Unsigned subtract wraps: same as modular arithmetic on a circle.
        --------------------------------------------------------------------
        v_diff        := reference_phase - feedback_phase;
        v_diff_signed := signed(v_diff);

        --------------------------------------------------------------------
        -- If error is tiny, report zero so PI does not hunt on noise / LSB dither.
        --------------------------------------------------------------------
        if G_DEAD_ZONE_MAX_ABS /= 0 and
           v_diff_signed >= -to_signed(G_DEAD_ZONE_MAX_ABS, G_PHASE_WIDTH) and
           v_diff_signed <=  to_signed(G_DEAD_ZONE_MAX_ABS, G_PHASE_WIDTH) then
          s_error_reg <= (others => '0');

        --------------------------------------------------------------------
        -- Wide error path: keep full signed difference (resize only changes width).
        --------------------------------------------------------------------
        elsif G_ERROR_WIDTH >= G_PHASE_WIDTH then
          s_error_reg <= resize(v_diff_signed, G_ERROR_WIDTH);

        --------------------------------------------------------------------
        -- Narrow error: clamp so signed value fits in G_ERROR_WIDTH bits.
        -- Uses 2**(W-1). If G_ERROR_WIDTH = 32 and G_PHASE_WIDTH > 32, this path
        -- can overflow VHDL integer in simulation — use wide path (error ≥ phase) or W < 32.
        --------------------------------------------------------------------
        elsif v_diff_signed > to_signed(2**(G_ERROR_WIDTH-1)-1, G_PHASE_WIDTH) then
          s_error_reg <= to_signed(2**(G_ERROR_WIDTH-1)-1, G_ERROR_WIDTH);
        elsif v_diff_signed < to_signed(-2**(G_ERROR_WIDTH-1), G_PHASE_WIDTH) then
          s_error_reg <= to_signed(-2**(G_ERROR_WIDTH-1), G_ERROR_WIDTH);
        else
          s_error_reg <= resize(v_diff_signed, G_ERROR_WIDTH);
        end if;

        -- After first post-reset sample, error is meaningful every cycle.
        phase_error_valid <= '1';
      end if;
    end if;
  end process;

  -- Drive output port from register (avoids extra delta-cycle glitches).
  phase_error <= s_error_reg;

end architecture rtl;

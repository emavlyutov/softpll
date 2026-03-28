--------------------------------------------------------------------------------
-- loop_filter.vhd  —  Proportional–Integral (PI) loop filter for a digital PLL
--------------------------------------------------------------------------------
-- Intuition for students:
--   * Proportional (P): "push back" in proportion to *current* error — fast, but
--     alone it cannot cancel a *constant* frequency offset (steady phase ramp).
--   * Integral (I): sum past errors — builds a *bias* that can hold a non-zero
--     phase_inc correction so that phase error goes to (near) zero even when the
--     reference and nominal NCO rate differ.
--
-- Discrete-time implementation (this file):
--   P_term = error >> G_KP_SHIFT     (≈ Kp * error, Kp = 2^-KP_SHIFT)
--   Each clock when error_valid='1':
--        integrator += error >> G_KI_SHIFT    (≈ Ki * error)
--   output = P_term + integrator (after optional clamps).
--
-- error_valid:
--   When '0', integrator holds (e.g. lost reference) — avoids winding up on garbage.
--
-- Anti-windup:
--   Integrator is clamped to ±G_INTEGRATOR_LIMIT (or almost full range if limit=0)
--   so it cannot grow without bound during saturation / long transients.
--
-- output_valid:
--   Registered; updated on the same clock edges as s_out_reg, driven from error_valid.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity loop_filter is
  generic (
    G_ERROR_WIDTH             : natural := 16;
    G_INTEGRATOR_WIDTH        : natural := 32;
    G_OUTPUT_WIDTH            : natural := 32;
    G_KP_SHIFT                : natural := 4;
    G_KI_SHIFT                : natural := 8;
    G_INTEGRATOR_LIMIT        : natural := 0
  );
  port (
    clk                       : in  std_logic;
    rst                       : in  std_logic;
    error                     : in  signed(G_ERROR_WIDTH-1 downto 0);
    error_valid               : in  std_logic;
    output                    : out signed(G_OUTPUT_WIDTH-1 downto 0);
    output_valid              : out std_logic
  );
end entity loop_filter;

architecture rtl of loop_filter is

  ---------------------------------------------------------------------------
  -- Output clamp limits (signed full range for G_OUTPUT_WIDTH).
  ---------------------------------------------------------------------------
  constant C_OUT_MAX          : signed(G_OUTPUT_WIDTH-1 downto 0) :=
    to_signed(2**(G_OUTPUT_WIDTH-1) - 1, G_OUTPUT_WIDTH);
  constant C_OUT_MIN          : signed(G_OUTPUT_WIDTH-1 downto 0) :=
    to_signed(-2**(G_OUTPUT_WIDTH-1), G_OUTPUT_WIDTH);

  ---------------------------------------------------------------------------
  -- f_int_limit_pos: max magnitude for integrator state (either user limit or max).
  ---------------------------------------------------------------------------
  function f_int_limit_pos return signed is
  begin
    if G_INTEGRATOR_LIMIT > 0 then
      return to_signed(G_INTEGRATOR_LIMIT, G_INTEGRATOR_WIDTH);
    else
      return to_signed(2**(G_INTEGRATOR_WIDTH-1) - 1, G_INTEGRATOR_WIDTH);
    end if;
  end function;

  constant C_INT_MAX          : signed(G_INTEGRATOR_WIDTH-1 downto 0) := f_int_limit_pos;
  constant C_INT_MIN          : signed(G_INTEGRATOR_WIDTH-1 downto 0) := -f_int_limit_pos;

  -- I-state: remembers accumulated frequency correction (slow path of PLL).
  signal s_integrator : signed(G_INTEGRATOR_WIDTH-1 downto 0) := (others => '0');

  -- P path: pure combinational from *current* error port (see note in process).
  signal s_p_term             : signed(G_OUTPUT_WIDTH-1 downto 0);

  -- Registered PI sum sent to NCO frequency path.
  signal s_out_reg            : signed(G_OUTPUT_WIDTH-1 downto 0) := (others => '0');
  signal s_valid_reg          : std_logic := '0';

begin

  ---------------------------------------------------------------------------
  -- Combinational proportional term: arithmetic right shift preserves sign.
  ---------------------------------------------------------------------------
  s_p_term <= resize(shift_right(error, G_KP_SHIFT), G_OUTPUT_WIDTH);

  prc_pi_filter : process (clk)
    -- Ki * error implemented as shift; resized to integrator width.
    variable v_ki_term        : signed(G_INTEGRATOR_WIDTH-1 downto 0);
    -- W+1 bits so add cannot overflow before clamp decision.
    variable v_new_int        : signed(G_INTEGRATOR_WIDTH downto 0);
    -- Integrator value *to use this same cycle* for output (avoids off-by-one).
    variable v_int_used       : signed(G_INTEGRATOR_WIDTH-1 downto 0);
    -- W+1 bits for P +       I before output clamp.
    variable v_sum            : signed(G_OUTPUT_WIDTH downto 0);
  begin
    if rising_edge(clk) then
      if rst = '1' then
        s_integrator <= (others => '0');
        s_out_reg    <= (others => '0');
        s_valid_reg  <= '0';
      else
        --------------------------------------------------------------------
        -- Integrator input: only trust error when error_valid = '1'.
        --------------------------------------------------------------------
        v_ki_term  := resize(shift_right(error, G_KI_SHIFT), G_INTEGRATOR_WIDTH);
        v_int_used := s_integrator;

        if error_valid = '1' then
          v_new_int := resize(s_integrator, G_INTEGRATOR_WIDTH+1) +
                       resize(v_ki_term,    G_INTEGRATOR_WIDTH+1);
          if v_new_int > resize(C_INT_MAX, G_INTEGRATOR_WIDTH+1) then
            s_integrator <= C_INT_MAX;
            v_int_used   := C_INT_MAX;
          elsif v_new_int < resize(C_INT_MIN, G_INTEGRATOR_WIDTH+1) then
            s_integrator <= C_INT_MIN;
            v_int_used   := C_INT_MIN;
          else
            s_integrator <= v_new_int(G_INTEGRATOR_WIDTH-1 downto 0);
            v_int_used   := v_new_int(G_INTEGRATOR_WIDTH-1 downto 0);
          end if;
        end if;

        --------------------------------------------------------------------
        -- Output = P(now) + I(updated or held).  v_int_used matches updated I.
        --------------------------------------------------------------------
        v_sum := resize(s_p_term, G_OUTPUT_WIDTH+1) +
                 resize(v_int_used, G_OUTPUT_WIDTH+1);
        if v_sum > resize(C_OUT_MAX, G_OUTPUT_WIDTH+1) then
          s_out_reg <= C_OUT_MAX;
        elsif v_sum < resize(C_OUT_MIN, G_OUTPUT_WIDTH+1) then
          s_out_reg <= C_OUT_MIN;
        else
          s_out_reg <= v_sum(G_OUTPUT_WIDTH-1 downto 0);
        end if;

        -- Tracks whether downstream should treat output as tied to a trusted error.
        s_valid_reg <= error_valid;
      end if;
    end if;
  end process;

  output       <= s_out_reg;
  output_valid <= s_valid_reg;

end architecture rtl;

# Soft PLL (Phase-Locked Loop) - VHDL Implementation

All-digital PLL implemented in programmable logic for FPGA deployment. No dedicated PLL hardware blocks required.

## Architecture

```
Reference Phase ──► [Phase Detector] ──► [PI Loop Filter] ──► [NCO] ──► Output
                            ▲                    │
                            └── Feedback Phase ──┘
```

- **Phase Detector**: Computes signed phase error (reference - feedback), optional dead zone
- **Loop Filter**: PI controller with configurable Kp, Ki and integrator anti-windup
- **NCO**: Numerically Controlled Oscillator with quarter-wave sine LUT or square wave output

## Files

| File | Description |
|------|-------------|
| `rtl/nco.vhd` | NCO with quarter-wave sine ROM (half-sample offset) |
| `rtl/phase_detector.vhd` | Phase subtractor with wrap handling and dead zone |
| `rtl/loop_filter.vhd` | Proportional-Integral filter with anti-windup |
| `rtl/soft_pll.vhd` | Top-level PLL |
| `rtl/ref_phase_gen.vhd` | Converts ref clock to phase (optional, 3-cycle latency) |
| `sim/soft_pll_tb.vhd` | Self-checking testbench |

## Usage

### Generic Parameters (`soft_pll`)

| Parameter | Default | Description |
|-----------|---------|-------------|
| `G_PHASE_WIDTH` | 32 | Phase accumulator width |
| `G_ERROR_WIDTH` | 16 | Phase error word length |
| `G_SINE_WIDTH` | 12 | Sine output width (bits) |
| `G_NOMINAL_INC` | 0x0CCCCCCC | NCO phase increment for center frequency |
| `G_KP_SHIFT` | 4 | Kp = 2^(-G_KP_SHIFT) |
| `G_KI_SHIFT` | 8 | Ki = 2^(-G_KI_SHIFT) |
| `G_USE_SINE_NCO` | true | true = sine output, false = square only |
| `G_PD_DEAD_ZONE_MAX_ABS` | 0 | PD dead zone: \|error\| ≤ this (phase LSBs) → 0; 0 = off |
| `G_LOCK_THRESHOLD` | 256 | Lock detector: \|error\| must be below this (in error LSBs) |
| `G_LOCK_CYCLES` | 1024 | Lock detector: consecutive valid samples below threshold |
| `G_REF_TIMEOUT` | 0 | Reference watchdog: 0 = off; > 0 = unlock after this many clocks without `ref_phase_valid` |
| `G_INTEGRATOR_LIMIT` | 0 | Loop filter integrator anti-windup: 0 = full range; > 0 = clamp to ±value |

### Reference clock range (10 Hz … 300 kHz)

The RTL does **not** hard-limit reference frequency. Operation in **10 Hz–300 kHz** is a **system** requirement satisfied by:

- **System clock** `f_clk` well above the reference (e.g. MHz), so `ref_clk` can be synchronized and edge-detected (`ref_phase_gen`) or so `reference_phase` can be updated each cycle.
- **Matching rates**: choose `G_NOMINAL_INC` so the NCO center frequency matches the reference, and set `ref_phase_gen`'s `G_PHASE_INC_PER_EDGE` so each reference edge advances phase consistently (or drive `reference_phase` accordingly).
- **Loop gains** `G_KP_SHIFT` / `G_KI_SHIFT`: at very low reference rates (10 Hz) updates may be sparse if you only strobe on edges—tune bandwidth for stability.

There is no on-chip frequency meter; validating 10 Hz–300 kHz is the integrator's responsibility (constraints, simulation, lab).

### Phase detector dead zone

`G_PD_DEAD_ZONE_MAX_ABS` (passed to `phase_detector` as `G_DEAD_ZONE_MAX_ABS`) defines a **symmetric** dead zone in **phase LSBs** (same units as the raw phase difference before scaling to `G_ERROR_WIDTH`): if the signed phase error magnitude is ≤ this value, the PD outputs **zero** to reduce limit-cycle chatter near lock. Set to **0** to disable.

### Frequency Relation

```
f_out = (phase_inc × f_clk) / 2^PHASE_WIDTH
```

Example: f_clk = 100 MHz, PHASE_WIDTH = 32, phase_inc = 0x0CCCCCCC (≈ 51.2 MHz)

### Ports

- `reference_phase`: Target phase (drive from ref clock or external source)
- `ref_phase_valid`: Strobe when `reference_phase` is valid
- `locked`: Asserted when |phase error| < `G_LOCK_THRESHOLD` for `G_LOCK_CYCLES` consecutive valid samples
- `phase_out`, `sine_out`, `square_out`: NCO outputs

## Simulation

**ModelSim/Questasim:**
```bash
cd scripts
vsim -do run_sim.do
```

**GHDL:**
```bash
ghdl -a --std=08 rtl/nco.vhd rtl/phase_detector.vhd rtl/loop_filter.vhd rtl/soft_pll.vhd sim/soft_pll_tb.vhd
ghdl -e --std=08 soft_pll_tb
ghdl -r soft_pll_tb --stop-time=100us --wave=wave.ghw
```

## Tuning

- **Bandwidth**: Increase Kp/Ki (smaller shift values) for faster lock, decrease for stability
- **Damping**: Typical Kp > Ki for overdamped response
- **Lock threshold / cycles**: `G_LOCK_THRESHOLD`, `G_LOCK_CYCLES` in `soft_pll`
- **Anti-windup**: `G_INTEGRATOR_LIMIT` — set to a fraction of the output range for meaningful windup protection; 0 = overflow guard only

## Synthesis Notes

- `nco.vhd` uses `ieee.math_real` for sine LUT initialization. Vivado and Quartus typically support this at elaboration. If your tool does not, set `G_USE_SINE_ROM => false` for square-wave-only output.

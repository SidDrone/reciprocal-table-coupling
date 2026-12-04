# l2_divgen_sweep — which rows are valid

Raw output of `scripts/synth_l2_divgen_sweep.tcl` (EXP-082 in `STATUS.md`). `metrics.csv` is
left exactly as the tool wrote it, so use this table to read it.

| Rows | Valid? | Why |
|---|---|---|
| `ref_lut_kernel` | yes | Reproduces Upgrade E exactly (101/46/1/2, WNS +2.315 ns) |
| `r2_int_*` | **yes** | The L13 netlist is bit-exact against true division (0/20,012). Every row shares the one wrapper and layout |
| `r2_frac_*` | no | div_gen's signed fraction is scaled 2^-13 (one bit short of Q2.14), and the wrapper's mapping was wrong |
| `hr_frac_*` | no | Wrong output layout: High_Radix packs {quotient, fraction} contiguously. It's also ~1/3 throughput by design (tready ~3 of 9 cycles), so it isn't a 1-tick/cycle baseline |

The minimum closing point is `r2_int_L13`: a 16-cycle / 128 ns kernel at 128.7 MHz, with 607 LUT,
597 FF, 0 DSP and 0 BRAM. Closure near the boundary is noisy (L16 has only +0.006 ns).

## Phase 2 addendum (24 Oct 2026): `hr_int_*` rows

`-tclargs hrint`: High_Radix in the integer formulation (28-bit dividend = numer << 14, 15-bit
signed divisor, Remainder), the same contract as the valid `r2_int` rows; output layout from the
fixed `dout_layout` (width cross-checked against the generated IP). **Timing, latency and
resources only:** the wrapper ignores tready (valid for Radix2, not for High_Radix), so these rows
carry no functional check and no throughput measurement.

| IP latency | kernel cycles | Slice LUT | FF | DSP | BRAM tiles | WNS | closes 125 |
|---|---|---|---|---|---|---|---|
| 12 | 15 | 358 | 437 | 6 | 1 | −3.911 | no |
| **14** | **17** | 335 | 445 | 6 | 1 | +0.751 | **yes** |
| 16 | 19 | 388 | 489 | 6 | 1 | −0.572 | no |
| 18 | 21 | 387 | 377 | 6 | 1 | +0.646 | yes |
| 20 | 23 | 376 | 472 | 6 | 1 | +0.715 | yes |
| auto (30) | 33 | 426 | 662 | 6 | 1 | +1.036 | yes |

Minimum closing: 17 cycles (vs Radix2 16). Closure is noisy, as for Radix2 (L16 fails between
passing L14 and L18). Throughput: one operand per ~3 cycles was measured in the fractional
configuration (EXP-082); not re-measured for the integer configuration.

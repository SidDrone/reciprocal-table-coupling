# Range–Precision Coupling in FPGA Reciprocal Tables: artifact

RTL, testbenches, scripts and result files for the brief *Range–Precision Coupling in FPGA
Reciprocal Tables* by Siddhant Bhadra, Kunj Goel, Dhruv Bhatt and Govind Prasad (BITS Pilani).

A direct reciprocal table `T[d] = round(2^f / d)` with one shared fixed point couples range and
precision: its worst-case relative error is about `2^(w-f-1)`. The brief prices four places the
exponent can live (shared, per segment, stored per entry, computed by normalizing `d`), gives a
two-line rule that sets the table's range from a denominator trace, and builds all four
placements for order-book imbalance and an NDVI kernel, bit-exact in RTL simulation and on the
routed netlist.

## Layout

| Path | Contents |
|---|---|
| `rtl/` | Verilog: the order-book datapath (`feature_unit_l2*.v`), segmented, stored-exponent and CLZ variants, NDVI kernels (`ndvi_kernels.v`, `ndvi_seg_kernel.v`), the clamp hold gate (`lut_regime_guard.v`) and the full design used for timing simulation (`top.v`) |
| `tb/` | Self-checking testbenches; each compares the DUT against a golden-model vector file |
| `data/` | Generated reciprocal-table initialization files (`.hex`, `.coe`) read by the RTL |
| `scripts/` | Table generators, golden models and vector generators, Vivado synthesis (`synth_*.tcl`), simulation drivers (`sim_*.sh`) and the analysis scripts behind each table and figure |
| `synth_out/` | Synthesis and timing results (`metrics.csv` per study) |
| `sim_out/` | Verification summaries and logs (vector counts, mismatches) |
| `paper/` | Result tables written by the analysis scripts, and SHA-256 hashes of the Tardis.dev inputs |
| `captures/` | Logic-analyzer (ILA) capture of the board build's handshake-to-decision latency |
| `constraints/` | Board constraints for the full design |

## Where each result comes from

| Result in the brief | Script(s) | Result file(s) |
|---|---|---|
| Fig. 1(a) design map | `scripts/gen_fig_design_map.py` (uses `wlo_baseline.py`) | `synth_out/l2_alt_kernels/metrics.csv` |
| Fig. 1(b), *Across devices* | `scripts/run_expc_devices.sh`, `scripts/synth_expc_point.tcl` | `synth_out/expc_devices/metrics.csv` |
| Fig. 2 datapath | — | `rtl/feature_unit_l2.v`, `rtl/recip_lut.v`, `rtl/lut_regime_guard.v` |
| Equal-mean-error premium, Eq. (6) tests | `scripts/mean_premium.py`, `scripts/mean_premium_fsweep.py` | `paper/notes/mean_premium.csv`, `paper/notes/mean_premium_fsweep.csv` |
| Segmented vs. stored BRAM map (bit-count model) | `scripts/wp_bram_map.py` | `paper/notes/wp_bram_map.csv`, `.txt` |
| Table I and *Against WLO* (address width) | `scripts/wlo_baseline.py`, `scripts/wlo_cost_recheck.py` | `paper/wlo_baseline.csv`, `paper/notes/wlo_cost_recheck.csv` |
| Fraction width from two moments; worst-case vs. 99th-percentile breakdown | `scripts/wlo_f_probe.py` | `paper/notes/wlo_f_probe.csv` |
| Table I, NDVI biome scenes | `scripts/ndvi_more_scenes.py` | `paper/ndvi/more_scenes.csv`, `.json` |
| Table I, multi-day transfer | `scripts/lob_transfer.py` | `paper/lob/transfer_days.csv`, `transfer_pairs.csv`, `transfer_summary.json` |
| Table II, shared / stored / CLZ rows (incl. the 24-bit pre-shift CLZ) | `scripts/synth_l2_alt_kernels.tcl`, `scripts/synth_exp109.tcl` | `synth_out/l2_alt_kernels/metrics.csv`, `synth_out/exp109/metrics.csv` |
| Table II, segmented rows | `scripts/synth_l2_seg_kernels.tcl`, `scripts/seg_family_analysis.py` | `synth_out/l2_seg_q17/metrics.csv`, `sim_out/l2_seg_q17/seg_family_analysis.txt` |
| Table II, vendor divider | `scripts/synth_l2_divgen_sweep.tcl`, `scripts/sim_l2_divgen.sh` | `synth_out/l2_divgen_sweep/README.md` |
| Table II, MAE and flips | `scripts/arch_accuracy.py`, `scripts/eval_l2_clz_accuracy.py`, `scripts/gen_l2_clz_post_vectors.py --mae` | `paper/l2_clz_accuracy_summary.csv`, `sim_out/l2_seg_q17/seg_family_analysis.txt` |
| Segmented tables across 37 workloads (d\* test) | `scripts/seg_workloads.py` | `paper/notes/seg_workloads.csv` |
| Table III, NDVI on Spartan-7 | `scripts/synth_ndvi_kernels.tcl`, `scripts/synth_exp109.tcl`, `scripts/gen_ndvi_vectors.py` | `synth_out/ndvi_kernels/metrics.csv`, `synth_out/exp109/metrics.csv`, `paper/notes/ndvi_kernel_accuracy.csv` |
| Bit-exact verification, RTL and routed netlist | `scripts/sim_l2_*_exact.sh`, `scripts/sim_*_netlist.sh`, `scripts/sim_ndvi_exact.sh`, `scripts/sim_exp109.sh` | `sim_out/**/` summaries and logs |
| Post-route timing simulation of the full design | `scripts/synth_top_timesim.tcl`, `scripts/sim_top_timesim.sh` | `synth_out/top_timesim/metrics.csv`, `sim_out/top_timesim/full/summary.txt` |
| 8-cycle latency on hardware (16-bit build) | — | `captures/l2_handshake.csv` |

## Input data (not redistributed)

- **Order books (equities):** LOBSTER 5-level sample files for 2012-06-21 (AAPL, AMZN, GOOG,
  INTC, MSFT), from <https://data.lobsterdata.com/info/DataSamples.php>. Convert with
  `scripts/convert_lobster_orderbook.py`; check with `scripts/check_lobster_consistency.py`.
- **Order books (crypto):** Tardis.dev free Deribit `book_snapshot_5` files for BTC-PERPETUAL and
  ETH-PERPETUAL on the first day of each month of 2024, placed under `data/external/tardis/`.
  Verify with `paper/lob/tardis_SHA256SUMS.txt`.
- **NDVI scenes:** Sentinel-2 L2A surface reflectance (contains modified Copernicus Sentinel data
  2021). `scripts/ndvi_more_scenes.py` selects and fetches scenes through the Earth Search STAC
  API.

Scripts that need these inputs expect them at the paths noted in each script's header.

## Tools

- Xilinx/AMD Vivado 2025.2 (synthesis, implementation, `xsim`); all results are routed out of
  context at speed grade -1.
- Python 3 with `numpy`, `pandas`, `matplotlib` and `rasterio`.
- The simulation drivers are bash scripts, run here under Git Bash on Windows.

## License

MIT; see [`LICENSE`](LICENSE). The license covers the code, RTL and result files in this
repository, not the third-party input data listed above, which keeps its own terms.

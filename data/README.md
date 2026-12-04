# Data Notes

This directory now contains both the raw downloaded sample and the repo-ready CSVs for the current project workflow.

## Source Used

- Official LOBSTER 5-level sample ZIP:
  `https://data.lobsterdata.com/info/sample/LOBSTER_SampleFile_AAPL_2012-06-21_5.zip`
- Official LOBSTER docs:
  - `https://data.lobsterdata.com/info/DataSamples.php`
  - `https://data.lobsterdata.com/info/DataStructure.php`

## Files

- `LOBSTER_SampleFile_AAPL_2012-06-21_5.zip`
  Official downloaded archive.
- `LOBSTER_SampleFile_INTC_2012-06-21_5.zip`
  Official downloaded archive for the second-dataset comparison.
- `lobster_aapl_5/`
  Extracted official sample contents:
  - `AAPL_2012-06-21_34200000_57600000_orderbook_5.csv`
  - `AAPL_2012-06-21_34200000_57600000_message_5.csv`
  - `LOBSTER_SampleFiles_ReadMe.txt`
- `lobster_intc_5/`
  Extracted official sample contents:
  - `INTC_2012-06-21_34200000_57600000_orderbook_5.csv`
  - `INTC_2012-06-21_34200000_57600000_message_5.csv`
  - `LOBSTER_SampleFiles_ReadMe.txt`
- `tick_data_full_aapl_lobster_2012-06-21.csv`
  Full repo-schema conversion of the LOBSTER orderbook file.
- `tick_data_full_intc_lobster_2012-06-21.csv`
  Full repo-schema conversion of the second official LOBSTER sample.
- `tick_data.csv`
  Working project dataset. This is a 100-row curated subset for lab/software use.
- `tick_data_template.csv`
  Header-only schema template.

## Repo Schema

The repo expects:

- `bid_price_0, bid_vol_0, ... bid_price_4, bid_vol_4`
- `ask_price_0, ask_vol_0, ... ask_price_4, ask_vol_4`

This matches `sw/axi_tx.py` and the AXI ingestion path.

## Conversion Performed

The official LOBSTER `orderbook_5.csv` was converted into the repo schema as follows:

1. Read the 20 LOBSTER columns as alternating ask/bid pairs per level:
   - `ask_price_0, ask_vol_0, bid_price_0, bid_vol_0, ... ask_price_4, ask_vol_4, bid_price_4, bid_vol_4`
2. Reordered columns into the repo format:
   - all bids first, then all asks
3. Converted LOBSTER prices from integer `price * 10000` into integer price values by `round(price / 10000)`
4. Kept raw volume integers unchanged

The conversion is now reproducible via:

- `scripts/convert_lobster_orderbook.py --input <orderbook_5.csv> --output <repo_csv>`

Prices are currently carried through the software / AXI path for packet completeness, but the present RTL feature units only consume volume fields.

## Why `tick_data.csv` Is Small

The original converted file has 301,587 rows, which is useful for analysis but awkward for quick lab bring-up and manual sanity checks.

The working `tick_data.csv` was therefore reduced to 100 rows by:

1. Computing L1 OBI for every row as:
   - `obi = (bid_vol_0 + ... + bid_vol_4) - (ask_vol_0 + ... + ask_vol_4)`
2. Sorting rows by this OBI value
3. Selecting 100 evenly spaced samples across that sorted OBI distribution
4. Restoring those chosen rows to original chronological order before export

This gives a compact file with a broader spread of imbalance values than simply taking the first 100 rows.

## Sanity Checks Completed

- `sw/sw_baseline_l1.cpp` compiled locally with `g++`
- `sw/sw_baseline_l1.exe --csv data/tick_data.csv` ran successfully
- Observed on the 100-row working subset:
  - tick count: `100`
  - OBI min: `-1633`
  - OBI max: `2385`
  - OBI mean: `115.700`

## Notes

- The full converted file is preserved specifically so later clamping-frequency and threshold-tuning analysis can use more than the 100-row working subset.
- Volumes above `1023` are intentionally retained in CSV form; quantisation/clamping happens in the software/AXI ingestion path to mirror the RTL design decision.

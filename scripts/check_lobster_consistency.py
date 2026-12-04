#!/usr/bin/env python3
"""
Internal-consistency checks for mirror-sourced LOBSTER samples vs the two
byte/format-verified tickers (AAPL, INTC). Confirms the MSFT/AMZN/GOOG files
pulled from the HF mirror are structurally sound before they back the 5x5.

Checks per ticker:
 - message<->orderbook row match (LOBSTER pairs them 1:1)
 - timestamps: monotic non-decreasing, and within the session window
   [34200, 57600] s (09:30-16:00)
 - event-type distribution (col 2) vs the verified AAPL/INTC shape
LOBSTER message cols: Time, EventType, OrderID, Size, Price, Direction.
"""
from __future__ import annotations
import sys
from pathlib import Path
import numpy as np
import pandas as pd

SESSION_LO, SESSION_HI = 34200.0, 57600.0
TICKERS = ["AAPL", "INTC", "MSFT", "AMZN", "GOOG"]
TYPE_LABELS = {1: "new", 2: "cancel", 3: "delete", 4: "exec_vis", 5: "exec_hid", 6: "cross", 7: "halt"}


def paths(t: str):
    d = Path("data") / f"lobster_{t.lower()}_5"
    stem = f"{t}_2012-06-21_34200000_57600000"
    return d / f"{stem}_message_5.csv", d / f"{stem}_orderbook_5.csv"


def check(t: str) -> dict:
    msg_p, ob_p = paths(t)
    msg = pd.read_csv(msg_p, header=None, usecols=[0, 1], names=["time", "type"])
    ob_rows = sum(1 for _ in open(ob_p, "rb"))
    time = msg["time"].to_numpy()
    typ = msg["type"].to_numpy()
    n = len(msg)
    monotonic = bool(np.all(np.diff(time) >= 0))
    in_session = int(np.count_nonzero((time >= SESSION_LO) & (time <= SESSION_HI)))
    dist = {int(k): int(v) for k, v in zip(*np.unique(typ, return_counts=True))}
    return {
        "ticker": t, "msg_rows": n, "ob_rows": ob_rows, "rows_match": n == ob_rows,
        "t_min": float(time.min()), "t_max": float(time.max()),
        "monotonic": monotonic, "in_session_pct": 100.0 * in_session / n,
        "dist": dist,
    }


def main() -> int:
    results = [check(t) for t in TICKERS]
    print(f"{'ticker':6} {'msg':>8} {'ob':>8} {'rows=':>6} {'mono':>5} "
          f"{'t_min':>10} {'t_max':>10} {'in_sess%':>9}")
    all_ok = True
    for r in results:
        ok = r["rows_match"] and r["monotonic"] and r["in_session_pct"] == 100.0
        all_ok &= ok
        print(f"{r['ticker']:6} {r['msg_rows']:>8} {r['ob_rows']:>8} "
              f"{str(r['rows_match']):>6} {str(r['monotonic']):>5} "
              f"{r['t_min']:>10.1f} {r['t_max']:>10.1f} {r['in_session_pct']:>9.4f}")
    print("\nevent-type distribution (% of messages):")
    all_types = sorted({k for r in results for k in r["dist"]})
    hdr = "ticker " + " ".join(f"{TYPE_LABELS.get(k, k):>9}" for k in all_types)
    print(hdr)
    for r in results:
        row = f"{r['ticker']:6} " + " ".join(
            f"{100.0 * r['dist'].get(k, 0) / r['msg_rows']:>9.3f}" for k in all_types)
        print(row)
    print(f"\nALL STRUCTURAL CHECKS PASS: {all_ok}")
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())

"""
gen_recip_lut.py - Generate reciprocal LUT init files for RTL and HLS.

The repo now uses five reciprocal tables:
  - L2 direct-index (Q2.16, adopted): 12-bit / 4096-entry x 18-bit table (EXP-083)
  - L2 direct-index:       12-bit / 4096-entry table (Q2.14; board-measured build)
  - L2 direct-index (13b): 13-bit / 8192-entry table (13-bit synthesis point)
  - L2 CLZ-normalised:      8-bit / 256-entry mantissa table
  - L3 direct-index:       14-bit / 16384-entry table

For the direct-index tables (entry width = frac_bits + 2):
    entry[d] = round((1 / d) * 2^frac_bits), with d=0 saturated to 2^(frac_bits+2) - 1
The Q1.f tables (EXP-104) store the same entries in frac_bits + 1 bits: every entry
for d >= 1 is <= 2^frac_bits, and entry 0 is read only when numer = 0 (d = 0), so it
is 0 there and the top bit of the Q2.f word is never needed.

For the CLZ-normalised table:
    entry[i] = round((1 / (1 + i / 2^MANT_BITS)) * 2^22)

Outputs:
    data/recip_lut_l2_q16.coe      - L2 direct-index Q2.16 / 18-bit COE (adopted)
    data/recip_lut_l2_q16.hex      - L2 direct-index Q2.16 / 18-bit plain hex (adopted)
    data/recip_lut.coe             - L2 direct-index COE file
    data/recip_lut.hex             - L2 direct-index plain hex
    data/recip_lut_l2_13bit.coe    - L2 13-bit/8192 COE (13-bit synthesis point)
    data/recip_lut_l2_13bit.hex    - L2 13-bit/8192 plain hex
    data/recip_lut_l2_clz.coe      - L2 CLZ mantissa COE file
    data/recip_lut_l2_clz.hex      - L2 CLZ mantissa plain hex
    data/recip_lut_l3.coe          - L3 direct-index COE file
    data/recip_lut_l3.hex          - L3 direct-index plain hex
    hls/recip_lut_l2_table.h       - HLS header for the adopted L2 baseline
    hls/recip_lut_l2_clz_table.h   - HLS header for the CLZ side architecture
"""

from pathlib import Path


L2_ADDR_BITS = 12
L2_CLZ_ADDR_BITS = 8
L3_ADDR_BITS = 14
DATA_BITS = 16
FRAC_BITS = 14
L2_CLZ_DATA_BITS = 24
L2_CLZ_FRAC_BITS = 22
MAX_VAL = (1 << DATA_BITS) - 1
SCALE = 1 << FRAC_BITS
L2_CLZ_MAX_VAL = (1 << L2_CLZ_DATA_BITS) - 1
L2_CLZ_SCALE = 1 << L2_CLZ_FRAC_BITS

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"
HLS_DIR = REPO_ROOT / "hls"


def reciprocal_fixed(denom: int) -> int:
    if denom == 0:
        return MAX_VAL
    return min(round(SCALE / denom), MAX_VAL)


def reciprocal_fixed_q(denom: int, frac_bits: int) -> int:
    max_val = (1 << (frac_bits + 2)) - 1
    if denom == 0:
        return max_val
    return min(round((1 << frac_bits) / denom), max_val)


def write_direct_lut_q1(addr_bits: int, hex_name: str, label: str, frac_bits: int):
    """Q1.f direct table in frac_bits + 1 bits (EXP-104); entries for d >= 1 as Q2.f."""
    data_bits = frac_bits + 1
    entries = [0] + [round((1 << frac_bits) / d) for d in range(1, 1 << addr_bits)]
    assert entries[1] == 1 << frac_bits and max(entries) < 1 << data_bits
    write_hex(entries, DATA_DIR / hex_name, data_bits)
    print(f"{label}: wrote {len(entries)} x {data_bits}-bit (Q1.{frac_bits}) entries to {DATA_DIR / hex_name}")
    return entries


def reciprocal_norm_fixed(index: int, mant_bits: int) -> int:
    mantissa = 1.0 + (index / float(1 << mant_bits))
    return min(round(L2_CLZ_SCALE / mantissa), L2_CLZ_MAX_VAL)


def write_hex(entries, path: Path, data_bits: int) -> None:
    hex_digits = (data_bits + 3) // 4
    with path.open("w", encoding="ascii") as handle:
        for value in entries:
            handle.write(f"{value:0{hex_digits}X}\n")


def write_coe(entries, path: Path, header_lines, data_bits: int) -> None:
    hex_digits = (data_bits + 3) // 4
    with path.open("w", encoding="ascii") as handle:
        for line in header_lines:
            handle.write(f"{line}\n")
        handle.write("memory_initialization_radix=16;\n")
        handle.write("memory_initialization_vector=\n")
        for i, value in enumerate(entries):
            comma = "," if i < len(entries) - 1 else ";"
            handle.write(f"{value:0{hex_digits}X}{comma}\n")

def write_hls_header(entries, path: Path, symbol: str, banner: str, data_bits: int) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    guard = f"{symbol}_H_".upper()
    hex_digits = (data_bits + 3) // 4
    with path.open("w", encoding="ascii") as handle:
        handle.write(f"#ifndef {guard}\n")
        handle.write(f"#define {guard}\n\n")
        handle.write('#include "ap_int.h"\n\n')
        handle.write(f"// {banner}\n")
        handle.write(f"static const ap_uint<{data_bits}> {symbol}[{len(entries)}] = {{\n")
        for idx, value in enumerate(entries):
            suffix = "," if idx < len(entries) - 1 else ""
            if idx % 8 == 0:
                handle.write("    ")
            handle.write(f"0x{value:0{hex_digits}X}{suffix}")
            if idx % 8 == 7 or idx == len(entries) - 1:
                handle.write("\n")
            else:
                handle.write(" ")
        handle.write("};\n\n")
        handle.write(f"#endif  // {guard}\n")


def write_direct_lut(addr_bits: int, coe_name: str, hex_name: str, label: str,
                     frac_bits: int = FRAC_BITS):
    data_bits = frac_bits + 2
    scale = 1 << frac_bits
    max_val = (1 << data_bits) - 1
    entries = [reciprocal_fixed_q(d, frac_bits) for d in range(1 << addr_bits)]
    if frac_bits == FRAC_BITS:
        assert entries == [reciprocal_fixed(d) for d in range(1 << addr_bits)]

    assert entries[0] == max_val, f"{label} d=0 should saturate, got {entries[0]}"
    assert entries[1] == scale, f"{label} 1/1 should be {scale}, got {entries[1]}"
    assert entries[2] == scale // 2, f"{label} 1/2 should be {scale//2}, got {entries[2]}"

    coe_path = DATA_DIR / coe_name
    hex_path = DATA_DIR / hex_name

    write_coe(
        entries,
        coe_path,
        [
            f"; Reciprocal LUT - {1 << addr_bits} x {data_bits}-bit fixed-point (Q2.{frac_bits})",
            f"; Entry d: round(2^{frac_bits} / d), d=0 saturates to 0x{max_val:X}",
        ],
        data_bits,
    )
    write_hex(entries, hex_path, data_bits)

    print(f"{label}: wrote {len(entries)} entries to {coe_path}")
    print(f"{label}: wrote {len(entries)} entries to {hex_path}")
    print(f"  d=0:        0x{entries[0]:04X} (saturated)")
    print(f"  d=1:        0x{entries[1]:04X} = {entries[1]/scale:.6f}")
    print(f"  d=2:        0x{entries[2]:04X} = {entries[2]/scale:.6f}")
    print(f"  d=1023:     0x{entries[1023]:04X} = {entries[1023]/scale:.6f}")
    if len(entries) > 4095:
        print(f"  d=4095:     0x{entries[4095]:04X} = {entries[4095]/scale:.6f}")
    if len(entries) > 8191:
        print(f"  d=8191:     0x{entries[8191]:04X} = {entries[8191]/scale:.6f}")
    if len(entries) > 16383:
        print(f"  d=16383:    0x{entries[16383]:04X} = {entries[16383]/scale:.6f}")
    return entries


def write_clz_lut(addr_bits: int, coe_name: str, hex_name: str, label: str):
    entries = [reciprocal_norm_fixed(i, addr_bits) for i in range(1 << addr_bits)]

    assert entries[0] == L2_CLZ_SCALE, f"{label} index 0 should be 1.0, got {entries[0]}"
    assert entries[-1] < entries[0], f"{label} should decrease with index"

    coe_path = DATA_DIR / coe_name
    hex_path = DATA_DIR / hex_name

    write_coe(
        entries,
        coe_path,
        [
            f"; CLZ-normalised reciprocal LUT - {1 << addr_bits} x {L2_CLZ_DATA_BITS}-bit fixed-point",
            "; Entry i: round(2^22 / (1 + i / 2^ADDR_BITS))",
        ],
        L2_CLZ_DATA_BITS,
    )
    write_hex(entries, hex_path, L2_CLZ_DATA_BITS)

    print(f"{label}: wrote {len(entries)} entries to {coe_path}")
    print(f"{label}: wrote {len(entries)} entries to {hex_path}")
    print(f"  idx=0:      0x{entries[0]:06X} = {entries[0]/L2_CLZ_SCALE:.6f}")
    print(f"  idx=64:     0x{entries[64]:06X} = {entries[64]/L2_CLZ_SCALE:.6f}")
    print(f"  idx=128:    0x{entries[128]:06X} = {entries[128]/L2_CLZ_SCALE:.6f}")
    print(f"  idx=255:    0x{entries[255]:06X} = {entries[255]/L2_CLZ_SCALE:.6f}")
    return entries


def main():
    HLS_DIR.mkdir(parents=True, exist_ok=True)

    l2_entries = write_direct_lut(L2_ADDR_BITS, "recip_lut.coe", "recip_lut.hex", "L2")
    write_hls_header(
        l2_entries,
        HLS_DIR / "recip_lut_l2_table.h",
        "L2_RECIP_LUT",
        "Generated from scripts/gen_recip_lut.py. Mirrors data/recip_lut.hex.",
        DATA_BITS,
    )
    print()

    l2_clz_entries = write_clz_lut(
        L2_CLZ_ADDR_BITS,
        "recip_lut_l2_clz.coe",
        "recip_lut_l2_clz.hex",
        "L2 CLZ",
    )
    write_hls_header(
        l2_clz_entries,
        HLS_DIR / "recip_lut_l2_clz_table.h",
        "L2_CLZ_RECIP_LUT",
        "Generated from scripts/gen_recip_lut.py. Mirrors data/recip_lut_l2_clz.hex.",
        L2_CLZ_DATA_BITS,
    )
    print()

    write_direct_lut(L3_ADDR_BITS, "recip_lut_l3.coe", "recip_lut_l3.hex", "L3")
    print()

    # 13-bit / 8192-entry L2 reciprocal LUT: the pre-freeze "13-bit synthesis
    # point" (Vivado-only). Makes every methodology-prescribed width across the
    # three domains (equity 12b / NDVI-Geneva 13b / NDVI-Sahara 14b) synthesis-
    # and timing-verifiable at 125 MHz. Same Q2.14 16-bit format as the 12-bit
    # table; only the address depth changes. RTL-synth only (no HLS header).
    write_direct_lut(13, "recip_lut_l2_13bit.coe", "recip_lut_l2_13bit.hex", "L2_13BIT")
    print()

    # Adopted L2 table (EXP-083): same 4096 depth, 18-bit Q2.16 entries. The
    # 1K x 18 RAMB18 aspect makes the two extra fraction bits free (4 BRAM18
    # either way); feature_unit_l2 rounds the product back to Q2.14.
    write_direct_lut(L2_ADDR_BITS, "recip_lut_l2_q16.coe", "recip_lut_l2_q16.hex", "L2_Q16",
                     frac_bits=16)
    print()

    # Design-map point (EXP-095): the shared-point table the coupling law asks for
    # at w = 13 and delta = 3.1% (f = w - 1 + 5 = 17, 19-bit entries), the case
    # that crosses the 18-bit BRAM word. Compared against the stored-shift table at
    # the same depth (scripts/gen_recip_lut_ss.py --addr-w 13). Not deployed.
    write_direct_lut(13, "recip_lut_l2_w13_q17.coe", "recip_lut_l2_w13_q17.hex", "L2_W13_Q17",
                     frac_bits=17)
    print()

    # Design-map point (EXP-099): the NDVI range, w = 14, at the same delta = 3.1%
    # (f = 18, 20-bit entries), against gen_recip_lut_ss.py --addr-w 14 --mant-w 5.
    write_direct_lut(14, "recip_lut_l2_w14_q18.coe", "recip_lut_l2_w14_q18.hex", "L2_W14_Q18",
                     frac_bits=18)
    print()

    # EXP-104: the same shared-exponent tables without the unneeded top bit (Q1.f,
    # f + 1 bits): the rule's w = 12 table at f = 17 (the 18-bit word filled), and
    # the w = 13 / 14 equal-delta points; w = 14, f = 17 is the 18-bit delta* point.
    write_direct_lut_q1(12, "recip_lut_l2_q1_17.hex", "L2_Q1_17", 17)
    write_direct_lut_q1(13, "recip_lut_l2_w13_q1_17.hex", "L2_W13_Q1_17", 17)
    write_direct_lut_q1(14, "recip_lut_l2_w14_q1_18.hex", "L2_W14_Q1_18", 18)
    write_direct_lut_q1(14, "recip_lut_l2_w14_q1_17.hex", "L2_W14_Q1_17", 17)


if __name__ == "__main__":
    main()

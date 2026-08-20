#!/usr/bin/env python
"""Load pulled Google Sheet CSVs (data/raw/*.csv) into DuckDB and build the
cleaned relational schema on top of them.

Each source sheet sometimes has a side pivot-table or a column-legend block
tacked on after the real data (separated by a blank row). We trim at the
first fully-blank row so only the real data table gets loaded.

Usage:
    pixi run build
    python scripts/build_db.py [--db PATH]
"""
import argparse
import csv
import re
from pathlib import Path

import duckdb
import pandas as pd
import yaml

ROOT = Path(__file__).resolve().parent.parent
CONFIG_PATH = ROOT / "config" / "sheets.yaml"
RAW_DIR = ROOT / "data" / "raw"
SCHEMA_SQL = ROOT / "sql" / "schema.sql"
DEFAULT_DB = ROOT / "sampledb.duckdb"

# Some sheets use slightly different header text for the same logical
# column across tables. Normalize to the canonical name used in sql/schema.sql.
COLUMN_ALIASES = {
    "raw_animal_metadata": {"sample_id": "sample_name"},
}


def normalize_colname(name: str) -> str:
    name = name.strip().lower()
    name = re.sub(r"[^\w]+", "_", name)
    name = re.sub(r"_+", "_", name).strip("_")
    return name or "col"


def load_data_block(csv_path: Path) -> pd.DataFrame:
    """Read a sheet CSV, keeping only the header row + contiguous data rows
    up to (not including) the first fully-blank row. This drops any trailing
    pivot/summary tables or legend blocks placed lower in the same sheet."""
    with csv_path.open(newline="", encoding="utf-8") as f:
        rows = list(csv.reader(f))
    if not rows:
        return pd.DataFrame()

    header = rows[0]
    # trim trailing empty header cells
    last_real = max((i for i, h in enumerate(header) if h.strip()), default=-1)
    header = header[: last_real + 1]
    ncols = len(header)
    colnames = [normalize_colname(h) for h in header]
    # de-dupe any repeated normalized names
    seen = {}
    for i, c in enumerate(colnames):
        if c in seen:
            seen[c] += 1
            colnames[i] = f"{c}_{seen[c]}"
        else:
            seen[c] = 0

    data_rows = []
    for row in rows[1:]:
        if not any(cell.strip() for cell in row):
            break
        row = (row + [""] * ncols)[:ncols]
        data_rows.append(row)

    return pd.DataFrame(data_rows, columns=colnames)


def load_wood_frog_spore_qpcr(csv_path: Path) -> pd.DataFrame:
    """This sheet has a two-row header: row 0 has group labels
    ("Inoculation attempt #1", ...) spanning 6 columns each, row 1 has the
    real per-column field names (Animal ID, Sample 1, qPCR, Spore shoot,
    Sample 2, qPCR, Spore shoot, repeated per attempt). The generic loader
    would grab row 0 as the header, which is mostly blank. Unpivot into one
    row per (animal, inoculation attempt, sample slot) instead."""
    with csv_path.open(newline="", encoding="utf-8") as f:
        rows = list(csv.reader(f))
    if len(rows) < 3:
        return pd.DataFrame()
    group_row, field_row, data_rows = rows[0], rows[1], rows[2:]

    attempts = []
    current = None
    for cell in group_row:
        if cell.strip():
            m = re.search(r"(\d+)", cell)
            current = int(m.group(1)) if m else current
        attempts.append(current)

    records = []
    for row in data_rows:
        if not any(c.strip() for c in row):
            continue
        animal_id = row[0].strip() if row else ""
        if not animal_id:
            continue
        col = 1
        while col + 2 < len(field_row):
            fname = normalize_colname(field_row[col])
            attempt = attempts[col] if col < len(attempts) else None
            sample_slot = 1 if fname == "sample_1" else (2 if fname == "sample_2" else None)
            if attempt is not None and sample_slot is not None:
                sample_id = row[col].strip() if col < len(row) else ""
                qpcr = row[col + 1].strip() if col + 1 < len(row) else ""
                spore = row[col + 2].strip() if col + 2 < len(row) else ""
                if sample_id or qpcr or spore:
                    records.append(
                        {
                            "sample_name": animal_id,
                            "inoculation_attempt": attempt,
                            "sample_slot": sample_slot,
                            "inoculated_sample_id": sample_id or None,
                            "qpcr_positive": qpcr or None,
                            "spore_shoot_positive": spore or None,
                        }
                    )
            col += 3
    return pd.DataFrame(records)


# Sheets whose layout the generic header/blank-row loader can't handle
# correctly (e.g. multi-row headers). Each maps to a function that returns
# an already-clean DataFrame in place of load_data_block().
SPECIAL_LOADERS = {
    "raw_wood_frog_spore_qpcr": load_wood_frog_spore_qpcr,
}


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", default=str(DEFAULT_DB))
    args = parser.parse_args()

    config = yaml.safe_load(CONFIG_PATH.read_text())
    entries = config.get("core_tables", []) + config.get("extra_tables", [])

    con = duckdb.connect(args.db)

    print(f"Loading raw tables into {args.db}")
    for entry in entries:
        csv_path = RAW_DIR / f"{entry['raw_table']}.csv"
        if not csv_path.exists():
            print(f"  SKIP {entry['name']}: {csv_path.relative_to(ROOT)} not found (run `pixi run pull` first)")
            continue
        loader = SPECIAL_LOADERS.get(entry["raw_table"], load_data_block)
        df = loader(csv_path)
        df = df.rename(columns=COLUMN_ALIASES.get(entry["raw_table"], {}))
        con.register("df_tmp", df)
        con.execute(f"CREATE OR REPLACE TABLE {entry['raw_table']} AS SELECT * FROM df_tmp")
        con.unregister("df_tmp")
        print(f"  {entry['raw_table']}: {len(df)} rows, {len(df.columns)} cols -> {list(df.columns)}")

    if SCHEMA_SQL.exists():
        print(f"\nApplying {SCHEMA_SQL.relative_to(ROOT)} ...")
        con.execute(SCHEMA_SQL.read_text())
        print("Done.")
    else:
        print(f"\nNo {SCHEMA_SQL.relative_to(ROOT)} found; raw tables only.")

    con.close()


if __name__ == "__main__":
    main()

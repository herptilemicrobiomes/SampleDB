#!/usr/bin/env python
"""Export curated, public-safe tables from sampledb.duckdb to Parquet for
the GitHub Pages dashboard (dashboard/data/*.parquet), which loads them
client-side via duckdb-wasm.

This repo is public: only run this after checking sql/dashboard_export.sql
still matches what's safe to publish (rounded GPS, no exact site/notes/
collector, summary counts only for lab data).

Usage:
    pixi run dashboard-export
    python scripts/export_dashboard_data.py [--db PATH]
"""
import argparse
from pathlib import Path

import duckdb

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_DB = ROOT / "sampledb.duckdb"
DASHBOARD_SQL = ROOT / "sql" / "dashboard_export.sql"
DATA_DIR = ROOT / "dashboard" / "data"

TABLES = ["dashboard_animals", "dashboard_biosample_summary", "dashboard_biosamples"]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", default=str(DEFAULT_DB))
    args = parser.parse_args()

    con = duckdb.connect(args.db)
    con.execute(DASHBOARD_SQL.read_text())

    DATA_DIR.mkdir(parents=True, exist_ok=True)
    for table in TABLES:
        out_path = DATA_DIR / f"{table}.parquet"
        con.execute(f"COPY {table} TO '{out_path}' (FORMAT PARQUET)")
        n = con.sql(f"SELECT count(*) FROM {table}").fetchone()[0]
        print(f"  {table}: {n} rows -> {out_path.relative_to(ROOT)}")

    con.close()


if __name__ == "__main__":
    main()

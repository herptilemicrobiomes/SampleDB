#!/usr/bin/env python
"""Pull Google Sheets listed in config/sheets.yaml down to local CSVs.

Requires a Google service-account JSON key at credentials/service_account.json
(override with GOOGLE_SERVICE_ACCOUNT_JSON env var), and that service
account's email must have at least Viewer access to each sheet (or to the
parent Drive folder).

Usage:
    pixi run pull
    python scripts/pull_sheets.py [--only NAME ...]
"""
import argparse
import os
import sys
from pathlib import Path

import gspread
import yaml
from google.oauth2.service_account import Credentials

ROOT = Path(__file__).resolve().parent.parent
CONFIG_PATH = ROOT / "config" / "sheets.yaml"
RAW_DIR = ROOT / "data" / "raw"
SCOPES = [
    "https://www.googleapis.com/auth/spreadsheets.readonly",
    "https://www.googleapis.com/auth/drive.readonly",
]


def get_client() -> gspread.Client:
    key_path = Path(
        os.environ.get(
            "GOOGLE_SERVICE_ACCOUNT_JSON",
            ROOT / "credentials" / "service_account.json",
        )
    )
    if not key_path.exists():
        sys.exit(
            f"Service account key not found at {key_path}.\n"
            "See README.md for how to create one and share the sheets with it."
        )
    creds = Credentials.from_service_account_file(str(key_path), scopes=SCOPES)
    return gspread.authorize(creds)


def pull_one(client: gspread.Client, entry: dict) -> None:
    sheet_id = entry["sheet_id"]
    worksheet_name = entry.get("worksheet")
    raw_table = entry["raw_table"]

    sh = client.open_by_key(sheet_id)
    ws = sh.worksheet(worksheet_name) if worksheet_name else sh.sheet1

    values = ws.get_all_values()
    out_path = RAW_DIR / f"{raw_table}.csv"
    RAW_DIR.mkdir(parents=True, exist_ok=True)

    import csv

    with out_path.open("w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f)
        writer.writerows(values)

    print(f"  {entry['name']}: {len(values)} rows -> {out_path.relative_to(ROOT)}")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--only",
        nargs="*",
        default=None,
        help="Only pull these table names (matches config 'name' field)",
    )
    args = parser.parse_args()

    config = yaml.safe_load(CONFIG_PATH.read_text())
    entries = config.get("core_tables", []) + config.get("extra_tables", [])
    if args.only:
        entries = [e for e in entries if e["name"] in args.only]
        if not entries:
            sys.exit(f"No matching table names in config for --only {args.only}")

    client = get_client()
    print(f"Pulling {len(entries)} sheet(s)...")
    for entry in entries:
        try:
            pull_one(client, entry)
        except gspread.exceptions.APIError as e:
            print(f"  FAILED {entry['name']}: {e}", file=sys.stderr)


if __name__ == "__main__":
    main()

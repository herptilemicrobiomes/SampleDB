# Herptile SampleDB

Local DuckDB mirror of the herptile sample-tracking Google Sheets, so
`sample_name` / `biosample` IDs can be joined across animal, DNA, sequencing,
culture, and chemistry data in one place.

## Source sheets

All under the Drive folder
[`SampleDB`](https://drive.google.com/drive/folders/19H9c1oYZXuFDWxyCc32YyDS0o_DpE6ck):

| sheet | role |
|---|---|
| `animal_metadata` | one row per animal (`sample_name`): taxonomy, collection site, GPS, host traits |
| `sample_metadata` | registers each `biosample` taken from an animal, tagged with `data_type` |
| `dna_metadata` | DNA extractions; `biosample_parent` -> `sample_metadata.biosample` |
| `sequence_metadata` | sequencing libraries (16S/ITS amplicon, etc.); `biosample_parent` -> `dna_metadata.biosample` |
| `culture_metadata` | fungal/bacterial isolates; `biosample_parent` -> `sample_metadata.biosample` |
| `chemistry_metadata` | metabolome / GI-content samples; `biosample_parent` sometimes lists multiple pooled biosample ids |

Plus four wood-frog / stabilized-microbiome sub-study sheets, integrated as:

| sheet | clean table |
|---|---|
| `wood_frog_study_2022` | `wood_frog_vivarium_biosamples` — root-level vivarium biosamples (tank, treatment, lesion scoring) |
| `wood_frog_study_2023_WF23_database2` | `wood_frog_growth_measurements` — growth measurements only; the sheet's mirrored "next measurement due" tracking columns are dropped |
| `Wood frog study 2023 spore shoot and qPCR results` | `wood_frog_spore_qpcr_results` — unpivoted from the source sheet's 5-attempt wide layout into one row per (animal, attempt, sample slot) |
| `stabilized_microbiome_experiments` | `stabilized_microbiome_samples` — culture passages, `biosample_parent` -> upstream biosample |

See `sql/schema.sql` for the full provenance model and `config/sheets.yaml`
for the sheet IDs.

## One-time setup: Google service account

The sync script authenticates as a **service account**, not your personal
Google login, so it can run unattended.

1. In Google Cloud Console, create (or reuse) a project, then enable the
   **Google Sheets API** and **Google Drive API**.
2. Create a service account (IAM & Admin -> Service Accounts), and generate
   a JSON key for it.
3. Save that key as `credentials/service_account.json` in this repo (already
   gitignored — never commit it).
4. Share the `SampleDB` Drive folder with the service account's email
   (looks like `something@project-id.iam.gserviceaccount.com`) as **Viewer**.
   Sharing the parent folder covers every sheet inside it.

## Usage

```bash
pixi install
pixi run pull    # pulls each sheet to data/raw/*.csv via the service account
pixi run build   # loads data/raw/*.csv into sampledb.duckdb + builds clean schema
# or both:
pixi run sync
```

Then query it:

```bash
pixi run python -c "
import duckdb
con = duckdb.connect('sampledb.duckdb')
print(con.sql('''
    SELECT sample_name, host_taxon, count(*) FILTER (WHERE source_table = 'dna_metadata') AS n_dna,
           count(*) FILTER (WHERE source_table = 'sequence_metadata') AS n_seq
    FROM animal_biosamples
    GROUP BY sample_name, host_taxon
    ORDER BY sample_name
    LIMIT 20
'''))
"
```

or open it directly: `duckdb sampledb.duckdb`.

## Dashboard (GitHub Pages)

`dashboard/` is a static, client-side search UI over the database — no
backend, no server-side queries. It runs
[duckdb-wasm](https://github.com/duckdb/duckdb-wasm) directly in the
browser against two Parquet files exported from `sampledb.duckdb`.

**This repo is public**, so treat `dashboard/data/*.parquet` as published
data. `sql/dashboard_export.sql` intentionally curates what goes in it:
- GPS is rounded to 1 decimal degree (~11km) — enough for a distribution
  map, not enough to relocate a specific field site.
- Exact `site` names, freeform notes, and collector names are dropped.
- Lab-processing data (DNA/sequence/culture/chemistry) is exposed only as
  per-sample counts and data-type tags, not raw QC values, plate layouts,
  or filenames.
- The UI itself only offers curated filters/search (taxon, state, dataset,
  has-DNA/sequence/culture/chemistry, sample-name lookup) — there's no raw
  SQL box, so what can be queried is bounded by what's in the two exported
  tables.

Regenerate the exported data after every `pixi run sync`:
```bash
pixi run dashboard-export   # sql/dashboard_export.sql -> dashboard/data/*.parquet
pixi run dashboard-serve    # preview locally at http://localhost:8000
```

To publish: in the GitHub repo settings, enable **Pages**, source =
`main` branch, root folder. The dashboard will be live at
`https://herptilemicrobiomes.github.io/SampleDB/dashboard/`. Before
re-enabling/updating it, re-check `sql/dashboard_export.sql` still matches
what's safe to publish if the source sheets gain new sensitive columns.

## Notes on data quality

- `biosample_parent` in `chemistry_metadata` is sometimes a comma-separated
  list of pooled biosample IDs, not a single integer. `chemistry_samples`
  keeps the raw text in `biosample_parent_raw`; `biosample_parent_id` is
  only populated when it parsed as a single integer.
- `culture_metadata` has a handful of duplicate `biosample` numbers from
  data-entry error, so `culture_isolates` uses a surrogate `row_id` as its
  real key and treats `biosample_id` as a lookup column only.
- Re-running `pixi run build` fully rebuilds all tables from whatever is in
  `data/raw/` — safe to re-run after every `pixi run pull`.

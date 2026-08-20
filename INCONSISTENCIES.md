# Data Inconsistencies Report

Generated from `sampledb.duckdb`, built from the live `SampleDB` Google Sheets
via `pixi run sync`. This documents data-quality issues found in the source
sheets during schema build — some were fixed in the pipeline (noted below),
others are flagged for cleanup at the source and are queryable via the
`animal_metadata_conflicts` / `biosamples_missing_animal_metadata` views.

## Summary

| Issue | Count | Status |
|---|---|---|
| `animal_metadata` rows disagreeing across duplicates of the same animal | 89 animals | **Needs source cleanup** |
| Biosamples registered with no `animal_metadata` row at all | 547 sample names (21 controls, 526 real animal IDs) | **Needs source cleanup** (or accept as expected for controls) |
| Duplicate `biosample` numbers in `culture_metadata` (data-entry error) | 6 biosample ids / 12 rows | **Needs source cleanup** |
| `chemistry_metadata.biosample_parent` listing multiple pooled biosample ids as free text | 99 rows | **By design** — kept as text, not a bug |
| `biosample` values with a thousands-separator comma (e.g. `"12,608"`) silently failing numeric cast | 123 rows total (52 in `dna_metadata`, 71 in `sample_metadata`) | **Fixed** in `sql/schema.sql` (`parse_bioint` macro) |
| `sample_metadata.biosample` using the animal's own text ID instead of a numeric biosample id (all in the older `cryo`/STP dataset) | 591 rows | **Open design question**, see below |

## 1. Animals with disagreeing duplicate rows

`animal_metadata` is documented (in its own legend) as one row per animal,
but the real sheet has one row per biosample vial — `sample_name` repeats,
usually with identical host/collection data copy-pasted across rows. For
89 animals, though, the copies actually **disagree**:

- **88 animals** have two different `collection_date` values across their
  rows — almost all are off by exactly one day (e.g. `UHM151`:
  `2022-05-08` vs `2022-05-09`), suggesting the animal was logged on one
  day and a follow-up sample taken/entered the next, or a fencepost error
  in whoever back-filled the sheet.
- **1 animal** (`UHM1131`) has two different GPS coordinates
  (`35.22106799, -86.2487124` vs `35.2144732, -86.25455314` — about 1km
  apart), suggesting either a re-visit to a different spot or a transcription
  error.

Query the full list any time with:
```sql
SELECT * FROM animal_metadata_conflicts ORDER BY n_rows DESC;
```
The `animals` table itself doesn't error out on these — it picks the most
complete row per animal (most non-null fields, lowest `biosample` as
tie-break), which is a deterministic but arbitrary choice, not a merge of
the conflicting values. Anyone trusting `animals.collection_date` or GPS for
these 89 IDs should check `animal_metadata_conflicts` first.

## 2. Biosamples with no animal_metadata row

547 `sample_name`s appear somewhere in the biosample provenance chain
(DNA/sequence/culture/chemistry/sample_metadata) but have **no row at all**
in `animal_metadata`:

- **21** are clearly non-animal controls (`NTC`, `DNA_neg_control`,
  `Pos_control`, `spike_blank`, `reagent_blank`, `CBS931` (a reference
  fungal culture), etc.) — expected to have no animal metadata, not a bug.
- **526** look like real animal IDs (e.g. `UHM17`, `UHM97`,
  `STP101B`...`STP???B` — a whole run of "B"-suffixed STP samples — see
  `/tmp/missing_real.csv` for the full list generated during this session,
  not checked into the repo). These are animals with lab work recorded
  against them but no collection/taxonomy metadata on file — worth a
  spot-check with whoever maintains `animal_metadata` to see if the rows
  just never got entered, or if `animal_metadata` covers a different
  sample-naming convention for some sub-studies.

Query any time with:
```sql
SELECT * FROM biosamples_missing_animal_metadata ORDER BY sample_name;
```

## 3. Duplicate biosample ids in culture_metadata

6 `biosample` numbers appear on two different rows with **different**
`sample_name`s — a data-entry error, since biosample ids should be unique:

| biosample_id | sample_names | culture_isolates.row_id |
|---|---|---|
| 4136 | UHM170, UHM171 | 47, 51 |
| 4137 | UHM170, UHM172 | 48, 52 |
| 4138 | UHM170, UHM173 | 49, 53 |
| 12925 | UHM965 (twice) | 763, 766 |
| 13115 | UHM984 (twice) | 435, 445 |
| 16546 | UHM1327 (twice) | 855, 888 |

The first three look like a copy-paste error (UHM171/172/173 each duplicate
one of UHM170's three biosample numbers instead of getting their own). The
last three are the same `sample_name` reusing a biosample id on two rows —
possibly a genuine duplicate entry, possibly two different isolates that
should have distinct ids. `culture_isolates` uses a surrogate `row_id` as
its real key specifically to tolerate this without failing the build; fixing
the source data would let `biosample_id` become trustworthy as a join key
for that sheet.

## 4. Pooled chemistry biosample_parent (expected, not a bug)

99 rows in `chemistry_metadata` list several biosample ids in
`biosample_parent` as a comma-separated string (e.g. `UHM17` /
biosample `10841` -> parent `"215, 216, 217, 218, ..."`), because those
chemistry samples were pooled from multiple fecal biosamples. This is
preserved as-is in `chemistry_samples.biosample_parent_raw`;
`biosample_parent_id` (the typed BIGINT column) is `NULL` for these rows by
design, since there's no single correct parent id.

## 5. Thousands-separator commas in biosample ids (fixed)

123 rows had a `biosample` or `biosample_parent` value like `"12,608"` —
Google Sheets rendering a number with thousands separators as sheet-cell
text. A plain `TRY_CAST(... AS BIGINT)` rejects that string outright,
which was **silently dropping the row** from `dna_biosamples` (52 rows) and
`biosamples` (71 rows) before this fix.

Fixed by `parse_bioint()` (a DuckDB macro in `sql/schema.sql`): it only
strips commas when the text matches a single comma-grouped integer
(`^[0-9]{1,3}(,[0-9]{3})+$`), so a genuine comma-separated list like
`"215, 216, 217"` (pooled chemistry parents, see #4) still correctly fails
to parse as one number instead of being mangled into `215216217`.

## 6. Text-based biosample ids in the cryo/STP dataset (open question)

591 rows in `sample_metadata` — all from the older `cryo` dataset
(`STP###` sample names, pre-2022) — have `biosample` set to the animal's
own text ID (e.g. `sample_name=STP100, biosample=STP100`) instead of a
numeric biosample id. Since `biosamples.biosample_id` is typed `BIGINT`
(matching every other sheet, where biosample ids are always numeric), these
591 rows currently don't make it into the `biosamples` table at all —
they're not "wrong", just outside the numeric-id convention the rest of the
schema assumes.

This wasn't fixed here because it's a real design decision, not a bug:
either (a) `biosample_id` becomes `VARCHAR` everywhere to accommodate both
conventions, which weakens joins for the 20k+ numeric-id rows, or (b) these
591 cryo rows get a separate synthetic numeric id, or (c) they're left out
of the `biosamples` registry on the reasoning that the STP/cryo dataset
never really had a DNA/sequence/culture/chemistry biosample hierarchy under
it anyway (worth confirming). Flagging for a decision before building on
top of it.

## Reproducing this report

```bash
pixi run sync   # or: python scripts/pull_sheets.py && python scripts/build_db.py
python3 -c "
import duckdb
con = duckdb.connect('sampledb.duckdb')
print(con.sql('SELECT * FROM animal_metadata_conflicts'))
print(con.sql('SELECT * FROM biosamples_missing_animal_metadata'))
"
```

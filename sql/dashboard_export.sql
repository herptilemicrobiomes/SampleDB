-- Curated, public-safe views for the GitHub Pages dashboard (dashboard/).
-- This repo is PUBLIC, so anything exported here is exported to the world.
-- Rules:
--   * GPS is rounded to the nearest whole degree (~111km) -- enough for a
--     distribution map, not enough to relocate a specific field site.
--   * Exact `site` names, freeform notes, and collector names are dropped --
--     they can describe access-controlled or sensitive locations in ways a
--     rounded coordinate doesn't.
--   * Only summary counts (not raw QC values, plate layouts, or filenames)
--     are exposed for the lab-processing side.
--   * `data_type` is NEVER exposed as free text: it's an internal lab
--     classification field, and some values directly describe necropsy/
--     euthanasia (e.g. "dead frog", "stomach", "duodenum", "ileum",
--     "complete GI"). Only pre-defined, broad category counts (dna/
--     sequence/culture/chemistry/substudy) are published -- an allowlist
--     of what to show, not a blocklist of terms to hide, so a new
--     data_type value added to a source sheet later can't slip through.

CREATE OR REPLACE TABLE dashboard_animals AS
SELECT
    sample_name,
    dataset,
    host_taxon,
    host_genus,
    host_species,
    animal_type,
    animal_ecomode,
    clade_order,
    family,
    diet,
    habitat,
    metamorphosis,
    reproduction,
    sex,
    svl_mm,
    weight_g,
    collection_date,
    state,
    county,
    ecoregion_iii,
    ecoregion_iv,
    ROUND(gps_lat) AS gps_lat_approx,
    ROUND(gps_lon) AS gps_lon_approx
FROM animals;

CREATE OR REPLACE TABLE dashboard_biosample_summary AS
SELECT
    sample_name,
    count(*)                                                    AS n_biosamples,
    count(*) FILTER (WHERE source_table = 'dna_metadata')       AS n_dna,
    count(*) FILTER (WHERE source_table = 'sequence_metadata')  AS n_sequence,
    count(*) FILTER (WHERE source_table = 'culture_metadata')   AS n_culture,
    count(*) FILTER (WHERE source_table = 'chemistry_metadata') AS n_chemistry,
    count(*) FILTER (WHERE source_table IN
        ('wood_frog_study_2022', 'stabilized_microbiome_experiments')) AS n_substudy
FROM biosample_registry
GROUP BY sample_name;

-- Per-biosample rows for the animal detail view: id + broad category +
-- source sheet only. Same allowlist rule as above -- no data_type free
-- text, no notes.
CREATE OR REPLACE TABLE dashboard_biosamples AS
SELECT
    sample_name,
    biosample_id,
    CASE source_table
        WHEN 'dna_metadata' THEN 'dna'
        WHEN 'sequence_metadata' THEN 'sequence'
        WHEN 'culture_metadata' THEN 'culture'
        WHEN 'chemistry_metadata' THEN 'chemistry'
        WHEN 'sample_metadata' THEN 'sample'
        ELSE 'substudy'
    END AS category,
    source_table
FROM biosample_registry;

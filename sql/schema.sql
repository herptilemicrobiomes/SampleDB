-- Cleaned/typed schema built on top of raw_* staging tables (all-VARCHAR,
-- one row per sheet row) loaded by scripts/build_db.py.
--
-- Provenance model: an `animal` (sample_name) is collected once. Each
-- physical/derived specimen taken from it is a `biosample`, registered in
-- sample_metadata and then further detailed in one of the type-specific
-- sheets (dna_metadata, sequence_metadata, culture_metadata,
-- chemistry_metadata). Each of those rows carries its own biosample id
-- (`biosample`) plus a `biosample_parent` pointing at the biosample it was
-- derived from, forming a provenance chain:
--
--   animal (sample_name)
--     -> biosample            (sample_metadata.biosample)
--       -> dna biosample      (dna_metadata.biosample, parent = above)
--         -> sequence biosample (sequence_metadata.biosample, parent = dna biosample)
--       -> culture biosample  (culture_metadata.biosample, parent = above)
--       -> chemistry biosample (chemistry_metadata.biosample, parent = above; sometimes pooled)
--
-- biosample_parent is NOT enforced as a strict foreign key: pooled/chemistry
-- samples sometimes list multiple parent ids as free text, and there are a
-- handful of duplicate biosample numbers in the culture sheet. Those rows
-- are kept as-is (raw_* preserves the original text) rather than dropped.

-- Some biosample ids are entered with a thousands-separator comma
-- (e.g. "12,608" from Google Sheets number formatting) which TRY_CAST(...
-- AS BIGINT) alone would reject, silently dropping the row. Only strip
-- commas when the text is a single comma-grouped integer -- NOT when it's
-- a comma-separated list of multiple ids (pooled chemistry samples use
-- "215, 216, 217", which must keep failing this cast so it's preserved as
-- free text instead of being parsed as one wrong number).
CREATE OR REPLACE MACRO parse_bioint(x) AS (
    CASE WHEN regexp_matches(trim(x), '^[0-9]{1,3}(,[0-9]{3})+$')
         THEN TRY_CAST(replace(x, ',', '') AS BIGINT)
         ELSE TRY_CAST(x AS BIGINT)
    END
);

-- animal_metadata is documented as "one row per animal" but the real sheet
-- actually has one row per biosample vial taken from that animal (biosample
-- values increment across duplicate sample_name rows). Keep the full
-- per-row detail here...
CREATE OR REPLACE TABLE animal_metadata_rows AS
SELECT
    NULLIF(trim(sample_name), '')                    AS sample_name,
    parse_bioint(biosample)                     AS biosample_id,
    NULLIF(trim(other_sample_id), '')                 AS other_sample_id,
    NULLIF(trim(collaborator_sample_id), '')          AS collaborator_sample_id,
    NULLIF(trim(dataset), '')                         AS dataset,
    NULLIF(trim(env_broad_scale), '')                 AS env_broad_scale,
    NULLIF(trim(env_medium), '')                      AS env_medium,
    NULLIF(trim(storage_medium), '')                  AS storage_medium,
    NULLIF(trim(host_pooped), '')                     AS host_pooped,
    NULLIF(trim(host_taxon), '')                      AS host_taxon,
    NULLIF(trim(host_genus), '')                      AS host_genus,
    NULLIF(trim(host_species), '')                    AS host_species,
    NULLIF(trim(animal_type), '')                     AS animal_type,
    NULLIF(trim(animal_ecomode), '')                  AS animal_ecomode,
    NULLIF(trim(clade_order), '')                     AS clade_order,
    NULLIF(trim(family), '')                          AS family,
    NULLIF(trim(diet), '')                            AS diet,
    NULLIF(trim(diet_detailed), '')                   AS diet_detailed,
    NULLIF(trim(habitat), '')                         AS habitat,
    NULLIF(trim(metamorphosis), '')                   AS metamorphosis,
    NULLIF(trim(reproduction), '')                    AS reproduction,
    NULLIF(trim(sex), '')                              AS sex,
    TRY_CAST(svl AS DOUBLE)                            AS svl_mm,
    TRY_CAST(weight AS DOUBLE)                         AS weight_g,
    TRY_CAST(TRY_STRPTIME(collection_date, '%m/%d/%Y') AS DATE) AS collection_date,
    NULLIF(trim(state), '')                            AS state,
    NULLIF(trim(county), '')                           AS county,
    NULLIF(trim(ecoregion_iii), '')                    AS ecoregion_iii,
    NULLIF(trim(ecoregion_iv), '')                     AS ecoregion_iv,
    NULLIF(trim(site), '')                             AS site,
    TRY_CAST(gps_n AS DOUBLE)                          AS gps_lat,
    TRY_CAST(gps_w AS DOUBLE)                          AS gps_lon,
    NULLIF(trim(walker_wash_swab_protocol), '')        AS walker_wash_swab_protocol,
    NULLIF(trim(data_type), '')                        AS data_type,
    NULLIF(trim(collector), '')                        AS collector,
    NULLIF(trim(notes_host), '')                       AS notes_host,
    NULLIF(trim(notes_lab), '')                        AS notes_lab,
    NULLIF(trim(temp_code), '')                        AS temp_code
FROM raw_animal_metadata
WHERE NULLIF(trim(sample_name), '') IS NOT NULL;

-- ...and collapse to one row per animal here. When duplicate rows for a
-- sample_name disagree (see animal_metadata_conflicts below), the most
-- complete row wins (most non-null fields, lowest biosample id as
-- tie-break) -- an arbitrary but deterministic choice, not a merge.
CREATE OR REPLACE TABLE animals AS
WITH scored AS (
    SELECT *,
        (CASE WHEN host_taxon IS NOT NULL THEN 1 ELSE 0 END +
         CASE WHEN host_genus IS NOT NULL THEN 1 ELSE 0 END +
         CASE WHEN collection_date IS NOT NULL THEN 1 ELSE 0 END +
         CASE WHEN gps_lat IS NOT NULL THEN 1 ELSE 0 END +
         CASE WHEN sex IS NOT NULL THEN 1 ELSE 0 END +
         CASE WHEN svl_mm IS NOT NULL THEN 1 ELSE 0 END +
         CASE WHEN weight_g IS NOT NULL THEN 1 ELSE 0 END +
         CASE WHEN notes_host IS NOT NULL THEN 1 ELSE 0 END +
         CASE WHEN notes_lab IS NOT NULL THEN 1 ELSE 0 END) AS completeness
    FROM animal_metadata_rows
),
ranked AS (
    SELECT *,
        ROW_NUMBER() OVER (
            PARTITION BY sample_name
            ORDER BY completeness DESC, biosample_id ASC NULLS LAST
        ) AS rn
    FROM scored
)
SELECT * EXCLUDE (biosample_id, completeness, rn)
FROM ranked
WHERE rn = 1;

CREATE UNIQUE INDEX IF NOT EXISTS idx_animals_sample_name ON animals(sample_name);

-- QC view: sample_names whose duplicate animal_metadata rows disagree on
-- fields that should be constant per animal. Anything listed here is a
-- data-entry inconsistency worth fixing at the source (Google Sheet).
CREATE OR REPLACE VIEW animal_metadata_conflicts AS
SELECT
    sample_name,
    count(*)                          AS n_rows,
    count(DISTINCT host_taxon)        AS n_distinct_host_taxon,
    count(DISTINCT collection_date)   AS n_distinct_collection_date,
    count(DISTINCT gps_lat)           AS n_distinct_gps_lat,
    count(DISTINCT gps_lon)           AS n_distinct_gps_lon,
    count(DISTINCT state)             AS n_distinct_state,
    count(DISTINCT county)            AS n_distinct_county,
    count(DISTINCT site)              AS n_distinct_site
FROM animal_metadata_rows
GROUP BY sample_name
HAVING count(*) > 1
   AND (count(DISTINCT host_taxon) > 1
     OR count(DISTINCT collection_date) > 1
     OR count(DISTINCT gps_lat) > 1
     OR count(DISTINCT gps_lon) > 1
     OR count(DISTINCT state) > 1
     OR count(DISTINCT county) > 1
     OR count(DISTINCT site) > 1);


CREATE OR REPLACE TABLE biosamples AS
SELECT
    parse_bioint(biosample)      AS biosample_id,
    NULLIF(trim(sample_name), '')      AS sample_name,
    NULLIF(trim(data_type), '')        AS data_type
FROM raw_sample_metadata
WHERE parse_bioint(biosample) IS NOT NULL;


CREATE OR REPLACE TABLE dna_biosamples AS
SELECT
    parse_bioint(biosample)              AS biosample_id,
    NULLIF(trim(sample_name), '')              AS sample_name,
    parse_bioint(biosample_parent)       AS biosample_parent_id,
    NULLIF(trim(biosample_parent), '')         AS biosample_parent_raw,
    NULLIF(trim(data_type), '')                AS data_type,
    NULLIF(trim(sample_type), '')              AS sample_type,
    TRY_CAST(TRY_STRPTIME(dna_experiment_date, '%m/%d/%Y') AS DATE) AS dna_experiment_date,
    NULLIF(trim(dna_extraction_success), '')   AS dna_extraction_success,
    NULLIF(trim(basidiobolus_present), '')     AS basidiobolus_present,
    TRY_CAST(ct_value AS DOUBLE)               AS ct_value,
    TRY_CAST(copy_number AS DOUBLE)            AS copy_number,
    TRY_CAST(dna_qc_ng_ul_fluorometer AS DOUBLE) AS dna_qc_ng_ul,
    TRY_CAST(dna_qc_a260_280 AS DOUBLE)        AS dna_qc_a260_280,
    NULLIF(trim(qualitative_visualization_1_5_scale), '') AS qualitative_visualization
FROM raw_dna_metadata
WHERE parse_bioint(biosample) IS NOT NULL;


CREATE OR REPLACE TABLE sequence_biosamples AS
SELECT
    parse_bioint(biosample)              AS biosample_id,
    NULLIF(trim(sample_name), '')              AS sample_name,
    parse_bioint(biosample_parent)       AS biosample_parent_id,
    NULLIF(trim(biosample_parent), '')         AS biosample_parent_raw,
    NULLIF(trim(data_type), '')                AS data_type,
    TRY_CAST(ampliconlibrary_quantification_ng_ul AS DOUBLE) AS ampliconlibrary_quant_ng_ul,
    NULLIF(trim(plate_id), '')                 AS plate_id,
    NULLIF(trim(well_location), '')            AS well_location,
    NULLIF(trim(sample_or_blank), '')          AS sample_or_blank,
    NULLIF(trim(sample_spiked_blank), '')      AS sample_spiked_blank,
    TRY_CAST(spiked_volume AS DOUBLE)          AS spiked_volume,
    TRY_CAST(tetra_cell_count AS DOUBLE)       AS tetra_cell_count,
    TRY_CAST(dekkera_cell_count AS DOUBLE)     AS dekkera_cell_count,
    NULLIF(trim(swab_presence), '')            AS swab_presence,
    NULLIF(trim(mk_spike), '')                 AS mk_spike,
    NULLIF(trim(filename), '')                 AS filename,
    NULLIF(trim(other_id), '')                 AS other_id,
    NULLIF(trim(source), '')                   AS source,
    NULLIF(trim(note), '')                     AS note,
    NULLIF(trim(sequencer), '')                AS sequencer
FROM raw_sequence_metadata
WHERE parse_bioint(biosample) IS NOT NULL;


CREATE OR REPLACE TABLE culture_isolates AS
SELECT
    row_number() OVER ()                       AS row_id,
    parse_bioint(biosample)               AS biosample_id,
    NULLIF(trim(sample_name), '')               AS sample_name,
    parse_bioint(biosample_parent)        AS biosample_parent_id,
    NULLIF(trim(biosample_parent), '')          AS biosample_parent_raw,
    NULLIF(trim(data_type), '')                 AS data_type,
    NULLIF(trim(organism), '')                  AS organism,
    NULLIF(trim(culture_genus), '')             AS culture_genus,
    NULLIF(trim(culture_species), '')           AS culture_species,
    NULLIF(trim(strain), '')                    AS strain,
    NULLIF(trim(isol_growth_condt), '')         AS isolation_growth_condition,
    NULLIF(trim(sequence_data_0_1), '')         AS sequence_data_flag,
    NULLIF(trim(in_its_tree_0_1), '')           AS in_its_tree_flag,
    NULLIF(trim(confirmed_basidiobolus_0_1), '') AS confirmed_basidiobolus_flag,
    NULLIF(trim(notes), '')                     AS notes
FROM raw_culture_metadata
WHERE NULLIF(trim(sample_name), '') IS NOT NULL;
-- NOTE: biosample_id is NOT unique in the source sheet (some rows duplicate
-- an earlier row's biosample number by data-entry error). row_id is the
-- real primary key here; treat biosample_id as a lookup column only.


CREATE OR REPLACE TABLE chemistry_samples AS
SELECT
    row_number() OVER ()                       AS row_id,
    parse_bioint(biosample)               AS biosample_id,
    NULLIF(trim(sample_name), '')               AS sample_name,
    NULLIF(trim(biosample_parent), '')          AS biosample_parent_raw,
    -- populated only when biosample_parent is a single integer; pooled
    -- samples list several comma-separated parent ids in biosample_parent_raw
    parse_bioint(biosample_parent)        AS biosample_parent_id,
    NULLIF(trim(data_type), '')                 AS data_type,
    NULLIF(trim(sample_type), '')               AS sample_type,
    TRY_CAST(TRY_STRPTIME(date_biosample_assn, '%m/%d/%Y') AS DATE) AS date_biosample_assigned,
    NULLIF(trim(date_extracted), '')            AS date_extracted_raw,
    NULLIF(trim(date_lcmsaq), '')               AS date_lcms_acquired_raw,
    NULLIF(trim(msfilename), '')                AS ms_filename,
    NULLIF(trim(massiveid), '')                 AS massive_id,
    NULLIF(trim(notes), '')                     AS notes
FROM raw_chemistry_metadata
WHERE NULLIF(trim(sample_name), '') IS NOT NULL;


-- === Wood frog / stabilized-microbiome sub-studies ===============
-- These sheets follow the same biosample-registry pattern as the core
-- tables (root-level biosample or biosample+biosample_parent), so they
-- plug directly into biosample_registry below.

-- wood_frog_study_2022: root-level "vivarium" biosamples for the 2022
-- wood frog experiment, keyed like sample_metadata (no biosample_parent --
-- these ARE the root biosample, just with vivarium-specific detail columns
-- sample_metadata doesn't have: tank, treatment, lesion scoring, etc).
CREATE OR REPLACE TABLE wood_frog_vivarium_biosamples AS
SELECT
    parse_bioint(biosample)                    AS biosample_id,
    NULLIF(trim(sample_name), '')              AS sample_name,
    NULLIF(trim(data_type), '')                AS data_type,
    NULLIF(trim(env_broad_scale), '')          AS env_broad_scale,
    NULLIF(trim(env_medium), '')               AS env_medium,
    TRY_CAST(TRY_STRPTIME(collection_date, '%m/%d/%Y') AS DATE) AS collection_date,
    TRY_CAST(TRY_STRPTIME(metamorphosis_date, '%m/%d/%Y') AS DATE) AS metamorphosis_date,
    TRY_CAST(TRY_STRPTIME(basidiobolus_feeding_date, '%m/%d/%Y') AS DATE) AS basidiobolus_feeding_date,
    NULLIF(trim(collection_event), '')         AS collection_event,
    NULLIF(trim(treatment), '')                AS treatment,
    NULLIF(trim(egg_mass), '')                 AS egg_mass,
    NULLIF(trim(tank), '')                     AS tank,
    NULLIF(trim(animal_type), '')              AS animal_type,
    NULLIF(trim(host_genus), '')               AS host_genus,
    NULLIF(trim(host_species), '')             AS host_species,
    TRY_CAST(host_length AS DOUBLE)            AS host_length_mm,
    TRY_CAST(mass_g AS DOUBLE)                 AS mass_g,
    NULLIF(trim(host_sex), '')                 AS host_sex,
    NULLIF(trim(geo_loc_name), '')             AS geo_loc_name,
    TRY_CAST(gps_n AS DOUBLE)                  AS gps_lat,
    TRY_CAST(gps_w AS DOUBLE)                  AS gps_lon,
    NULLIF(trim(state), '')                    AS state,
    NULLIF(trim(clinical_signs), '')           AS clinical_signs,
    NULLIF(trim(lesion_type), '')              AS lesion_type,
    NULLIF(trim(lesion_location), '')          AS lesion_location,
    TRY_CAST(lesion_number AS DOUBLE)          AS lesion_number,
    NULLIF(trim(lesion_coverage), '')          AS lesion_coverage,
    NULLIF(trim(collector), '')                AS collector,
    NULLIF(trim(temp_id), '')                  AS temp_id,
    NULLIF(trim(notes_lab), '')                AS notes_lab
FROM raw_wood_frog_study_2022
WHERE parse_bioint(biosample) IS NOT NULL;

-- stabilized_microbiome_experiments: culture passages derived from an
-- existing biosample (biosample_parent), same shape as culture_isolates.
-- Note: collection_date here is stored as YYYYMMDD (e.g. "20240716"), a
-- different format than every other sheet's M/D/YYYY.
CREATE OR REPLACE TABLE stabilized_microbiome_samples AS
SELECT
    row_number() OVER ()                       AS row_id,
    parse_bioint(biosample)                    AS biosample_id,
    NULLIF(trim(sample_name), '')              AS sample_name,
    parse_bioint(biosample_parent)             AS biosample_parent_id,
    NULLIF(trim(biosample_parent), '')         AS biosample_parent_raw,
    NULLIF(trim(data_type), '')                AS data_type,
    NULLIF(trim(env_broad_scale), '')          AS env_broad_scale,
    NULLIF(trim(env_medium), '')               AS env_medium,
    TRY_CAST(TRY_STRPTIME(collection_date, '%Y%m%d') AS DATE) AS collection_date,
    TRY_CAST(passage_number AS INTEGER)        AS passage_number,
    NULLIF(trim(sample_number), '')            AS sample_number,
    NULLIF(trim(replicate), '')                AS replicate,
    NULLIF(trim(media_type), '')               AS media_type,
    NULLIF(trim(iron_conc), '')                AS iron_conc,
    NULLIF(trim(treatment_stp1710_7_anaerobic), '') AS treatment_stp1710_7_anaerobic,
    NULLIF(trim(treatment_stp1710_7_aerobic), '')   AS treatment_stp1710_7_aerobic,
    NULLIF(trim(treatment_ypss_ext), '')       AS treatment_ypss_ext,
    NULLIF(trim(treatment_dmso), '')           AS treatment_dmso,
    NULLIF(trim(treatment_day), '')            AS treatment_day,
    TRY_CAST(incubation_temp AS DOUBLE)        AS incubation_temp_c,
    TRY_CAST(incubation_duration AS DOUBLE)    AS incubation_duration_hr,
    NULLIF(trim(processing_aliquot_location), '') AS processing_aliquot_location,
    NULLIF(trim(collector), '')                AS collector,
    NULLIF(trim(notes_lab), '')                AS notes_lab
FROM raw_stabilized_microbiome
WHERE NULLIF(trim(sample_name), '') IS NOT NULL;

-- wood_frog_study_2023: this sheet is a live growth-tracking worksheet with
-- a second, mirrored block of "next measurement due" columns bolted on
-- (sample_name_1, soonest_date, ... -- duplicates of the same animals, not
-- new data). Only the real per-measurement columns are kept here.
CREATE OR REPLACE TABLE wood_frog_growth_measurements AS
SELECT
    row_number() OVER ()                       AS row_id,
    NULLIF(trim(sample_name), '')               AS sample_name,
    TRY_CAST(host_length AS DOUBLE)              AS host_length_mm,
    TRY_CAST(mass_mg AS DOUBLE)                  AS mass_mg,
    TRY_CAST(TRY_STRPTIME(measure_date, '%m/%d/%Y') AS DATE)        AS measure_date,
    TRY_CAST(TRY_STRPTIME(metamorphosis_date, '%m/%d/%Y') AS DATE)  AS metamorphosis_date
FROM raw_wood_frog_study_2023
WHERE NULLIF(trim(sample_name), '') IS NOT NULL;

-- wood_frog_spore_qpcr: already unpivoted to long format by
-- scripts/build_db.py's SPECIAL_LOADERS (the source sheet has a two-row
-- wide header -- "Inoculation attempt #N" spanning a Sample/qPCR/Spore
-- shoot triplet, repeated 5x -- that the generic loader can't parse).
CREATE OR REPLACE TABLE wood_frog_spore_qpcr_results AS
SELECT
    row_number() OVER ()                       AS row_id,
    NULLIF(trim(sample_name), '')               AS sample_name,
    inoculation_attempt,
    sample_slot,
    NULLIF(trim(inoculated_sample_id), '')       AS inoculated_sample_id,
    TRY_CAST(qpcr_positive AS BOOLEAN)            AS qpcr_positive,
    TRY_CAST(spore_shoot_positive AS BOOLEAN)     AS spore_shoot_positive
FROM raw_wood_frog_spore_qpcr;


-- Unified provenance registry: every biosample from every typed sheet,
-- with its immediate parent id and originating animal, in one place.
-- Use this to walk the full chain from an animal down to any derived
-- biosample (or back up from a biosample to its animal).
CREATE OR REPLACE VIEW biosample_registry AS
SELECT biosample_id, sample_name, NULL::BIGINT AS biosample_parent_id, data_type, 'sample_metadata' AS source_table FROM biosamples
UNION ALL
SELECT biosample_id, sample_name, biosample_parent_id, data_type, 'dna_metadata' FROM dna_biosamples
UNION ALL
SELECT biosample_id, sample_name, biosample_parent_id, data_type, 'sequence_metadata' FROM sequence_biosamples
UNION ALL
SELECT biosample_id, sample_name, biosample_parent_id, data_type, 'culture_metadata' FROM culture_isolates
UNION ALL
SELECT biosample_id, sample_name, biosample_parent_id, data_type, 'chemistry_metadata' FROM chemistry_samples
UNION ALL
SELECT biosample_id, sample_name, NULL::BIGINT AS biosample_parent_id, data_type, 'wood_frog_study_2022' FROM wood_frog_vivarium_biosamples
UNION ALL
SELECT biosample_id, sample_name, biosample_parent_id, data_type, 'stabilized_microbiome_experiments' FROM stabilized_microbiome_samples;


-- QC view: sample_names that have registered biosamples but no row in
-- animal_metadata at all. Includes legitimate non-animal controls (NTC,
-- DNA_neg_control, Pos_control, etc.) alongside real animal IDs that are
-- simply missing from the animal_metadata sheet -- worth spot-checking.
CREATE OR REPLACE VIEW biosamples_missing_animal_metadata AS
SELECT sample_name, count(*) AS n_biosample_rows,
       array_agg(DISTINCT data_type) AS data_types,
       array_agg(DISTINCT source_table) AS source_tables
FROM biosample_registry
WHERE sample_name NOT IN (SELECT sample_name FROM animals)
GROUP BY sample_name
ORDER BY sample_name;


-- Convenience view: animal metadata joined with every biosample derived
-- from it (across all typed sheets), for "give me everything on sample X".
CREATE OR REPLACE VIEW animal_biosamples AS
SELECT
    a.sample_name,
    a.host_taxon,
    a.state,
    a.county,
    a.collection_date,
    r.biosample_id,
    r.biosample_parent_id,
    r.data_type,
    r.source_table
FROM animals a
JOIN biosample_registry r USING (sample_name);

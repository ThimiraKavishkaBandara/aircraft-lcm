-- ============================================================
-- MIGRATION 02: Add component_units table
-- Run this in Supabase > SQL Editor AFTER 01_schema_and_seed.sql
--
-- What this does:
--   1. Creates component_units — one row per physical serialized part
--   2. Migrates existing installations to reference component_unit_id
--   3. Drops prior_* columns from installations (now live on the unit)
--   4. Recreates component_status view with serial_number included
-- ============================================================


-- ============================================================
-- STEP 1: Create component_units table
-- ============================================================
CREATE TABLE IF NOT EXISTS component_units (
    id                      SERIAL PRIMARY KEY,
    component_id            INT             NOT NULL REFERENCES components(id),

    -- The unique identity of this physical part
    serial_number           VARCHAR(50)     NOT NULL UNIQUE,
    manufacture_date        DATE,

    -- Accumulated life across ALL installations on ANY aircraft.
    -- Updated automatically when the unit is removed from an aircraft.
    -- At install time these represent "prior life" the part already consumed.
    total_airframe_hours    NUMERIC(8,1)    NOT NULL DEFAULT 0,
    total_airframe_cycles   INT             NOT NULL DEFAULT 0,
    total_engine_hours      NUMERIC(8,1)    NOT NULL DEFAULT 0,
    total_engine_cycles     INT             NOT NULL DEFAULT 0,

    status                  VARCHAR(20)     NOT NULL DEFAULT 'serviceable'
                                CHECK (status IN ('serviceable', 'installed', 'in_shop', 'scrapped')),
    notes                   TEXT,
    created_at              TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ     NOT NULL DEFAULT NOW()
);


-- ============================================================
-- STEP 2: Create one unit per existing installation
--         Serial numbers are auto-generated from part_number + install id
--         for the seed data. Real parts will have real serials going forward.
-- ============================================================
INSERT INTO component_units (
    component_id, serial_number,
    total_airframe_hours, total_airframe_cycles,
    total_engine_hours,   total_engine_cycles,
    status
)
SELECT
    i.component_id,
    c.part_number || '-' || LPAD(i.id::TEXT, 4, '0'),
    i.prior_airframe_hours,
    i.prior_airframe_cycles,
    i.prior_engine_hours,
    i.prior_engine_cycles,
    'installed'
FROM installations i
JOIN components c ON c.id = i.component_id;


-- ============================================================
-- STEP 3: Add component_unit_id column to installations
-- ============================================================
ALTER TABLE installations ADD COLUMN component_unit_id INT REFERENCES component_units(id);

UPDATE installations i
SET component_unit_id = cu.id
FROM component_units cu
WHERE cu.serial_number = (
    SELECT c.part_number || '-' || LPAD(i2.id::TEXT, 4, '0')
    FROM installations i2
    JOIN components c ON c.id = i2.component_id
    WHERE i2.id = i.id
);

ALTER TABLE installations ALTER COLUMN component_unit_id SET NOT NULL;


-- ============================================================
-- STEP 4: Drop the old view first (it depends on prior_* columns),
--         then drop the columns
-- ============================================================
DROP VIEW IF EXISTS component_status;

ALTER TABLE installations
    DROP COLUMN IF EXISTS prior_airframe_hours,
    DROP COLUMN IF EXISTS prior_airframe_cycles,
    DROP COLUMN IF EXISTS prior_engine_hours,
    DROP COLUMN IF EXISTS prior_engine_cycles;


-- ============================================================
-- STEP 5: Recreate component_status view
--         Now joins through component_units so serial_number is visible
--         and accumulated life comes from the unit rather than the install row
-- ============================================================
DROP VIEW IF EXISTS component_status;

CREATE OR REPLACE VIEW component_status AS
SELECT
    i.id                                AS installation_id,
    a.registration,
    a.id                                AS aircraft_id,
    c.id                                AS component_id,
    cu.id                               AS component_unit_id,
    cu.serial_number,
    c.aircraft_type,
    c.subsystem,
    c.component_name,
    c.part_number,
    c.tracking_metrics,
    c.action_at_limit,
    i.install_date,
    i.status,

    -- ── Calendar ──────────────────────────────────────────
    c.limit_calendar_days,
    CASE WHEN c.limit_calendar_days IS NOT NULL
         THEN i.install_date + c.limit_calendar_days
         ELSE NULL END                  AS due_date_calendar,
    CASE WHEN c.limit_calendar_days IS NOT NULL
         THEN c.limit_calendar_days - (CURRENT_DATE - i.install_date)
         ELSE NULL END                  AS remaining_days_calendar,

    -- ── Airframe Hours ────────────────────────────────────
    c.limit_airframe_hours,
    CASE WHEN c.limit_airframe_hours IS NOT NULL
         THEN c.limit_airframe_hours
              - (a.total_airframe_hours - i.airframe_hours_at_install)
              - cu.total_airframe_hours
         ELSE NULL END                  AS remaining_af_hours,

    -- ── Airframe Cycles ───────────────────────────────────
    c.limit_airframe_cycles,
    CASE WHEN c.limit_airframe_cycles IS NOT NULL
         THEN c.limit_airframe_cycles
              - (a.total_airframe_cycles - i.airframe_cycles_at_install)
              - cu.total_airframe_cycles
         ELSE NULL END                  AS remaining_af_cycles,

    -- ── Engine Hours ──────────────────────────────────────
    c.limit_engine_hours,
    CASE WHEN c.limit_engine_hours IS NOT NULL
         THEN c.limit_engine_hours
              - (a.total_engine_hours - i.engine_hours_at_install)
              - cu.total_engine_hours
         ELSE NULL END                  AS remaining_eng_hours,

    -- ── Engine Cycles ─────────────────────────────────────
    c.limit_engine_cycles,
    CASE WHEN c.limit_engine_cycles IS NOT NULL
         THEN c.limit_engine_cycles
              - (a.total_engine_cycles - i.engine_cycles_at_install)
              - cu.total_engine_cycles
         ELSE NULL END                  AS remaining_eng_cycles

FROM installations i
JOIN aircraft        a  ON a.id  = i.aircraft_id
JOIN component_units cu ON cu.id = i.component_unit_id
JOIN components      c  ON c.id  = cu.component_id
WHERE i.status = 'active';

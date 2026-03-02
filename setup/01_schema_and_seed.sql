-- ============================================================
-- CESSNA 172 LIFECYCLE MANAGEMENT — SUPABASE SCHEMA + SEED
-- Run this entire file in Supabase > SQL Editor
-- ============================================================


-- ============================================================
-- TABLE 1: aircraft
-- The physical aircraft being tracked
-- ============================================================
CREATE TABLE IF NOT EXISTS aircraft (
    id                      SERIAL PRIMARY KEY,
    registration            VARCHAR(10)     NOT NULL UNIQUE,  -- e.g. N172SK
    serial_number           VARCHAR(30)     NOT NULL UNIQUE,
    model                   VARCHAR(50)     NOT NULL DEFAULT 'Cessna 172',
    manufacture_year        INT,

    -- Airframe running totals (updated each flight log entry)
    total_airframe_hours    NUMERIC(8,1)    NOT NULL DEFAULT 0,
    total_airframe_cycles   INT             NOT NULL DEFAULT 0,  -- total landings

    -- Engine running totals (can differ from airframe)
    total_engine_hours      NUMERIC(8,1)    NOT NULL DEFAULT 0,
    total_engine_cycles     INT             NOT NULL DEFAULT 0,  -- start/stop cycles

    -- Engine identity
    engine_serial           VARCHAR(30),
    propeller_serial        VARCHAR(30),

    created_at              TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ     NOT NULL DEFAULT NOW()
);


-- ============================================================
-- TABLE 2: components
-- Master dictionary — one row per component type
-- This is your seed data table (the 87 components)
-- ============================================================
CREATE TABLE IF NOT EXISTS components (
    id                      SERIAL PRIMARY KEY,
    aircraft_type           VARCHAR(20)     NOT NULL CHECK (aircraft_type IN ('Airframe', 'Powerplant', 'Avionics')),
    subsystem               VARCHAR(50)     NOT NULL,
    component_name          VARCHAR(100)    NOT NULL,
    part_number             VARCHAR(30),

    -- Limit columns — NULL means that metric does not apply
    limit_calendar_days     INT,            -- calendar days from install date
    limit_airframe_hours    NUMERIC(8,1),   -- airframe hobbs hours
    limit_airframe_cycles   INT,            -- takeoff → landing cycles
    limit_engine_hours      NUMERIC(8,1),   -- engine running hours
    limit_engine_cycles     INT,            -- engine start → stop cycles

    -- Comma-separated list of active metrics e.g. 'CAL, ENG-HRS'
    -- Values: CAL | AF-HRS | AF-CYC | ENG-HRS | ENG-CYC
    tracking_metrics        VARCHAR(60)     NOT NULL,

    action_at_limit         VARCHAR(60)     NOT NULL,
    notes                   TEXT,

    created_at              TIMESTAMPTZ     NOT NULL DEFAULT NOW()
);


-- ============================================================
-- TABLE 3: installations
-- Tracks each time a component is installed on an aircraft.
-- A component can be removed and reinstalled (used parts).
-- ============================================================
CREATE TABLE IF NOT EXISTS installations (
    id                      SERIAL PRIMARY KEY,
    aircraft_id             INT             NOT NULL REFERENCES aircraft(id),
    component_id            INT             NOT NULL REFERENCES components(id),

    -- When installed
    install_date            DATE            NOT NULL,

    -- Aircraft totals AT THE MOMENT OF INSTALLATION
    -- These are the baselines — we subtract these from current totals
    -- to get "hours/cycles since installation"
    airframe_hours_at_install   NUMERIC(8,1)    NOT NULL DEFAULT 0,
    airframe_cycles_at_install  INT             NOT NULL DEFAULT 0,
    engine_hours_at_install     NUMERIC(8,1)    NOT NULL DEFAULT 0,
    engine_cycles_at_install    INT             NOT NULL DEFAULT 0,

    -- If this is a USED part, it arrives with pre-existing life already consumed
    -- e.g. a magneto with 200 hrs already on it before installation
    prior_airframe_hours    NUMERIC(8,1)    NOT NULL DEFAULT 0,
    prior_airframe_cycles   INT             NOT NULL DEFAULT 0,
    prior_engine_hours      NUMERIC(8,1)    NOT NULL DEFAULT 0,
    prior_engine_cycles     INT             NOT NULL DEFAULT 0,

    -- Status
    status                  VARCHAR(20)     NOT NULL DEFAULT 'active'
                                CHECK (status IN ('active', 'removed', 'overhaul')),
    removal_date            DATE,
    removal_reason          TEXT,

    created_at              TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ     NOT NULL DEFAULT NOW()
);


-- ============================================================
-- TABLE 4: flight_logs
-- Each entry = one flight or ground engine run
-- This is how airframe/engine hours and cycles accumulate
-- ============================================================
CREATE TABLE IF NOT EXISTS flight_logs (
    id                      SERIAL PRIMARY KEY,
    aircraft_id             INT             NOT NULL REFERENCES aircraft(id),

    log_date                DATE            NOT NULL,
    departure               VARCHAR(10),    -- ICAO code e.g. KORD
    destination             VARCHAR(10),

    -- Airframe metrics for this flight
    airframe_hours_flown    NUMERIC(5,1)    NOT NULL DEFAULT 0,
    airframe_cycles         INT             NOT NULL DEFAULT 0,  -- landings this flight

    -- Engine metrics for this flight (may differ — ground runs etc.)
    engine_hours_run        NUMERIC(5,1)    NOT NULL DEFAULT 0,
    engine_cycles           INT             NOT NULL DEFAULT 0,  -- start/stops this flight

    notes                   TEXT,
    logged_by               VARCHAR(60),
    created_at              TIMESTAMPTZ     NOT NULL DEFAULT NOW()
);


-- ============================================================
-- VIEW: component_status
-- The core calculated view — shows remaining life for every
-- active installation. Logic: whichever metric hits zero first
-- is the binding limit.
-- ============================================================
CREATE OR REPLACE VIEW component_status AS
SELECT
    i.id                                AS installation_id,
    a.registration,
    a.id                                AS aircraft_id,
    c.id                                AS component_id,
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
              - i.prior_airframe_hours
         ELSE NULL END                  AS remaining_af_hours,

    -- ── Airframe Cycles ───────────────────────────────────
    c.limit_airframe_cycles,
    CASE WHEN c.limit_airframe_cycles IS NOT NULL
         THEN c.limit_airframe_cycles
              - (a.total_airframe_cycles - i.airframe_cycles_at_install)
              - i.prior_airframe_cycles
         ELSE NULL END                  AS remaining_af_cycles,

    -- ── Engine Hours ──────────────────────────────────────
    c.limit_engine_hours,
    CASE WHEN c.limit_engine_hours IS NOT NULL
         THEN c.limit_engine_hours
              - (a.total_engine_hours - i.engine_hours_at_install)
              - i.prior_engine_hours
         ELSE NULL END                  AS remaining_eng_hours,

    -- ── Engine Cycles ─────────────────────────────────────
    c.limit_engine_cycles,
    CASE WHEN c.limit_engine_cycles IS NOT NULL
         THEN c.limit_engine_cycles
              - (a.total_engine_cycles - i.engine_cycles_at_install)
              - i.prior_engine_cycles
         ELSE NULL END                  AS remaining_eng_cycles

FROM installations i
JOIN aircraft      a ON a.id = i.aircraft_id
JOIN components    c ON c.id = i.component_id
WHERE i.status = 'active';


-- ============================================================
-- FUNCTION: update_aircraft_totals()
-- Automatically updates aircraft running totals when a
-- flight log entry is inserted
-- ============================================================
CREATE OR REPLACE FUNCTION update_aircraft_totals()
RETURNS TRIGGER AS $$
BEGIN
    UPDATE aircraft
    SET
        total_airframe_hours  = total_airframe_hours  + NEW.airframe_hours_flown,
        total_airframe_cycles = total_airframe_cycles + NEW.airframe_cycles,
        total_engine_hours    = total_engine_hours    + NEW.engine_hours_run,
        total_engine_cycles   = total_engine_cycles   + NEW.engine_cycles,
        updated_at            = NOW()
    WHERE id = NEW.aircraft_id;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_update_aircraft_totals
AFTER INSERT ON flight_logs
FOR EACH ROW EXECUTE FUNCTION update_aircraft_totals();


-- ============================================================
-- SEED: aircraft (dummy Cessna 172 for MVP testing)
-- ============================================================
INSERT INTO aircraft (
    registration, serial_number, model, manufacture_year,
    total_airframe_hours, total_airframe_cycles,
    total_engine_hours,   total_engine_cycles,
    engine_serial,        propeller_serial
) VALUES (
    'N172SK', '17280001', 'Cessna 172 Skyhawk', 1998,
    1240.0,  820,
    340.0,   835,
    'L-32400-51A', '770234'
);


-- ============================================================
-- SEED: components (all 87 components)
-- ============================================================
INSERT INTO components
    (aircraft_type, subsystem, component_name, part_number,
     limit_calendar_days, limit_airframe_hours, limit_airframe_cycles,
     limit_engine_hours, limit_engine_cycles,
     tracking_metrics, action_at_limit, notes)
VALUES
-- AIRFRAME — Scheduled Inspection
('Airframe','Scheduled Inspection','Annual Inspection (Full Aircraft)','ANN-INSP',365,NULL,NULL,NULL,NULL,'CAL','Inspect / Certify','FAR 91.409 – required every 12 calendar months'),
('Airframe','Scheduled Inspection','100-Hour Inspection (Commercial Ops)','100HR-INSP',NULL,100,NULL,NULL,NULL,'AF-HRS','Inspect','FAR 91.409(b) – required for hire / instruction operations'),
-- AIRFRAME — Structure
('Airframe','Structure','Wing Spar (Primary Structure)','C172-SPAR-01',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition','No hard life limit – inspect for cracks & corrosion at annual'),
('Airframe','Structure','Fuselage Skin Panels','C172-FUSE-SK',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition','Check for corrosion, fatigue, impact damage at annual'),
('Airframe','Structure','Empennage (Tail Assembly)','C172-TAIL-01',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition','Includes horizontal stabilizer, vertical fin, attach fittings'),
('Airframe','Structure','Engine Mount (Airframe Side)','C172-ENG-MNT',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect / Replace on Condition','Check for cracks & corrosion at each 100-hr or annual'),
-- AIRFRAME — Flight Controls
('Airframe','Flight Controls','Aileron – Left','C172-AIL-L',NULL,NULL,NULL,NULL,NULL,'CAL, AF-HRS','Inspect on Condition','Check hinge, pushrod, cable tension at annual'),
('Airframe','Flight Controls','Aileron – Right','C172-AIL-R',NULL,NULL,NULL,NULL,NULL,'CAL, AF-HRS','Inspect on Condition','Check hinge, pushrod, cable tension at annual'),
('Airframe','Flight Controls','Elevator','C172-ELEV-01',NULL,NULL,NULL,NULL,NULL,'CAL, AF-HRS','Inspect on Condition','Check hinge, push-pull tube, trim tab'),
('Airframe','Flight Controls','Rudder','C172-RUD-01',NULL,NULL,NULL,NULL,NULL,'CAL, AF-HRS','Inspect on Condition','Check hinge, rudder cable tension at annual'),
('Airframe','Flight Controls','Elevator Trim Tab','C172-TRIM-01',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition',''),
('Airframe','Flight Controls','Flap Assembly (Left & Right)','C172-FLAP-01',NULL,NULL,NULL,NULL,NULL,'CAL, AF-HRS','Inspect on Condition','Check actuator, hinge, travel stops at each 100-hr'),
('Airframe','Flight Controls','Control Cables (Full Set)','C172-CABLE-KT',3650,NULL,NULL,NULL,NULL,'CAL','Replace','Replace every 10 years or if worn / kinked / corroded'),
('Airframe','Flight Controls','Mixture & Throttle Cables','C172-THROT-CB',NULL,NULL,NULL,2000,NULL,'ENG-HRS','Replace at Engine TBO','Cessna Ch.5 – replace at every engine TBO'),
-- AIRFRAME — Landing Gear
('Airframe','Landing Gear','Main Landing Gear Struts (x2)','C172-MLG-STR',NULL,NULL,NULL,NULL,NULL,'CAL, AF-CYC','Inspect on Condition','Check for cracks, corrosion; stroke test at annual'),
('Airframe','Landing Gear','Nose Landing Gear Strut','C172-NLG-STR',NULL,NULL,NULL,NULL,NULL,'CAL, AF-CYC','Inspect on Condition','Check shimmy dampener, fork, torque links'),
('Airframe','Landing Gear','Main Wheel Tires (x2)','C172-TIRE-M',NULL,NULL,500,NULL,NULL,'AF-CYC','Replace','Replace at 500 landings or on condition (worn / cut tread)'),
('Airframe','Landing Gear','Nose Wheel Tire','C172-TIRE-N',NULL,NULL,500,NULL,NULL,'AF-CYC','Replace','Replace at 500 landings or on condition'),
('Airframe','Landing Gear','Main Wheel Brake Assembly (x2)','C172-BRAKE-M',NULL,NULL,600,NULL,NULL,'AF-CYC','Overhaul / Replace Pads','Replace brake pads; check discs at ~600 cycles or on condition'),
('Airframe','Landing Gear','Nose Gear Torque Links','C172-NLG-TL',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition','Grease fitting; inspect bushings at annual'),
('Airframe','Landing Gear','Wheel Bearings (Main x2, Nose x1)','C172-WHLBRG',NULL,100,NULL,NULL,NULL,'AF-HRS','Inspect / Repack','Repack with grease every 100 hours per Cessna MM'),
-- AIRFRAME — Windows & Doors
('Airframe','Windows & Doors','Windshield','C172-WSHLD-01',NULL,NULL,NULL,NULL,NULL,'CAL','Replace on Condition','Check for crazing, delamination, UV degradation at annual'),
('Airframe','Windows & Doors','Cabin Windows (x2)','C172-WIN-CAB',NULL,NULL,NULL,NULL,NULL,'CAL','Replace on Condition',''),
('Airframe','Windows & Doors','Door Seals (x2)','C172-SEAL-DR',1825,NULL,NULL,NULL,NULL,'CAL','Replace','Replace every 5 years or on condition (cracking / loss of seal)'),
-- AIRFRAME — Cabin Safety
('Airframe','Cabin Safety','Seat Belts / Shoulder Harness','C172-SEATBLT',2555,NULL,NULL,NULL,NULL,'CAL','Replace','AMSAFE: replace 7 years from manufacture date – Cessna Ch.5'),
('Airframe','Cabin Safety','ELT (Emergency Locator Transmitter)','C172-ELT-01',365,NULL,NULL,NULL,NULL,'CAL','Inspect / Battery Check','Inspect & battery check every 12 months per TSO-C91a'),
('Airframe','Cabin Safety','ELT Battery Pack','C172-ELT-BAT',730,NULL,1,NULL,NULL,'CAL, AF-CYC','Replace','Replace every 2 years OR after 1 cumulative hour of use – first wins'),
('Airframe','Cabin Safety','Fire Extinguisher','C172-FEXT-01',730,NULL,NULL,NULL,NULL,'CAL','Inspect / Recharge','Inspect every 2 years; recharge per manufacturer schedule'),
-- AIRFRAME — Fuel System
('Airframe','Fuel System','Fuel Tanks – Left & Right Wing','C172-FUELTK',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition','Check for leaks, sealant, fuel cap seals at annual'),
('Airframe','Fuel System','Fuel Cap Seals (x2)','C172-FCAP-SL',1825,NULL,NULL,NULL,NULL,'CAL','Replace Seals','Replace O-rings every 5 years or on condition'),
('Airframe','Fuel System','Fuel Selector Valve','C172-FSEL-01',NULL,500,NULL,NULL,NULL,'AF-HRS','Inspect / Overhaul','Lubricate & inspect every 500 hours'),
('Airframe','Fuel System','Fuel Strainer / Gascolator','C172-FSTR-01',NULL,100,NULL,NULL,NULL,'AF-HRS','Drain / Inspect','Drain & inspect every 100 hours; clean screen'),
-- AIRFRAME — Hydraulic / Brake
('Airframe','Hydraulic / Brake','Brake Master Cylinders (x2)','C172-BKMC-01',NULL,NULL,NULL,NULL,NULL,'CAL, AF-CYC','Inspect / Overhaul on Condition','Check for leaks, seals at each annual'),
('Airframe','Hydraulic / Brake','Brake Fluid (MIL-H-5606)','C172-BKFL-01',730,NULL,NULL,NULL,NULL,'CAL','Replace','Replace every 2 years or when contaminated'),

-- POWERPLANT — Engine Assembly
('Powerplant','Engine Assembly','Engine – Lycoming O-320 / O-360','LYC-O320-ASY',4380,NULL,NULL,2000,NULL,'CAL, ENG-HRS','Overhaul (TBO)','Lycoming TBO: 2000 eng hrs or 12 years calendar – whichever first'),
('Powerplant','Engine Assembly','Engine Cylinders (x4)','LYC-CYL-4PK',NULL,NULL,NULL,2000,NULL,'ENG-HRS','Overhaul at TBO','Overhaul or replace at engine TBO; borescope at each 100-hr'),
('Powerplant','Engine Assembly','Crankshaft','LYC-CRNK-01',NULL,NULL,NULL,2000,NULL,'ENG-HRS','Inspect / Overhaul at TBO','Magnetic particle inspection at overhaul'),
('Powerplant','Engine Assembly','Camshaft','LYC-CAM-01',NULL,NULL,NULL,2000,NULL,'ENG-HRS','Inspect / Replace at TBO','O-320-H series subject to AD 80-04-03 – cam spalling issue'),
('Powerplant','Engine Assembly','Connecting Rods (x4)','LYC-CONRD-4',NULL,NULL,NULL,2000,NULL,'ENG-HRS','Inspect / Overhaul at TBO',''),
('Powerplant','Engine Assembly','Pistons & Rings (x4)','LYC-PISTON-4',NULL,NULL,NULL,2000,NULL,'ENG-HRS','Replace at TBO',''),
('Powerplant','Engine Assembly','Valve Train – Intake & Exhaust (x8)','LYC-VALVE-8',NULL,NULL,NULL,2000,NULL,'ENG-HRS','Inspect / Replace at TBO','Check valve clearance at each 100-hr'),
-- POWERPLANT — Ignition
('Powerplant','Ignition System','Magneto – Left (Slick / Bendix)','SLK-4370-L',NULL,NULL,NULL,500,NULL,'ENG-HRS','Overhaul / Replace','Overhaul every 500 eng hrs per Slick SB; replace at engine TBO'),
('Powerplant','Ignition System','Magneto – Right (Slick / Bendix)','SLK-4370-R',NULL,NULL,NULL,500,NULL,'ENG-HRS','Overhaul / Replace','Same interval as left magneto'),
('Powerplant','Ignition System','Spark Plugs (x8)','CHA-RHB32E-8',NULL,NULL,NULL,100,NULL,'ENG-HRS','Rotate / Replace','Rotate top-to-bottom every 100 eng hrs; replace every 200–500 hrs'),
('Powerplant','Ignition System','Ignition Harness / Lead Set','LYC-IGN-HRNS',NULL,NULL,NULL,500,NULL,'ENG-HRS','Inspect / Replace','Inspect at 500 eng hrs; replace at TBO or if leakage found'),
-- POWERPLANT — Lubrication
('Powerplant','Lubrication','Engine Oil (Aeroshell W100+)','AERO-W100+',NULL,NULL,NULL,50,NULL,'ENG-HRS','Change','Change oil every 50 eng hrs; oil filter every 100 eng hrs'),
('Powerplant','Lubrication','Oil Filter','CHA-CH48110',NULL,NULL,NULL,100,NULL,'ENG-HRS','Replace','Replace every 100 eng hrs; cut open & inspect for metal debris'),
('Powerplant','Lubrication','Oil Cooler','LYC-OILCLR-01',NULL,NULL,NULL,2000,NULL,'ENG-HRS','Inspect / Overhaul at TBO','Inspect for leaks at annual; reverse flush every 500 eng hrs'),
('Powerplant','Lubrication','Oil Pressure / Suction Screen','LYC-OILSCR-01',NULL,NULL,NULL,100,NULL,'ENG-HRS','Clean / Inspect','Clean at each 100-hr oil change; check for metal particles'),
-- POWERPLANT — Fuel / Induction
('Powerplant','Fuel / Induction','Carburetor (Marvel-Schebler MA-4-5)','MSA-MA4-5',NULL,NULL,NULL,2000,NULL,'ENG-HRS','Overhaul at TBO','Inspect throttle shaft wear, float level every 500 eng hrs'),
('Powerplant','Fuel / Induction','Carburetor Heat Box / Muff','C172-CARB-HTB',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition','Check for cracks, CO leakage at each annual'),
('Powerplant','Fuel / Induction','Fuel Pump (Engine-Driven)','LYC-FUELP-01',NULL,NULL,NULL,2000,NULL,'ENG-HRS','Overhaul at TBO','Inspect at 100-hr; overhaul at TBO'),
('Powerplant','Fuel / Induction','Air Filter (Induction)','C172-AIRFLT',NULL,NULL,NULL,500,NULL,'ENG-HRS','Replace','Replace every 500 eng hrs or if contaminated / damaged'),
-- POWERPLANT — Exhaust
('Powerplant','Exhaust','Exhaust Manifold / Stacks','C172-EXHMFLD',NULL,NULL,NULL,NULL,NULL,'CAL, ENG-HRS','Inspect on Condition','Inspect for cracks at each 100-hr – CO hazard if cracked'),
('Powerplant','Exhaust','Exhaust Gaskets (x4)','LYC-EXHGSK-4',NULL,NULL,NULL,500,NULL,'ENG-HRS','Replace','Replace every 500 eng hrs or at cylinder removal'),
('Powerplant','Exhaust','Muffler / Heat Exchanger','C172-MUFF-01',NULL,NULL,NULL,NULL,NULL,'CAL, ENG-HRS','Inspect on Condition','Critical CO risk – inspect rigorously at every 100-hr'),
-- POWERPLANT — Engine Accessories
('Powerplant','Engine Accessories','Starter Motor','C172-STRT-01',NULL,NULL,NULL,NULL,2000,'ENG-CYC','Inspect on Condition','Check brushes & Bendix drive at annual or ~2000 engine cycles'),
('Powerplant','Engine Accessories','Alternator (60A)','C172-ALT-60A',NULL,NULL,NULL,2000,NULL,'ENG-HRS','Inspect / Overhaul at TBO','Check output voltage & brushes at each annual'),
('Powerplant','Engine Accessories','Engine Hoses – Oil, Fuel, Breather','C172-ENGHOSE',3650,NULL,NULL,2000,NULL,'CAL, ENG-HRS','Replace','Replace every 10 years OR at engine TBO – whichever first (Cessna Ch.5)'),
('Powerplant','Engine Accessories','Engine Baffles & Seals','C172-BFFL-01',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect / Replace on Condition','Torn baffles cause cooling issues; inspect at each annual'),
('Powerplant','Engine Accessories','Engine Mount Bolts & Isolators','C172-MNTISO',3650,NULL,NULL,NULL,NULL,'CAL','Inspect / Replace','Lord/Barry mounts: replace every 10 years or on condition'),
-- POWERPLANT — Propeller
('Powerplant','Propeller','Propeller – McCauley 1C160/DTM7553','MCC-1C160DTM',NULL,NULL,NULL,2000,NULL,'ENG-HRS','Overhaul','McCauley TBO: 2000 eng hrs; inspect for nicks & tracking at annual'),
('Powerplant','Propeller','Propeller Spinner & Bulkhead','C172-SPNR-01',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition','Check for cracks at each annual'),
('Powerplant','Propeller','Propeller Flange Bolts (x6)','LYC-PROPBLT-6',NULL,NULL,NULL,500,NULL,'ENG-HRS','Torque Check / Replace','Torque check every 500 eng hrs; replace at engine TBO'),

-- AVIONICS — Pitot-Static
('Avionics','Pitot-Static','Pitot-Static System (Full Recertification)','C172-PSTAT-SYS',730,NULL,NULL,NULL,NULL,'CAL','Recertify (FAR 91.411)','24-month test required per FAR 91.411 for IFR operations'),
('Avionics','Pitot-Static','Altimeter','C172-ALTM-01',730,NULL,NULL,NULL,NULL,'CAL','Test / Recertify','24-month test per FAR 91.411'),
('Avionics','Pitot-Static','Airspeed Indicator','C172-ASI-01',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition','Inspect at annual; no hard life limit'),
('Avionics','Pitot-Static','Vertical Speed Indicator','C172-VSI-01',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition',''),
('Avionics','Pitot-Static','Pitot Tube & Drain','C172-PITOT-01',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition','Check for blockage at each pre-flight & annual'),
-- AVIONICS — Transponder
('Avionics','Transponder','Transponder – Mode C / ADS-B Out','GAR-GTX345-01',730,NULL,NULL,NULL,NULL,'CAL','Test / Recertify (FAR 91.413)','24-month test required per FAR 91.413'),
('Avionics','Transponder','ADS-B In Receiver','GAR-GDL82-01',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition','No hard interval; check function at annual'),
-- AVIONICS — Comms / Nav
('Avionics','Comms / Nav','COM Radio (Garmin GTR 225 or equiv.)','GAR-GTR225',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition','No hard life limit; inspect connectors & function at annual'),
('Avionics','Comms / Nav','NAV/COM – Garmin GNS 430 / 530','GAR-GNS430W',NULL,NULL,NULL,NULL,NULL,'CAL','Function Check','Navigation database update every 28 days for IFR use'),
('Avionics','Comms / Nav','GPS Navigation Database (AIRAC Cycle)','GPS-DB-28DAY',28,NULL,NULL,NULL,NULL,'CAL','Update','IFR: update every 28 days per AIRAC cycle'),
('Avionics','Comms / Nav','Audio Panel','GAR-GMA340-01',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition',''),
-- AVIONICS — Gyroscopic
('Avionics','Gyroscopic','Attitude Indicator (Vacuum Gyro)','C172-AI-VAC',NULL,600,NULL,NULL,NULL,'AF-HRS','Overhaul / Replace','Overhaul at 600 hrs per vacuum gyro manufacturer'),
('Avionics','Gyroscopic','Directional Gyro / HSI (Vacuum)','C172-DG-VAC',NULL,600,NULL,NULL,NULL,'AF-HRS','Overhaul / Replace','Same 600 hr interval'),
('Avionics','Gyroscopic','Gyro Vacuum Filter','C172-GYFLT-01',NULL,600,NULL,NULL,NULL,'AF-HRS','Replace','Cessna Ch.5 (P/N C294502-0201): replace at 600 hours'),
('Avionics','Gyroscopic','Vacuum Pump (Engine-Driven)','C172-VACPMP-01',NULL,NULL,NULL,500,NULL,'ENG-HRS','Replace','Dry vacuum pumps – replace every 500 eng hrs (high failure mode)'),
-- AVIONICS — Electrical
('Avionics','Electrical','Main Aircraft Battery (24V)','C172-BATT-24V',730,NULL,NULL,NULL,NULL,'CAL','Test / Replace','Replace every 2 years or when capacity below 80%'),
('Avionics','Electrical','Battery Contactor / Relay','C172-BATT-RLY',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition','Check at annual for pitting, corrosion'),
('Avionics','Electrical','Master Switch (Dual)','C172-MSTR-SW',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition',''),
('Avionics','Electrical','Circuit Breakers (Panel)','C172-CB-PANEL',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect / Test on Condition','Check for nuisance tripping; replace failed CBs'),
('Avionics','Electrical','Wiring Harness (General)','C172-WIRE-HRN',7300,NULL,NULL,NULL,NULL,'CAL','Inspect / Replace Segments','Inspect for chafing at annual; hard limit ~20 years'),
-- AVIONICS — Lighting
('Avionics','Lighting','Navigation Lights – Wingtip L/R + Tail','C172-NAVLTS',NULL,NULL,NULL,NULL,NULL,'CAL','Replace Bulbs on Condition','LED: inspect at annual; incandescent: replace every 500 hrs'),
('Avionics','Lighting','Landing Light','C172-LNDLGT',NULL,250,NULL,NULL,NULL,'AF-HRS','Replace Bulb','Incandescent PAR36: replace every 250 hrs; LED: on condition'),
('Avionics','Lighting','Strobe / Anti-Collision Lights','C172-STROBE',NULL,NULL,NULL,NULL,NULL,'CAL','Inspect on Condition','Check flash rate & function at annual');


-- ============================================================
-- SEED: installations
-- Install all 87 components on N172SK using the dummy
-- baseline values (aircraft has 1240 AF hrs, 820 cycles,
-- 340 eng hrs, 835 eng cycles at time of this MVP setup)
-- ============================================================
INSERT INTO installations (
    aircraft_id, component_id,
    install_date,
    airframe_hours_at_install, airframe_cycles_at_install,
    engine_hours_at_install,   engine_cycles_at_install,
    prior_airframe_hours, prior_airframe_cycles,
    prior_engine_hours,   prior_engine_cycles,
    status
)
SELECT
    1,          -- aircraft_id = N172SK
    c.id,
    '2024-01-15'::DATE,   -- dummy install date for all components
    1240.0,     -- airframe hours when installed
    820,        -- airframe cycles when installed
    340.0,      -- engine hours when installed
    835,        -- engine cycles when installed
    0, 0, 0, 0, -- all installed as new (no prior life)
    'active'
FROM components c;

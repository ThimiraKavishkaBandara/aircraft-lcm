# Aircraft LCM — Data Model & Business Logic Reference

## Core Concept: Part Number vs Serial Number

| Term | What it means | Example |
|---|---|---|
| **Part Number** | Identifies the *type* of component | `SLK-4370` (Slick Magneto) |
| **Serial Number** | Identifies one *specific physical unit* | `SLK-4370-A1234` |

A part number is not unique across the fleet — two aircraft can both have the same magneto part number installed. A serial number IS unique — it identifies one physical object that exists in the world. The system tracks life against serial numbers, not part numbers.

---

## Table Hierarchy

```
components          — part type dictionary (part number, limits, tracking rules)
    └── component_units     — physical serialized parts (serial number, accumulated life)
            └── installations   — which unit is on which aircraft, and when
```

### `components`
The catalogue of all component types. Defines:
- Part number
- Which metrics to track (CAL / AF-HRS / AF-CYC / ENG-HRS / ENG-CYC)
- The limit for each active metric
- What action is required at the limit

This table is static seed data. It does not change when parts are serviced.

### `component_units`
One row per physical part that exists in the world. Tracks:
- `serial_number` — the unique physical identity
- `component_id` — which type of part this is (FK to components)
- `total_airframe_hours/cycles` — accumulated life across ALL installations on ANY aircraft
- `total_engine_hours/cycles` — same, for engine metrics
- `status` — `serviceable` | `installed` | `in_shop` | `scrapped`

**Key rule:** `total_*` values are only updated when the unit is *removed* from an aircraft. While installed, they represent the life the unit had *before this installation*. This is what makes the remaining-life calculation work correctly.

### `installations`
One row per time a unit is mounted on an aircraft. Tracks:
- `component_unit_id` — which physical unit
- `aircraft_id` — which aircraft
- `install_date` — when it went on
- `*_at_install` — snapshot of the aircraft's running totals at the moment of installation (the baseline for calculating "hours since install")
- `status` — `active` | `removed` | `overhaul`

---

## How Remaining Life is Calculated

The `component_status` view computes remaining life for every active installation:

```
remaining = limit - hours_accumulated_on_this_aircraft - prior_life_on_other_aircraft
          = limit - (aircraft.total_eng_hours - installation.engine_hours_at_install)
                  - component_unit.total_engine_hours
```

`component_unit.total_engine_hours` is zero for a brand new part. For a used part, it reflects all the hours it accumulated before arriving at this aircraft.

---

## Service Event Cases

### Case 1: Replacement (new part)
A worn or failed component is swapped out for a brand new one with a different serial number.

**What happens:**
1. Current installation is closed — accumulated life during this installation is calculated and added to the old unit's `total_*` fields. Old unit status → `serviceable`.
2. A new `component_unit` row is created with the new serial number and `total_* = 0`.
3. A new installation is opened with the aircraft's current totals as the baseline.

**Result:** New part starts tracking from zero. Old part retains its full history and could theoretically be reinstalled elsewhere.

---

### Case 2: Overhaul (same serial, life reset)
The same physical part is removed, sent to an overhaul shop, and returned to zero-time condition.

**What happens:**
1. Current installation is closed — accumulated life is added to the unit's `total_*` (reflecting total life before overhaul).
2. The unit's `total_*` fields are reset to `0` (the overhaul restored it to zero-time).
3. A new installation is opened for the same unit.

**Result:** The serial number persists (part traceability is maintained) but its accumulated life restarts at zero. The system correctly shows it has its full limit available again.

---

### Case 3: Inspection / Repair (same serial, life carries over)
The part is removed for inspection or a minor repair and returned to service. The work did not restore it to zero-time.

**What happens:**
1. Current installation is closed — accumulated life is added to the unit's `total_*`.
2. No life reset.
3. A new installation is opened for the same unit.

**Result:** The unit carries its full accumulated life into the new installation. Only the calendar clock resets (because `install_date` changes). Hours and cycles continue from where they were.

**Important nuance — calendar limits:** Calendar limits are always calculated from `install_date`. This means an inspection correctly resets the calendar interval (e.g. an annual inspection resets the 365-day clock). Hours/cycles are unaffected.

---

### Case 4: Used Part Transfer Between Aircraft
A serviceable part is removed from Aircraft A and installed on Aircraft B. Common when aircraft of the same type share a pool of rotable parts.

**What happens:**
1. Remove from Aircraft A — life accumulated on A is added to the unit's `total_*`.
2. Install on Aircraft B — the unit's `total_*` already reflects all prior life (from Aircraft A and any earlier aircraft).
3. The remaining-life calculation on Aircraft B automatically accounts for the prior life.

**Result:** The system correctly shows reduced remaining life on Aircraft B. The part cannot "cheat" its limits by moving between aircraft. Full cross-aircraft history is preserved on the `component_unit` row.

---

### Case 5: Used Part with Pre-Existing Life (initial entry)
A used part is being entered into the system for the first time (e.g. purchasing a second-hand aircraft or part with documented prior hours).

**What happens:**
Use `create_component_unit()` with the known prior life values passed as `total_*` arguments:
```python
create_component_unit(
    component_id=42,
    serial_number="SLK-4370-A1234",
    total_engine_hours=320.0,   # hours already consumed before entering system
    total_engine_cycles=0,
)
```

**Result:** The remaining-life calculation immediately reflects the pre-existing life. The system will show the correct reduced remaining life from day one.

---

## Edge Cases & Important Notes

### Duplicate serial numbers
`serial_number` has a `UNIQUE` constraint in the database. Attempting to create two units with the same serial number will raise an error. This is intentional — a serial number must be globally unique.

### Negative remaining life
If a part is past its limit, remaining life will be negative (displayed as "X over" in the UI). This is not an error — it is a deliberate design choice to clearly show by how much a limit has been exceeded rather than clamping to zero.

### Multiple tracking metrics — the binding limit
A component can have multiple active metrics (e.g. `CAL, ENG-HRS`). The **binding limit** is whichever metric has the least remaining life — this is what drives the alert status. The part must be serviced when *any* limit is reached, not just the one with the most remaining life.

### Airframe hours vs engine hours
On the Cessna 172, airframe hours and engine hours usually track closely but can diverge:
- Engine hours accumulate during ground runs (engine running, aircraft stationary)
- Airframe hours/cycles only accumulate during actual flight

Components in the Powerplant category track engine hours. Components in the Airframe category track airframe hours. Some components track both.

### Calendar limits and timezones
Calendar remaining days are calculated in the Supabase view using `CURRENT_DATE`, which uses the database server's date (UTC). This should be consistent but is worth noting if your operation spans multiple timezones.

### The `in_shop` status
`component_units.status` has an `in_shop` value for future use — to represent a part that has been removed and sent to a maintenance facility but has not yet been returned. Currently the app sets status to `serviceable` on removal. The `in_shop` state would be set manually or through a future workflow.

---

## `component_status` View — Field Reference

| Field | Source | Description |
|---|---|---|
| `installation_id` | installations.id | Used to identify which record to close on service |
| `component_unit_id` | component_units.id | The physical unit currently installed |
| `serial_number` | component_units.serial_number | Unique identity of the physical part |
| `component_id` | components.id | The part type |
| `part_number` | components.part_number | Part type identifier |
| `remaining_days_calendar` | Calculated | Days until calendar limit from install_date |
| `remaining_af_hours` | Calculated | Airframe hours remaining = limit − (since install) − prior |
| `remaining_af_cycles` | Calculated | Same for airframe cycles |
| `remaining_eng_hours` | Calculated | Same for engine hours |
| `remaining_eng_cycles` | Calculated | Same for engine cycles |
| `binding_limit` | Python (db.py) | Dict: which metric hits zero first |

---

## db.py Function Reference

| Function | Purpose |
|---|---|
| `get_aircraft(registration)` | Fetch aircraft, optionally filter by reg |
| `get_aircraft_by_id(id)` | Fetch one aircraft |
| `log_flight(...)` | Log a flight — DB trigger auto-updates aircraft totals |
| `get_component_status(aircraft_id)` | All active installs with remaining life |
| `get_overdue_components(aircraft_id)` | Only components past their limit |
| `get_due_soon(aircraft_id)` | Components within warning threshold |
| `get_component_unit_by_id(unit_id)` | Fetch a single physical unit |
| `get_component_units(component_id)` | Fetch units, optionally by type |
| `create_component_unit(...)` | Register a new serialized physical part |
| `reset_component_unit_life(unit_id)` | Zero out accumulated life after overhaul |
| `install_component(aircraft_id, unit_id, date)` | Install a unit, snapshot aircraft baselines |
| `remove_component(installation_id, date, reason)` | Close installation, update unit totals |
| `get_components(aircraft_type, subsystem)` | Browse the component type dictionary |
| `get_flight_logs(aircraft_id, limit)` | Fetch flight history |

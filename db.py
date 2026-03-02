# =============================================================
# db.py — Supabase connection helper for Flask MVP
# =============================================================
# SETUP:
#   pip install supabase python-dotenv
#
# Create a .env file in your project root with:
#   SUPABASE_URL=https://your-project-ref.supabase.co
#   SUPABASE_KEY=your-anon-public-key
#
# Both values are in Supabase > Project Settings > API
# =============================================================

import os
from datetime import datetime, timezone
from dotenv import load_dotenv
from supabase import create_client, Client

load_dotenv()

_client: Client = None

def get_client() -> Client:
    """Return a shared Supabase client instance."""
    global _client
    if _client is None:
        url = os.environ.get("SUPABASE_URL")
        key = os.environ.get("SUPABASE_KEY")
        if not url or not key:
            raise RuntimeError(
                "Missing SUPABASE_URL or SUPABASE_KEY in environment / .env file"
            )
        _client = create_client(url, key)
    return _client


# =============================================================
# AIRCRAFT
# =============================================================

def get_aircraft(registration: str = None) -> list[dict]:
    """Fetch all aircraft, or filter by registration."""
    db = get_client()
    q = db.table("aircraft").select("*")
    if registration:
        q = q.eq("registration", registration)
    return q.execute().data


def get_aircraft_by_id(aircraft_id: int) -> dict | None:
    db = get_client()
    result = db.table("aircraft").select("*").eq("id", aircraft_id).single().execute()
    return result.data


# =============================================================
# FLIGHT LOGS
# =============================================================

def log_flight(
    aircraft_id: int,
    log_date: str,          # "YYYY-MM-DD"
    airframe_hours: float,
    airframe_cycles: int,
    engine_hours: float,
    engine_cycles: int,
    departure: str = None,
    destination: str = None,
    notes: str = None,
    logged_by: str = None,
) -> dict:
    """
    Insert a flight log entry.
    The database trigger automatically updates aircraft totals.
    """
    db = get_client()
    payload = {
        "aircraft_id":          aircraft_id,
        "log_date":             log_date,
        "airframe_hours_flown": airframe_hours,
        "airframe_cycles":      airframe_cycles,
        "engine_hours_run":     engine_hours,
        "engine_cycles":        engine_cycles,
        "departure":            departure,
        "destination":          destination,
        "notes":                notes,
        "logged_by":            logged_by,
    }
    return db.table("flight_logs").insert(payload).execute().data


def get_flight_logs(aircraft_id: int, limit: int = 50) -> list[dict]:
    """Fetch recent flight logs for an aircraft."""
    db = get_client()
    return (
        db.table("flight_logs")
        .select("*")
        .eq("aircraft_id", aircraft_id)
        .order("log_date", desc=True)
        .limit(limit)
        .execute()
        .data
    )


# =============================================================
# COMPONENT STATUS (the main lifecycle view)
# =============================================================

def get_component_status(aircraft_id: int) -> list[dict]:
    """
    Returns all active installations with remaining life
    calculated for each active tracking metric.
    Adds a computed 'binding_limit' field showing which
    metric will expire first.
    """
    db = get_client()
    rows = (
        db.table("component_status")
        .select("*")
        .eq("aircraft_id", aircraft_id)
        .execute()
        .data
    )
    for row in rows:
        row["binding_limit"] = _get_binding_limit(row)
    return rows


def get_overdue_components(aircraft_id: int) -> list[dict]:
    """Return components where any active metric is at or below zero."""
    all_components = get_component_status(aircraft_id)
    return [c for c in all_components if _is_overdue(c)]


def get_due_soon(aircraft_id: int, days_threshold: int = 30,
                 hours_threshold: float = 50, cycles_threshold: int = 25) -> list[dict]:
    """
    Return components approaching their limit.
    Default: within 30 days / 50 hours / 25 cycles.
    """
    all_components = get_component_status(aircraft_id)
    due = []
    for c in all_components:
        metrics = [m.strip() for m in c.get("tracking_metrics", "").split(",")]
        if "CAL"     in metrics and c.get("remaining_days_calendar")  is not None:
            if 0 < c["remaining_days_calendar"]  <= days_threshold:
                due.append(c); continue
        if "AF-HRS"  in metrics and c.get("remaining_af_hours")       is not None:
            if 0 < c["remaining_af_hours"]        <= hours_threshold:
                due.append(c); continue
        if "AF-CYC"  in metrics and c.get("remaining_af_cycles")      is not None:
            if 0 < c["remaining_af_cycles"]       <= cycles_threshold:
                due.append(c); continue
        if "ENG-HRS" in metrics and c.get("remaining_eng_hours")      is not None:
            if 0 < c["remaining_eng_hours"]       <= hours_threshold:
                due.append(c); continue
        if "ENG-CYC" in metrics and c.get("remaining_eng_cycles")     is not None:
            if 0 < c["remaining_eng_cycles"]      <= cycles_threshold:
                due.append(c); continue
    return due


# =============================================================
# COMPONENT UNITS (serialized physical parts)
# =============================================================

def get_component_unit_by_id(unit_id: int) -> dict | None:
    """Fetch a single component unit by its id."""
    db = get_client()
    result = db.table("component_units").select("*").eq("id", unit_id).single().execute()
    return result.data


def get_component_units(component_id: int = None) -> list[dict]:
    """Fetch all component units, optionally filtered by component type."""
    db = get_client()
    q = db.table("component_units").select("*, components(component_name, part_number)").order("id")
    if component_id:
        q = q.eq("component_id", component_id)
    return q.execute().data


def create_component_unit(
    component_id: int,
    serial_number: str,
    manufacture_date: str = None,
    total_airframe_hours: float = 0,
    total_airframe_cycles: int = 0,
    total_engine_hours: float = 0,
    total_engine_cycles: int = 0,
) -> dict:
    """
    Register a new serialized physical component unit.
    Pass prior total_* values if this is a used part arriving
    with pre-existing life already consumed on other aircraft.
    Leave at 0 for a brand new part.
    """
    db = get_client()
    payload = {
        "component_id":          component_id,
        "serial_number":         serial_number,
        "manufacture_date":      manufacture_date,
        "total_airframe_hours":  total_airframe_hours,
        "total_airframe_cycles": total_airframe_cycles,
        "total_engine_hours":    total_engine_hours,
        "total_engine_cycles":   total_engine_cycles,
        "status":                "serviceable",
    }
    result = db.table("component_units").insert(payload).execute()
    return result.data[0] if result.data else {}


def reset_component_unit_life(unit_id: int) -> dict:
    """
    Reset accumulated life on a unit to zero.
    Called after an overhaul — the overhaul process restores the part
    to zero-time condition.
    """
    db = get_client()
    now = datetime.now(timezone.utc).isoformat()
    return (
        db.table("component_units")
        .update({
            "total_airframe_hours":  0,
            "total_airframe_cycles": 0,
            "total_engine_hours":    0,
            "total_engine_cycles":   0,
            "updated_at":            now,
        })
        .eq("id", unit_id)
        .execute()
        .data
    )


# =============================================================
# INSTALLATIONS
# =============================================================

def install_component(
    aircraft_id: int,
    component_unit_id: int,
    install_date: str,      # "YYYY-MM-DD"
) -> dict:
    """
    Install a component unit on an aircraft.
    The unit's accumulated life (total_*) serves as the prior life baseline —
    the view subtracts these from the limit to give true remaining life.
    For a new or overhauled unit these will be 0.
    """
    db = get_client()

    aircraft = get_aircraft_by_id(aircraft_id)
    if not aircraft:
        raise ValueError(f"Aircraft id={aircraft_id} not found")

    payload = {
        "aircraft_id":                aircraft_id,
        "component_unit_id":          component_unit_id,
        "install_date":               install_date,
        "airframe_hours_at_install":  aircraft["total_airframe_hours"],
        "airframe_cycles_at_install": aircraft["total_airframe_cycles"],
        "engine_hours_at_install":    aircraft["total_engine_hours"],
        "engine_cycles_at_install":   aircraft["total_engine_cycles"],
        "status":                     "active",
    }

    now = datetime.now(timezone.utc).isoformat()
    db.table("component_units").update(
        {"status": "installed", "updated_at": now}
    ).eq("id", component_unit_id).execute()

    return db.table("installations").insert(payload).execute().data


def remove_component(installation_id: int, removal_date: str,
                     reason: str = None) -> dict:
    """
    Mark an installation as removed.
    Automatically calculates how much life the unit accumulated during
    this installation and adds it to the unit's running totals.
    This means the unit 'remembers' its full history across all aircraft.
    """
    db = get_client()

    install = (
        db.table("installations")
        .select("*")
        .eq("id", installation_id)
        .single()
        .execute()
        .data
    )

    # Calculate life accumulated during this installation
    aircraft = get_aircraft_by_id(install["aircraft_id"])
    af_hrs  = aircraft["total_airframe_hours"]  - install["airframe_hours_at_install"]
    af_cyc  = aircraft["total_airframe_cycles"] - install["airframe_cycles_at_install"]
    eng_hrs = aircraft["total_engine_hours"]    - install["engine_hours_at_install"]
    eng_cyc = aircraft["total_engine_cycles"]   - install["engine_cycles_at_install"]

    # Add accumulated life to the unit's running totals
    unit = get_component_unit_by_id(install["component_unit_id"])
    now  = datetime.now(timezone.utc).isoformat()
    db.table("component_units").update({
        "total_airframe_hours":  unit["total_airframe_hours"]  + af_hrs,
        "total_airframe_cycles": unit["total_airframe_cycles"] + af_cyc,
        "total_engine_hours":    unit["total_engine_hours"]    + eng_hrs,
        "total_engine_cycles":   unit["total_engine_cycles"]   + eng_cyc,
        "status":                "serviceable",
        "updated_at":            now,
    }).eq("id", install["component_unit_id"]).execute()

    # Close the installation record
    return (
        db.table("installations")
        .update({
            "status":         "removed",
            "removal_date":   removal_date,
            "removal_reason": reason,
        })
        .eq("id", installation_id)
        .execute()
        .data
    )


# =============================================================
# COMPONENTS DICTIONARY
# =============================================================

def get_components(aircraft_type: str = None, subsystem: str = None) -> list[dict]:
    """Fetch component definitions, optionally filtered."""
    db = get_client()
    q = db.table("components").select("*").order("id")
    if aircraft_type:
        q = q.eq("aircraft_type", aircraft_type)
    if subsystem:
        q = q.eq("subsystem", subsystem)
    return q.execute().data


# =============================================================
# INTERNAL HELPERS
# =============================================================

def _get_binding_limit(row: dict) -> dict:
    """
    Given a component_status row, return which metric
    has the least remaining life (the binding limit).
    Returns: { 'metric': 'CAL', 'remaining': 45, 'unit': 'days' }
    """
    metrics = [m.strip() for m in row.get("tracking_metrics", "").split(",")]

    candidates = []
    if "CAL"     in metrics and row.get("remaining_days_calendar")  is not None:
        candidates.append(("CAL",     row["remaining_days_calendar"],  "days"))
    if "AF-HRS"  in metrics and row.get("remaining_af_hours")       is not None:
        candidates.append(("AF-HRS",  row["remaining_af_hours"],       "airframe hours"))
    if "AF-CYC"  in metrics and row.get("remaining_af_cycles")      is not None:
        candidates.append(("AF-CYC",  row["remaining_af_cycles"],      "airframe cycles"))
    if "ENG-HRS" in metrics and row.get("remaining_eng_hours")      is not None:
        candidates.append(("ENG-HRS", row["remaining_eng_hours"],      "engine hours"))
    if "ENG-CYC" in metrics and row.get("remaining_eng_cycles")     is not None:
        candidates.append(("ENG-CYC", row["remaining_eng_cycles"],     "engine cycles"))

    if not candidates:
        return {"metric": "CAL", "remaining": None, "unit": "days"}

    binding = min(candidates, key=lambda x: x[1])
    return {"metric": binding[0], "remaining": binding[1], "unit": binding[2]}


def _is_overdue(row: dict) -> bool:
    """Return True if any active metric has hit or passed its limit."""
    metrics = [m.strip() for m in row.get("tracking_metrics", "").split(",")]
    checks = {
        "CAL":     row.get("remaining_days_calendar"),
        "AF-HRS":  row.get("remaining_af_hours"),
        "AF-CYC":  row.get("remaining_af_cycles"),
        "ENG-HRS": row.get("remaining_eng_hours"),
        "ENG-CYC": row.get("remaining_eng_cycles"),
    }
    return any(
        checks[m] is not None and checks[m] <= 0
        for m in metrics if m in checks
    )

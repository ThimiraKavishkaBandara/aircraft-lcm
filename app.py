from flask import Flask, render_template, request, redirect, url_for, flash
from db import (
    get_aircraft, get_aircraft_by_id, get_component_status,
    get_overdue_components, get_due_soon, log_flight,
    install_component, remove_component, get_components,
    get_flight_logs, get_client,
    create_component_unit, reset_component_unit_life,
)
from datetime import date

app = Flask(__name__)
app.secret_key = "change-this-in-production"

AIRCRAFT_ID = 1  # N172SK — our single demo aircraft


# ── DASHBOARD ────────────────────────────────────────────────────────────────
@app.route("/")
def dashboard():
    aircraft    = get_aircraft_by_id(AIRCRAFT_ID)
    overdue     = get_overdue_components(AIRCRAFT_ID)
    due_soon    = get_due_soon(AIRCRAFT_ID, days_threshold=30,
                               hours_threshold=50, cycles_threshold=25)
    all_status  = get_component_status(AIRCRAFT_ID)
    recent_logs = get_flight_logs(AIRCRAFT_ID, limit=5)

    # Summary counts
    total       = len(all_status)
    overdue_ct  = len(overdue)
    due_soon_ct = len([c for c in due_soon if c not in overdue])
    ok_ct       = total - overdue_ct - due_soon_ct

    return render_template("dashboard.html",
        aircraft    = aircraft,
        overdue     = overdue,
        due_soon    = due_soon,
        recent_logs = recent_logs,
        total       = total,
        overdue_ct  = overdue_ct,
        due_soon_ct = due_soon_ct,
        ok_ct       = ok_ct,
        today       = date.today().isoformat(),
    )


# ── COMPONENT STATUS ─────────────────────────────────────────────────────────
@app.route("/components")
def components():
    all_status   = get_component_status(AIRCRAFT_ID)
    aircraft     = get_aircraft_by_id(AIRCRAFT_ID)

    # Filter params
    filter_type  = request.args.get("type", "All")
    filter_sub   = request.args.get("subsystem", "All")
    filter_alert = request.args.get("alert", "All")

    # Attach status label to each component
    overdue_ids  = {c["installation_id"] for c in get_overdue_components(AIRCRAFT_ID)}
    due_soon_ids = {c["installation_id"] for c in get_due_soon(AIRCRAFT_ID)}

    for c in all_status:
        if c["installation_id"] in overdue_ids:
            c["alert"] = "overdue"
        elif c["installation_id"] in due_soon_ids:
            c["alert"] = "due_soon"
        else:
            c["alert"] = "ok"

    # Apply filters
    filtered = all_status
    if filter_type != "All":
        filtered = [c for c in filtered if c["aircraft_type"] == filter_type]
    if filter_sub != "All":
        filtered = [c for c in filtered if c["subsystem"] == filter_sub]
    if filter_alert != "All":
        filtered = [c for c in filtered if c["alert"] == filter_alert]

    # Build filter options
    types      = ["All"] + sorted(set(c["aircraft_type"] for c in all_status))
    subsystems = ["All"] + sorted(set(c["subsystem"] for c in all_status))

    return render_template("components.html",
        aircraft     = aircraft,
        components   = filtered,
        types        = types,
        subsystems   = subsystems,
        filter_type  = filter_type,
        filter_sub   = filter_sub,
        filter_alert = filter_alert,
    )


# ── LOG FLIGHT ───────────────────────────────────────────────────────────────
@app.route("/log-flight", methods=["GET", "POST"])
def log_flight_view():
    aircraft = get_aircraft_by_id(AIRCRAFT_ID)

    if request.method == "POST":
        try:
            log_flight(
                aircraft_id     = AIRCRAFT_ID,
                log_date        = request.form["log_date"],
                airframe_hours  = float(request.form["airframe_hours"]),
                airframe_cycles = int(request.form["airframe_cycles"]),
                engine_hours    = float(request.form["engine_hours"]),
                engine_cycles   = int(request.form["engine_cycles"]),
                departure       = request.form.get("departure", "").upper() or None,
                destination     = request.form.get("destination", "").upper() or None,
                notes           = request.form.get("notes") or None,
                logged_by       = request.form.get("logged_by") or None,
            )
            flash("Flight logged successfully. Aircraft totals updated.", "success")
            return redirect(url_for("dashboard"))
        except Exception as e:
            flash(f"Error logging flight: {str(e)}", "error")

    return render_template("log_flight.html",
        aircraft = aircraft,
        today    = date.today().isoformat(),
    )


# ── LOG SERVICE / OVERHAUL ───────────────────────────────────────────────────
@app.route("/log-service", methods=["GET", "POST"])
def log_service():
    aircraft       = get_aircraft_by_id(AIRCRAFT_ID)
    all_components = get_component_status(AIRCRAFT_ID)

    if request.method == "POST":
        try:
            installation_id   = int(request.form["installation_id"])
            component_id      = int(request.form["component_id"])
            component_unit_id = int(request.form["component_unit_id"])
            service_date      = request.form["service_date"]
            service_type      = request.form["service_type"]
            notes             = request.form.get("notes") or None

            # Close existing installation — auto-updates unit's accumulated life totals
            remove_component(installation_id, service_date,
                             reason=f"{service_type}: {notes or 'logged via app'}")

            if service_type == "Replacement":
                # New physical part with a new serial number
                new_serial = request.form.get("new_serial_number", "").strip()
                if not new_serial:
                    raise ValueError("Serial number is required for a replacement part.")
                new_unit = create_component_unit(component_id, new_serial)
                install_component(AIRCRAFT_ID, new_unit["id"], service_date)

            elif service_type == "Overhaul":
                # Same physical part — overhaul resets accumulated life to zero
                reset_component_unit_life(component_unit_id)
                install_component(AIRCRAFT_ID, component_unit_id, service_date)

            else:
                # Inspection / Repair — same unit reinstalled, life carries over
                install_component(AIRCRAFT_ID, component_unit_id, service_date)

            flash(f"Service recorded ({service_type}). Component lifecycle updated.", "success")
            return redirect(url_for("components"))
        except Exception as e:
            flash(f"Error recording service: {str(e)}", "error")

    return render_template("log_service.html",
        aircraft   = aircraft,
        components = all_components,
        today      = date.today().isoformat(),
    )


# ── FLIGHT HISTORY ───────────────────────────────────────────────────────────
@app.route("/flights")
def flight_history():
    aircraft = get_aircraft_by_id(AIRCRAFT_ID)
    logs     = get_flight_logs(AIRCRAFT_ID, limit=100)
    return render_template("flight_history.html",
        aircraft = aircraft,
        logs     = logs,
    )


if __name__ == "__main__":
    app.run(debug=True)

# Aircraft Lifecycle MVP — Supabase Setup Guide

## Step 1: Create your Supabase project

1. Go to https://supabase.com and sign up (free)
2. Click **New Project**
3. Name it: `aircraft-lifecycle-mvp`
4. Set a database password (save it somewhere safe)
5. Choose a region close to you
6. Wait ~2 minutes for it to provision

---

## Step 2: Run the SQL schema

1. In your Supabase project, go to **SQL Editor** (left sidebar)
2. Click **New query**
3. Open the file `01_schema_and_seed.sql` from this folder
4. Paste the entire contents into the editor
5. Click **Run**

This will create 4 tables, 1 view, 1 trigger, and seed all 87 components + the dummy aircraft N172SK.

---

## Step 3: Get your API keys

1. Go to **Project Settings** > **API** (left sidebar)
2. Copy:
   - **Project URL** → looks like `https://abcdefgh.supabase.co`
   - **anon / public key** → long JWT string

---

## Step 4: Create your .env file

Create a file called `.env` in your Flask project root:

```
SUPABASE_URL=https://your-project-ref.supabase.co
SUPABASE_KEY=your-anon-public-key
```

Never commit this file to Git. Add `.env` to your `.gitignore`.

---

## Step 5: Install Python dependencies

```bash
pip install flask supabase python-dotenv
```

---

## Step 6: Test the connection

```python
from db import get_aircraft, get_component_status

# Should return the dummy N172SK aircraft
aircraft = get_aircraft()
print(aircraft)

# Should return all 87 components with remaining life
status = get_component_status(aircraft_id=1)
for c in status[:5]:
    print(c["component_name"], "→", c["binding_limit"])
```

---

## Database tables summary

| Table | Purpose |
|---|---|
| `aircraft` | The physical aircraft (registration, running totals) |
| `components` | Master dictionary of all 87 component types |
| `installations` | Each time a component is installed (links aircraft ↔ component) |
| `flight_logs` | Each flight entry — trigger auto-updates aircraft totals |
| `component_status` | VIEW — calculated remaining life for all active installations |

---

## db.py function reference

| Function | What it does |
|---|---|
| `get_aircraft()` | Fetch all aircraft |
| `get_aircraft_by_id(id)` | Fetch one aircraft |
| `log_flight(...)` | Log a flight — automatically updates aircraft totals |
| `get_component_status(aircraft_id)` | All components with remaining life + binding limit |
| `get_overdue_components(aircraft_id)` | Only components past their limit |
| `get_due_soon(aircraft_id)` | Components within threshold of their limit |
| `install_component(...)` | Install a component (new or used) |
| `remove_component(...)` | Mark a component as removed |
| `get_components()` | Browse the component dictionary |

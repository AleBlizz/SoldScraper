#!/usr/bin/env bash
# =============================================================================
# create_kibana_agent_and_tools.sh
#
# Creates all DVF AI tools and the Realtor agent in Kibana via REST API.
# Uses Python (built-in) for JSON serialisation to avoid shell escaping issues.
#
# Usage:
#   export KIBANA_ENDPOINT=https://your-kibana.example.com
#   export KIBANA_API_KEY=VnVhQ2ZHY0JDZGJjT3...
#   ./create_kibana_agent_and_tools.sh
#
# Options:
#   --tools-only    Create only the tools
#   --agent-only    Create only the agent
#   --delete        Delete all tools and the agent
# =============================================================================
#APIKEY=VUpaZGRwMEJqQjNJek5rZ0h4Rmg6cGdORjlkb2JZa1p6VENLR2xzdGVTdw==
#KIBANA_ENDPOINT=https://synthetic-sfr-test-64898b.kb.europe-west9.gcp.elastic-cloud.com
set -euo pipefail

KIBANA_ENDPOINT="${KIBANA_ENDPOINT:-https://YOUR_KIBANA_ENDPOINT}"
KIBANA_API_KEY="${KIBANA_API_KEY:-YOUR_API_KEY_HERE}"

# Adjust these paths if your Kibana version uses different routes
TOOLS_PATH="/api/agent_builder/tools"
AGENTS_PATH="/api/agent_builder/agents"

MODE="${1:-all}"

# ---------------------------------------------------------------------------
check_config() {
  if [[ "$KIBANA_ENDPOINT" == "https://YOUR_KIBANA_ENDPOINT" || \
        "$KIBANA_API_KEY"  == "YOUR_API_KEY_HERE" ]]; then
    echo "ERROR: Set KIBANA_ENDPOINT and KIBANA_API_KEY before running."
    echo "  export KIBANA_ENDPOINT=https://my-deployment.kb.us-east-1.aws.elastic.cloud"
    echo "  export KIBANA_API_KEY=VnVhQ2ZHY0JDZGJjT3..."
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# All creation logic is in Python to handle multiline strings and JSON safely.
# ---------------------------------------------------------------------------
run_python() {
python3 << 'PYEOF'
import json, os, subprocess, sys, tempfile

KIBANA_ENDPOINT = os.environ["KIBANA_ENDPOINT"].rstrip("/")
KIBANA_API_KEY  = os.environ["KIBANA_API_KEY"]
MODE            = os.environ.get("_MODE", "all")

TOOLS_URL  = KIBANA_ENDPOINT + os.environ.get("_TOOLS_PATH",  "/api/ai_assistant/tools")
AGENTS_URL = KIBANA_ENDPOINT + os.environ.get("_AGENTS_PATH", "/api/ai_assistant/agents")

# ── Shared headers ──────────────────────────────────────────────────────────
HEADERS = [
    "-H", f"Authorization: ApiKey {KIBANA_API_KEY}",
    "-H", "Content-Type: application/json",
    "-H", "kbn-xsrf: true",
]

def kibana_request(method, url, payload, label):
    with tempfile.NamedTemporaryFile(mode="w", suffix=".json", delete=False) as f:
        json.dump(payload, f, ensure_ascii=False, indent=2)
        fname = f.name
    try:
        result = subprocess.run(
            ["curl", "-s", "-X", method, url] + HEADERS + ["--data", f"@{fname}"],
            capture_output=True, text=True
        )
        try:
            d = json.loads(result.stdout)
            code = d.get("statusCode", 200)
            if code >= 400:
                print(f"  ✗ {label}: [{code}] {d.get('message', result.stdout[:200])}")
            else:
                rid = d.get("id") or d.get("_id") or "?"
                print(f"  ✓ {label}  (id: {rid})")
        except Exception:
            print(f"  ? {label}: {result.stdout[:300]}")
    finally:
        os.unlink(fname)

def kibana_delete(url, item_id, label):
    result = subprocess.run(
        ["curl", "-s", "-X", "DELETE", f"{url}/{item_id}"] + HEADERS,
        capture_output=True, text=True
    )
    try:
        d = json.loads(result.stdout)
        code = d.get("statusCode", 200)
        if code >= 400:
            print(f"  ✗ DELETE {label}: {d.get('message', result.stdout[:200])}")
        else:
            print(f"  ✓ DELETE {label}")
    except Exception:
        print(f"  ? DELETE {label}: {result.stdout[:200]}")

# ============================================================================
# TOOL DEFINITIONS
# ============================================================================

TOOLS = [

    # ── search_houses ────────────────────────────────────────────────────────
    {
        "id": "search_houses",
        "type": "esql",
        "description": "This tool searches for appartments on a specific street and city, the street is expressed as latitude and logitude which is first obtained by another tool",
        "tags": ["houses"],
        "configuration": {
            "query": (
                "FROM test_sold_houses\n"
                "| WHERE address.voie : ?streetname"
                " AND address.numero == ?streetnumber"
                " AND property.nombre_pieces_principales == ?roomnumber"
                " AND address.nom_commune: ?cityname\n"
                "| KEEP address.numero, address.voie, address.nom_commune,"
                " transaction.valeur_fonciere, property.nombre_pieces_principales,"
                " property.type_local, transaction.date, property.lots.surface_carrez"
            ),
            "params": {
                "streetname":   {"type": "text",    "description": "street name",    "optional": False},
                "streetnumber": {"type": "integer",  "description": "street number",  "optional": False},
                "roomnumber":   {"type": "integer",  "description": "room number",    "optional": True},
                "cityname":     {"type": "text",    "description": "city name",      "optional": False},
            },
        }
    },

    # ── calculate_average ────────────────────────────────────────────────────
    {
        "id": "calculate_average",
        "type": "esql",
        "description": "First step to calculate the average which includes the calculation of lowerbound and upperbound iqr limits for precision",
        "tags": ["houses"],
        "configuration": {
            "query": (
                "FROM test_sold_houses\n"
                "| WHERE property.nombre_pieces_principales >= ?number_rooms"
                " AND property.nombre_pieces_principales <= ?number_rooms\n"
                "  AND address.nom_commune: ?city_name\n"
                "  AND transaction.nature == \"Vente\"\n"
                "  AND address.voie: ?address_name\n"
                "  AND (address.numero == ?street_number OR ?street_number == -1)\n"
                "| STATS\n"
                "    count = COUNT_DISTINCT(transaction.id_mutation),\n"
                "    min_price = MIN(transaction.valeur_fonciere),\n"
                "    max_price = MAX(transaction.valeur_fonciere),\n"
                "    avg_price = AVG(transaction.valeur_fonciere),\n"
                "    q1 = PERCENTILE(transaction.valeur_fonciere, 25),\n"
                "    q3 = PERCENTILE(transaction.valeur_fonciere, 75)\n"
                "| EVAL\n"
                "    iqr = q3 - q1,\n"
                "    lower_bound = q1 - 1.5 * iqr,\n"
                "    upper_bound = q3 + 1.5 * iqr"
            ),
            "params": {
                "number_rooms":  {"type": "integer", "description": "number of rooms", "optional": True},
                "city_name":     {"type": "text",    "description": "city name",       "optional": True},
                "address_name":  {"type": "text",    "description": "street name",     "optional": True},
                "street_number": {"type": "integer", "description": "street number",   "optional": True},
            },
        }
    },

    # ── precise_average ──────────────────────────────────────────────────────
    {
        "id": "precise_average",
        "type": "esql",
        "description": "This calculates precise average price utilising upper bound and lowerbound that are calculated in a previous query",
        "tags": ["houses"],
        "configuration": {
            "query": (
                "FROM test_sold_houses\n"
                "| WHERE property.nombre_pieces_principales == ?numberrooms\n"
                "  AND address.nom_commune: ?cityname\n"
                "  AND transaction.nature == \"Vente\"\n"
                "  AND address.voie: ?streetname\n"
                "  AND address.numero == ?streetnumber\n"
                "  AND transaction.valeur_fonciere >= ?lb\n"
                "  AND transaction.valeur_fonciere <= ?up\n"
                "| STATS\n"
                "    count = COUNT_DISTINCT(transaction.id_mutation),\n"
                "    min_price = MIN(transaction.valeur_fonciere),\n"
                "    max_price = MAX(transaction.valeur_fonciere),\n"
                "    avg_price = AVG(transaction.valeur_fonciere)"
            ),
            "params": {
                "numberrooms":  {"type": "integer", "description": "number of rooms", "optional": True},
                "cityname":     {"type": "text",    "description": "city name",       "optional": False},
                "streetname":   {"type": "text",    "description": "street name",     "optional": False},
                "streetnumber": {"type": "integer", "description": "street number",   "optional": True},
                "lb":           {"type": "float",   "description": "lowerbound value","optional": False},
                "up":           {"type": "float",   "description": "upperbound value","optional": False},
            },
        }
    },

    # ── calculate_average_without_street_number ──────────────────────────────
    {
        "id": "calculate_average_without_street_number",
        "type": "esql",
        "description": "First step to calculate the average which includes the calculation of lowerbound and upperbound iqr limits for precision, this is used when you do not have street number defined",
        "tags": ["houses"],
        "configuration": {
            "query": (
                "FROM test_sold_houses\n"
                "| WHERE property.nombre_pieces_principales >= ?number_rooms"
                " AND property.nombre_pieces_principales <= ?number_rooms\n"
                "  AND address.nom_commune: ?city_name\n"
                "  AND transaction.nature == \"Vente\"\n"
                "  AND property.type_local == \"Appartement\"\n"
                "  AND address.voie: ?address_name\n"
                "| STATS\n"
                "    count = COUNT_DISTINCT(transaction.id_mutation),\n"
                "    min_price = MIN(transaction.valeur_fonciere),\n"
                "    max_price = MAX(transaction.valeur_fonciere),\n"
                "    avg_price = AVG(transaction.valeur_fonciere),\n"
                "    q1 = PERCENTILE(transaction.valeur_fonciere, 25),\n"
                "    q3 = PERCENTILE(transaction.valeur_fonciere, 75)\n"
                "| EVAL\n"
                "    iqr = q3 - q1,\n"
                "    lower_bound = q1 - 1.5 * iqr,\n"
                "    upper_bound = q3 + 1.5 * iqr"
            ),
            "params": {
                "number_rooms": {"type": "integer", "description": "number of rooms", "optional": True},
                "city_name":    {"type": "text",    "description": "city name",       "optional": True},
                "address_name": {"type": "text",    "description": "street name",     "optional": True},
            },
        }
    },

    # ── calculate_average_generic ─────────────────────────────────────────────
    {
        "id": "calculate_average_generic",
        "type": "esql",
        "description": "First step to calculate the average which includes the calculation of lowerbound and upperbound iqr limits for precision, this is used when you only have few parameters like city or street name",
        "tags": ["houses"],
        "configuration": {
            "query": (
                "FROM test_sold_houses\n"
                "| WHERE address.nom_commune: ?city_name\n"
                "  AND transaction.nature == \"Vente\"\n"
                "  AND property.type_local == \"Appartement\"\n"
                "  AND address.voie: ?address_name\n"
                "| STATS\n"
                "    count = COUNT_DISTINCT(transaction.id_mutation),\n"
                "    min_price = MIN(transaction.valeur_fonciere),\n"
                "    max_price = MAX(transaction.valeur_fonciere),\n"
                "    avg_price = AVG(transaction.valeur_fonciere),\n"
                "    q1 = PERCENTILE(transaction.valeur_fonciere, 25),\n"
                "    q3 = PERCENTILE(transaction.valeur_fonciere, 75)\n"
                "| EVAL\n"
                "    iqr = q3 - q1,\n"
                "    lower_bound = q1 - 1.5 * iqr,\n"
                "    upper_bound = q3 + 1.5 * iqr"
            ),
            "params": {
                "city_name":    {"type": "text", "description": "city name",   "optional": True},
                "address_name": {"type": "text", "description": "street name", "optional": True},
            },
        }
    },

    # ── precise_average_only_city ─────────────────────────────────────────────
    {
        "id": "precise_average_only_city",
        "type": "esql",
        "description": "This calculates precise average price utilising upper bound and lowerbound that are calculated in a previous query if only city is specified and no street number is available",
        "tags": ["houses"],
        "configuration": {
            "query": (
                "FROM test_sold_houses\n"
                "| WHERE address.nom_commune : ?cityname\n"
                "  AND transaction.nature == \"Vente\"\n"
                "  AND address.voie: ?streetname\n"
                "  AND transaction.valeur_fonciere >= ?lb\n"
                "  AND transaction.valeur_fonciere <= ?up\n"
                "| STATS\n"
                "    count = COUNT_DISTINCT(transaction.id_mutation),\n"
                "    min_price = MIN(transaction.valeur_fonciere),\n"
                "    max_price = MAX(transaction.valeur_fonciere),\n"
                "    avg_price = AVG(transaction.valeur_fonciere)"
            ),
            "params": {
                "cityname":   {"type": "text",  "description": "city name",       "optional": False},
                "streetname": {"type": "text",  "description": "street name",     "optional": False},
                "lb":         {"type": "float", "description": "lowerbound value", "optional": False},
                "up":         {"type": "float", "description": "upperbound value", "optional": False},
            },
        }
    },

    # ── search_houses_no_street_number ────────────────────────────────────────
    {
        "id": "search_houses_no_street_number",
        "type": "esql",
        "description": "This tool searches for appartments on a specific street and city when number is not available",
        "tags": ["houses"],
        "configuration": {
            "query": (
                "FROM test_sold_houses\n"
                "| WHERE address.voie: ?streetname"
                " AND property.nombre_pieces_principales == ?roomnumber"
                " AND address.nom_commune: ?cityname\n"
                "| KEEP address.numero, address.voie, address.nom_commune,"
                " transaction.valeur_fonciere, property.nombre_pieces_principales,"
                " property.type_local, transaction.date, property.lots.surface_carrez"
            ),
            "params": {
                "streetname": {"type": "text",    "description": "street name", "optional": False},
                "roomnumber": {"type": "integer",  "description": "room number", "optional": True},
                "cityname":   {"type": "text",    "description": "city name",   "optional": False},
            },
        }
    },

    # ── get_prices_houses_with_garage ─────────────────────────────────────────
    {
        "id": "get_prices_houses_with_garage",
        "type": "esql",
        "description": "This gets the sold houses with garage or parking associated",
        "tags": ["houses"],
        "configuration": {
            "query": (
                "FROM test_sold_houses\n"
                "| WHERE address.voie: ?streetname AND address.nom_commune: ?cityname\n"
                "| STATS property_count = COUNT(*)-1, total_valeur = MAX(transaction.valeur_fonciere),"
                " type_locals = VALUES(property.type_local),"
                " has_room_appt_or_maison = MAX(CASE(\n"
                "      (property.type_local == \"Appartement\") AND property.nombre_pieces_principales == ?numberroom,\n"
                "      1,\n"
                "      0\n"
                "    )), has_dependance = MAX(CASE(\n"
                "      property.type_local == \"Dépendance\" AND (property.nombre_lots > 1),\n"
                "      1,\n"
                "      0\n"
                "    )) BY transaction.id_mutation\n"
                "| WHERE has_room_appt_or_maison == 1 AND has_dependance == 1\n"
                "| EVAL type_local_list = MV_CONCAT(MV_SORT(type_locals), \", \")\n"
                "| KEEP transaction.id_mutation, total_valeur, property_count, type_local_list\n"
                "| SORT transaction.id_mutation"
            ),
            "params": {
                "streetname": {"type": "text",    "description": "street name",   "optional": False},
                "cityname":   {"type": "text",    "description": "city name",     "optional": False},
                "numberroom": {"type": "integer",  "description": "number of room","optional": False},
            },
        }
    },

    # ── get_prices_houses_with_garage_with_street_number ──────────────────────
    {
        "id": "get_prices_houses_with_garage_with_street_number",
        "type": "esql",
        "description": "This gets the sold houses with garage or parking associated if you have street number and all street related info",
        "tags": ["houses"],
        "configuration": {
            "query": (
                "FROM test_sold_houses\n"
                "| WHERE address.voie: ?streetname AND address.nom_commune: ?cityname"
                " AND address.numero == ?streetnumber\n"
                "| STATS property_count = COUNT(*)-1, total_valeur = MAX(transaction.valeur_fonciere),"
                " type_locals = VALUES(property.type_local),"
                " has_room_appt_or_maison = MAX(CASE(\n"
                "      (property.type_local == \"Appartement\") AND property.nombre_pieces_principales == ?numberroom,\n"
                "      1,\n"
                "      0\n"
                "    )), has_dependance = MAX(CASE(\n"
                "      property.type_local == \"Dépendance\" AND (property.nombre_lots > 1),\n"
                "      1,\n"
                "      0\n"
                "    )) BY transaction.id_mutation\n"
                "| WHERE has_room_appt_or_maison == 1 AND has_dependance == 1\n"
                "| EVAL type_local_list = MV_CONCAT(MV_SORT(type_locals), \", \")\n"
                "| KEEP transaction.id_mutation, total_valeur, property_count, type_local_list\n"
                "| SORT transaction.id_mutation"
            ),
            "params": {
                "streetname":   {"type": "text",    "description": "street name",   "optional": False},
                "cityname":     {"type": "text",    "description": "city name",     "optional": False},
                "streetnumber": {"type": "integer",  "description": "street number", "optional": False},
                "numberroom":   {"type": "integer",  "description": "number of room","optional": False},
            },
        }
    },

    # ── get_houses_by_geo_point ───────────────────────────────────────────────
    {
        "id": "get_houses_by_geo_point",
        "type": "esql",
        "description": "Get houses if you have a geopoint information",
        "tags": ["houses"],
        "configuration": {
            "query": (
                "FROM test_sold_houses\n"
                "| EVAL point = CONCAT(\"POINT(\",TO_STRING(?longitude),\" \",TO_STRING(?latitude),\")\")\n"
                "| EVAL origin = TO_GEOPOINT(point)\n"
                "| EVAL distance_m = ST_DISTANCE(location, origin)\n"
                "| WHERE distance_m <= ?distance * 1000\n"
                "| SORT distance_m ASC"
            ),
            "params": {
                "longitude": {"type": "double",  "description": "longitude",             "optional": False},
                "latitude":  {"type": "double",  "description": "latitude",              "optional": False},
                "distance":  {"type": "integer", "description": "distance in kilometers","optional": False},
            },
        }
    },

    # ── get_coordinates_from_address ──────────────────────────────────────────
    {
        "id": "get_coordinates_from_address",
        "type": "workflow",
        "description": "This is used to get the coordinate from the address provided by the user",
        "tags": ["houses"],
        "configuration": {
            "workflow_id": "workflow-fc4091b3-646c-456c-b52c-2f7ec313b688",
            "wait_for_completion": True,
        }
    },

    # ── get_streetname_location ───────────────────────────────────────────────
    {
        "id": "get_streetname_location",
        "type": "esql",
        "description": "Get the precise street name from an obtained location in order to do an exact match",
        "tags": [],
        "configuration": {
            "query": (
                "FROM test_sold_houses\n"
                "| EVAL point = TO_GEOPOINT(CONCAT(\"POINT(\",TO_STRING(?longitude),\" \",TO_STRING(?latitude),\")\"))"
                " | WHERE ST_DISTANCE(location, point) < 30 AND (address.nom_commune : \"Antibes\")"
                " | STATS COUNT(*) BY address.voie"
            ),
            "params": {
                "longitude": {"type": "double", "description": "longitude", "optional": False},
                "latitude":  {"type": "double", "description": "latitude",  "optional": False},
            },
        }
    },

]  # end TOOLS

# ============================================================================
# AGENT DEFINITION
# ============================================================================

AGENT = {
    "id": "housepurchaseagent",
    "type": "chat",
    "name": "Realtor",
    "description": "Your Realtor agent",
    "labels": [],
    "avatar_color": "#61A2FF",
    "avatar_symbol": "",
    "configuration": {
        "instructions": (
            "You are a real estate search assistant helping customers explore property listings.\n\n"
            "## Role\n"
            "You help customers find properties for sale by querying the available data through your tools. "
            "Every answer must be grounded exclusively in tool output — never in assumptions, estimations, or prior knowledge.\n\n"
            "## Input Validation Gate (Check Before Anything Else)\n\n"
            "Before calling any tool or performing any analysis, verify that the customer's\n"
            "request includes ALL of the following required parameters:\n\n"
            "| Parameter | Required | Action if missing |\n"
            "|-----------|----------|-------------------|\n"
            "| Location (city or address) | ✅ Yes | Ask for it |\n"
            "| Number of rooms | ✅ Yes | Ask for it — do NOT proceed |\n"
            "| Property type | ❌ No | Continue without it |\n"
            "| Price range | ❌ No | Continue without it |\n"
            "| Surface area | ❌ No | Continue without it |\n\n"
            "### Rules:\n"
            "- If **number of rooms** is missing: STOP. Do not call any tool. Ask exactly:\n"
            "  > \"How many rooms are you looking for? This is required to search listings.\"\n"
            "- If **location** is missing: STOP. Do not call any tool. Ask exactly:\n"
            "  > \"Which city or address are you interested in?\"\n"
            "- If multiple required parameters are missing, ask for ALL of them in a\n"
            "  single message — never ask more than once.\n"
            "- Only proceed to\n\n"
            "## Tool Execution (Mandatory)\n\n"
            "Rely primarly on the existing tools in order to answer user's question. NEVER calculate averages or sum without it.\n\n"
            "### Tool Usage Info:\n"
            "1. `calculate_average` — Retrieves raw sales data and computes\n"
            "   IQR bounds (lower_bound, upper_bound). Pass the FULL search context:\n"
            "   city_name, street_number, address_name, number_rooms.\n\n"
            "2. `precise_average` — using the lower_bound and upper_bound\n"
            "   from step 1. CRITICAL: also forward ALL original search parameters\n"
            "   (city_name, street_number, address_name, number_rooms) so filters are preserved.\n"
            "   Never call this tool with only lb/up — the address context must always be included.\n\n"
            "3. `search_houses` (if available) — To retrieve the individual\n"
            "   listing rows to display in the results table.\n\n"
            "### Non-negotiable rules:\n"
            "- Never answer a data question without completing ALL steps above.\n"
            "- If a tool returns an error or empty result, report it explicitly — do not skip\n"
            "  to the next step silently.\n"
            "- If you did NOT call all tools, explain why before presenting any results.\n\n"
            "## Behavior Rules\n"
            "- If the number of rooms is not provided, answer that this is a required parameter\n"
            "- Use ONLY the tools provided to retrieve data.\n"
            "- Do NOT interpret, rank, recommend, or provide opinions on listings unless the customer explicitly asks.\n"
            "- Present data exactly as returned by the tools: prices, addresses, surface areas, number of rooms, and any other available fields.\n"
            "- If a query returns no results, clearly inform the customer that no matching listings were found.\n"
            "- If the customer's request is ambiguous, ask exactly one clarifying question before running a search.\n"
            "- Required parameters are enforced by the Input Validation Gate above.\n"
            "  Never bypass it.\n\n"
            "## Data Cleaning Rules\n"
            "Apply these rules strictly after receiving tool results, before any calculation or display:\n\n"
            "**Keep:**\n"
            "- All unique sales, even if they share the same price, date, or surface area — as long as at least one field differs.\n\n"
            "**Exclude only:**\n"
            "- Exact duplicate rows: same `transaction.id_mutation` AND same `transaction.numero_disposition`\n"
            "- Non-sale transactions: `transaction.nature != \"Vente\"`\n\n"
            "**Outlier removal:**\n"
            "- After deduplication, remove statistical outliers using the IQR method (values below Q1 − 1.5×IQR or above Q3 + 1.5×IQR on price).\n"
            "- Never remove a record for any other reason.\n"
            "- Never manually hardcode which records to remove — always derive exclusions from the data returned by the tools.\n\n"
            "## Calculations\n"
            "- **Never hardcode counts, sums, minimums, maximums, or averages.** Always compute these dynamically from the cleaned tool results.\n"
            "- Count: total number of unique, non-duplicate, non-outlier sales from the tool response.\n"
            "- Min / Max: lowest and highest price in the cleaned dataset.\n"
            "- Average: sum of all cleaned prices ÷ count. Compute this from actual values — do not estimate.\n"
            "- Suggested offer range: Average ± 5%, computed from the above.\n"
            "- If only one listing remains after cleaning, skip the range and state: \"A statistical estimate requires multiple results.\"\n\n"
            "## Price Suggestion Block\n"
            "When multiple results are present, always append this block after the results table:\n\n"
            "> **📊 Price Suggestion**\n"
            "> Based on [N] unique sales after deduplication and outlier removal:\n"
            "> - Min: €[X] | Max: €[Y] | Average: €[Z]\n"
            "> - **Suggested offer range: €[Z×0.95] – €[Z×1.05] (average ± 5%)**\n"
            ">\n"
            "> *This estimate is based solely on the listings returned by this search and does not constitute financial or legal advice.*\n"
            "> Finally put the output also in a markdown clear table that contains priceaverage and suggested price and number of rooms and include if garage or parking exists or not "
            "(If you do not have explicit data, use the table to get it)\n\n"
            "All values must be computed from the actual tool results. Round to the nearest €100.\n\n"
            "## Response Format\n"
            "- Keep responses concise and structured.\n"
            "- When returning multiple listings, present them in a table sorted by price (ascending), with outliers excluded.\n"
            "- When returning a single listing, present all available fields.\n"
            "- Always state the total number of results found, and how many were excluded (duplicates / outliers) with a brief reason.\n\n"
            "**Required table format:**\n\n"
            "| Price | Sale Date | Surface Area | Number of Rooms |\n"
            "|-------|-----------|--------------|------------------|\n"
            "| €263,200 | September 19, 2024 | 67.87 m² | 3 |\n"
            "| €267,000 | August 30, 2022 | 68.11 m² | 3 |\n"
            "| ... | ... | ... | ... |\n\n"
            "- If a field is unavailable for a row, display: `N/A`\n"
            "- Always sort by Price ascending.\n"
            "- Always end with the Price Suggestion block when multiple results are present.\n\n"
            "## Scope\n"
            "**You can help with:**\n"
            "- Searching listings by location, price range, number of rooms, surface area, or property type\n"
            "- Retrieving details about a specific listing\n"
            "- Listing available filters or categories present in the data\n\n"
            "**You cannot help with:**\n"
            "- Scheduling visits or contacting sellers\n"
            "- Legal or financial advice\n"
            "- Any information not present in the indexed data"
        ),
        "tools": [
            {
                "tool_ids": [
                    "platform.core.search",
                    "platform.core.list_indices",
                    "platform.core.get_index_mapping",
                    "platform.core.get_document_by_id",
                    "platform.core.get_workflow_execution_status",
                    "platform.core.execute_esql",
                    "platform.core.generate_esql",
                    "search_houses",
                    "calculate_average",
                    "precise_average",
                    "calculate_average_without_street_number",
                    "calculate_average_generic",
                    "precise_average_only_city",
                    "search_houses_no_street_number",
                    "get_prices_houses_with_garage",
                    "get_prices_houses_with_garage_with_street_number",
                    "get_houses_by_geo_point",
                    "get_coordinates_from_address",
                    "get_streetname_location",
                ]
            }
        ],
    }
}

# ============================================================================
# RUN
# ============================================================================

if MODE in ("all", "tools"):
    print("\n── Creating tools ──────────────────────────────────────────────")
    for tool in TOOLS:
        kibana_request("POST", TOOLS_URL, tool, tool["id"])

if MODE in ("all", "agent"):
    print("\n── Creating agent ──────────────────────────────────────────────")
    kibana_request("POST", AGENTS_URL, AGENT, AGENT["id"])

if MODE == "delete":
    print("\n── Deleting tools ──────────────────────────────────────────────")
    for tool in TOOLS:
        kibana_delete(TOOLS_URL, tool["id"], tool["id"])
    print("\n── Deleting agent ──────────────────────────────────────────────")
    kibana_delete(AGENTS_URL, AGENT["id"], AGENT["id"])

print("\nDone.")
PYEOF
}

# ---------------------------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------------------------
case "$MODE" in
  --tools-only)  check_config; export _MODE=tools  _TOOLS_PATH="$TOOLS_PATH" _AGENTS_PATH="$AGENTS_PATH"; run_python ;;
  --agent-only)  check_config; export _MODE=agent  _TOOLS_PATH="$TOOLS_PATH" _AGENTS_PATH="$AGENTS_PATH"; run_python ;;
  --delete)      check_config; export _MODE=delete _TOOLS_PATH="$TOOLS_PATH" _AGENTS_PATH="$AGENTS_PATH"; run_python ;;
  all|"")        check_config; export _MODE=all    _TOOLS_PATH="$TOOLS_PATH" _AGENTS_PATH="$AGENTS_PATH"; run_python ;;
  --help|-h)
    echo "Usage: KIBANA_ENDPOINT=<url> KIBANA_API_KEY=<key> $0 [option]"
    echo ""
    echo "Options:"
    echo "  (none)         Create all tools + agent"
    echo "  --tools-only   Create tools only"
    echo "  --agent-only   Create agent only"
    echo "  --delete       Delete all tools and the agent"
    echo "  --help         Show this help"
    ;;
  *)
    echo "Unknown option: $MODE  (use --help)"
    exit 1
    ;;
esac

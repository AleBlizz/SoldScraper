# DVF Sold Property Scraper & AI Realtor Agent

A pipeline to collect French real estate transaction data (DVF — *Demandes de Valeurs Foncières*), index it into Elasticsearch, and expose it through an AI-powered real estate agent built on Kibana's Agent Builder.

---

## Overview

The project is made up of three layers:

1. **Data collection** — Download and filter raw DVF data from the French government open-data portal.
2. **Elasticsearch ingestion** — Index the cleaned data with a structured mapping that supports geo queries, full-text street search with a French analyzer, and statistical aggregations.
3. **AI Realtor Agent** — A Kibana-powered conversational agent that answers property price questions using ES|QL tools, with a local Flask proxy to expose the agent in a browser UI.

---

## Project Structure

```
.
├── dvf_scraper.py                  # Full DVF collector: download → filter → index to Elastic
├── dvf_extract.py                  # Lightweight extractor: download → filter → clean CSV output
├── ingest_to_elasticsearch.sh      # Shell script to create index / bulk-ingest NDJSON via curl
├── create_kibana_agent_and_tools.sh # Creates ES|QL tools and the Realtor agent in Kibana
├── proxy.py                        # Flask proxy server for the browser-based chat UI
├── immo-agent.html                 # Browser chat UI for the Realtor agent
├── dvf_analyzer.html               # Standalone HTML tool to analyze DVF CSV data
├── dvf_*.csv                       # Sample exported CSVs (Antibes, dept. 06)
└── .env                            # Local environment variables (not committed)
```

---

## Data Source

DVF data is published by the French government at:

```
https://files.data.gouv.fr/geo-dvf/latest/csv/{year}/departements/{dept_code}.csv.gz
```

Each file contains all notarized real estate transactions for a department and year.

---

## Scripts

### `dvf_scraper.py` — Collect & Index

Downloads DVF data for one year or a range of years, optionally filters by city and/or street, saves to CSV, and can bulk-index directly into an Elastic Cloud deployment.

```bash
# Single year, save to CSV
python dvf_scraper.py --year 2024 --dept 06 --city ANTIBES

# Range of years, filter by street, index to Elastic
python dvf_scraper.py \
  --year-range 2020 2025 \
  --dept 06 \
  --city ANTIBES \
  --elastic-cloud-id "my-deployment:..." \
  --elastic-api-key "VnVh..." \
  --elastic-index test_sold_houses
```

**Arguments:**

| Argument | Required | Description |
|---|---|---|
| `--year` | one of | Single year |
| `--year-range FROM TO` | one of | Inclusive year range |
| `--dept` | yes | Department code (e.g. `06`, `75`, `2A`) |
| `--city` | no | Filter by commune name |
| `--street` | no | Filter by street name (partial match) |
| `--output` | no | Output CSV path (auto-generated if omitted) |
| `--elastic-cloud-id` | no | Elastic Cloud deployment ID |
| `--elastic-api-key` | no | Elastic Cloud API key |
| `--elastic-index` | no | Target index name (default: `dvf`) |

The script creates the index with the full mapping (including a custom French street analyzer) if it does not already exist. Indexing is idempotent — re-running with the same dataset will not create duplicates.

---

### `dvf_extract.py` — Extract Clean CSV

A simpler extractor that downloads one year's data and outputs a clean CSV with only the columns relevant for analysis: `date`, `year`, `type`, `street`, `size_m2`, `rooms`, `price`, `price_per_m2`.

```bash
python dvf_extract.py \
  --year 2024 \
  --dept 06 \
  --city ANTIBES \
  --street "PEYREGOUE" \
  --type appartement
```

**Arguments:**

| Argument | Required | Description |
|---|---|---|
| `--year` | yes | Transaction year |
| `--dept` | yes | Department code |
| `--city` | yes | Commune name |
| `--street` | no | Street name (partial match) |
| `--type` | no | `appartement` or `maison` |
| `--output` | no | Output CSV path |

---

### `ingest_to_elasticsearch.sh` — Shell Ingestion

A curl-based script to manage the Elasticsearch index and bulk-ingest NDJSON data without Python.

```bash
export ES_ENDPOINT=https://my-cluster.es.us-east-1.aws.elastic.cloud
export ES_API_KEY=VnVhQ2ZHY0JDZGJjT3...

./ingest_to_elasticsearch.sh create-index
./ingest_to_elasticsearch.sh ingest-doc          # single sample document
./ingest_to_elasticsearch.sh bulk data.ndjson    # bulk from NDJSON file
./ingest_to_elasticsearch.sh delete-index        # prompts for confirmation
```

Bulk ingestion is chunked into batches of 1,000 documents to avoid timeouts.

---

### `create_kibana_agent_and_tools.sh` — Kibana Agent Setup

Creates the ES|QL tools and the **Realtor** AI agent in Kibana via the Agent Builder REST API. Uses Python internally for safe JSON serialization.

```bash
export KIBANA_ENDPOINT=https://my-deployment.kb.us-east-1.aws.elastic.cloud
export KIBANA_API_KEY=VnVhQ2ZHY0JDZGJjT3...

./create_kibana_agent_and_tools.sh               # create tools + agent
./create_kibana_agent_and_tools.sh --tools-only
./create_kibana_agent_and_tools.sh --agent-only
./create_kibana_agent_and_tools.sh --delete      # remove all tools + agent
```

**Tools created:**

| Tool ID | Type | Purpose |
|---|---|---|
| `search_houses` | ES\|QL | Search listings by street, number, rooms, city |
| `search_houses_no_street_number` | ES\|QL | Same without street number |
| `calculate_average` | ES\|QL | Compute IQR bounds for outlier-aware averaging |
| `calculate_average_without_street_number` | ES\|QL | IQR average without street number |
| `calculate_average_generic` | ES\|QL | IQR average with only city/street |
| `precise_average` | ES\|QL | Compute average within IQR bounds |
| `precise_average_only_city` | ES\|QL | Precise average when only city is known |
| `get_prices_houses_with_garage` | ES\|QL | Find sales that include a parking/garage |
| `get_prices_houses_with_garage_with_street_number` | ES\|QL | Same with street number |
| `get_houses_by_geo_point` | ES\|QL | Find houses within a radius of a geo point |
| `get_coordinates_from_address` | Workflow | Geocode an address to lat/lon |
| `get_streetname_location` | ES\|QL | Resolve exact street name from geo coordinates |

---

### `proxy.py` — Local Chat UI Proxy

A Flask server that proxies browser requests to Kibana's Agent Builder API, working around CORS restrictions so the chat UI can run locally.

```bash
# Set credentials in .env or environment
export ELASTIC_URL=https://my-deployment.kb.europe-west9.gcp.elastic-cloud.com
export ELASTIC_API_KEY=ApiKey VnVh...

python proxy.py
# Open http://localhost:5001
```

The proxy exposes two routes:
- `POST /proxy/converse` → forwards to `/api/agent_builder/converse`
- `GET /proxy/conversations` → forwards to `/api/agent_builder/conversations`

---

## Elasticsearch Index Mapping

The index (`test_sold_houses` by default) uses the following structure:

```
transaction
  ├── id_mutation      (keyword)
  ├── date             (date)
  ├── nature           (keyword)   — e.g. "Vente"
  ├── numero_disposition (short)
  └── valeur_fonciere  (float)     — sale price in €

address
  ├── numero           (short)     — street number
  ├── voie             (text)      — street name, French street analyzer
  ├── code_voie        (keyword)
  ├── code_postal      (keyword)
  ├── code_commune     (keyword)
  ├── nom_commune      (text)
  └── code_departement (keyword)

location                (geo_point) — lat/lon for geo queries

property
  ├── type_local       (text)      — "Appartement", "Maison", "Dépendance"
  ├── code_type_local  (float)
  ├── surface_reelle_bati (float)  — built surface in m²
  ├── nombre_pieces_principales (byte)
  ├── nombre_lots      (byte)
  └── lots[]
        ├── numero     (short)
        └── surface_carrez (float)

year                    (short)
```

The French street analyzer strips common street-type prefixes (rue, avenue, chemin, etc.) and applies stemming so that queries like `"peyregoue"` match `"CHEMIN DE LA PEYREGOUE"`.

---

## Realtor Agent Behavior

The **Realtor** agent enforces a strict workflow before answering any price question:

1. **Input validation** — Requires at minimum a location and number of rooms. If either is missing, it asks for them before calling any tool.
2. **IQR-based averaging** — Always calls `calculate_average` first to get statistical bounds, then `precise_average` with those bounds to compute an outlier-robust average.
3. **Data cleaning** — Deduplicates on `id_mutation + numero_disposition`, excludes non-sale transactions, and removes outliers using the IQR method.
4. **Price suggestion** — Presents a suggested offer range of average ± 5%, computed only from cleaned tool results.

---

## Requirements

**Python packages:**

```bash
pip install pandas elasticsearch flask flask-cors python-dotenv requests
```

**External tools:**

- `curl` (for the shell ingestion script)
- Python 3.10+ (for `str | None` union type syntax)

---

## Environment Variables

| Variable | Used by | Description |
|---|---|---|
| `ES_ENDPOINT` | `ingest_to_elasticsearch.sh` | Elasticsearch endpoint URL |
| `ES_API_KEY` | `ingest_to_elasticsearch.sh` | Elasticsearch API key |
| `ES_INDEX` | `ingest_to_elasticsearch.sh` | Target index name |
| `KIBANA_ENDPOINT` | `create_kibana_agent_and_tools.sh` | Kibana endpoint URL |
| `KIBANA_API_KEY` | `create_kibana_agent_and_tools.sh` | Kibana API key |
| `ELASTIC_URL` | `proxy.py` | Kibana URL for the proxy |
| `ELASTIC_API_KEY` | `proxy.py` | API key for the proxy |

Store these in a `.env` file at the project root (already listed in `.gitignore`).

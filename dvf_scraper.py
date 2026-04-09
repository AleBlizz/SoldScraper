#!/usr/bin/env python3
"""
DVF (Demandes de Valeurs Foncieres) data collector.
Downloads French real estate transaction data from:
https://files.data.gouv.fr/geo-dvf/latest/csv/{year}/departements/{dept_code}.csv.gz
"""

import argparse
import gzip
import io
import sys
from urllib.request import urlopen, Request
from urllib.error import HTTPError, URLError

import pandas as pd

BASE_URL = "https://files.data.gouv.fr/geo-dvf/latest/csv"

# ---------------------------------------------------------------------------
# Elasticsearch helpers
# ---------------------------------------------------------------------------

def _val(row: dict, key, cast=None):
    """Return row[key] if present and not NaN, else None."""
    v = row.get(key)
    if v is None or (isinstance(v, float) and v != v):  # NaN check
        return None
    return cast(v) if cast else v


def row_to_doc(row: dict) -> dict:
    """
    Convert a DVF row (dict) into a structured Elasticsearch document.

    Top-level structure
    ───────────────────
    transaction   – sale metadata (id, date, nature, price)
    address       – full postal address fields
    location      – { lat, lon } geo_point for geo queries
    property      – building / apartment details and lot breakdown
    land          – land-use type and surface
    year          – integer year added by the scraper
    """
    lots = []
    for i in range(1, 6):
        num = _val(row, f"lot{i}_numero")
        if num is not None:
            lots.append({
                "numero": num,
                "surface_carrez": _val(row, f"lot{i}_surface_carrez", float),
            })

    lat = _val(row, "latitude", float)
    lon = _val(row, "longitude", float)

    return {
        "transaction": {
            "id_mutation": _val(row, "id_mutation"),
            "date": _val(row, "date_mutation"),
            "numero_disposition": _val(row, "numero_disposition", int),
            "nature": _val(row, "nature_mutation"),
            "valeur_fonciere": _val(row, "valeur_fonciere", float),
        },
        "address": {
            "numero": _val(row, "adresse_numero"),
            "suffixe": _val(row, "adresse_suffixe"),
            "voie": _val(row, "adresse_nom_voie"),
            "code_voie": _val(row, "adresse_code_voie"),
            "code_postal": str(int(_val(row, "code_postal"))).zfill(5) if _val(row, "code_postal") is not None else None,
            "code_commune": _val(row, "code_commune"),
            "nom_commune": _val(row, "nom_commune"),
            "code_departement": str(int(_val(row, "code_departement"))).zfill(2) if _val(row, "code_departement") is not None else None,
        },
        "location": {"lat": lat, "lon": lon} if lat is not None and lon is not None else None,
        "property": {
            "code_type_local": _val(row, "code_type_local"),
            "type_local": _val(row, "type_local"),
            "surface_reelle_bati": _val(row, "surface_reelle_bati", float),
            "nombre_pieces_principales": _val(row, "nombre_pieces_principales", int),
            "nombre_lots": _val(row, "nombre_lots", int),
            "lots": lots or None,
        },
        "land": {
            "code_nature_culture": _val(row, "code_nature_culture"),
            "nature_culture": _val(row, "nature_culture"),
            "nature_culture_speciale": _val(row, "nature_culture_speciale"),
            "surface_terrain": _val(row, "surface_terrain", float),
        },
        "year": _val(row, "year", int),
    }


def index_to_elastic(df: pd.DataFrame, cloud_id: str, api_key: str, index: str) -> None:
    """Bulk-index DVF rows into an Elastic Cloud index."""
    try:
        from elasticsearch import Elasticsearch
        from elasticsearch.helpers import bulk, BulkIndexError
    except ImportError:
        sys.exit("Error: 'elasticsearch' package not installed. Run: pip install elasticsearch")

    es = Elasticsearch(cloud_id=cloud_id, api_key=api_key)

    # Verify connectivity
    if not es.ping():
        sys.exit("Error: Could not connect to Elastic Cloud. Check your CLOUD_ID and API_KEY.")

    # Create index with mapping if it doesn't exist
    if not es.indices.exists(index=index):
        es.indices.create(index=index, body={
            "settings": {
                "analysis": {
                "analyzer": {
                    "french_street_analyzer": {
                    "type": "custom",
                    "tokenizer": "whitespace",
                    "char_filter": [
                        "html_strip"
                    ],
                    "filter": [
                        "lowercase",
                        "asciifolding",
                        "french_street_stop",
                        "french_street_stem"
                    ]
                    }
                },
                "filter": {
                    "french_street_stop": {
                    "type": "stop",
                    "stopwords": [
                        "rue",
                        "avenue",
                        "av",
                        "boulevard",
                        "bd",
                        "bld",
                        "blvd",
                        "chemin",
                        "ch",
                        "route",
                        "rte",
                        "impasse",
                        "imp",
                        "allee",
                        "allee",
                        "place",
                        "pl",
                        "passage",
                        "villa",
                        "residence",
                        "residence",
                        "voie",
                        "sentier",
                        "domaine",
                        "lotissement",
                        "hameau",
                        "lieu-dit",
                        "lieudit",
                        "cite",
                        "cite",
                        "square",
                        "sq",
                        "quai",
                        "cours",
                        "faubourg",
                        "fbg",
                        "grande",
                        "grand",
                        "esplanade",
                        "promenade",
                        "corniche",
                        "traverse",
                        "traboule",
                        "montee",
                        "montee",
                        "descente",
                        "de",
                        "du",
                        "des",
                        "de la",
                        "la",
                        "le",
                        "les",
                        "l",
                        "au",
                        "aux",
                        "en",
                        "sur",
                        "sous",
                        "par",
                        "et",
                        "un",
                        "une",
                        "d",
                        "a",
                        "a"
                    ]
                    },
                    "french_street_stem": {
                    "type": "stemmer",
                    "language": "french"
                    }
                }
                }
            },
            "mappings": {
                "properties": {
                    "address": {
                        "properties": {
                            "code_commune": {"type": "keyword"},
                            "code_departement": {"type": "keyword"},
                            "code_postal": {"type": "keyword"},
                            "code_voie": {"type": "keyword"},
                            "nom_commune": {"type": "text"},
                            "numero": {"type": "short"},
                            "voie": {"type": "text","analyzer": "french_street_analyzer", "search_analyzer": "french_street_analyzer"},
                        }
                    },
                    "location": {"type": "geo_point"},
                    "property": {
                        "properties": {
                            "code_type_local": {"type": "float"},
                            "lots": {
                                "properties": {
                                    "numero": {
                                        "type": "short"
                                    },
                                    "surface_carrez": {"type": "float"},
                                }
                            },
                            "nombre_lots": {"type": "byte"},
                            "nombre_pieces_principales": {"type": "byte"},
                            "surface_reelle_bati": {"type": "float"},
                            "type_local": {"type": "text"},
                        }
                    },
                    "transaction": {
                        "properties": {
                            "date": {"type": "date"},
                            "id_mutation": {"type": "keyword"},
                            "nature": {"type": "keyword"},
                            "numero_disposition": {"type": "short"},
                            "valeur_fonciere": {"type": "float"},
                        }
                    },
                    "year": {"type": "short"},
                }
            }
        })
        print(f"Created index '{index}' with mapping.")

    def _actions():
        for i, row in enumerate(df.to_dict(orient="records")):
            doc = row_to_doc(row)
            # Use id_mutation + numero_disposition + row index as a stable document ID
            # so re-indexing the same dataset is idempotent.
            # Row index is included to avoid collisions when a single mutation spans
            # multiple property lines with the same id_mutation + numero_disposition.
            mutation_id = doc["transaction"]["id_mutation"] or ""
            disposition = doc["transaction"]["numero_disposition"] or ""
            doc_id = f"{mutation_id}_{disposition}_{i}" if mutation_id else None
            action = {"_index": index, "_source": doc}
            if doc_id:
                action["_id"] = doc_id
            yield action

    print(f"Indexing {len(df)} documents into '{index}' ...")
    try:
        success, errors = bulk(es, _actions(), raise_on_error=False, stats_only=False)
        print(f"Indexed {success} document(s) successfully.")
        if errors:
            print(f"ERROR: {len(errors)} document(s) failed to index:")
            for err in errors:
                op = err.get("index", err)
                doc_id = op.get("_id", "unknown")
                status = op.get("status", "unknown")
                reason = op.get("error", {}).get("reason", "unknown error")
                error_type = op.get("error", {}).get("type", "unknown type")
                print(f"  [FAILED] id={doc_id} status={status} type={error_type} reason={reason}")
    except BulkIndexError as e:
        print(f"ERROR: Bulk index error ({len(e.errors)} failure(s)):")
        for err in e.errors:
            op = err.get("index", err)
            doc_id = op.get("_id", "unknown")
            status = op.get("status", "unknown")
            reason = op.get("error", {}).get("reason", "unknown error")
            error_type = op.get("error", {}).get("type", "unknown type")
            print(f"  [FAILED] id={doc_id} status={status} type={error_type} reason={reason}")


def build_url(year: int, dept_code: str) -> str:
    return f"{BASE_URL}/{year}/departements/{dept_code}.csv.gz"


def fetch_dvf(year: int, dept_code: str) -> pd.DataFrame | None:
    """Download and decompress a DVF CSV for the given year and department.
    Returns None if data is not available for that year."""
    url = build_url(year, dept_code)
    print(f"Downloading {url} ...")
    try:
        req = Request(url, headers={"User-Agent": "DVF-Scraper/1.0"})
        with urlopen(req, timeout=60) as resp:
            compressed = resp.read()
    except HTTPError as e:
        if e.code == 404:
            print(f"Warning: No data found for year={year}, dept={dept_code}. Skipping.")
            return None
        raise
    except URLError as e:
        sys.exit(f"Error: Could not reach server — {e.reason}")

    raw_csv = gzip.decompress(compressed)
    df = pd.read_csv(io.BytesIO(raw_csv), low_memory=False)
    df["year"] = year
    print(f"Loaded {len(df)} rows for department {dept_code}, year {year}.")
    return df


def fetch_dvf_range(year_start: int, year_end: int, dept_code: str) -> pd.DataFrame:
    """Download and concatenate DVF data for a range of years."""
    frames = []
    for year in range(year_start, year_end + 1):
        df = fetch_dvf(year, dept_code)
        if df is not None:
            frames.append(df)
    if not frames:
        sys.exit(f"Error: No data retrieved for any year in {year_start}–{year_end}, dept={dept_code}.")
    combined = pd.concat(frames, ignore_index=True)
    print(f"Combined total: {len(combined)} rows across {len(frames)} year(s).")
    return combined


def filter_by_city(df: pd.DataFrame, city: str) -> pd.DataFrame:
    """Filter the dataframe by commune name (case-insensitive)."""
    col = "nom_commune" if "nom_commune" in df.columns else None
    if col is None:
        print("Warning: 'nom_commune' column not found. Skipping city filter.")
        return df
    mask = df[col].str.upper() == city.upper()
    filtered = df[mask]
    print(f"Filtered to {len(filtered)} rows for city '{city}'.")
    return filtered


def filter_by_street(df: pd.DataFrame, street: str) -> pd.DataFrame:
    """Filter the dataframe by street name (case-insensitive, partial match)."""
    col = "adresse_nom_voie" if "adresse_nom_voie" in df.columns else None
    if col is None:
        print("Warning: 'adresse_nom_voie' column not found. Skipping street filter.")
        return df
    mask = df[col].str.upper().str.contains(street.upper(), na=False)
    filtered = df[mask]
    print(f"Filtered to {len(filtered)} rows for street '{street}'.")
    return filtered


def main():
    parser = argparse.ArgumentParser(description="Collect French real estate (DVF) transaction data.")
    year_group = parser.add_mutually_exclusive_group(required=True)
    year_group.add_argument("--year", type=int, help="Single transaction year (e.g. 2023)")
    year_group.add_argument("--year-range", type=int, nargs=2, metavar=("FROM", "TO"),
                            help="Inclusive year range (e.g. --year-range 2022 2025)")
    parser.add_argument("--dept", type=str, required=True,
                        help="Department code (e.g. 75 for Paris, 2A for Corse-du-Sud)")
    parser.add_argument("--city", type=str, default=None,
                        help="Optional: filter by commune name (e.g. Paris, Marseille)")
    parser.add_argument("--street", type=str, default=None,
                        help="Optional: filter by street name, partial match (e.g. 'Rivoli', 'Rue de la Paix')")
    parser.add_argument("--output", type=str, default=None,
                        help="Output CSV file path. Defaults to dvf_{year(s)}_{dept}[_{city}].csv")
    elastic = parser.add_argument_group("Elastic Cloud")
    elastic.add_argument("--elastic-cloud-id", type=str, default=None, metavar="CLOUD_ID",
                         help="Elastic Cloud deployment Cloud ID")
    elastic.add_argument("--elastic-api-key", type=str, default=None, metavar="API_KEY",
                         help="Elastic Cloud API key (base64 encoded id:key)")
    elastic.add_argument("--elastic-index", type=str, default="dvf", metavar="INDEX",
                         help="Target Elasticsearch index name (default: dvf)")
    args = parser.parse_args()

    if bool(args.elastic_cloud_id) ^ bool(args.elastic_api_key):
        sys.exit("Error: --elastic-cloud-id and --elastic-api-key must both be provided.")

    dept_code = args.dept.strip().upper()

    if args.year:
        df = fetch_dvf(args.year, dept_code)
        if df is None:
            sys.exit(f"Error: No data found for year={args.year}, dept={dept_code}.")
        year_label = str(args.year)
    else:
        year_start, year_end = args.year_range
        if year_start > year_end:
            sys.exit("Error: FROM year must be <= TO year.")
        df = fetch_dvf_range(year_start, year_end, dept_code)
        year_label = f"{year_start}-{year_end}"

    if args.city:
        df = filter_by_city(df, args.city)

    if args.street:
        df = filter_by_street(df, args.street)

    if args.output:
        out_path = args.output
    else:
        name_parts = ["dvf", year_label, dept_code]
        if args.city:
            name_parts.append(args.city.replace(" ", "_"))
        if args.street:
            name_parts.append(args.street.replace(" ", "_"))
        out_path = "_".join(name_parts) + ".csv"

    df.to_csv(out_path, index=False)
    print(f"Saved {len(df)} rows to {out_path}")

    if args.elastic_cloud_id and args.elastic_api_key:
        index_to_elastic(df, args.elastic_cloud_id, args.elastic_api_key, args.elastic_index)


if __name__ == "__main__":
    main()

"""
Proxy Flask pour Elastic Agent Builder
--------------------------------------
Lance avec :  python proxy.py
Puis ouvre :  http://localhost:5001
"""

from flask import Flask, request, jsonify, send_from_directory
from flask_cors import CORS
from dotenv import load_dotenv
import requests
import os
import logging

load_dotenv()

logging.basicConfig(
    level=logging.DEBUG,
    format="%(asctime)s [%(levelname)s] %(message)s",
    datefmt="%H:%M:%S",
)
log = logging.getLogger(__name__)

app = Flask(__name__, static_folder=".")
CORS(app)

# ── Config (modifie ici ou via variables d'environnement) ──────
ELASTIC_URL = os.getenv("ELASTIC_URL", "https://playgorund-v2.kb.europe-west9.gcp.elastic-cloud.com")
ELASTIC_API_KEY = os.getenv("ELASTIC_API_KEY", "")   # ApiKey xxxx...
# ───────────────────────────────────────────────────────────────

@app.route("/")
def index():
    return send_from_directory(".", "immo-agent.html")

@app.route("/proxy/converse", methods=["POST"])
def converse():
    """Relaie POST /api/agent_builder/converse vers Elastic Cloud."""
    payload = request.get_json()
    target_url = f"{ELASTIC_URL}/api/agent_builder/converse"
    log.debug("→ POST %s", target_url)
    log.debug("  payload: %s", payload)
    auth_value = ELASTIC_API_KEY if ELASTIC_API_KEY.startswith("ApiKey") else f"ApiKey {ELASTIC_API_KEY}"
    log.debug("  Authorization header: %s…", auth_value[:30] if len(auth_value) > 30 else auth_value)
    headers = {
        "Content-Type": "application/json",
        "kbn-xsrf": "true",
        "Authorization": auth_value,
    }
    try:
        resp = requests.post(target_url, json=payload, headers=headers, timeout=(10, 120))
        log.debug("← %s %s (%.0f ms)", resp.status_code, resp.reason,
                  resp.elapsed.total_seconds() * 1000)
        try:
            log.debug("  response body: %s", resp.json())
        except Exception:
            log.debug("  response body (raw): %s", resp.text)
        return (resp.text, resp.status_code, {"Content-Type": "application/json"})
    except requests.exceptions.RequestException as e:
        log.error("  connection error: %s", e)
        return jsonify({"error": str(e)}), 502

@app.route("/proxy/conversations", methods=["GET"])
def conversations():
    """Liste les conversations existantes."""
    target_url = f"{ELASTIC_URL}/api/agent_builder/conversations"
    log.debug("→ GET %s", target_url)
    headers = {
        "Authorization": ELASTIC_API_KEY if ELASTIC_API_KEY.startswith("ApiKey") else f"ApiKey {ELASTIC_API_KEY}",
    }
    try:
        resp = requests.get(target_url, headers=headers, timeout=30)
        log.debug("← %s %s", resp.status_code, resp.reason)
        if not resp.ok:
            log.warning("  response body: %s", resp.text[:500])
        return (resp.text, resp.status_code, {"Content-Type": "application/json"})
    except requests.exceptions.RequestException as e:
        log.error("  connection error: %s", e)
        return jsonify({"error": str(e)}), 502

if __name__ == "__main__":
    key_preview = (ELASTIC_API_KEY[:12] + "…") if ELASTIC_API_KEY else "NOT SET"
    print("🏠  ImmoIntelligence proxy démarré")
    print(f"🔗  Elastic Cloud : {ELASTIC_URL}")
    print(f"🔑  API Key       : {key_preview}")
    print(f"🌐  Ouvre http://localhost:5001 dans ton navigateur")
    app.run(port=5001, debug=True)

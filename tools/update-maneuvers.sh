#!/usr/bin/env bash
set -Eeuo pipefail

readonly GTFS_URL="https://www.mpkrzeszow.pl/gtfs/latest.zip"
readonly POLAND_PBF_URL="https://download.geofabrik.de/europe/poland-latest.osm.pbf"
readonly OSRM_IMAGE="ghcr.io/project-osrm/osrm-backend:v5.27.1"
readonly GTFS_ZIP="${RUNNER_TEMP:?}/mpk-rzeszow-gtfs.zip"
readonly POLAND_PBF="${RUNNER_TEMP}/poland-latest.osm.pbf"
readonly REGION_PBF="${RUNNER_TEMP}/rzeszow-region.osm.pbf"
readonly AUDIT_JSON="${RUNNER_TEMP}/maneuvers-current.json"
readonly DATA_DIR="${RUNNER_TEMP}/osrm-data"

mkdir -p "$DATA_DIR"

echo "Pobieram oficjalny GTFS MPK Rzeszów."
curl --fail --location --retry 5 --retry-delay 3 --connect-timeout 20 --max-time 180 \
  "$GTFS_URL" --output "$GTFS_ZIP"

read -r GTFS_SHA BBOX SHAPE_COUNT < <(python3 - "$GTFS_ZIP" <<'PY'
import csv
import hashlib
import math
import sys
import zipfile

archive_path = sys.argv[1]
with zipfile.ZipFile(archive_path) as archive:
    names = set(archive.namelist())
    for required in ("trips.txt", "stops.txt", "stop_times.txt", "shapes.txt"):
        if required not in names:
            raise SystemExit(f"GTFS nie zawiera {required}")
    rows = archive.open("shapes.txt")
    text = (line.decode("utf-8-sig") for line in rows)
    reader = csv.DictReader(text)
    latitudes, longitudes = [], []
    for row in reader:
        try:
            lat = float(row["shape_pt_lat"])
            lon = float(row["shape_pt_lon"])
        except (KeyError, TypeError, ValueError):
            raise SystemExit("Nieprawidłowy punkt w shapes.txt")
        if not math.isfinite(lat) or not math.isfinite(lon) or not (-90 <= lat <= 90) or not (-180 <= lon <= 180):
            raise SystemExit("Nieprawidłowe współrzędne w shapes.txt")
        latitudes.append(lat)
        longitudes.append(lon)

if len(latitudes) < 2:
    raise SystemExit("GTFS nie zawiera wystarczającej geometrii tras")

margin = 0.10
bbox = ",".join(f"{value:.6f}" for value in (
    max(-180.0, min(longitudes) - margin),
    max(-90.0, min(latitudes) - margin),
    min(180.0, max(longitudes) + margin),
    min(90.0, max(latitudes) + margin),
))
with open(archive_path, "rb") as stream:
    sha = hashlib.sha256(stream.read()).hexdigest()
print(sha, bbox, len(latitudes))
PY
)

readonly TARGET="maneuvers-${GTFS_SHA}.json"
echo "GTFS SHA-256: $GTFS_SHA; punkty geometrii: $SHAPE_COUNT; zakres OSM: $BBOX"

if [[ -f "$TARGET" ]]; then
  python3 - "$TARGET" "$GTFS_SHA" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    document = json.load(stream)
if document.get("schema") != 2 or document.get("gtfsSha256", "").lower() != sys.argv[2]:
    raise SystemExit("Istniejący plik dla SHA ma niezgodny schemat lub GTFS")
print("Audyt dla tej paczki GTFS już istnieje; pomijam kosztowne dopasowanie.")
PY
  exit 0
fi

echo "Instaluję narzędzie do bezpiecznego wycięcia obszaru OSM."
sudo apt-get update
sudo apt-get install --yes --no-install-recommends osmium-tool

echo "Pobieram aktualny wyciąg OpenStreetMap Polski."
# Geofabrik supports byte ranges; keep partial data and resume on retries.
curl --fail --location --retry 5 --retry-delay 3 --connect-timeout 20 --max-time 1800 \
  --continue-at - \
  "$POLAND_PBF_URL" --output "$POLAND_PBF"

LAST_MODIFIED="$(curl --fail --silent --show-error --location --head --max-time 30 "$POLAND_PBF_URL" \
  | tr -d '\r' | awk 'BEGIN { IGNORECASE=1 } /^Last-Modified:/ { sub(/^[^:]*:[[:space:]]*/, ""); print; exit }')"
if [[ -z "$LAST_MODIFIED" ]]; then
  echo "Serwer Geofabrik nie podał daty wyciągu OSM; przerywam, aby nie podpisać danych nieznaną datą." >&2
  exit 1
fi
OSM_DATA_DATE="$(date -u --date="$LAST_MODIFIED" +%F)"

osmium extract --overwrite --strategy=complete_ways -b "$BBOX" \
  "$POLAND_PBF" --output "$REGION_PBF"

echo "Buduję lokalny OSRM z OSM; publiczne serwery routingu nie są używane."
docker pull "$OSRM_IMAGE"
docker run --rm --volume "$RUNNER_TEMP:/data" "$OSRM_IMAGE" \
  osrm-extract -p /opt/car.lua /data/rzeszow-region.osm.pbf
docker run --rm --volume "$RUNNER_TEMP:/data" "$OSRM_IMAGE" \
  osrm-partition /data/rzeszow-region.osrm
docker run --rm --volume "$RUNNER_TEMP:/data" "$OSRM_IMAGE" \
  osrm-customize /data/rzeszow-region.osrm

docker rm --force navigator-rzeszow-osrm >/dev/null 2>&1 || true
docker run --detach --name navigator-rzeszow-osrm --publish 5000:5000 \
  --volume "$RUNNER_TEMP:/data" "$OSRM_IMAGE" \
  osrm-routed --algorithm mld --max-matching-size 1000 /data/rzeszow-region.osrm >/dev/null
trap 'docker rm --force navigator-rzeszow-osrm >/dev/null 2>&1 || true' EXIT

ready=0
for attempt in $(seq 1 90); do
  if curl --fail --silent --show-error \
    "http://127.0.0.1:5000/route/v1/driving/21.9990,50.0413;22.0040,50.0450?overview=false" >/dev/null; then
    ready=1
    break
  fi
  sleep 2
done
if [[ "$ready" != "1" ]]; then
  echo "Lokalny OSRM nie uruchomił się." >&2
  docker logs navigator-rzeszow-osrm >&2 || true
  exit 1
fi

pwsh -NoLogo -NoProfile -File tools/Build-Maneuvers.ps1 \
  -GtfsZip "$GTFS_ZIP" \
  -OsrmBaseUrl "http://127.0.0.1:5000" \
  -OutputFile "$AUDIT_JSON" \
  -EngineVersion "5.27.1" \
  -OsmDataDate "$OSM_DATA_DATE"

python3 - "$AUDIT_JSON" "$GTFS_SHA" "$OSM_DATA_DATE" "$TARGET" "$GITHUB_WORKSPACE/status.json" <<'PY'
import json
import os
import shutil
import sys

audit_path, expected_sha, osm_date, target_path, status_path = sys.argv[1:]
with open(audit_path, encoding="utf-8") as stream:
    audit = json.load(stream)

summary = audit.get("summary") or {}
shapes = audit.get("shapes") or {}
total = int(summary.get("totalShapes", 0))
approved = int(summary.get("approvedShapes", 0))
rejected = int(summary.get("rejectedShapes", 0))
ratio = approved / total if total else 0
if audit.get("schema") != 2 or audit.get("gtfsSha256", "").lower() != expected_sha:
    raise SystemExit("Wygenerowany audyt nie odpowiada dokładnemu archiwum GTFS.")
if total != len(shapes) or total != approved + rejected:
    raise SystemExit("Podsumowanie audytu nie zgadza się z listą przebiegów.")
if ratio < 0.80:
    raise SystemExit(f"Audyt nie spełnia progu 80%: {approved}/{total} ({ratio:.1%}).")
if os.path.getsize(audit_path) > 25 * 1024 * 1024:
    raise SystemExit("Audyt przekracza limit pobierania w aplikacji (25 MiB).")

data_sources = audit.get("dataSources") or {}
if data_sources.get("osmLicense") != "Open Database License (ODbL) v1.0":
    raise SystemExit("Brakuje wymaganej informacji o źródle i licencji OSM.")

shutil.copyfile(audit_path, target_path)
status = {
    "schema": 1,
    "state": "published",
    "message": "Wygenerowano audyt manewrów dla dokładnego archiwum GTFS",
    "checkedAtUtc": audit.get("generatedAtUtc"),
    "gtfsSha256": expected_sha,
    "summary": summary,
    "dataSources": data_sources,
    "osmDataDate": osm_date,
}
with open(status_path, "w", encoding="utf-8") as stream:
    json.dump(status, stream, ensure_ascii=False, separators=(",", ":"))
print(f"Audyt gotowy: {approved}/{total} przebiegów zaakceptowanych ({ratio:.1%}); {rejected} odrzucono.")
PY

git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git add -- "$TARGET" status.json
if git diff --cached --quiet; then
  echo "Brak zmian do opublikowania."
else
  git commit -m "Publish audited maneuvers for GTFS ${GTFS_SHA:0:12}"
  git push origin "HEAD:${GITHUB_REF_NAME}"
  echo "Opublikowano audyt ${GTFS_SHA}."
fi

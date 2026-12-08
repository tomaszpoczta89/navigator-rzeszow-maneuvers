#!/usr/bin/env bash
set -Eeuo pipefail

if [[ -z "$FEED_ID" ]]; then echo "FEED_ID is required" >&2; exit 2; fi
case "$FEED_ID" in
  rzeszow|szczecin|zielona-gora|pabianice|gdansk|gdynia|bydgoszcz|warszawa|kielce|krakow-mpk|krakow-mobilis|lomza|siedlce|torun|wejherowo|radom|elk|kalisz-kla|kalisz-inni|kalisz-pks|legnica|lodz|wroclaw|gorzow|slupsk|poznan|gzm) ;;
  *) echo "Nieznany FEED_ID: $FEED_ID" >&2; exit 2 ;;
esac

readonly OUTPUT_DIR="$RUNNER_TEMP/city-output"
readonly GTFS_ZIP="$RUNNER_TEMP/gtfs-$FEED_ID.zip"
readonly FEED_META="$RUNNER_TEMP/feed-$FEED_ID.json"
readonly AUDIT_JSON="$RUNNER_TEMP/maneuvers-$FEED_ID.tmp.json"
readonly OSRM_IMAGE="ghcr.io/project-osrm/osrm-backend:v5.27.1"
readonly DATA_DIR="$RUNNER_TEMP/osrm-data-$FEED_ID"
mkdir -p "$OUTPUT_DIR" "$DATA_DIR"

python3 tools/prepare-city-feed.py "$FEED_ID" \
  --archive "$GTFS_ZIP" \
  --metadata "$FEED_META" \
  --output-dir "$OUTPUT_DIR"

read -r GTFS_SHA BBOX SHAPE_COUNT OSM_PBF_URL FIRST_COORDINATES STATE < <(
  python3 - "$FEED_META" <<'PY'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as stream:
    meta = json.load(stream)
print(meta.get("gtfsSha256", ""), meta.get("bbox") or "", meta.get("tripShapeCount", 0),
      meta.get("osmPbfUrl", ""), meta.get("firstCoordinates") or "", meta.get("state", "error"))
PY
)

if [[ "$STATE" != "ready" ]]; then
  echo "$FEED_ID: brak geometrii GTFS używanej przez kursy; bez tworzenia wskazówek."
  exit 0
fi

readonly TARGET="maneuvers-$GTFS_SHA.json"
readonly COVERAGE="$OUTPUT_DIR/coverage-$FEED_ID.json"
echo "$FEED_ID: GTFS SHA-256 $GTFS_SHA; warianty tras używane przez kursy: $SHAPE_COUNT."

if [[ -f "$TARGET" ]]; then
  python3 - "$TARGET" "$COVERAGE" "$FEED_META" <<'PY'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as stream:
    audit = json.load(stream)
with open(sys.argv[3], encoding="utf-8") as stream:
    meta = json.load(stream)
if audit.get("schema") != 2 or audit.get("gtfsSha256", "").lower() != meta["gtfsSha256"]:
    raise SystemExit("Istniejący plik manewrów ma inny GTFS lub schemat.")
summary = audit.get("summary") or {}
status = {
    "schema": 1, "state": "already_published", "feedId": meta["feedId"],
    "displayName": meta["displayName"], "gtfsSha256": meta["gtfsSha256"],
    "downloadUrl": meta["downloadUrl"], "summary": {
        **summary,
        "tripCount": meta["tripCount"],
        "tripCountWithShapeId": meta["tripCountWithShapeId"],
        "tripCountWithoutShapeId": meta["tripCountWithoutShapeId"],
        "tripCountWithGeometry": meta["tripCountWithGeometry"],
        "tripCountWithoutGeometry": meta["tripCountWithoutGeometry"],
        "tripShapeCount": meta["tripShapeCount"],
        "geometryShapeCount": meta["geometryShapeCount"],
        "missingGeometryShapeCount": meta["missingGeometryShapeCount"],
        "usableGeometryShapeCount": meta.get("usableGeometryShapeCount", 0),
        "outOfPolandPointCount": meta.get("outOfPolandPointCount", 0),
        "outOfPolandShapeCount": meta.get("outOfPolandShapeCount", 0)
    }
}
with open(sys.argv[2], "w", encoding="utf-8") as stream:
    json.dump(status, stream, ensure_ascii=False, separators=(",", ":"))
print("Audyt dla tego dokładnego GTFS już istnieje; OSRM pominięty.")
PY
  exit 0
fi

echo "$FEED_ID: pobieram wyciąg OSM województwa."
sudo apt-get update
sudo apt-get install --yes --no-install-recommends osmium-tool
readonly OSM_PBF="$RUNNER_TEMP/osm-$FEED_ID.osm.pbf"
readonly REGION_PBF="$DATA_DIR/$FEED_ID-region.osm.pbf"
curl --fail --location --retry 5 --retry-delay 10 --retry-max-time 300 --retry-connrefused --connect-timeout 20 --max-time 1800 \
  --continue-at - "$OSM_PBF_URL" --output "$OSM_PBF"

LAST_MODIFIED="$(curl --fail --silent --show-error --location --head --retry 3 --retry-delay 5 --retry-max-time 60 --retry-connrefused --max-time 30 "$OSM_PBF_URL" \
  | tr -d '\r' | awk 'BEGIN { IGNORECASE=1 } /^Last-Modified:/ { sub(/^[^:]*:[[:space:]]*/, ""); print; exit }')"
if [[ -z "$LAST_MODIFIED" ]]; then
  echo "Geofabrik nie podał daty wyciągu OSM dla $FEED_ID." >&2
  exit 1
fi
OSM_DATA_DATE="$(date -u --date="$LAST_MODIFIED" +%F)"
osmium extract --overwrite --strategy=complete_ways -b "$BBOX" \
  "$OSM_PBF" --output "$REGION_PBF"

echo "$FEED_ID: buduję lokalny OSRM; punkty tras nie są wysyłane do publicznego routera."
docker pull "$OSRM_IMAGE"
docker run --rm --volume "$DATA_DIR:/data" "$OSRM_IMAGE" \
  osrm-extract -p /opt/car.lua "/data/$FEED_ID-region.osm.pbf"
docker run --rm --volume "$DATA_DIR:/data" "$OSRM_IMAGE" \
  osrm-partition "/data/$FEED_ID-region.osrm"
docker run --rm --volume "$DATA_DIR:/data" "$OSRM_IMAGE" \
  osrm-customize "/data/$FEED_ID-region.osrm"

CONTAINER="navigator-osrm-$FEED_ID"
docker rm --force "$CONTAINER" >/dev/null 2>&1 || true
docker run --detach --name "$CONTAINER" --publish 5000:5000 \
  --volume "$DATA_DIR:/data" "$OSRM_IMAGE" \
  osrm-routed --algorithm mld --max-matching-size 1000 "/data/$FEED_ID-region.osrm" >/dev/null
trap 'docker rm --force "$CONTAINER" >/dev/null 2>&1 || true' EXIT

ready=0
for attempt in $(seq 1 90); do
  # The response status may be 400 when OSRM finds no route; a response proves the service is listening.
  if curl --silent --show-error --output /dev/null --max-time 2 \
    "http://127.0.0.1:5000/route/v1/driving/$FIRST_COORDINATES?overview=false"; then
    ready=1
    break
  fi
  sleep 2
done
if [[ "$ready" != "1" ]]; then
  echo "Lokalny OSRM nie uruchomił się dla $FEED_ID." >&2
  docker logs "$CONTAINER" >&2 || true
  exit 1
fi

pwsh -NoLogo -NoProfile -File tools/Build-Maneuvers.ps1 \
  -GtfsZip "$GTFS_ZIP" \
  -OsrmBaseUrl "http://127.0.0.1:5000" \
  -OutputFile "$AUDIT_JSON" \
  -EngineVersion "5.27.1" \
  -OsmDataDate "$OSM_DATA_DATE"

python3 - "$AUDIT_JSON" "$GTFS_SHA" "$OSM_DATA_DATE" "$OUTPUT_DIR" "$FEED_ID" "$FEED_META" <<'PY'
import json
import os
import shutil
import sys

audit_path, expected_sha, osm_date, output_dir, feed_id, meta_path = sys.argv[1:]
with open(audit_path, encoding="utf-8") as stream:
    audit = json.load(stream)
with open(meta_path, encoding="utf-8") as stream:
    meta = json.load(stream)
summary = audit.get("summary") or {}
shapes = audit.get("shapes") or {}
total = int(summary.get("totalShapes", 0))
approved = int(summary.get("approvedShapes", 0))
rejected = int(summary.get("rejectedShapes", 0))
if audit.get("schema") != 2 or audit.get("gtfsSha256", "").lower() != expected_sha:
    raise SystemExit("Audyt nie odpowiada dokładnemu archiwum GTFS.")
if total != len(shapes) or total != approved + rejected:
    raise SystemExit("Nie każda używana przez kursy geometria ma wynik audytu.")
if total != int(meta["tripShapeCount"]):
    raise SystemExit("Audyt nie obejmuje wszystkich shape_id wskazanych przez kursy GTFS.")
if os.path.getsize(audit_path) > 25 * 1024 * 1024:
    raise SystemExit("Audyt przekracza limit pobierania w aplikacji (25 MiB).")
data_sources = audit.get("dataSources") or {}
if data_sources.get("osmLicense") != "Open Database License (ODbL) v1.0":
    raise SystemExit("Brakuje wymaganej informacji o źródle/licencji OSM.")

state = "published" if approved == total else "partial"
status = {
    "schema": 1, "state": state, "feedId": feed_id,
    "displayName": meta["displayName"], "gtfsSha256": expected_sha,
    "downloadUrl": meta["downloadUrl"], "osmDataDate": osm_date,
    "summary": {
        **summary,
        "tripCount": meta["tripCount"],
        "tripCountWithShapeId": meta["tripCountWithShapeId"],
        "tripCountWithoutShapeId": meta["tripCountWithoutShapeId"],
        "tripCountWithGeometry": meta["tripCountWithGeometry"],
        "tripCountWithoutGeometry": meta["tripCountWithoutGeometry"],
        "tripShapeCount": meta["tripShapeCount"],
        "geometryShapeCount": meta["geometryShapeCount"],
        "missingGeometryShapeCount": meta["missingGeometryShapeCount"],
        "usableGeometryShapeCount": meta.get("usableGeometryShapeCount", 0),
        "outOfPolandPointCount": meta.get("outOfPolandPointCount", 0),
        "outOfPolandShapeCount": meta.get("outOfPolandShapeCount", 0)
    }
}
if approved > 0:
    target = os.path.join(output_dir, "maneuvers-" + expected_sha + ".json")
    shutil.copyfile(audit_path, target)
    print(f"{feed_id}: bezpieczne instrukcje dla {approved}/{total} wariantów tras.")
else:
    status["state"] = "no_road_matches"
    status["message"] = "Żaden przebieg nie przeszedł audytu; brak komend skrętu."
    print(f"{feed_id}: 0/{total} wariantów przeszło audyt; nie publikuję komend.")
with open(os.path.join(output_dir, "coverage-" + feed_id + ".json"), "w", encoding="utf-8") as stream:
    json.dump(status, stream, ensure_ascii=False, separators=(",", ":"))
PY

#!/usr/bin/env python3
"""Resolve and download the exact GTFS package currently selected by the Android app."""
import argparse
import csv
import datetime as dt
import hashlib
import io
import json
import math
import os
import re
import sys
import urllib.parse
import urllib.request
import zipfile
import time
import urllib.error

USER_AGENT = "NavigatorRzeszow/1.0"
BASE = "https://download.geofabrik.de/europe/poland/"
FEEDS = {
    "rzeszow": ("Rzeszów • MPK", "podkarpackie", [
        "https://www.mpkrzeszow.pl/gtfs/latest.zip",
        "https://mpkrzeszow.pl/gtfs/latest.zip",
        "https://ztm.rzeszow.pl/gtfs/latest.zip",
        "https://ztm.erzeszow.pl/gtfs/latest.zip",
    ]),
    "szczecin": ("Szczecin • ZDiTM", "zachodniopomorskie", ["https://www.zditm.szczecin.pl/storage/gtfs/gtfs.zip"]),
    "zielona-gora": ("Zielona Góra • MZK", "lubuskie", ["https://www.mzk.zgora.pl/storage/website/dla_deweloperow_gdttq.zip"]),
    "pabianice": ("Pabianice • MZK", "lodzkie", ["https://gtfs.mzkpabianice.pl/GTFS.zip"]),
    "gdansk": ("Gdańsk • ZTM", "pomorskie", ["https://ckan.multimediagdansk.pl/dataset/c24aa637-3619-4dc2-a171-a23eec8f2172/resource/30e783e4-2bec-4a7d-bb22-ee3e3b26ca96/download/gtfsgoogle.zip"]),
    "gdynia": ("Gdynia • ZKM", "pomorskie", ["https://api.zdiz.gdynia.pl/pt/gtfs.zip"]),
    "bydgoszcz": ("Bydgoszcz • ZDMiKP", "kujawsko-pomorskie", ["https://zdmikp.bydgoszcz.pl/rozklady/paczka/gtfs/gtfs.zip"]),
    "warszawa": ("Warszawa • ZTM", "mazowieckie", ["https://gtfs.ztm.waw.pl/last"]),
    "kielce": ("Kielce • ZTM", "swietokrzyskie", ["https://ztm.kielce.pl/GTFS/GTFS.zip"]),
    "krakow-mpk": ("Kraków • MPK", "malopolskie", ["https://gtfs.ztp.krakow.pl/GTFS_KRK_A.zip"]),
    "krakow-mobilis": ("Kraków • Mobilis", "malopolskie", ["https://gtfs.ztp.krakow.pl/GTFS_KRK_M.zip"]),
    "lomza": ("Łomża • MPK", "podlaskie", ["https://www.mpklomza.pl/dane-otwarte/GTFS-static.zip"]),
    "siedlce": ("Siedlce • MPK", "mazowieckie", []),
    "torun": ("Toruń • MZK", "kujawsko-pomorskie", ["https://mkuran.pl/gtfs/torun.zip"]),
    "wejherowo": ("Wejherowo • MZK", "pomorskie", ["https://mkuran.pl/gtfs/wejherowo.zip"]),
    "radom": ("Radom • MZDiK", "mazowieckie", ["https://mkuran.pl/gtfs/radom.zip"]),
    "elk": ("Ełk • MZK", "warminsko-mazurskie", ["https://mkuran.pl/gtfs/elk.zip"]),
    "kalisz-kla": ("Kalisz • KLA", "wielkopolskie", ["https://gtfs.kasznia.net/static/kalisz.zip"]),
    "kalisz-inni": ("Kalisz • inni przewoźnicy", "wielkopolskie", ["https://gtfs.kasznia.net/static/kalisz-others.zip"]),
    "kalisz-pks": ("Kalisz • PKS", "wielkopolskie", ["https://gtfs.kasznia.net/static/kalisz-pks.zip"]),
    "legnica": ("Legnica • MPK", "dolnoslaskie", ["https://gtfs.legnica.eu/static/GTFS.zip"]),
    "lodz": ("Łódź • ZDiT/MPK", "lodzkie", ["https://otwarte.miasto.lodz.pl/wp-content/uploads/2025/06/GTFS.zip"]),
    "wroclaw": ("Wrocław • Wydział Transportu", "dolnoslaskie", []),
    "gorzow": ("Gorzów Wielkopolski • MZK", "lubuskie", []),
    "slupsk": ("Słupsk • ZIM", "pomorskie", []),
    "poznan": ("Poznań • ZTM", "wielkopolskie", []),
    "gzm": ("Metropolia GZM • ZTM", "slaskie", []),
}

def fetch(url, max_bytes=100 * 1024 * 1024):
    last_error = None
    for attempt in range(3):
        request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        try:
            with urllib.request.urlopen(request, timeout=180) as response:
                chunks = []
                size = 0
                while True:
                    block = response.read(1024 * 1024)
                    if not block:
                        break
                    size += len(block)
                    if size > max_bytes:
                        raise ValueError("GTFS przekracza limit aplikacji 100 MiB")
                    chunks.append(block)
                return response.geturl(), b"".join(chunks)
        except urllib.error.HTTPError as error:
            if error.code < 500 or attempt == 2:
                raise
            last_error = error
        except (urllib.error.URLError, TimeoutError, OSError) as error:
            last_error = error
            if attempt == 2:
                raise
        time.sleep(5 * (attempt + 1))
    raise last_error

def fetch_text(url):
    return fetch(url, 4_000_000)[1].decode("utf-8", "replace")

def safe_https(url, expected_host):
    parsed = urllib.parse.urlparse(url)
    return parsed.scheme.lower() == "https" and parsed.hostname == expected_host

def candidates_for(feed_id, service_date):
    if feed_id not in FEEDS:
        raise ValueError("Nieznany identyfikator feedu: " + feed_id)
    urls = list(FEEDS[feed_id][2])
    if feed_id == "wroclaw":
        page = fetch_text("https://open-data.cui.wroclaw.pl/hdb/ft/6/")
        match = re.search(r'href="/hdb/download/(\d+)/', page)
        if not match:
            raise ValueError("Indeks Wrocławia nie zwrócił numeru najnowszego pliku")
        urls = ["https://open-data.cui.wroclaw.pl/hdb/download/" + match.group(1) + "/"]
    elif feed_id == "gorzow":
        page = fetch_text("https://bip.mzk-gorzow.com.pl/gtfs.html")
        matches = re.findall(r'href\s*=\s*["\']([^"\']+\.zip(?:\?[^"\']*)?)["\']', page, re.I)
        urls = [urllib.parse.urljoin("https://bip.mzk-gorzow.com.pl/gtfs.html", x.replace("&amp;", "&"))
                for x in matches if "gtfs" in x.lower()]
        urls = [x for x in urls if safe_https(x, "bip.mzk-gorzow.com.pl")]
        urls = urls[-1:]
    elif feed_id == "slupsk":
        page = fetch_text("https://zimslupsk.pl/otwarte-dane.html")
        match = re.search(r'href\s*=\s*["\']([^"\']*files/image/transport/[^"\']+\.zip(?:\?[^"\']*)?)["\']', page, re.I)
        if not match:
            raise ValueError("Strona ZIM Słupsk nie zwróciła paczki GTFS")
        url = urllib.parse.urljoin("https://zimslupsk.pl/otwarte-dane.html", match.group(1).replace("&amp;", "&"))
        if urllib.parse.urlparse(url).hostname not in ("zimslupsk.pl", "www.zimslupsk.pl"):
            raise ValueError("Nieoczekiwana domena feedu Słupska")
        urls = [url]
    elif feed_id == "poznan":
        page = fetch_text("https://www.ztm.poznan.pl/otwarte-dane/gtfsfiles/")
        names = list(dict.fromkeys(re.findall(r"(\d{8}_\d{8}\.zip)", page, re.I)))
        active = []
        for name in names:
            try:
                start = dt.datetime.strptime(name[:8], "%Y%m%d").date()
                end = dt.datetime.strptime(name[9:17], "%Y%m%d").date()
                if start <= service_date <= end:
                    active.append(name)
            except ValueError:
                continue
        urls = ["https://www.ztm.poznan.pl/pl/dla-deweloperow/getGTFSFile/?file=" + urllib.parse.quote(name)
                for name in active]
        if not urls:
            urls = ["https://www.ztm.poznan.pl/pl/dla-deweloperow/getGTFSFile"]
    elif feed_id == "gzm":
        api = ("https://otwartedane.metropoliagzm.pl/api/3/action/package_show"
               "?id=rozklady-jazdy-i-lokalizacja-przystankow-gtfs-wersja-rozszerzona")
        payload = json.loads(fetch_text(api))
        if not payload.get("success"):
            raise ValueError("CKAN GZM nie zwrócił listy zasobów")
        candidates = []
        pattern = re.compile(r"(\d{4})[._-](\d{2})[._-](\d{2})")
        for index, resource in enumerate(payload.get("result", {}).get("resources", [])):
            address = str(resource.get("url", "")).strip()
            name = str(resource.get("name", "")).strip()
            fmt = str(resource.get("format", "")).lower()
            if not address or not ("zip" in fmt or name.lower().endswith(".zip") or ".zip" in address.lower()):
                continue
            if not safe_https(address, "otwartedane.metropoliagzm.pl"):
                continue
            match = pattern.search(name + " " + address)
            start = None
            if match:
                try:
                    start = dt.date(int(match.group(1)), int(match.group(2)), int(match.group(3)))
                except ValueError:
                    pass
            position = resource.get("position", index)
            try:
                position = int(position)
            except (TypeError, ValueError):
                position = index
            candidates.append((start, position, address))
        def sort_key(item):
            start, position, _ = item
            if start is None:
                return (2, dt.date.max, position)
            if start <= service_date:
                return (0, -start.toordinal(), position)
            return (1, start.toordinal(), position)
        urls = [item[2] for item in sorted(candidates, key=sort_key)]
    elif feed_id == "siedlce":
        page = fetch_text("https://ftp.mpk.siedlce.pl/")
        matches = re.findall(r'href\s*=\s*["\']([^"\']+GTFS\.zip(?:\?[^"\']*)?)["\']', page, re.I)
        urls = [urllib.parse.urljoin("https://ftp.mpk.siedlce.pl/", x.replace("&amp;", "&"))
                for x in matches]
        urls = [x for x in urls if safe_https(x, "ftp.mpk.siedlce.pl")][-1:]
    if not urls:
        raise ValueError("Źródło nie zwróciło bezpiecznego URL GTFS")
    return urls

def archive_date_range(archive, service_date):
    names = {name.rsplit("/", 1)[-1].lower(): name for name in archive.namelist()}
    found = False
    calendar_name = names.get("calendar.txt")
    if calendar_name:
        text = io.TextIOWrapper(archive.open(calendar_name), encoding="utf-8-sig", newline="")
        for row in csv.DictReader(text):
            try:
                start = dt.datetime.strptime(row["start_date"], "%Y%m%d").date()
                end = dt.datetime.strptime(row["end_date"], "%Y%m%d").date()
                if start <= service_date <= end:
                    found = True
                    break
            except (KeyError, ValueError):
                continue
    if not found:
        exception_name = names.get("calendar_dates.txt")
        if exception_name:
            text = io.TextIOWrapper(archive.open(exception_name), encoding="utf-8-sig", newline="")
            found = any(row.get("date") == service_date.strftime("%Y%m%d") and row.get("exception_type") == "1"
                        for row in csv.DictReader(text))
    return found

def inspect_archive(archive, feed_id, service_date):
    names = {name.rsplit("/", 1)[-1].lower(): name for name in archive.namelist()}
    for required in ("trips.txt", "stops.txt", "stop_times.txt"):
        if required not in names:
            raise ValueError("GTFS nie zawiera " + required)
    if feed_id in ("poznan", "gzm") and not archive_date_range(archive, service_date):
        raise ValueError("Paczka GTFS nie obejmuje bieżącej daty rozkładu")
    trips_text = io.TextIOWrapper(archive.open(names["trips.txt"]), encoding="utf-8-sig", newline="")
    trip_rows = list(csv.DictReader(trips_text))
    trip_shape_values = [str(row.get("shape_id", "")).strip() for row in trip_rows]
    trip_shape_ids = [value for value in trip_shape_values if value]
    trip_shapes = set(trip_shape_ids)
    trip_count = len(trip_rows)
    trip_count_with_shape_id = len(trip_shape_ids)
    shape_name = names.get("shapes.txt")
    if not shape_name:
        return archive, {"state": "no_geometry", "tripCount": trip_count,
                         "tripCountWithShapeId": trip_count_with_shape_id,
                         "tripCountWithoutShapeId": trip_count - trip_count_with_shape_id,
                         "tripCountWithGeometry": 0, "tripCountWithoutGeometry": trip_count,
                         "tripShapeCount": len(trip_shapes), "geometryShapeCount": 0,
                         "missingGeometryShapeCount": len(trip_shapes), "pointCount": 0,
                         "outOfPolandPointCount": 0, "outOfPolandShapeCount": 0,
                         "bbox": None, "firstCoordinates": None}
    geometry_ids = set()
    points_by_shape = {}
    latitudes, longitudes = [], []
    point_count = 0
    out_of_poland_point_count = 0
    out_of_poland_shape_ids = set()
    shapes_text = io.TextIOWrapper(archive.open(shape_name), encoding="utf-8-sig", newline="")
    for row in csv.DictReader(shapes_text):
        shape_id = str(row.get("shape_id", "")).strip()
        if shape_id not in trip_shapes:
            continue
        try:
            lat = float(row["shape_pt_lat"])
            lon = float(row["shape_pt_lon"])
        except (KeyError, TypeError, ValueError):
            raise ValueError("Nieprawidłowy punkt w shapes.txt")
        if not math.isfinite(lat) or not math.isfinite(lon) or not (-90 <= lat <= 90) or not (-180 <= lon <= 180):
            raise ValueError("Współrzędne w shapes.txt są poza zakresem")
        sequence = int(row.get("shape_pt_sequence", "0") or "0")
        points_by_shape.setdefault(shape_id, []).append((sequence, lon, lat))
        geometry_ids.add(shape_id)
        point_count += 1
        if 48.0 <= lat <= 56.0 and 13.0 <= lon <= 25.0:
            latitudes.append(lat)
            longitudes.append(lon)
        else:
            out_of_poland_point_count += 1
            out_of_poland_shape_ids.add(shape_id)
    usable = {shape_id: sorted(points) for shape_id, points in points_by_shape.items() if len(points) >= 2}
    if not usable:
        return archive, {"state": "no_trip_geometry", "tripCount": trip_count,
                         "tripCountWithShapeId": trip_count_with_shape_id,
                         "tripCountWithoutShapeId": trip_count - trip_count_with_shape_id,
                         "tripCountWithGeometry": 0, "tripCountWithoutGeometry": trip_count,
                         "tripShapeCount": len(trip_shapes), "geometryShapeCount": len(geometry_ids),
                         "missingGeometryShapeCount": len(trip_shapes - geometry_ids),
                         "pointCount": point_count, "outOfPolandPointCount": out_of_poland_point_count,
                         "outOfPolandShapeCount": len(out_of_poland_shape_ids),
                         "bbox": None, "firstCoordinates": None}
    margin = 0.10
    bbox = ",".join(f"{value:.6f}" for value in (
        max(-180.0, min(longitudes) - margin),
        max(-90.0, min(latitudes) - margin),
        min(180.0, max(longitudes) + margin),
        min(90.0, max(latitudes) + margin),
    ))
    first_shape = sorted(usable)[0]
    line = usable[first_shape]
    first_coordinates = ";".join(f"{point[1]:.6f},{point[2]:.6f}" for point in (line[0], line[1]))
    trip_count_with_geometry = sum(1 for shape_id in trip_shape_values if shape_id in usable)
    return archive, {"state": "ready", "tripCount": trip_count,
                     "tripCountWithShapeId": trip_count_with_shape_id,
                     "tripCountWithoutShapeId": trip_count - trip_count_with_shape_id,
                     "tripCountWithGeometry": trip_count_with_geometry,
                     "tripCountWithoutGeometry": trip_count - trip_count_with_geometry,
                     "tripShapeCount": len(trip_shapes), "geometryShapeCount": len(geometry_ids),
                     "missingGeometryShapeCount": len(trip_shapes - geometry_ids),
                     "usableGeometryShapeCount": len(usable), "pointCount": point_count,
                     "outOfPolandPointCount": out_of_poland_point_count,
                     "outOfPolandShapeCount": len(out_of_poland_shape_ids),
                     "bbox": bbox, "firstCoordinates": first_coordinates}

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("feed_id")
    parser.add_argument("--archive", required=True)
    parser.add_argument("--metadata", required=True)
    parser.add_argument("--output-dir", required=True)
    args = parser.parse_args()
    if args.feed_id not in FEEDS:
        raise SystemExit("Nieznany feed_id: " + args.feed_id)
    display_name, zone, _ = FEEDS[args.feed_id]
    try:
        from zoneinfo import ZoneInfo
        service_date = dt.datetime.now(ZoneInfo("Europe/Warsaw")).date()
    except Exception:
        service_date = dt.datetime.now(dt.timezone.utc).date()
    errors = []
    selected = None
    for url in candidates_for(args.feed_id, service_date):
        try:
            final_url, data = fetch(url)
            with zipfile.ZipFile(io.BytesIO(data)) as archive:
                archive, stats = inspect_archive(archive, args.feed_id, service_date)
            selected = (final_url, data, stats)
            break
        except Exception as error:
            errors.append(str(error))
    if selected is None:
        raise SystemExit("Nie udało się pobrać i zweryfikować GTFS: " + " | ".join(errors[-3:]))
    final_url, data, stats = selected
    with open(args.archive, "wb") as stream:
        stream.write(data)
    sha = hashlib.sha256(data).hexdigest()
    info = {
        "feedId": args.feed_id, "displayName": display_name, "gtfsSha256": sha,
        "downloadUrl": final_url, "osmZone": zone,
        "osmPbfUrl": BASE + zone + "-latest.osm.pbf",
        "serviceDate": service_date.isoformat(), **stats
    }
    with open(args.metadata, "w", encoding="utf-8") as stream:
        json.dump(info, stream, ensure_ascii=False, separators=(",", ":"))
    os.makedirs(args.output_dir, exist_ok=True)
    if stats["state"] != "ready":
        status = {
            "schema": 1, "state": stats["state"], "feedId": args.feed_id,
            "displayName": display_name, "gtfsSha256": sha, "downloadUrl": final_url,
            "message": "Brak geometrii GTFS używanej przez kursy; nie utworzono komend skrętu.",
            "summary": {
                "tripCount": stats["tripCount"],
                "tripCountWithShapeId": stats["tripCountWithShapeId"],
                "tripCountWithoutShapeId": stats["tripCountWithoutShapeId"],
                "tripCountWithGeometry": stats["tripCountWithGeometry"],
                "tripCountWithoutGeometry": stats["tripCountWithoutGeometry"],
                "tripShapeCount": stats["tripShapeCount"],
                "geometryShapeCount": stats["geometryShapeCount"],
                "missingGeometryShapeCount": stats["missingGeometryShapeCount"],
                "outOfPolandPointCount": stats["outOfPolandPointCount"],
                "outOfPolandShapeCount": stats["outOfPolandShapeCount"],
                "pointCount": stats["pointCount"]
            }
        }
        with open(os.path.join(args.output_dir, "coverage-" + args.feed_id + ".json"), "w", encoding="utf-8") as stream:
            json.dump(status, stream, ensure_ascii=False, separators=(",", ":"))
        print(json.dumps(info, ensure_ascii=False))
        return
    print(json.dumps(info, ensure_ascii=False))

if __name__ == "__main__":
    main()

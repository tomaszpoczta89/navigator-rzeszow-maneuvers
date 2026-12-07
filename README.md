# navigator-rzeszow-maneuvers

Bezpieczne, wersjonowane audyty manewrów dla aplikacji Navigator Rzeszów.

Plik `maneuvers-<sha256>.json` jest generowany dla dokładnego archiwum GTFS i publikowany tylko po automatycznej kontroli zgodności przebiegów z siecią drogową. Aplikacja pobiera wyłącznie plik o SHA-256 identycznym z aktualnie używanym GTFS.

## Automatyczna aktualizacja

Workflow `Audyt manewrów GTFS — Rzeszów` sprawdza oficjalną paczkę MPK co sześć godzin oraz może być uruchomiony ręcznie. Gdy hash GTFS jest już opublikowany, pomija budowanie routingu. Gdy paczka się zmieni, workflow pobiera aktualny wyciąg OSM, buduje własny lokalny OSRM i uruchamia generator z `tools/Build-Maneuvers.ps1`. Nie wysyła tras do publicznego serwera routingu.

Wynik jest publikowany tylko wtedy, gdy zgadza się SHA i schemat, co najmniej 80% przebiegów przejdzie audyt, plik mieści się w limicie aplikacji, a każde odrzucone shape pozostaje oznaczone jako niedostępne dla wskazówek. Aplikacja pozostaje cicha na przebiegach bez zgodnego audytu.

Po zmianie GTFS nie trzeba zmieniać kodu prowadzenia w aplikacji: powstaje osobny plik dla nowego SHA. Aplikacja już sprawdza i pobiera brakujący audyt w tle dla dokładnie zainstalowanej paczki.

## Źródła danych i licencje

- Rozkład i geometria tras: [GTFS MPK Rzeszów](https://www.mpkrzeszow.pl/gtfs/latest.zip). Wygenerowany plik zawiera SHA paczki oraz informację o przetworzeniu; warunki wykorzystania danych GTFS pozostają warunkami ich wydawcy.
- Sieć drogowa i nazwy ulic: © OpenStreetMap contributors, na licencji [Open Database License (ODbL) 1.0](https://www.openstreetmap.org/copyright). Źródło i licencja są zapisywane również w manifeście wygenerowanego audytu.
- Dopasowanie dróg i wyznaczenie manewrów: OSRM, profil `driving`, wersja `5.27.1`.

Generator nie wyprowadza skrętów z samego kąta przebiegu GTFS. Dopasowanie musi przejść kontrole odchylenia, długości, ciągłości i pewności; niepewne lub niezgodne przebiegi otrzymują status `rejected`.

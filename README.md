# navigator-rzeszow-maneuvers

Bezpieczne, wersjonowane audyty manewrów dla aplikacji Navigator Rzeszów.

Plik `maneuvers-<sha256>.json` jest generowany dla dokładnego archiwum GTFS i publikowany tylko po automatycznej kontroli zgodności przebiegów z siecią drogową. Aplikacja pobiera wyłącznie plik o SHA-256 identycznym z aktualnie używanym GTFS.

## Automatyczna aktualizacja

Workflow `Audyt manewrów GTFS — Rzeszów` sprawdza oficjalną paczkę MPK co sześć godzin oraz może być uruchomiony ręcznie. Gdy hash GTFS jest już opublikowany, pomija budowanie routingu. Gdy paczka się zmieni, workflow pobiera aktualny wyciąg OSM, buduje własny lokalny OSRM i uruchamia generator z `tools/Build-Maneuvers.ps1`. Nie wysyła tras do publicznego serwera routingu.

W starszym workflow Rzeszowa obowiązuje próg co najmniej 80% zatwierdzonych wariantów. Audyt wielomiastowy publikuje bezpieczny wynik częściowy, jeśli zatwierdzono przynajmniej jeden wariant: zatwierdzone shape'y otrzymują podpowiedzi, a odrzucone lub brakujące geometrie pozostają ciche. Zawsze muszą zgadzać się SHA i schemat, a plik musi mieścić się w limicie aplikacji.

Po zmianie GTFS nie trzeba zmieniać kodu prowadzenia w aplikacji: powstaje osobny plik dla nowego SHA. Aplikacja już sprawdza i pobiera brakujący audyt w tle dla dokładnie zainstalowanej paczki.

## Źródła danych i licencje

- Rozkład i geometria tras: [GTFS MPK Rzeszów](https://www.mpkrzeszow.pl/gtfs/latest.zip). Wygenerowany plik zawiera SHA paczki oraz informację o przetworzeniu; warunki wykorzystania danych GTFS pozostają warunkami ich wydawcy.
- Sieć drogowa i nazwy ulic: © OpenStreetMap contributors, na licencji [Open Database License (ODbL) 1.0](https://www.openstreetmap.org/copyright). Źródło i licencja są zapisywane również w manifeście wygenerowanego audytu.
- Dopasowanie dróg i wyznaczenie manewrów: OSRM, profil `driving`, wersja `5.27.1`.

Generator nie wyprowadza skrętów z samego kąta przebiegu GTFS. Dopasowanie musi przejść kontrole odchylenia, długości, ciągłości i pewności; niepewne lub niezgodne przebiegi otrzymują status `rejected`.

## Audyty dla wszystkich feedów w aplikacji

Workflow `Audyt manewrów GTFS — wszystkie miasta` sprawdza każdą paczkę miasta/operatora z selektora aplikacji raz dziennie oraz po ręcznym uruchomieniu. Dla każdego feedu pobiera dokładny GTFS, pobiera właściwy wyciąg województwa OpenStreetMap i buduje lokalny OSRM. Nie wysyła geometrii tras do publicznego routera.

Wynik jest przypisany do SHA-256 dokładnego archiwum GTFS. Aplikacja już pobiera plik po tym hashu, więc przełączenie miasta nie wymaga osobnego APK ani wspólnej paczki tras. GZM jest jednym feedem używanym przez kilka etykiet miast; Kraków i Kalisz mają osobne feedy operatorów.

Generator liczy wyłącznie `shape_id` wskazane przez kursy GTFS. Każdy taki wariant dostaje wynik `approved` albo `rejected`; braki geometrii są jawnie odrzucane. Bezpieczne częściowe wyniki mogą być publikowane: aplikacja wypowiada komendy tylko dla zatwierdzonych wariantów i milczy dla reszty. Pliki `coverage-<feed>.json` zapisują liczbę kursów, wariantów tras z geometrią oraz wyniki audytu.

Feed bez używanej geometrii, wariant niepasujący do dróg albo dane zbyt niepewne nie otrzymają sztucznych komend. Do poprawienia takich przypadków potrzebna jest prawidłowa geometria GTFS albo osobna ręczna weryfikacja przebiegu.

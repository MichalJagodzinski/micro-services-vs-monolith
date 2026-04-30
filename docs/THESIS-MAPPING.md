# Mapowanie pracy → kod eksperymentu

Dokument identyfikuje, który element pracy (tabela, rysunek, twierdzenie liczbowe) odpowiada której części kodu / którym wynikom eksperymentów. Po uruchomieniu eksperymentów wartości w pracy należy zaktualizować zgodnie z tym mapowaniem.

## Tabele

### Tabela 12 - Latencja zapytań HTTP w scenariuszach obciążeniowych

**Lokalizacja w pracy**: rozdział 4.1, strona ~50

**Źródło danych**: pliki k6 JSON
- `load-tests/results/S1_monolith_rep*.json`
- `load-tests/results/S1_microservices_rep*.json`
- `load-tests/results/S2_monolith_rep*.json`
- `load-tests/results/S2_microservices_rep*.json`
- `load-tests/results/S3_monolith_rep*.json`
- `load-tests/results/S3_microservices_rep*.json`

**Klucze JSON do tabeli**:
- p50 → `metrics.http_duration_ms.values.med`
- p95 → `metrics.http_duration_ms.values["p(95)"]`
- p99 → `metrics.http_duration_ms.values["p(99)"]`

**Skrypt agregujący**: `scripts/analyze-results.py` → wynik w `analysis/table_12_latency.csv`

**Procedura**:
1. Uruchom eksperymenty: `bash scripts/run-all-experiments.sh`
2. Uruchom analizę: `python3 scripts/analyze-results.py load-tests/results/`
3. Otwórz `load-tests/results/analysis/table_12_latency.csv`
4. Wartości kolumn `p50_med`, `p95_med` (mediana z 5 powtórzeń) podstaw w Tabeli 12 pracy

### Tabela 12a - Odchylenia standardowe i test U Manna-Whitneya

**Lokalizacja w pracy**: rozdział 4.1, strona ~51

**Źródło**: te same pliki S1, S2, S3 co Tabela 12

**Skrypt**: `scripts/analyze-results.py` → wynik w `analysis/table_12a_stats.csv`

**Klucze**: kolumny `std_monolith_p95`, `std_microservices_p95`, `p_value`, `istotnosc`.

### Tabela 13 - Wyniki testów odporności (R1-R5)

**Lokalizacja w pracy**: rozdział 4.2, strona ~54

**Źródło**: pliki CSV z testów odporności
- `load-tests/results/R1_<variant>_rep<N>.csv` (kolumna `phase=mttr`, wartość `timestamp_ms`)
- `R2_*.csv`, `R3_*.csv`, `R4_*.csv`, `R5_*.csv`

**Skrypt**: `scripts/analyze-results.py` → wynik w `analysis/table_13_resilience.csv`

**Procedura**:
- Wartość MTTR w sekundach: `mttr_median_s`
- Wpływ na p95 (R3): kolumna `latency_p95_during_stress`
- Odsetek błędów (R4): kolumna `error_rate_during_stress`

### Tabela 14 - Metryki DORA

**Lokalizacja w pracy**: rozdział 4.3, strona ~55

**Źródło**: pliki CSV z deploy_*
- `load-tests/results/deploy_monolith_rep*.csv`
- `load-tests/results/deploy_microservices_*_rep*.csv`

**Skrypt**: `scripts/analyze-results.py` → wynik w `analysis/table_14_dora.csv`

**Mapowanie kolumn**:
- Czas budowania → `phase=build`, kolumna `duration_median_s`
- Czas wdrożenia → `phase=deploy`, `duration_median_s`
- Lead time → `phase=lead_time`, `duration_median_s`
- Failure rate → `failure_rate`

### Tabela 15 - Szacunek 3-letniego TCO

**Lokalizacja w pracy**: rozdział 4.4, strona ~57

**Źródło**: szacunek autorski na podstawie cenników 2024 i polskich stawek rynkowych.

**Status**: te wartości NIE pochodzą z eksperymentu - to oszacowanie ekonomiczne. Należy zachować obecne wartości w pracy z adnotacją w przypisie, że są szacunkami opartymi na publicznie dostępnych cennikach z 2024 r. (AWS, GCP, raporty Just Join IT, Sedlak & Sedlak).

### Tabele 16, 17

Pozostają jak w obecnej pracy - to wkład autorski oparty na analizie literatury i ram regulacyjnych, nie na eksperymencie.

## Rysunki

### Rysunek 6 - Interfejs Prometheus z zapytaniem PromQL

**Lokalizacja w pracy**: rozdział 3.6, strona ~46

**Procedura zrobienia rzeczywistego zrzutu**:
1. `cd monolith && docker compose up -d && sleep 60`
2. Uruchom test obciążeniowy w drugim terminalu:
   ```bash
   cd load-tests
   k6 run -e BASE_URL=http://localhost:8080 -e VARIANT=monolith -e REPETITION=1 \
          scenarios/s1-profile-80-20.js
   ```
3. Otwórz http://localhost:9090
4. Wprowadź zapytanie:
   ```promql
   histogram_quantile(0.95, sum by (le) (rate(http_server_requests_seconds_bucket{application="monolith"}[5m]))) * 1000
   ```
5. Kliknij "Execute" → "Graph"
6. Poczekaj ~3 min aż wykres się wypełni
7. Print Screen lub `gnome-screenshot -w` → `figure6_prometheus_real.png`
8. Wymień obecny obraz Rysunku 6 w `Praca_poprawiona.docx`

### Rysunek 7 - Pulpit Grafana z czterema panelami

**Lokalizacja w pracy**: rozdział 3.6, strona ~47

**Procedura**:
1. Stos uruchomiony, test obciążeniowy w tle (jak dla Rys. 6)
2. http://localhost:3000 (admin / admin)
3. Dashboards → Browse → folder "Thesis" → "Eksperymenty: mikroserwisy vs monolit"
4. Poczekaj ~5 minut aż wszystkie 4 panele się wypełnią danymi
5. Print Screen całego dashboardu lub każdy panel osobno (View → screenshot)
6. Zapisz jako `figure7_grafana_real.png`

### Rysunki 8-11 (wykresy z rozdziału 4)

**Lokalizacja**: rozdział 4 (Rys. 8 latencja, Rys. 9 DORA, Rys. 10 TCO, Rys. 11 próg opłacalności)

**Status**: zostały wygenerowane przez skrypt `create_ch4_figures.py` na podstawie wartości szacunkowych zgodnych z literaturą. Po uzyskaniu rzeczywistych danych z eksperymentów (Tabele 12-14) należy:
1. Zaktualizować wartości w skrypcie `create_ch4_figures.py` (wstaw dane z `analysis/table_*.csv`)
2. Wygenerować ponownie: `python3 create_ch4_figures.py`
3. Wstawić zaktualizowane PNG do pracy

## Twierdzenia liczbowe w tekście pracy

W rozdziale 4 pojawiają się konkretne wartości procentowe ("redukcja latencji p95 o 11%", "MTTR 45 sekund"). Po uruchomieniu prawdziwych eksperymentów:
1. Zaktualizuj wartości w tekście zgodnie z `analysis/table_*.csv`
2. Jeśli różnica nie jest statystycznie istotna (`table_12a_stats.csv` pokazuje p > 0,05), zaznacz to w tekście jak w obecnej wersji
3. Konserwatywna interpretacja: nie formułuj twardych wniosków przy małej liczbie powtórzeń (5-10) - używaj określeń "obserwowano", "trend wskazuje", a nie "udowodniono"

## Sekcja 3.6 - link do repozytorium

Obecny tekst zawiera placeholder `https://github.com/mjagodzinski/thesis-microservices-vs-monolith`. Po opublikowaniu repozytorium:
1. Stwórz konto na GitHubie (jeśli brak)
2. Utwórz publiczne repozytorium o tej dokładnej nazwie
3. Wgraj zawartość: `git push origin main`
4. Sprawdź że plik `docs/README.md` widać na stronie głównej repo
5. Po utworzeniu repo - link w sekcji 3.6 będzie prawdziwy

## Sekcja 4.8 - Ograniczenia metodologiczne

W dokumencie pracy w sekcji 4.8 jest zadeklarowane ograniczenie pojedynczej maszyny. Jest to świadome i poprawne - nie wymaga zmiany przy tej iteracji. Możesz dodatkowo wzmocnić wiarygodność uruchamiając eksperymenty na różnych maszynach (laptop, VPS, Cloud VM) i porównując wyniki.

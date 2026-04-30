# Praca licencjacka: Mikroserwisy vs Monolit - kod eksperymentu

Repozytorium zawiera dwie funkcjonalnie równoważne implementacje tego samego procesu biznesowego (zamówienie → płatność → dokument sprzedaży → powiadomienie) w dwóch wariantach architektonicznych:

- **Wariant A**: monolit (Spring Boot 3, jedna baza PostgreSQL, jeden artefakt JAR)
- **Wariant B**: mikroserwisy (4 serwisy Spring Boot 3, 4 bazy PostgreSQL, Apache Kafka, brama Spring Cloud Gateway)

Cel: empiryczne porównanie obu wariantów w trzech wymiarach - wydajności, odporności na awarie oraz metryk wdrożeniowych DORA.

## Spis treści

1. [Wymagania systemowe](#wymagania-systemowe)
2. [Szybki start](#szybki-start)
3. [Architektura systemów](#architektura-systemów)
4. [Uruchamianie eksperymentów](#uruchamianie-eksperymentów)
5. [Zbieranie danych](#zbieranie-danych)
6. [Analiza wyników](#analiza-wyników)
7. [Robienie zrzutów ekranu Grafana / Prometheus do pracy](#robienie-zrzutów-ekranu-grafana--prometheus-do-pracy)
8. [Rozwiązywanie problemów](#rozwiązywanie-problemów)

---

## Wymagania systemowe

### Sprzęt zalecany

- 8 vCPU, 16 GB RAM (minimum), zalecane 32 GB
- ~30 GB wolnego miejsca na dysku (Docker images + dane Prometheus + wyniki testów)
- Linux (Ubuntu 22.04+ / Fedora 38+) lub macOS / WSL2 na Windows

### Oprogramowanie

| Narzędzie | Wersja minimalna | Cel |
|-----------|------------------|------|
| Docker Engine | 25.0+ | Uruchamianie kontenerów |
| Docker Compose | 2.24+ | Orkiestracja |
| k6 | 0.49+ | Testy obciążeniowe |
| Python | 3.11+ | Skrypt analityczny |
| bash | 5.0+ | Skrypty automatyzacji |
| curl, jq, bc | dowolna | Skrypty pomocnicze |

### Instalacja Dockera (Ubuntu)

```bash
# Aktualizuj listę pakietów
sudo apt update
sudo apt install -y docker.io docker-compose-plugin curl jq bc

# Dodaj użytkownika do grupy docker (wymaga ponownego zalogowania)
sudo usermod -aG docker $USER

# Sprawdź instalację
docker --version
docker compose version
```

### Instalacja k6

```bash
# Linux (przez gpg key)
sudo gpg -k
sudo gpg --no-default-keyring --keyring /usr/share/keyrings/k6-archive-keyring.gpg \
  --keyserver hkp://keyserver.ubuntu.com:80 --recv-keys C5AD17C747E3415A3642D57D77C6C491D6AC1D69
echo "deb [signed-by=/usr/share/keyrings/k6-archive-keyring.gpg] https://dl.k6.io/deb stable main" | \
  sudo tee /etc/apt/sources.list.d/k6.list
sudo apt update
sudo apt install -y k6

# macOS
brew install k6

# Sprawdzenie
k6 version
```

### Instalacja Pythona z zależnościami

```bash
sudo apt install -y python3 python3-pip
pip3 install pandas numpy scipy
```

---

## Szybki start

### 1. Klonowanie repozytorium

```bash
git clone https://github.com/mjagodzinski/thesis-microservices-vs-monolith.git
cd thesis-microservices-vs-monolith
```

### 2. Uruchomienie wariantu A (monolit)

```bash
cd monolith
docker compose up -d --build

# Czekaj ~60 sekund aż Postgres + monolit się uruchomią
sleep 60

# Sprawdź czy działa
curl http://localhost:8080/actuator/health

# Stwórz testowe zamówienie
curl -X POST http://localhost:8080/api/orders \
  -H "Content-Type: application/json" \
  -d '{"customerId":"test","productId":"prod1","quantity":2,"unitPrice":19.99}'
```

Dostępne URL-e:
- Aplikacja: http://localhost:8080
- Prometheus: http://localhost:9090
- Grafana: http://localhost:3000 (admin / admin)
- Toxiproxy API: http://localhost:8474

### 3. Zatrzymanie i uruchomienie wariantu B (mikroserwisy)

```bash
# Zatrzymaj monolit (zwalniamy porty)
cd ../monolith
docker compose down

# Uruchom mikroserwisy
cd ../microservices
docker compose up -d --build

# Czekaj ~120 sekund (więcej kontenerów = dłuższy start)
sleep 120

# Sprawdź czy brama API działa
curl http://localhost:8080/actuator/health

# Test end-to-end przez bramę
curl -X POST http://localhost:8080/api/orders \
  -H "Content-Type: application/json" \
  -d '{"customerId":"test","productId":"prod1","quantity":2,"unitPrice":19.99}'
```

Dostępne URL-e: identyczne jak dla monolitu (brama API słucha na porcie 8080).

**WAŻNE**: nie uruchamiaj obu wariantów jednocześnie - kolidują o porty 8080, 9090, 3000, 5432.

---

## Architektura systemów

### Wariant A - Monolit

```
Klient → [HTTP :8080]
              ↓
         Monolit Spring Boot
         ┌────────────────────┐
         │ orders / payments  │
         │ documents /        │
         │ notifications      │   (jeden proces JVM)
         └─────────┬──────────┘
                   ↓
            PostgreSQL :5432 (jedna baza, wspólny schema)
```

Plik: `monolith/docker-compose.yml`. Komponenty: `monolith`, `monolith-db`, `prometheus`, `grafana`, `toxiproxy`.

### Wariant B - Mikroserwisy

```
Klient → [HTTP :8080]
              ↓
       API Gateway (Spring Cloud Gateway)
              ↓
   ┌──────────┴──────────────────────────┐
   ↓                                     ↓
order-service  ──[Kafka:orders]→  document-service
   :8081                                 :8083
   ↓ (HTTP, sync)                          ↓
payment-service                            ↓
   :8082                                  ↓
                                  notification-service
                              [Kafka:orders+documents]→ :8084

Każdy serwis ma własną bazę PostgreSQL (database-per-service).
```

Plik: `microservices/docker-compose.yml`. Komponenty: `order-service`, `payment-service`, `document-service`, `notification-service`, `api-gateway`, `kafka`, `zookeeper`, 4× PostgreSQL, `prometheus`, `grafana`, `toxiproxy`.

### Stos technologiczny (oba warianty)

- Java 21 LTS
- Spring Boot 3.2.1 (Spring Framework 6, Jakarta EE 10)
- PostgreSQL 16
- Apache Kafka 3.6 (tylko wariant B)
- Spring Cloud Gateway 4.1 (tylko wariant B)
- Resilience4j 2.2 (tylko wariant B)
- Docker / Docker Compose
- Micrometer + Prometheus + Grafana 10.2
- k6 v0.49 (testy obciążeniowe)
- Toxiproxy 2.7 (testy odporności)

---

## Uruchamianie eksperymentów

### Pełen pakiet eksperymentów (200+ prób)

```bash
# Uruchamia automatycznie:
# - 30 testów obciążeniowych (3 scenariusze × 5 powtórzeń × 2 warianty)
# - 50 testów odporności (5 testów × 5 powtórzeń × 2 warianty)
# - 40 wdrożeń (20 wdrożeń × 2 warianty)
# Łącznie ~120 prób eksperymentalnych. Czas wykonania: ~8-12 godzin.
bash scripts/run-all-experiments.sh
```

Konfiguracja przez zmienne środowiskowe:

```bash
LOAD_REPS=5 \
RESILIENCE_REPS=5 \
DEPLOY_COUNT=20 \
WARMUP_S=60 \
bash scripts/run-all-experiments.sh
```

### Pojedynczy scenariusz obciążeniowy

```bash
# 1. Uruchom wariant
cd monolith && docker compose up -d && sleep 60

# 2. Uruchom test S1 (profil 80/20, 500 RPS, 30 min)
cd ../load-tests
VARIANT=monolith REPETITION=1 \
  k6 run -e BASE_URL=http://localhost:8080 \
         -e VARIANT=monolith \
         -e REPETITION=1 \
         scenarios/s1-profile-80-20.js

# Wynik: results/S1_monolith_rep1_<timestamp>.json
```

### Pojedynczy test odporności

```bash
# Wymaga: stos uruchomiony, Toxiproxy dostępne na :8474

# R1 - awaria pojedynczego komponentu
VARIANT=monolith REPETITION=1 bash resilience-tests/r1-service-failure.sh

# R3 - latencja sieciowa +200ms
VARIANT=microservices REPETITION=1 bash resilience-tests/r3-network-latency.sh

# Wyniki w: load-tests/results/R{N}_{variant}_rep{N}.csv
```

### Pojedyncze wdrożenie (DORA)

```bash
# Monolit
REPETITION=1 bash scripts/deploy-monolith.sh

# Mikroserwisy (zmiana w jednym serwisie)
SERVICE=order-service REPETITION=1 bash scripts/deploy-microservice.sh

# 20 wdrożeń pod rząd:
VARIANT=monolith COUNT=20 bash scripts/run-20-deployments.sh
```

---

## Zbieranie danych

Wszystkie wyniki lądują w `load-tests/results/`:

| Plik | Zawartość |
|------|-----------|
| `S1_<variant>_rep<N>_<ts>.json` | Wyniki k6 dla scenariusza S1 (latencja, RPS, błędy) |
| `S2_<variant>_rep<N>_<ts>.json` | Wyniki k6 dla S2 |
| `S3_<variant>_rep<N>_<ts>.json` | Wyniki k6 dla S3 (spike) |
| `R<N>_<variant>_rep<N>.csv` | Próbki testów odpornościowych R1-R5 (timestamp, status, latencja) |
| `deploy_<variant>_rep<N>.csv` | Pomiary fazowe wdrożeń (build, deploy, lead_time) |
| `experiment-metadata.json` | Metadane sprzętu i konfiguracji eksperymentu |

Format CSV: `scenario,variant,repetition,phase,timestamp_ms,http_status,latency_ms`.

---

## Analiza wyników

```bash
# Po zakończeniu eksperymentów:
python3 scripts/analyze-results.py load-tests/results/

# Wyniki pojawią się w: load-tests/results/analysis/
# - table_12_latency.csv  → Tabela 12 (mediany latencji p50/p95/p99)
# - table_12a_stats.csv   → Tabela 12a (odchylenia + test Manna-Whitneya)
# - table_13_resilience.csv → Tabela 13 (MTTR z R1-R5)
# - table_14_dora.csv     → Tabela 14 (metryki DORA)
```

Wartości wygenerowane w tych CSV należy podstawić w odpowiednich tabelach pliku `Praca_poprawiona.docx`. Mapowanie szczegółowe znajduje się w `docs/THESIS-MAPPING.md`.

---

## Robienie zrzutów ekranu Grafana / Prometheus do pracy

### Rysunek 6 (Prometheus)

1. Uruchom monolit: `cd monolith && docker compose up -d && sleep 60`
2. Uruchom test S1 w tle: `k6 run -e BASE_URL=http://localhost:8080 -e VARIANT=monolith -e REPETITION=1 load-tests/scenarios/s1-profile-80-20.js &`
3. Otwórz: http://localhost:9090
4. Wprowadź zapytanie:
   ```promql
   histogram_quantile(0.95, sum by (le) (rate(http_server_requests_seconds_bucket{application="monolith"}[5m]))) * 1000
   ```
5. Kliknij "Execute", przełącz na widok "Graph"
6. Zrzut ekranu (Print Screen lub `gnome-screenshot -w`) → zapisz jako `figure6_prometheus_real.png`
7. **Wstaw do pracy zamiast obecnego mockupu w sekcji 3.6 (Rys. 6)**

### Rysunek 7 (Grafana - 4-panelowy dashboard)

1. Uruchom dowolny wariant + test obciążeniowy w tle (jak wyżej)
2. Otwórz: http://localhost:3000 (admin / admin)
3. Folder "Thesis" → dashboard "Eksperymenty: mikroserwisy vs monolit"
4. Czekaj ~5 minut aż wykresy się wypełnią danymi
5. Każdy z 4 paneli można powiększyć (kliknij tytuł → "View")
6. Zrób zrzut ekranu całego dashboardu lub czterech paneli osobno
7. Zapisz jako `figure7_grafana_real.png`
8. **Wstaw do pracy zamiast mockupu w sekcji 3.6 (Rys. 7)**

### Wskazówka: eksport panelu jako PNG

Grafana umożliwia eksport panelu bezpośrednio: kliknij tytuł panelu → "Share" → "Direct link rendered image". Otrzymasz URL do obrazu PNG, który można pobrać `wget`-em.

---

## Rozwiązywanie problemów

### Konflikt portów

Jeśli `docker compose up` zwraca "port already in use":
```bash
# Sprawdź co używa portu (np. 8080)
sudo lsof -i :8080
sudo netstat -tlnp | grep 8080

# Zatrzymaj kolidujący proces lub zmień port w docker-compose.yml
```

Najczęściej zajęte porty: 8080 (aplikacja / brama), 9090 (Prometheus), 3000 (Grafana), 5432 (Postgres), 9092 (Kafka), 8474 (Toxiproxy).

### Kafka nie tworzy topiców

```bash
# Wymuś utworzenie ręcznie:
docker compose -f microservices/docker-compose.yml exec kafka \
  kafka-topics --bootstrap-server localhost:29092 --create --if-not-exists \
  --topic orders --partitions 3 --replication-factor 1
docker compose -f microservices/docker-compose.yml exec kafka \
  kafka-topics --bootstrap-server localhost:29092 --create --if-not-exists \
  --topic documents --partitions 3 --replication-factor 1
```

### Out of Memory (OOM) / kontenery padają

Zmniejsz `-Xmx` w `Dockerfile` każdego serwisu (z 1g do 512m) lub dodaj swap:
```bash
sudo fallocate -l 8G /swapfile
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile
```

### Toxiproxy: "proxy already exists"

Restart kontenera czyści stan:
```bash
docker compose restart toxiproxy
```

Lub usuń konkretny proxy:
```bash
curl -X DELETE http://localhost:8474/proxies/<nazwa_proxy>
```

### Build trwa wieczność

Pierwszy build pobiera ~3 GB obrazów Docker i ~500 MB zależności Gradle. Czas budowania wszystkich serwisów: 5-15 minut przy pierwszym uruchomieniu. Kolejne uruchomienia korzystają z cache.

### k6 zwraca "context deadline exceeded"

Aplikacja nie nadąża z odpowiedziami przy wysokim obciążeniu. To jest sygnał badany przez test (patrz scenariusz S3). Jeśli błędy >50% już przy S1 - sprawdź zasoby maszyny.

### Health check pada po wdrożeniu

```bash
# Sprawdź logi konkretnego kontenera:
docker compose logs --tail=100 monolith
docker compose logs --tail=100 order-service

# Sprawdź czy baza ruszyła:
docker compose ps
```

---

## Czyszczenie

```bash
# Zatrzymaj wszystko + usuń wolumeny (bezpowrotne!)
cd monolith && docker compose down -v
cd ../microservices && docker compose down -v

# Usuń obrazy (zwolni ~5 GB):
docker image prune -a
```

---

## Licencja i autor

Repozytorium powstało w ramach pracy licencjackiej Michała Jagodzińskiego (Uniwersytet Ekonomiczny we Wrocławiu, 2026). Kod udostępniony jako materiał towarzyszący pracy w celu replikacji wyników i jest licencjonowany na zasadach MIT.

# thesis-microservices-vs-monolith

Repozytorium kodu eksperymentalnego towarzyszącego pracy licencjackiej **"Opłacalność architektury mikroserwisowej wobec monolitu: ramy oceny kosztów i korzyści w projektach komercyjnych i publicznych"** (Uniwersytet Ekonomiczny we Wrocławiu, 2026).

## Co tu jest

Dwie funkcjonalnie równoważne implementacje tego samego procesu biznesowego (zamówienie → płatność → faktura → powiadomienie):

- **`monolith/`** - aplikacja monolityczna Spring Boot 3 z jedną bazą PostgreSQL
- **`microservices/`** - cztery niezależne mikroserwisy + brama API + Kafka + 4 bazy PostgreSQL

Plus pełna infrastruktura testowa:

- **`load-tests/`** - testy obciążeniowe k6 (S1, S2, S3)
- **`resilience-tests/`** - testy odporności z Toxiproxy (R1-R5)
- **`scripts/`** - skrypty wdrożeniowe (DORA) i analityczne
- **`observability/`** - konfiguracja Prometheus i pulpit Grafana
- **`docs/`** - dokumentacja, mapowanie pracy → kod, opis sprzętu

## Jak zacząć

Pełna instrukcja obsługi: **[docs/README.md](docs/README.md)**

Mapowanie tabel i rysunków pracy na pliki wynikowe: **[docs/THESIS-MAPPING.md](docs/THESIS-MAPPING.md)**

## Szybki start (30 sekund)

```bash
# Uruchom wariant monolityczny
cd monolith && docker compose up -d --build

# Po 60 sekundach zrób testowe zamówienie
curl -X POST http://localhost:8080/api/orders \
  -H "Content-Type: application/json" \
  -d '{"customerId":"c1","productId":"p1","quantity":2,"unitPrice":19.99}'

# Otwórz Grafana
open http://localhost:3000   # admin / admin
```

## Stos technologiczny

Java 21 LTS, Spring Boot 3.2.1, PostgreSQL 16, Apache Kafka 3.6, Spring Cloud Gateway 4.1, Resilience4j 2.2, Docker Compose, Prometheus, Grafana 10.2, k6, Toxiproxy.

## Licencja

MIT

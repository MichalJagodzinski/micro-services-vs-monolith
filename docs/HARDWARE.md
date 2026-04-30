# Środowisko testowe - dokumentacja

## Konfiguracja referencyjna (jeden host)

Wszystkie eksperymenty zostały zaprojektowane do uruchomienia na pojedynczej maszynie wirtualnej lub fizycznej. Konfiguracja referencyjna:

| Parametr | Wartość |
|----------|---------|
| CPU | 8 vCPU (Intel Xeon Cascade Lake lub równoważne) |
| RAM | 16 GB DDR4 |
| Dysk | SSD 50 GB (dane, obrazy Docker, wyniki) |
| OS | Ubuntu 22.04 LTS, kernel 5.15+ |
| Docker Engine | 25.0+ |
| JVM | OpenJDK 21 LTS (Eclipse Temurin) |

## Limity zasobów dla kontenerów

W obecnej konfiguracji (bez explicit limits w `docker-compose.yml`) kontenery dzielą zasoby hosta. Można dodać limity:

```yaml
# Przykład w docker-compose.yml:
services:
  monolith:
    deploy:
      resources:
        limits:
          memory: 2G
          cpus: '4.0'
```

Dla wariantu B sumarycznie 5 serwisów + Kafka + 4 Postgres = ~10 procesów konkurujących o te same 8 vCPU. To jest świadome ograniczenie (sekcja 4.8 pracy).

## Dlaczego ten setup zaniża wyniki mikroserwisów

Mikroserwisy są projektowane dla wdrożenia rozproszonego. Uruchomienie 5 serwisów na jednej maszynie:
- Wprowadza narzut TCP/serializacji bez korzyści izolacji zasobów
- Wszystkie serwisy konkurują o tą samą pulę CPU
- Kafka, Postgres ×4 i Spring Boot ×5 łącznie zajmują ~6-8 GB RAM przy starcie

W realnym wdrożeniu (klaster Kubernetes z 3+ węzłami) przewaga mikroserwisów w skalowalności i odporności byłaby wyraźniejsza. Dlatego wyniki empiryczne pracy traktować należy jako **dolne ograniczenie** korzyści mikroserwisów.

## Alternatywne setupy (rozszerzenie eksperymentu)

Aby wzmocnić wiarygodność wyników, eksperyment można powtórzyć na:

### Setup A: minikube / kind (klaster jednowęzłowy)
```bash
# Konwersja docker-compose → manifesty Kubernetes:
brew install kompose  # lub apt install kompose
kompose convert -f microservices/docker-compose.yml -o k8s/
kubectl apply -f k8s/
```

### Setup B: trzy maszyny VirtualBox / VMware
- VM1: order-service, payment-service, orders-db, payments-db
- VM2: document-service, notification-service, documents-db, notifications-db, kafka
- VM3: api-gateway, prometheus, grafana, k6

### Setup C: chmura publiczna
- 3× t3.medium AWS EC2 (~$0.10/h × 3 = $0.30/h)
- Albo 3× e2-standard-2 GCP (~$0.20/h)

W każdym z tych setupów `docker-compose.yml` należy podzielić na trzy pliki, jeden per maszyna, z uwzględnieniem zewnętrznych adresów Kafka/PostgreSQL.

## Jak udokumentować swój hardware w pracy

Po uruchomieniu eksperymentów dodaj do `experiment-metadata.json` (generowane automatycznie):
- liczbę CPU: `nproc`
- pamięć: `free -h`
- model CPU: `lscpu | grep "Model name"`
- OS: `uname -a`
- Docker: `docker version`

Te informacje można wkleić do tekstu pracy w sekcji 3.5 lub jako załącznik.

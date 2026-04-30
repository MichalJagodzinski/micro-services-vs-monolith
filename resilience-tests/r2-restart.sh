#!/usr/bin/env bash
# R2: Restart pojedynczego komponentu - mierzymy czas niedostępności podczas planowanego restartu
set -euo pipefail

VARIANT="${VARIANT:-monolith}"
REPETITION="${REPETITION:-1}"
RESULTS_DIR="$(dirname "$0")/../load-tests/results"
mkdir -p "$RESULTS_DIR"

OUT_CSV="$RESULTS_DIR/R2_${VARIANT}_rep${REPETITION}.csv"
echo "scenario,variant,repetition,phase,timestamp_ms,http_status,latency_ms" > "$OUT_CSV"

if [[ "$VARIANT" == "monolith" ]]; then
    SERVICE_NAME="monolith"
    COMPOSE_DIR="$(dirname "$0")/../monolith"
else
    SERVICE_NAME="payment-service"
    COMPOSE_DIR="$(dirname "$0")/../microservices"
fi
BASE_URL="http://localhost:8080"

probe() {
    local phase=$1
    local start_ms=$(date +%s%3N)
    local status
    status=$(curl -s -o /dev/null -w "%{http_code}" -m 5 \
        -X POST -H "Content-Type: application/json" \
        -d '{"customerId":"r2-probe","productId":"p1","quantity":1,"unitPrice":1}' \
        "$BASE_URL/api/orders" 2>/dev/null || echo "000")
    local end_ms=$(date +%s%3N)
    echo "R2,$VARIANT,$REPETITION,$phase,$end_ms,$status,$((end_ms - start_ms))" >> "$OUT_CSV"
}

echo "[$(date)] R2 starting"

# Baseline
for i in {1..5}; do probe "baseline"; sleep 1; done

# Restart
RESTART_TS=$(date +%s%3N)
(cd "$COMPOSE_DIR" && docker compose restart "$SERVICE_NAME")
echo "R2,$VARIANT,$REPETITION,restart_initiated,$RESTART_TS,000,0" >> "$OUT_CSV"

# Probe until recovery
RECOVERY_TS=""
for i in {1..120}; do
    probe "recovery"
    last_status=$(tail -1 "$OUT_CSV" | cut -d',' -f6)
    if [[ "$last_status" == "200" || "$last_status" == "201" ]]; then
        RECOVERY_TS=$(date +%s%3N)
        break
    fi
    sleep 1
done

if [[ -n "$RECOVERY_TS" ]]; then
    MTTR_MS=$((RECOVERY_TS - RESTART_TS))
    echo "R2,$VARIANT,$REPETITION,mttr,${MTTR_MS},MTTR_MS,$((MTTR_MS / 1000))" >> "$OUT_CSV"
    echo "[$(date)] MTTR: $((MTTR_MS / 1000))s"
fi

# Post-recovery
for i in {1..5}; do probe "stable"; sleep 1; done

echo "[$(date)] R2 complete: $OUT_CSV"

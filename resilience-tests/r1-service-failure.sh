#!/usr/bin/env bash
# R1: Awaria pojedynczego komponentu - mierzymy MTTR (Mean Time To Recovery)
# - Monolit: zatrzymujemy całą aplikację
# - Mikroserwisy: zatrzymujemy tylko serwis płatności
#
# Wynik zapisywany w results/R1_<variant>_rep<N>.csv

set -euo pipefail

VARIANT="${VARIANT:-monolith}"
REPETITION="${REPETITION:-1}"
RESULTS_DIR="$(dirname "$0")/../load-tests/results"
mkdir -p "$RESULTS_DIR"

OUT_CSV="$RESULTS_DIR/R1_${VARIANT}_rep${REPETITION}.csv"
LOG="$RESULTS_DIR/R1_${VARIANT}_rep${REPETITION}.log"

echo "scenario,variant,repetition,phase,timestamp_ms,http_status,latency_ms" > "$OUT_CSV"

if [[ "$VARIANT" == "monolith" ]]; then
    BASE_URL="http://localhost:8080"
    SERVICE_NAME="monolith"
    COMPOSE_DIR="$(dirname "$0")/../monolith"
else
    BASE_URL="http://localhost:8080"
    SERVICE_NAME="payment-service"
    COMPOSE_DIR="$(dirname "$0")/../microservices"
fi

probe() {
    local phase=$1
    local start_ms=$(date +%s%3N)
    local body='{"customerId":"r1-probe","productId":"prod-1","quantity":1,"unitPrice":9.99}'
    local status
    status=$(curl -s -o /dev/null -w "%{http_code}" -m 5 \
        -X POST -H "Content-Type: application/json" -d "$body" \
        "$BASE_URL/api/orders" 2>/dev/null || echo "000")
    local end_ms=$(date +%s%3N)
    local latency=$((end_ms - start_ms))
    echo "R1,$VARIANT,$REPETITION,$phase,$end_ms,$status,$latency" >> "$OUT_CSV"
}

{
    echo "[$(date)] R1 starting: variant=$VARIANT rep=$REPETITION"

    # Phase 1: baseline (10 probes over ~10s)
    echo "[$(date)] Phase 1: baseline"
    for i in {1..10}; do
        probe "baseline"
        sleep 1
    done

    # Phase 2: kill the service
    echo "[$(date)] Phase 2: killing $SERVICE_NAME"
    KILL_TS=$(date +%s%3N)
    (cd "$COMPOSE_DIR" && docker compose stop "$SERVICE_NAME")
    echo "R1,$VARIANT,$REPETITION,killed,$KILL_TS,000,0" >> "$OUT_CSV"

    # Phase 3: probe during outage (10s)
    echo "[$(date)] Phase 3: probing during outage"
    for i in {1..10}; do
        probe "outage"
        sleep 1
    done

    # Phase 4: restart the service
    echo "[$(date)] Phase 4: starting $SERVICE_NAME"
    START_TS=$(date +%s%3N)
    (cd "$COMPOSE_DIR" && docker compose start "$SERVICE_NAME")
    echo "R1,$VARIANT,$REPETITION,started,$START_TS,000,0" >> "$OUT_CSV"

    # Phase 5: probe until recovery (max 5 minutes)
    echo "[$(date)] Phase 5: waiting for recovery"
    RECOVERY_TS=""
    for i in {1..150}; do
        probe "recovery"
        # Check last status
        last_status=$(tail -1 "$OUT_CSV" | cut -d',' -f6)
        if [[ "$last_status" == "200" || "$last_status" == "201" ]]; then
            RECOVERY_TS=$(date +%s%3N)
            echo "R1,$VARIANT,$REPETITION,recovered,$RECOVERY_TS,$last_status,0" >> "$OUT_CSV"
            break
        fi
        sleep 2
    done

    if [[ -n "$RECOVERY_TS" ]]; then
        MTTR_MS=$((RECOVERY_TS - KILL_TS))
        MTTR_S=$((MTTR_MS / 1000))
        echo "[$(date)] MTTR: ${MTTR_S}s (${MTTR_MS}ms)"
        echo "R1,$VARIANT,$REPETITION,mttr,${MTTR_MS},MTTR_MS,${MTTR_S}" >> "$OUT_CSV"
    else
        echo "[$(date)] WARNING: service did not recover within timeout"
    fi

    # Phase 6: post-recovery stability (10 probes)
    echo "[$(date)] Phase 6: post-recovery stability"
    for i in {1..10}; do
        probe "stable"
        sleep 1
    done

    echo "[$(date)] R1 complete. Results: $OUT_CSV"
} 2>&1 | tee "$LOG"

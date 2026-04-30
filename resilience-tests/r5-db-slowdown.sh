#!/usr/bin/env bash
# R5: Spowolnienie sieci - bandwidth throttle.
#
# Ogranicza przepustowość kanału order-service -> payment-service do
# zadanej wartości (domyślnie 100 KB/s). Symuluje sytuację gdy infrastruktura
# sieciowa jest przeciążona, ale nie zerwana.

set -euo pipefail

VARIANT="${VARIANT:-monolith}"
REPETITION="${REPETITION:-1}"
RATE_KB="${RATE_KB:-100}"
DURATION_S="${DURATION_S:-180}"

RESULTS_DIR="$(dirname "$0")/../load-tests/results"
mkdir -p "$RESULTS_DIR"
OUT_CSV="$RESULTS_DIR/R5_${VARIANT}_rep${REPETITION}.csv"
LOG="$RESULTS_DIR/R5_${VARIANT}_rep${REPETITION}.log"
echo "scenario,variant,repetition,phase,timestamp_ms,http_status,latency_ms" > "$OUT_CSV"

TOXIPROXY_API="http://localhost:8474"
PROXY_NAME="payment_proxy"
PROBE_BODY='{"customerId":"r5-probe","productId":"prod-1","quantity":1,"unitPrice":9.99}'

probe() {
    local phase=$1
    local start_ms
    start_ms=$(date +%s%3N)
    local status
    status=$(curl -s -o /dev/null -w "%{http_code}" -m 20 \
        -X POST -H "Content-Type: application/json" -d "$PROBE_BODY" \
        "http://localhost:8080/api/orders" 2>/dev/null || echo "000")
    local end_ms
    end_ms=$(date +%s%3N)
    echo "R5,$VARIANT,$REPETITION,$phase,$end_ms,$status,$((end_ms - start_ms))" >> "$OUT_CSV"
}

remove_toxic() {
    curl -s -X DELETE "$TOXIPROXY_API/proxies/$PROXY_NAME/toxics/r5_slow" > /dev/null 2>&1 || true
}

trap remove_toxic EXIT

{
    echo "[$(date)] R5 starting: variant=$VARIANT rep=$REPETITION rate=${RATE_KB}KB/s duration=${DURATION_S}s"

    if [[ "$VARIANT" == "microservices" ]]; then
        if ! curl -sf "$TOXIPROXY_API/proxies/$PROXY_NAME" > /dev/null 2>&1; then
            echo "[$(date)] ERROR: payment_proxy not found in Toxiproxy"
            exit 1
        fi
    fi

    echo "[$(date)] Phase 1: baseline"
    for i in {1..60}; do probe "baseline"; sleep 0.5; done

    if [[ "$VARIANT" == "microservices" ]]; then
        echo "[$(date)] Phase 2: throttling bandwidth to ${RATE_KB}KB/s"
        curl -sf -X POST "$TOXIPROXY_API/proxies/$PROXY_NAME/toxics" \
            -H "Content-Type: application/json" \
            -d "{\"name\":\"r5_slow\",\"type\":\"bandwidth\",\"stream\":\"downstream\",\"toxicity\":1.0,\"attributes\":{\"rate\":$RATE_KB}}" \
            > /dev/null
    else
        echo "[$(date)] Phase 2: control measurement (monolith)"
    fi

    END=$(($(date +%s) + DURATION_S))
    while [[ $(date +%s) -lt $END ]]; do
        probe "throttled"
        sleep 1
    done

    if [[ "$VARIANT" == "microservices" ]]; then
        echo "[$(date)] Phase 3: removing toxic"
        remove_toxic
    fi

    for i in {1..60}; do probe "recovery"; sleep 0.5; done

    echo "[$(date)] R5 complete: $OUT_CSV"

    # Quick stats
    BASELINE_AVG=$(awk -F',' '$4=="baseline" && $7~/^[0-9]+$/ {s+=$7; n++} END {if(n>0) print int(s/n); else print "N/A"}' "$OUT_CSV")
    STRESS_AVG=$(awk -F',' '$4=="throttled" && $7~/^[0-9]+$/ {s+=$7; n++} END {if(n>0) print int(s/n); else print "N/A"}' "$OUT_CSV")
    echo "[$(date)] Avg latency: baseline=${BASELINE_AVG}ms, throttled=${STRESS_AVG}ms"

} 2>&1 | tee "$LOG"

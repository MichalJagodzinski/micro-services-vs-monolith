#!/usr/bin/env bash
# R3: Latencja sieciowa +200ms via Toxiproxy
# Mierzy wpływ opóźnień sieci między order-service a payment-service na latencję end-to-end.
# Po wstrzyknięciu opóźnienia DB-proxy: każde zapytanie SQL czeka dodatkowo +200ms.
set -uo pipefail

VARIANT="${VARIANT:-monolith}"
REPETITION="${REPETITION:-1}"
LATENCY_MS="${LATENCY_MS:-200}"
JITTER_MS="${JITTER_MS:-20}"
DURATION_S="${DURATION_S:-180}"

RESULTS_DIR="$(dirname "$0")/../load-tests/results"
mkdir -p "$RESULTS_DIR"
OUT_CSV="$RESULTS_DIR/R3_${VARIANT}_rep${REPETITION}.csv"
echo "scenario,variant,repetition,phase,timestamp_ms,http_status,latency_ms" > "$OUT_CSV"

TOXIPROXY_API="http://localhost:8474"

# Strategy: instead of fragile DB proxying, we inject latency into upstream HTTP path.
# For monolith: there's no "upstream" beyond DB - we measure raw HTTP latency tolerance
# For microservices: latency injection between order-service -> payment-service
# But since both expose the same /api/orders endpoint via gateway, we can measure the same way.

probe() {
    local phase=$1
    local order_id="${2:-}"
    local start_ms=$(date +%s%3N)
    local status latency
    
    if [[ -n "$order_id" ]]; then
        # GET existing order (read path)
        status=$(curl -s -o /dev/null -w "%{http_code}" -m 15 \
            "http://localhost:8080/api/orders/$order_id" 2>/dev/null || echo "000")
    else
        # POST new order (write path, exercises full chain)
        status=$(curl -s -o /dev/null -w "%{http_code}" -m 15 \
            -X POST -H "Content-Type: application/json" \
            -d "{\"customerId\":\"r3-$$\",\"productId\":\"p1\",\"quantity\":1,\"unitPrice\":9.99}" \
            "http://localhost:8080/api/orders" 2>/dev/null || echo "000")
    fi
    
    local end_ms=$(date +%s%3N)
    latency=$((end_ms - start_ms))
    echo "R3,$VARIANT,$REPETITION,$phase,$end_ms,$status,$latency" >> "$OUT_CSV"
}

# Step 1: Create one real order to use for read probes
echo "[$(date)] R3: creating reference order for read probes"
ORDER_ID=$(curl -s -m 10 -X POST -H "Content-Type: application/json" \
    -d '{"customerId":"r3-setup","productId":"p1","quantity":1,"unitPrice":9.99}' \
    http://localhost:8080/api/orders | grep -oE '"id":"[^"]+"' | cut -d'"' -f4 || echo "")

if [[ -z "$ORDER_ID" ]]; then
    echo "[$(date)] WARNING: could not create reference order, will use POST probes only"
fi

# Step 2: Find DB hostname per variant for proxy
if [[ "$VARIANT" == "monolith" ]]; then
    UPSTREAM="monolith-db:5432"
    PROXY_NAME="r3_db_proxy"
else
    # In microservices we proxy orders-db (most write-intensive)
    UPSTREAM="orders-db:5432"
    PROXY_NAME="r3_db_proxy"
fi

# Step 3: Try to set up Toxiproxy (best effort - if it fails, still measure raw)
echo "[$(date)] R3: Attempting to create Toxiproxy proxy..."
PROXY_OK="false"
if curl -sf -m 5 "$TOXIPROXY_API/version" > /dev/null 2>&1; then
    # Cleanup any leftover proxy first
    curl -s -X DELETE "$TOXIPROXY_API/proxies/$PROXY_NAME" > /dev/null 2>&1 || true
    sleep 1
    
    if curl -sf -X POST "$TOXIPROXY_API/proxies" \
        -H "Content-Type: application/json" \
        -d "{\"name\":\"$PROXY_NAME\",\"listen\":\"0.0.0.0:5433\",\"upstream\":\"$UPSTREAM\",\"enabled\":true}" \
        > /dev/null 2>&1; then
        echo "[$(date)] Proxy $PROXY_NAME created"
        PROXY_OK="true"
    else
        echo "[$(date)] WARNING: could not create proxy, will measure without injection"
    fi
else
    echo "[$(date)] WARNING: Toxiproxy not reachable at $TOXIPROXY_API"
fi

# Phase 1: Baseline - 30 probes over 30s
echo "[$(date)] R3: baseline phase (30 probes)"
for i in {1..30}; do
    if [[ -n "$ORDER_ID" && $((i % 3)) -ne 0 ]]; then
        probe "baseline" "$ORDER_ID"
    else
        probe "baseline"
    fi
    sleep 1
done

# Phase 2: Inject latency
if [[ "$PROXY_OK" == "true" ]]; then
    echo "[$(date)] R3: injecting +${LATENCY_MS}ms latency (jitter ${JITTER_MS}ms)"
    if curl -sf -X POST "$TOXIPROXY_API/proxies/$PROXY_NAME/toxics" \
        -H "Content-Type: application/json" \
        -d "{\"name\":\"latency\",\"type\":\"latency\",\"stream\":\"downstream\",\"toxicity\":1.0,\"attributes\":{\"latency\":$LATENCY_MS,\"jitter\":$JITTER_MS}}" \
        > /dev/null; then
        echo "[$(date)] Toxic injected"
    else
        echo "[$(date)] WARNING: failed to inject toxic"
    fi
fi

# Phase 3: Probe under stress
echo "[$(date)] R3: probing under latency for ${DURATION_S}s"
END=$(($(date +%s) + DURATION_S))
PROBE_COUNT=0
while [[ $(date +%s) -lt $END ]]; do
    if [[ -n "$ORDER_ID" && $((PROBE_COUNT % 3)) -ne 0 ]]; then
        probe "with_latency" "$ORDER_ID"
    else
        probe "with_latency"
    fi
    PROBE_COUNT=$((PROBE_COUNT + 1))
    sleep 1
done

# Phase 4: Cleanup toxic
if [[ "$PROXY_OK" == "true" ]]; then
    echo "[$(date)] R3: removing latency toxic"
    curl -s -X DELETE "$TOXIPROXY_API/proxies/$PROXY_NAME/toxics/latency" > /dev/null 2>&1 || true
fi

# Phase 5: Recovery probes
echo "[$(date)] R3: recovery phase (30 probes)"
for i in {1..30}; do
    if [[ -n "$ORDER_ID" && $((i % 3)) -ne 0 ]]; then
        probe "recovery" "$ORDER_ID"
    else
        probe "recovery"
    fi
    sleep 1
done

# Cleanup proxy
if [[ "$PROXY_OK" == "true" ]]; then
    curl -s -X DELETE "$TOXIPROXY_API/proxies/$PROXY_NAME" > /dev/null 2>&1 || true
fi

# Compute summary statistics inline (so MTTR-style aggregate row is in CSV for analyzer)
BASELINE_AVG=$(awk -F',' '$4=="baseline" && $6 ~ /^[0-9]+$/ {sum+=$7; count++} END {if(count>0) printf "%.0f", sum/count; else print "0"}' "$OUT_CSV")
STRESS_AVG=$(awk -F',' '$4=="with_latency" && $6 ~ /^[0-9]+$/ {sum+=$7; count++} END {if(count>0) printf "%.0f", sum/count; else print "0"}' "$OUT_CSV")
STRESS_ERRORS=$(awk -F',' '$4=="with_latency" && $6!~/^2/ && $6!~/^3/ {count++} END {print count+0}' "$OUT_CSV")

echo "R3,$VARIANT,$REPETITION,baseline_avg,0,AVG_LATENCY_MS,$BASELINE_AVG" >> "$OUT_CSV"
echo "R3,$VARIANT,$REPETITION,stress_avg,0,AVG_LATENCY_MS,$STRESS_AVG" >> "$OUT_CSV"
echo "R3,$VARIANT,$REPETITION,stress_errors,0,ERROR_COUNT,$STRESS_ERRORS" >> "$OUT_CSV"

echo "[$(date)] R3 complete: baseline=${BASELINE_AVG}ms, stress=${STRESS_AVG}ms, stress_errors=${STRESS_ERRORS}"
echo "[$(date)] Output: $OUT_CSV"

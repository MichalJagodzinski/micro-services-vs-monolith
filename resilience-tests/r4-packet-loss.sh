#!/usr/bin/env bash
# R4: Utrata pakietów / spowolnienie połączeń via Toxiproxy
# Symuluje niestabilną sieć: część połączeń bardzo spowolnionych zamiast prostego dropa
# (Toxiproxy nie wspiera prostego packet loss, więc używamy "slow_close" lub "limit_data")
set -uo pipefail

VARIANT="${VARIANT:-monolith}"
REPETITION="${REPETITION:-1}"
LOSS_PERCENT="${LOSS_PERCENT:-5}"
DURATION_S="${DURATION_S:-180}"

RESULTS_DIR="$(dirname "$0")/../load-tests/results"
mkdir -p "$RESULTS_DIR"
OUT_CSV="$RESULTS_DIR/R4_${VARIANT}_rep${REPETITION}.csv"
echo "scenario,variant,repetition,phase,timestamp_ms,http_status,latency_ms" > "$OUT_CSV"

TOXIPROXY_API="http://localhost:8474"

if [[ "$VARIANT" == "monolith" ]]; then
    UPSTREAM="monolith-db:5432"
else
    UPSTREAM="orders-db:5432"
fi
PROXY_NAME="r4_db_proxy"

# Setup proxy
echo "[$(date)] R4: creating proxy $PROXY_NAME -> $UPSTREAM"
PROXY_OK="false"
if curl -sf -m 5 "$TOXIPROXY_API/version" > /dev/null 2>&1; then
    curl -s -X DELETE "$TOXIPROXY_API/proxies/$PROXY_NAME" > /dev/null 2>&1 || true
    sleep 1
    if curl -sf -X POST "$TOXIPROXY_API/proxies" \
        -H "Content-Type: application/json" \
        -d "{\"name\":\"$PROXY_NAME\",\"listen\":\"0.0.0.0:5434\",\"upstream\":\"$UPSTREAM\",\"enabled\":true}" \
        > /dev/null 2>&1; then
        PROXY_OK="true"
        echo "[$(date)] Proxy created"
    fi
else
    echo "[$(date)] WARNING: Toxiproxy not reachable"
fi

probe() {
    local phase=$1
    local start_ms=$(date +%s%3N)
    local status
    status=$(curl -s -o /dev/null -w "%{http_code}" -m 15 \
        -X POST -H "Content-Type: application/json" \
        -d "{\"customerId\":\"r4-$$\",\"productId\":\"p1\",\"quantity\":1,\"unitPrice\":1}" \
        "http://localhost:8080/api/orders" 2>/dev/null || echo "000")
    local end_ms=$(date +%s%3N)
    echo "R4,$VARIANT,$REPETITION,$phase,$end_ms,$status,$((end_ms - start_ms))" >> "$OUT_CSV"
}

# Phase 1: Baseline
echo "[$(date)] R4: baseline phase (30 probes)"
for i in {1..30}; do
    probe "baseline"
    sleep 1
done

# Phase 2: Inject 'slow_close' toxic - simulates dropped connections more accurately
# slow_close delays TCP FIN, causing connections to hang. Combined with toxicity,
# only a fraction of connections are affected = realistic packet loss simulation.
INJECTED="false"
if [[ "$PROXY_OK" == "true" ]]; then
    TOXICITY=$(awk "BEGIN { printf \"%.2f\", $LOSS_PERCENT / 100 }")
    echo "[$(date)] R4: injecting connection failures (toxicity=$TOXICITY)"
    if curl -sf -X POST "$TOXIPROXY_API/proxies/$PROXY_NAME/toxics" \
        -H "Content-Type: application/json" \
        -d "{\"name\":\"reset\",\"type\":\"reset_peer\",\"stream\":\"downstream\",\"toxicity\":$TOXICITY,\"attributes\":{\"timeout\":0}}" \
        > /dev/null 2>&1; then
        INJECTED="true"
        echo "[$(date)] reset_peer toxic injected (resets ${LOSS_PERCENT}% of connections)"
    else
        echo "[$(date)] WARNING: failed to inject reset_peer"
    fi
fi

# Phase 3: Probe under loss conditions - explicitly named so it's not lost
echo "[$(date)] R4: probing under packet loss for ${DURATION_S}s..."
PROBE_PHASE="with_loss"
[[ "$INJECTED" != "true" ]] && PROBE_PHASE="loss_skipped"

PROBE_COUNT=0
END=$(($(date +%s) + DURATION_S))
while [[ $(date +%s) -lt $END ]]; do
    probe "$PROBE_PHASE"
    PROBE_COUNT=$((PROBE_COUNT + 1))
    sleep 1
done
echo "[$(date)] Recorded $PROBE_COUNT probes during '$PROBE_PHASE' phase"

# Phase 4: Cleanup
if [[ "$INJECTED" == "true" ]]; then
    echo "[$(date)] R4: removing toxic"
    curl -s -X DELETE "$TOXIPROXY_API/proxies/$PROXY_NAME/toxics/reset" > /dev/null 2>&1 || true
fi

# Phase 5: Recovery
echo "[$(date)] R4: recovery phase (30 probes)"
for i in {1..30}; do
    probe "recovery"
    sleep 1
done

# Cleanup proxy
if [[ "$PROXY_OK" == "true" ]]; then
    curl -s -X DELETE "$TOXIPROXY_API/proxies/$PROXY_NAME" > /dev/null 2>&1 || true
fi

# Summary statistics
BASELINE_ERRS=$(awk -F',' '$4=="baseline" && $6!~/^2/ {count++} END {print count+0}' "$OUT_CSV")
STRESS_ERRS=$(awk -F',' '$4=="with_loss" && $6!~/^2/ {count++} END {print count+0}' "$OUT_CSV")
STRESS_TOTAL=$(awk -F',' '$4=="with_loss" {count++} END {print count+0}' "$OUT_CSV")
STRESS_AVG=$(awk -F',' '$4=="with_loss" && $6 ~ /^[0-9]+$/ {sum+=$7; count++} END {if(count>0) printf "%.0f", sum/count; else print "0"}' "$OUT_CSV")

echo "R4,$VARIANT,$REPETITION,baseline_errors,0,ERROR_COUNT,$BASELINE_ERRS" >> "$OUT_CSV"
echo "R4,$VARIANT,$REPETITION,stress_total,0,TOTAL_PROBES,$STRESS_TOTAL" >> "$OUT_CSV"
echo "R4,$VARIANT,$REPETITION,stress_errors,0,ERROR_COUNT,$STRESS_ERRS" >> "$OUT_CSV"
echo "R4,$VARIANT,$REPETITION,stress_avg,0,AVG_LATENCY_MS,$STRESS_AVG" >> "$OUT_CSV"

echo "[$(date)] R4 complete:"
echo "  Baseline errors: $BASELINE_ERRS"
echo "  Stress: $STRESS_ERRS / $STRESS_TOTAL errors, avg latency ${STRESS_AVG}ms"
echo "  Output: $OUT_CSV"

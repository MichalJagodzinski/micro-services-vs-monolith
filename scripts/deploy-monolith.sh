#!/usr/bin/env bash
# Pomiar metryk DORA dla wariantu monolitycznego
# Mierzy: czas budowania (build), czas wdrożenia (deploy), całkowity lead time
set -euo pipefail

REPETITION="${REPETITION:-1}"
RESULTS_DIR="$(dirname "$0")/../load-tests/results"
mkdir -p "$RESULTS_DIR"
OUT_CSV="$RESULTS_DIR/deploy_monolith_rep${REPETITION}.csv"

if [[ ! -f "$OUT_CSV" ]]; then
    echo "deployment_id,variant,repetition,phase,duration_ms,timestamp_ms,success" > "$OUT_CSV"
fi

DEPLOYMENT_ID="dep-$(date +%s%3N)"
COMPOSE_DIR="$(dirname "$0")/../monolith"

echo "[$(date)] Starting deployment $DEPLOYMENT_ID"
LEAD_START=$(date +%s%3N)

# Phase 1: Build artifact (Gradle)
echo "[$(date)] Phase 1: gradle bootJar"
BUILD_START=$(date +%s%3N)
SUCCESS="true"
(cd "$COMPOSE_DIR" && docker compose build monolith) || SUCCESS="false"
BUILD_END=$(date +%s%3N)
BUILD_MS=$((BUILD_END - BUILD_START))
echo "$DEPLOYMENT_ID,monolith,$REPETITION,build,$BUILD_MS,$BUILD_END,$SUCCESS" >> "$OUT_CSV"
echo "[$(date)] Build: ${BUILD_MS}ms"

# Phase 2: Deploy (recreate container)
echo "[$(date)] Phase 2: deploy (compose up)"
DEPLOY_START=$(date +%s%3N)
(cd "$COMPOSE_DIR" && docker compose up -d --force-recreate monolith) || SUCCESS="false"

# Wait for healthy
HEALTH_OK="false"
for i in {1..60}; do
    if curl -sf -m 2 http://localhost:8080/actuator/health 2>/dev/null | grep -q '"UP"'; then
        HEALTH_OK="true"
        break
    fi
    sleep 2
done
DEPLOY_END=$(date +%s%3N)
DEPLOY_MS=$((DEPLOY_END - DEPLOY_START))
[[ "$HEALTH_OK" == "false" ]] && SUCCESS="false"
echo "$DEPLOYMENT_ID,monolith,$REPETITION,deploy,$DEPLOY_MS,$DEPLOY_END,$SUCCESS" >> "$OUT_CSV"
echo "[$(date)] Deploy: ${DEPLOY_MS}ms (healthy=$HEALTH_OK)"

# Phase 3: Lead time = total
LEAD_END=$(date +%s%3N)
LEAD_MS=$((LEAD_END - LEAD_START))
echo "$DEPLOYMENT_ID,monolith,$REPETITION,lead_time,$LEAD_MS,$LEAD_END,$SUCCESS" >> "$OUT_CSV"
echo "[$(date)] Lead time: ${LEAD_MS}ms (success=$SUCCESS)"
echo "[$(date)] Results: $OUT_CSV"

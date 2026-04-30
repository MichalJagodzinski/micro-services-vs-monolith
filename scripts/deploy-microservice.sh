#!/usr/bin/env bash
# Pomiar metryk DORA dla wariantu mikroserwisowego
# Buduje i wdraża TYLKO jeden wybrany serwis (zazwyczaj order-service)
set -euo pipefail

SERVICE="${SERVICE:-order-service}"
REPETITION="${REPETITION:-1}"
RESULTS_DIR="$(dirname "$0")/../load-tests/results"
mkdir -p "$RESULTS_DIR"
OUT_CSV="$RESULTS_DIR/deploy_microservices_${SERVICE}_rep${REPETITION}.csv"

if [[ ! -f "$OUT_CSV" ]]; then
    echo "deployment_id,variant,service,repetition,phase,duration_ms,timestamp_ms,success" > "$OUT_CSV"
fi

DEPLOYMENT_ID="dep-$(date +%s%3N)"
COMPOSE_DIR="$(dirname "$0")/../microservices"

echo "[$(date)] Deployment $DEPLOYMENT_ID for service=$SERVICE"
LEAD_START=$(date +%s%3N)

# Phase 1: Build only this service
BUILD_START=$(date +%s%3N)
SUCCESS="true"
(cd "$COMPOSE_DIR" && docker compose build "$SERVICE") || SUCCESS="false"
BUILD_END=$(date +%s%3N)
BUILD_MS=$((BUILD_END - BUILD_START))
echo "$DEPLOYMENT_ID,microservices,$SERVICE,$REPETITION,build,$BUILD_MS,$BUILD_END,$SUCCESS" >> "$OUT_CSV"
echo "[$(date)] Build $SERVICE: ${BUILD_MS}ms"

# Phase 2: Deploy this service
DEPLOY_START=$(date +%s%3N)
(cd "$COMPOSE_DIR" && docker compose up -d --force-recreate --no-deps "$SERVICE") || SUCCESS="false"

# Wait for healthy - port mapping depends on service
case "$SERVICE" in
    order-service) PORT=8081 ;;
    payment-service) PORT=8082 ;;
    document-service) PORT=8083 ;;
    notification-service) PORT=8084 ;;
    api-gateway) PORT=8080 ;;
    *) PORT=8080 ;;
esac

HEALTH_OK="false"
for i in {1..60}; do
    if (cd "$COMPOSE_DIR" && docker compose exec -T "$SERVICE" curl -sf -m 2 "http://localhost:$PORT/actuator/health" 2>/dev/null | grep -q '"UP"'); then
        HEALTH_OK="true"
        break
    fi
    sleep 2
done
DEPLOY_END=$(date +%s%3N)
DEPLOY_MS=$((DEPLOY_END - DEPLOY_START))
[[ "$HEALTH_OK" == "false" ]] && SUCCESS="false"
echo "$DEPLOYMENT_ID,microservices,$SERVICE,$REPETITION,deploy,$DEPLOY_MS,$DEPLOY_END,$SUCCESS" >> "$OUT_CSV"
echo "[$(date)] Deploy: ${DEPLOY_MS}ms (healthy=$HEALTH_OK)"

LEAD_END=$(date +%s%3N)
LEAD_MS=$((LEAD_END - LEAD_START))
echo "$DEPLOYMENT_ID,microservices,$SERVICE,$REPETITION,lead_time,$LEAD_MS,$LEAD_END,$SUCCESS" >> "$OUT_CSV"
echo "[$(date)] Lead: ${LEAD_MS}ms (success=$SUCCESS)"

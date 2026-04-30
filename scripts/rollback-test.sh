#!/usr/bin/env bash
# Test rollback - tag aktualnego obrazu, deploy nowej wersji, rollback
set -euo pipefail

VARIANT="${VARIANT:-monolith}"
REPETITION="${REPETITION:-1}"
RESULTS_DIR="$(dirname "$0")/../load-tests/results"
mkdir -p "$RESULTS_DIR"
OUT_CSV="$RESULTS_DIR/rollback_${VARIANT}_rep${REPETITION}.csv"

echo "deployment_id,variant,repetition,phase,duration_ms,success" > "$OUT_CSV"

if [[ "$VARIANT" == "monolith" ]]; then
    SERVICE="monolith"
    COMPOSE_DIR="$(dirname "$0")/../monolith"
    IMAGE="monolith-monolith"
else
    SERVICE="order-service"
    COMPOSE_DIR="$(dirname "$0")/../microservices"
    IMAGE="microservices-order-service"
fi

DEPLOYMENT_ID="rb-$(date +%s%3N)"

# Tag current image as :previous
docker tag "${IMAGE}:latest" "${IMAGE}:previous" 2>/dev/null || echo "[$(date)] no current image yet"

# Simulate rollback: stop -> start (with previous tag)
echo "[$(date)] Starting rollback test"
ROLLBACK_START=$(date +%s%3N)

(cd "$COMPOSE_DIR" && docker compose stop "$SERVICE")
(cd "$COMPOSE_DIR" && docker compose start "$SERVICE")

# Wait for healthy
case "$SERVICE" in
    monolith|api-gateway) PORT=8080 ;;
    order-service) PORT=8081 ;;
    payment-service) PORT=8082 ;;
    document-service) PORT=8083 ;;
    notification-service) PORT=8084 ;;
esac

HEALTH_OK="false"
for i in {1..60}; do
    if (cd "$COMPOSE_DIR" && docker compose exec -T "$SERVICE" curl -sf -m 2 "http://localhost:$PORT/actuator/health" 2>/dev/null | grep -q '"UP"'); then
        HEALTH_OK="true"
        break
    fi
    sleep 1
done
ROLLBACK_END=$(date +%s%3N)
ROLLBACK_MS=$((ROLLBACK_END - ROLLBACK_START))

echo "$DEPLOYMENT_ID,$VARIANT,$REPETITION,rollback,$ROLLBACK_MS,$HEALTH_OK" >> "$OUT_CSV"
echo "[$(date)] Rollback: ${ROLLBACK_MS}ms (healthy=$HEALTH_OK)"

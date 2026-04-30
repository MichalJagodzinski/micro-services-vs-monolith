#!/usr/bin/env bash
# Czeka aż wszystkie kontenery są zdrowe (status: healthy w docker compose).
# Lepsze niż "sleep 120" - sprawdza realny stan zamiast czekać sztywny czas.
#
# Use:
#   cd microservices && docker compose up -d
#   bash ../scripts/wait-for-stack.sh microservices

set -euo pipefail

VARIANT="${1:-microservices}"
MAX_WAIT_S="${MAX_WAIT_S:-300}"   # 5 minutes max

if [[ "$VARIANT" == "monolith" ]]; then
    REQUIRED=("monolith-db" "monolith")
elif [[ "$VARIANT" == "microservices" ]]; then
    REQUIRED=("orders-db" "payments-db" "documents-db" "notifications-db" \
              "kafka" "order-service" "payment-service" "document-service" \
              "notification-service" "api-gateway")
else
    echo "Unknown variant: $VARIANT (expected: monolith|microservices)"
    exit 1
fi

echo "Waiting for $VARIANT stack to be healthy (timeout ${MAX_WAIT_S}s)..."

START=$(date +%s)
while true; do
    NOW=$(date +%s)
    ELAPSED=$((NOW - START))
    if [[ $ELAPSED -gt $MAX_WAIT_S ]]; then
        echo ""
        echo "TIMEOUT: stack not healthy after ${MAX_WAIT_S}s"
        echo "Current state:"
        docker compose ps
        exit 1
    fi

    ALL_HEALTHY=true
    for SVC in "${REQUIRED[@]}"; do
        STATE=$(docker inspect --format='{{.State.Health.Status}}' "$SVC" 2>/dev/null || echo "missing")
        if [[ "$STATE" != "healthy" ]]; then
            ALL_HEALTHY=false
            break
        fi
    done

    if $ALL_HEALTHY; then
        echo ""
        echo "All services healthy after ${ELAPSED}s"
        exit 0
    fi

    printf "."
    sleep 5
done

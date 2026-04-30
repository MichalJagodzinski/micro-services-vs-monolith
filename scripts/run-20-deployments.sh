#!/usr/bin/env bash
# Symulacja 20 wdrożeń w celu zebrania metryk DORA (lead time, częstotliwość)
# Dla każdego wariantu (monolith, microservices) wykonuje 20 wdrożeń sekwencyjnie
set -euo pipefail

VARIANT="${VARIANT:-monolith}"
COUNT="${COUNT:-20}"
SLEEP_BETWEEN_S="${SLEEP_BETWEEN_S:-30}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

echo "[$(date)] Running $COUNT deployments for variant=$VARIANT"

FAILED_COUNT=0
for i in $(seq 1 "$COUNT"); do
    echo ""
    echo "================================================================"
    echo "Deployment $i / $COUNT (variant=$VARIANT)"
    echo "================================================================"

    REPETITION=$i
    export REPETITION

    if [[ "$VARIANT" == "monolith" ]]; then
        if ! "$SCRIPT_DIR/deploy-monolith.sh"; then
            FAILED_COUNT=$((FAILED_COUNT + 1))
        fi
    else
        # Rotate which service we deploy (more realistic)
        SERVICES=("order-service" "payment-service" "document-service" "notification-service")
        SERVICE_INDEX=$(( (i - 1) % 4 ))
        export SERVICE="${SERVICES[$SERVICE_INDEX]}"
        if ! "$SCRIPT_DIR/deploy-microservice.sh"; then
            FAILED_COUNT=$((FAILED_COUNT + 1))
        fi
    fi

    sleep "$SLEEP_BETWEEN_S"
done

echo ""
echo "================================================================"
echo "Summary: $COUNT deployments completed, $FAILED_COUNT failed"
echo "Failure rate: $(echo "scale=2; $FAILED_COUNT * 100 / $COUNT" | bc)%"
echo "================================================================"

#!/usr/bin/env bash
# Szybki smoke test - sprawdza czy stack działa zanim odpalisz długie testy obciążeniowe.
# Używaj po `docker compose up -d` przed `k6 run`.
#
# Use:
#   bash scripts/smoke-test.sh

set -euo pipefail

BASE_URL="${BASE_URL:-http://localhost:8080}"

echo "=== Smoke test: $BASE_URL ==="

# 1. Health check
echo ""
echo "[1/4] Gateway health..."
HEALTH=$(curl -sf -m 5 "$BASE_URL/actuator/health" || echo "FAIL")
if echo "$HEALTH" | grep -q '"UP"'; then
    echo "  OK: gateway is UP"
else
    echo "  FAIL: $HEALTH"
    echo "  >> Run: docker compose ps  - check what's down"
    exit 1
fi

# 2. POST a sample order
echo ""
echo "[2/4] Create order via gateway..."
RESP=$(curl -s -m 10 -w "\n%{http_code}" -X POST "$BASE_URL/api/orders" \
    -H "Content-Type: application/json" \
    -d '{"customerId":"smoke-test","productId":"prod-1","quantity":2,"unitPrice":19.99}')
STATUS=$(echo "$RESP" | tail -n1)
BODY=$(echo "$RESP" | head -n-1)

if [[ "$STATUS" == "200" || "$STATUS" == "201" ]]; then
    ORDER_ID=$(echo "$BODY" | grep -oE '"id":"[^"]+"' | cut -d'"' -f4)
    ORDER_STATUS=$(echo "$BODY" | grep -oE '"status":"[^"]+"' | cut -d'"' -f4)
    echo "  OK: order created (id=$ORDER_ID, status=$ORDER_STATUS)"
else
    echo "  FAIL: HTTP $STATUS"
    echo "  Body: $BODY"
    echo "  >> Run: docker compose logs --tail=100 api-gateway  AND  docker compose logs --tail=100 order-service"
    exit 1
fi

# 3. GET that order back
echo ""
echo "[3/4] Read order back via gateway..."
sleep 1
GET_STATUS=$(curl -s -o /dev/null -w "%{http_code}" -m 5 "$BASE_URL/api/orders/$ORDER_ID")
if [[ "$GET_STATUS" == "200" ]]; then
    echo "  OK: order readable"
else
    echo "  FAIL: HTTP $GET_STATUS"
    exit 1
fi

# 4. Multiple sequential calls (catches intermittent issues)
echo ""
echo "[4/4] 10 sequential POSTs (looking for intermittent failures)..."
SUCCESS=0
FAILED=0
for i in {1..10}; do
    S=$(curl -s -o /dev/null -w "%{http_code}" -m 10 -X POST "$BASE_URL/api/orders" \
        -H "Content-Type: application/json" \
        -d "{\"customerId\":\"smoke-$i\",\"productId\":\"p$i\",\"quantity\":1,\"unitPrice\":9.99}")
    if [[ "$S" == "200" || "$S" == "201" ]]; then
        SUCCESS=$((SUCCESS + 1))
    else
        FAILED=$((FAILED + 1))
        echo "  Request $i: HTTP $S"
    fi
done
echo "  Result: $SUCCESS/10 succeeded"

if [[ $SUCCESS -lt 8 ]]; then
    echo ""
    echo "FAIL: less than 80% success rate. Stack is unstable - do NOT run k6 yet."
    echo "Diagnostics:"
    echo "  docker compose ps"
    echo "  docker compose logs --tail=200 api-gateway"
    echo "  docker compose logs --tail=200 order-service"
    echo "  docker compose logs --tail=200 payment-service"
    exit 1
fi

echo ""
echo "==================================="
echo "Smoke test PASSED. Ready for k6."
echo "==================================="

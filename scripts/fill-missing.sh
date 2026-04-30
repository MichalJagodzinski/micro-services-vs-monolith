#!/usr/bin/env bash
# Skrypt uzupełniający - sprawdza co jest w results/ i odpala TYLKO brakujące testy.
# Idealnie po nieudanej nocy z run-all-experiments.sh.
#
# Use:
#   bash scripts/fill-missing.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RESULTS_DIR="$REPO_ROOT/load-tests/results"

LOAD_REPS="${LOAD_REPS:-3}"
RESILIENCE_REPS="${RESILIENCE_REPS:-3}"

# Find what's missing
MISSING_LOAD=()
MISSING_RES=()

for V in monolith microservices; do
    for S in S1 S2 S3; do
        for R in $(seq 1 "$LOAD_REPS"); do
            if ! find "$RESULTS_DIR" -name "${S}_${V}_rep${R}_*.json" 2>/dev/null | grep -q .; then
                MISSING_LOAD+=("${S}|${V}|${R}")
            fi
        done
    done
    
    for T in R1 R2 R3 R4 R5; do
        for R in $(seq 1 "$RESILIENCE_REPS"); do
            f="$RESULTS_DIR/${T}_${V}_rep${R}.csv"
            if [[ ! -f "$f" ]] || [[ "$(wc -l < "$f")" -lt 6 ]]; then
                MISSING_RES+=("${T}|${V}|${R}")
            fi
        done
    done
done

echo "================================================================"
echo "Missing data analysis"
echo "================================================================"
echo "Load tests missing: ${#MISSING_LOAD[@]}"
for x in "${MISSING_LOAD[@]}"; do echo "  - $x"; done
echo ""
echo "Resilience tests missing/incomplete: ${#MISSING_RES[@]}"
for x in "${MISSING_RES[@]}"; do echo "  - $x"; done
echo ""

if [[ ${#MISSING_LOAD[@]} -eq 0 && ${#MISSING_RES[@]} -eq 0 ]]; then
    echo "Nothing to do - all data is present!"
    exit 0
fi

echo "Estimated time: ~$((${#MISSING_LOAD[@]} * 32 + ${#MISSING_RES[@]} * 5)) minutes"
echo "Press Enter to continue, Ctrl+C to abort..."
read -r

# Group missing tests by variant - run all monolith first, then microservices
for VARIANT in monolith microservices; do
    LOAD_FOR_VARIANT=()
    RES_FOR_VARIANT=()
    
    for x in "${MISSING_LOAD[@]}"; do
        IFS='|' read -r s v r <<< "$x"
        [[ "$v" == "$VARIANT" ]] && LOAD_FOR_VARIANT+=("$s|$r")
    done
    for x in "${MISSING_RES[@]}"; do
        IFS='|' read -r t v r <<< "$x"
        [[ "$v" == "$VARIANT" ]] && RES_FOR_VARIANT+=("$t|$r")
    done
    
    if [[ ${#LOAD_FOR_VARIANT[@]} -eq 0 && ${#RES_FOR_VARIANT[@]} -eq 0 ]]; then
        echo "[$(date)] $VARIANT: nothing to fill"
        continue
    fi
    
    echo ""
    echo "================================================================"
    echo "Filling for $VARIANT (load: ${#LOAD_FOR_VARIANT[@]}, resilience: ${#RES_FOR_VARIANT[@]})"
    echo "================================================================"
    
    if [[ "$VARIANT" == "monolith" ]]; then
        (cd "$REPO_ROOT/monolith" && docker compose up -d --build)
    else
        (cd "$REPO_ROOT/microservices" && docker compose up -d --build)
    fi
    
    if ! bash "$REPO_ROOT/scripts/wait-for-stack.sh" "$VARIANT"; then
        echo "[$(date)] ERROR: $VARIANT did not become healthy, skipping"
        continue
    fi
    sleep 90
    if ! bash "$REPO_ROOT/scripts/smoke-test.sh"; then
        echo "[$(date)] ERROR: smoke test failed for $VARIANT, skipping"
        continue
    fi
    
    # Run missing load tests
    for entry in "${LOAD_FOR_VARIANT[@]}"; do
        IFS='|' read -r S R <<< "$entry"
        case "$S" in
            S1) script="s1-profile-80-20.js" ;;
            S2) script="s2-profile-50-50.js" ;;
            S3) script="s3-spike.js" ;;
        esac
        
        echo ""
        echo "[$(date)] Running $S / $VARIANT / rep=$R"
        cd "$REPO_ROOT/load-tests"
        VARIANT="$VARIANT" REPETITION="$R" k6 run \
            -e VARIANT="$VARIANT" \
            -e REPETITION="$R" \
            -e BASE_URL="http://localhost:8080" \
            "scenarios/$script" || echo "[WARN] $S/$VARIANT/rep$R failed"
        sleep 30
    done
    
    # Run missing resilience tests
    for entry in "${RES_FOR_VARIANT[@]}"; do
        IFS='|' read -r T R <<< "$entry"
        case "$T" in
            R1) script="r1-service-failure.sh" ;;
            R2) script="r2-restart.sh" ;;
            R3) script="r3-network-latency.sh" ;;
            R4) script="r4-packet-loss.sh" ;;
            R5) script="r5-db-slowdown.sh" ;;
        esac
        
        echo ""
        echo "[$(date)] Running $T / $VARIANT / rep=$R"
        VARIANT="$VARIANT" REPETITION="$R" \
            bash "$REPO_ROOT/resilience-tests/$script" || echo "[WARN] $T/$VARIANT/rep$R failed"
        sleep 15
    done
    
    if [[ "$VARIANT" == "monolith" ]]; then
        (cd "$REPO_ROOT/monolith" && docker compose down -v)
    else
        (cd "$REPO_ROOT/microservices" && docker compose down -v)
    fi
done

echo ""
echo "================================================================"
echo "Done. Re-check completeness:"
echo "  bash scripts/fill-missing.sh    # should report 'Nothing to do' if complete"
echo "================================================================"

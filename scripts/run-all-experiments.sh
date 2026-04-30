#!/usr/bin/env bash
# Master orchestrator: uruchamia komplet eksperymentów dla obu wariantów.
#
# Hardening v2 (po doświadczeniu z brakującymi danymi):
# - automatyczny retry pojedynczego testu jeśli k6 padnie
# - smoke test po starcie stosu - jeśli nie przejdzie, pomija ten wariant zamiast lecieć z błędami
# - walidacja po każdym teście że plik wynikowy został utworzony
# - na końcu: raport kompletności (lista brakujących plików)
# - kontynuacja po awarii pojedynczego testu (set -e wyłączone na poziomie pętli)
#
# Wymaga: docker compose, k6.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RESULTS_DIR="$REPO_ROOT/load-tests/results"
mkdir -p "$RESULTS_DIR"

LOAD_REPS="${LOAD_REPS:-3}"
RESILIENCE_REPS="${RESILIENCE_REPS:-3}"
DEPLOY_COUNT="${DEPLOY_COUNT:-10}"
WARMUP_S="${WARMUP_S:-90}"

K6_BIN="${K6_BIN:-k6}"

# Master log
MASTER_LOG="$RESULTS_DIR/orchestrator.log"
exec > >(tee -a "$MASTER_LOG") 2>&1

echo ""
echo "================================================================"
echo "Orchestrator started: $(date)"
echo "Config: LOAD_REPS=$LOAD_REPS, RESILIENCE_REPS=$RESILIENCE_REPS, DEPLOY_COUNT=$DEPLOY_COUNT"
echo "================================================================"

# Track failures
FAILED_TESTS=()

start_stack() {
    local variant=$1
    echo ""
    echo "[$(date)] Starting $variant stack..."
    if [[ "$variant" == "monolith" ]]; then
        (cd "$REPO_ROOT/monolith" && docker compose up -d --build)
    else
        (cd "$REPO_ROOT/microservices" && docker compose up -d --build)
    fi
    echo "[$(date)] Waiting for stack to be healthy..."
    if ! bash "$REPO_ROOT/scripts/wait-for-stack.sh" "$variant"; then
        echo "[$(date)] ERROR: $variant stack did not become healthy"
        return 1
    fi
    echo "[$(date)] Warmup ${WARMUP_S}s..."
    sleep "$WARMUP_S"
    
    # Smoke test before running anything
    if ! bash "$REPO_ROOT/scripts/smoke-test.sh"; then
        echo "[$(date)] ERROR: smoke test FAILED for $variant. Skipping this variant entirely."
        return 1
    fi
    return 0
}

stop_stack() {
    local variant=$1
    echo "[$(date)] Stopping $variant stack..."
    if [[ "$variant" == "monolith" ]]; then
        (cd "$REPO_ROOT/monolith" && docker compose down -v) || true
    else
        (cd "$REPO_ROOT/microservices" && docker compose down -v) || true
    fi
    sleep 5
}

restart_stack_if_unhealthy() {
    # Check if any container is not running, if so restart them
    local variant=$1
    local compose_dir
    if [[ "$variant" == "monolith" ]]; then
        compose_dir="$REPO_ROOT/monolith"
    else
        compose_dir="$REPO_ROOT/microservices"
    fi
    
    local unhealthy
    unhealthy=$(cd "$compose_dir" && docker compose ps --format '{{.State}}' | grep -v "running" | wc -l || echo "0")
    if [[ "$unhealthy" -gt 0 ]]; then
        echo "[$(date)] WARNING: detected unhealthy containers, restarting stack..."
        (cd "$compose_dir" && docker compose restart)
        sleep 60
        return 1
    fi
    return 0
}

run_load_scenario() {
    local scenario=$1
    local variant=$2
    local rep=$3
    local script="$REPO_ROOT/load-tests/scenarios/$scenario.js"
    
    # Map scenario file name to filename pattern
    local prefix
    case "$scenario" in
        s1-profile-80-20) prefix="S1" ;;
        s2-profile-50-50) prefix="S2" ;;
        s3-spike) prefix="S3" ;;
        *) prefix="$scenario" ;;
    esac
    
    local existing
    existing=$(find "$RESULTS_DIR" -name "${prefix}_${variant}_rep${rep}_*.json" 2>/dev/null | head -1)
    if [[ -n "$existing" ]]; then
        echo "[$(date)] SKIP: $existing already exists"
        return 0
    fi
    
    echo ""
    echo "================================================================"
    echo "LOAD: $scenario / $variant / rep=$rep / $(date)"
    echo "================================================================"
    
    # Make sure stack is alive before running
    restart_stack_if_unhealthy "$variant" || sleep 30
    
    # Run k6 with timeout protection (script duration + 5min buffer)
    cd "$REPO_ROOT/load-tests"
    local attempt=1
    local max_attempts=2
    while [[ $attempt -le $max_attempts ]]; do
        if VARIANT="$variant" REPETITION="$rep" "$K6_BIN" run \
            -e VARIANT="$variant" \
            -e REPETITION="$rep" \
            -e BASE_URL="http://localhost:8080" \
            "$script"; then
            
            # Validate output file exists
            local result
            result=$(find "$RESULTS_DIR" -name "${prefix}_${variant}_rep${rep}_*.json" 2>/dev/null | head -1)
            if [[ -n "$result" ]]; then
                echo "[$(date)] OK: $result"
                return 0
            else
                echo "[$(date)] WARN: k6 returned 0 but no result file found"
            fi
        fi
        
        attempt=$((attempt + 1))
        if [[ $attempt -le $max_attempts ]]; then
            echo "[$(date)] Attempt $attempt of $max_attempts (waiting 60s)..."
            sleep 60
            # Restart stack if needed
            restart_stack_if_unhealthy "$variant" || sleep 30
        fi
    done
    
    echo "[$(date)] FAILED after $max_attempts attempts: $scenario / $variant / rep=$rep"
    FAILED_TESTS+=("$scenario / $variant / rep=$rep")
    return 1
}

run_resilience() {
    local test=$1
    local variant=$2
    local rep=$3
    
    local prefix
    case "$test" in
        r1-service-failure) prefix="R1" ;;
        r2-restart) prefix="R2" ;;
        r3-network-latency) prefix="R3" ;;
        r4-packet-loss) prefix="R4" ;;
        r5-db-slowdown) prefix="R5" ;;
    esac
    
    local out_file="$RESULTS_DIR/${prefix}_${variant}_rep${rep}.csv"
    if [[ -f "$out_file" ]]; then
        # Check if file has actual phase data (not just header)
        local lines
        lines=$(wc -l < "$out_file" 2>/dev/null || echo 0)
        if [[ "$lines" -gt 5 ]]; then
            echo "[$(date)] SKIP: $out_file already has data ($lines lines)"
            return 0
        fi
    fi
    
    echo ""
    echo "================================================================"
    echo "RESILIENCE: $test / $variant / rep=$rep / $(date)"
    echo "================================================================"
    
    restart_stack_if_unhealthy "$variant" || sleep 30
    
    if VARIANT="$variant" REPETITION="$rep" \
        bash "$REPO_ROOT/resilience-tests/${test}.sh"; then
        echo "[$(date)] OK: $out_file"
        return 0
    else
        echo "[$(date)] FAILED: $test / $variant / rep=$rep"
        FAILED_TESTS+=("$test / $variant / rep=$rep")
        return 1
    fi
}

# ========== Save metadata ==========
cat > "$RESULTS_DIR/experiment-metadata.json" <<EOF
{
  "started_at": "$(date -Iseconds)",
  "load_reps": $LOAD_REPS,
  "resilience_reps": $RESILIENCE_REPS,
  "deploy_count": $DEPLOY_COUNT,
  "warmup_seconds": $WARMUP_S,
  "host": "$(hostname)",
  "kernel": "$(uname -r 2>/dev/null || echo unknown)",
  "docker_version": "$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo unknown)"
}
EOF

# ========== LOAD TESTS ==========
for VARIANT in monolith microservices; do
    if start_stack "$VARIANT"; then
        for SCENARIO in s1-profile-80-20 s2-profile-50-50 s3-spike; do
            for REP in $(seq 1 "$LOAD_REPS"); do
                run_load_scenario "$SCENARIO" "$VARIANT" "$REP" || true
                echo "[$(date)] Cooldown 30s..."
                sleep 30
            done
        done
        stop_stack "$VARIANT"
    else
        echo "[$(date)] Skipping load tests for $VARIANT (stack failed to start)"
        stop_stack "$VARIANT"
    fi
done

# ========== RESILIENCE TESTS ==========
for VARIANT in monolith microservices; do
    if start_stack "$VARIANT"; then
        for TEST in r1-service-failure r2-restart r3-network-latency r4-packet-loss r5-db-slowdown; do
            for REP in $(seq 1 "$RESILIENCE_REPS"); do
                run_resilience "$TEST" "$VARIANT" "$REP" || true
                sleep 15
            done
        done
        stop_stack "$VARIANT"
    else
        stop_stack "$VARIANT"
    fi
done

# ========== DEPLOYMENT TESTS ==========
for VARIANT in monolith microservices; do
    if start_stack "$VARIANT"; then
        VARIANT="$VARIANT" COUNT="$DEPLOY_COUNT" \
            bash "$REPO_ROOT/scripts/run-20-deployments.sh" || true
        stop_stack "$VARIANT"
    else
        stop_stack "$VARIANT"
    fi
done

# ========== COMPLETENESS REPORT ==========
echo ""
echo "================================================================"
echo "COMPLETENESS REPORT - $(date)"
echo "================================================================"

EXPECTED_LOAD=()
for V in monolith microservices; do
    for S in S1 S2 S3; do
        for R in $(seq 1 "$LOAD_REPS"); do
            EXPECTED_LOAD+=("${S}_${V}_rep${R}")
        done
    done
done

EXPECTED_RES=()
for V in monolith microservices; do
    for T in R1 R2 R3 R4 R5; do
        for R in $(seq 1 "$RESILIENCE_REPS"); do
            EXPECTED_RES+=("${T}_${V}_rep${R}")
        done
    done
done

MISSING=()
LOAD_OK=0
LOAD_MISSING=0
for E in "${EXPECTED_LOAD[@]}"; do
    if find "$RESULTS_DIR" -name "${E}_*.json" 2>/dev/null | grep -q .; then
        LOAD_OK=$((LOAD_OK + 1))
    else
        MISSING+=("$E.json")
        LOAD_MISSING=$((LOAD_MISSING + 1))
    fi
done

RES_OK=0
RES_MISSING=0
for E in "${EXPECTED_RES[@]}"; do
    if [[ -f "$RESULTS_DIR/${E}.csv" ]] && [[ "$(wc -l < "$RESULTS_DIR/${E}.csv")" -gt 5 ]]; then
        RES_OK=$((RES_OK + 1))
    else
        MISSING+=("$E.csv")
        RES_MISSING=$((RES_MISSING + 1))
    fi
done

echo "Load tests:        $LOAD_OK / ${#EXPECTED_LOAD[@]} present"
echo "Resilience tests:  $RES_OK / ${#EXPECTED_RES[@]} present"

if [[ ${#FAILED_TESTS[@]} -gt 0 ]]; then
    echo ""
    echo "Tests that reported failure:"
    for t in "${FAILED_TESTS[@]}"; do echo "  - $t"; done
fi

if [[ ${#MISSING[@]} -gt 0 ]]; then
    echo ""
    echo "Missing result files:"
    for m in "${MISSING[@]}"; do echo "  - $m"; done
    echo ""
    echo "To re-run individual missing tests, use commands from MISSING_TESTS_HOWTO.md"
fi

echo ""
echo "================================================================"
echo "Results in: $RESULTS_DIR"
echo "Run analysis: python $REPO_ROOT/scripts/analyze-results.py $RESULTS_DIR"
echo "Master log: $MASTER_LOG"
echo "================================================================"

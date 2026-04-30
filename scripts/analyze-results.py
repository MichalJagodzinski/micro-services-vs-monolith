#!/usr/bin/env python3
"""
Analiza wyników eksperymentów: agreguje pomiary k6, testów odporności i wdrożeń,
liczy mediany, odchylenia standardowe, IQR oraz testy istotności statystycznej.

Wyniki są mapowane na tabele w pracy:
- Tabela 12 (latencja S1/S2/S3): z plików S{N}_<variant>_rep*.json
- Tabela 12a (odchylenia, test U Manna-Whitneya): obliczane tutaj
- Tabela 13 (R1-R5 MTTR): z plików R{N}_<variant>_rep*.csv (kolumna phase=mttr)
- Tabela 14 (DORA): z plików deploy_*_rep*.csv

Użycie:
    python analyze-results.py [results_dir]
    python analyze-results.py /path/to/results --output summary.csv

Wymagania: pandas, scipy, numpy
    pip install pandas scipy numpy
"""

import sys
import os
import json
import glob
import argparse
from pathlib import Path

try:
    import pandas as pd
    import numpy as np
    from scipy import stats
except ImportError as e:
    print(f"BŁĄD: brak wymaganej biblioteki: {e}")
    print("Zainstaluj: pip install pandas scipy numpy")
    sys.exit(1)


def load_k6_results(results_dir):
    """Ładuje pliki JSON wygenerowane przez k6 dla scenariuszy S1, S2, S3."""
    rows = []
    for path in glob.glob(os.path.join(results_dir, "S*_*_rep*.json")):
        filename = os.path.basename(path)
        # Format: S<N>_<variant>_rep<R>_<timestamp>.json
        parts = filename.split('_')
        if len(parts) < 3:
            continue
        scenario = parts[0]
        variant = parts[1]
        rep_part = parts[2].replace('rep', '')
        try:
            repetition = int(rep_part)
        except ValueError:
            continue

        try:
            with open(path) as f:
                data = json.load(f)
        except Exception as e:
            print(f"WARN: nie można wczytać {path}: {e}")
            continue

        metrics = data.get('metrics', {})
        http_dur = metrics.get('http_duration_ms', {}).get('values', {})
        err_rate = metrics.get('error_rate', {}).get('values', {})

        rows.append({
            'scenario': scenario,
            'variant': variant,
            'repetition': repetition,
            'p50_ms': http_dur.get('med', np.nan),
            'p95_ms': http_dur.get('p(95)', np.nan),
            'p99_ms': http_dur.get('p(99)', np.nan),
            'avg_ms': http_dur.get('avg', np.nan),
            'max_ms': http_dur.get('max', np.nan),
            'rps': metrics.get('http_reqs', {}).get('values', {}).get('rate', np.nan),
            'error_rate': err_rate.get('rate', np.nan),
            'total_requests': metrics.get('http_reqs', {}).get('values', {}).get('count', 0),
        })
    return pd.DataFrame(rows)


def load_resilience_results(results_dir):
    """Ładuje wyniki testów R1-R5."""
    all_dfs = []
    for path in glob.glob(os.path.join(results_dir, "R*_*_rep*.csv")):
        try:
            df = pd.read_csv(path)
            all_dfs.append(df)
        except Exception as e:
            print(f"WARN: nie można wczytać {path}: {e}")
    if not all_dfs:
        return pd.DataFrame()
    return pd.concat(all_dfs, ignore_index=True)


def load_deployment_results(results_dir):
    """Ładuje pomiary DORA z deploy_*.csv."""
    all_dfs = []
    for path in glob.glob(os.path.join(results_dir, "deploy_*_rep*.csv")):
        try:
            df = pd.read_csv(path)
            all_dfs.append(df)
        except Exception as e:
            print(f"WARN: nie można wczytać {path}: {e}")
    if not all_dfs:
        return pd.DataFrame()
    return pd.concat(all_dfs, ignore_index=True)


def analyze_load_tests(df_k6, output_dir):
    """Tabela 12: mediany latencji p50/p95 dla S1, S2, S3."""
    if df_k6.empty:
        print("Brak danych obciążeniowych")
        return None

    print("\n" + "=" * 70)
    print("TABELA 12: Latencja zapytań HTTP w scenariuszach obciążeniowych")
    print("=" * 70)

    summary = df_k6.groupby(['scenario', 'variant']).agg(
        p50_med=('p50_ms', 'median'),
        p95_med=('p95_ms', 'median'),
        p99_med=('p99_ms', 'median'),
        rps_avg=('rps', 'mean'),
        err_avg=('error_rate', 'mean'),
        n_reps=('repetition', 'count'),
    ).reset_index()

    print(summary.to_string(index=False))
    summary.to_csv(os.path.join(output_dir, 'table_12_latency.csv'), index=False)

    # Tabela 12a: odchylenia i test Manna-Whitneya
    print("\n" + "=" * 70)
    print("TABELA 12a: Odchylenia standardowe + test U Manna-Whitneya (p95)")
    print("=" * 70)

    rows = []
    for scen in df_k6['scenario'].unique():
        sub = df_k6[df_k6['scenario'] == scen]
        mono = sub[sub['variant'] == 'monolith']['p95_ms'].dropna().values
        micro = sub[sub['variant'] == 'microservices']['p95_ms'].dropna().values

        std_mono = np.std(mono, ddof=1) if len(mono) > 1 else np.nan
        std_micro = np.std(micro, ddof=1) if len(micro) > 1 else np.nan

        if len(mono) >= 3 and len(micro) >= 3:
            try:
                u_stat, p_value = stats.mannwhitneyu(mono, micro, alternative='two-sided')
            except Exception as e:
                u_stat, p_value = np.nan, np.nan
        else:
            u_stat, p_value = np.nan, np.nan

        sig = ('Brak (p > 0,05)' if pd.isna(p_value) or p_value > 0.05
               else 'Wysoce istotna (p < 0,01)' if p_value < 0.01
               else 'Istotna (p < 0,05)')

        rows.append({
            'scenariusz': scen,
            'std_monolith_p95': round(std_mono, 2) if not np.isnan(std_mono) else 'N/A',
            'std_microservices_p95': round(std_micro, 2) if not np.isnan(std_micro) else 'N/A',
            'u_statistic': round(u_stat, 2) if not np.isnan(u_stat) else 'N/A',
            'p_value': round(p_value, 4) if not np.isnan(p_value) else 'N/A',
            'istotnosc': sig,
        })

    df_stats = pd.DataFrame(rows)
    print(df_stats.to_string(index=False))
    df_stats.to_csv(os.path.join(output_dir, 'table_12a_stats.csv'), index=False)
    return summary


def analyze_resilience(df_res, output_dir):
    """Tabela 13: MTTR z testów R1-R5."""
    if df_res.empty:
        print("Brak danych odpornościowych")
        return None

    print("\n" + "=" * 70)
    print("TABELA 13: MTTR z testów odporności (R1-R5)")
    print("=" * 70)

    # MTTR rows have phase='mttr' and timestamp_ms = MTTR_MS value
    mttr_rows = df_res[df_res['phase'] == 'mttr'].copy()
    if mttr_rows.empty:
        print("Brak wierszy z phase=mttr")
        return None

    mttr_rows['mttr_ms'] = pd.to_numeric(mttr_rows['timestamp_ms'], errors='coerce')

    summary = mttr_rows.groupby(['scenario', 'variant']).agg(
        mttr_median_ms=('mttr_ms', 'median'),
        mttr_mean_ms=('mttr_ms', 'mean'),
        mttr_std_ms=('mttr_ms', 'std'),
        n_reps=('repetition', 'count'),
    ).reset_index()

    summary['mttr_median_s'] = (summary['mttr_median_ms'] / 1000).round(1)
    summary['mttr_mean_s'] = (summary['mttr_mean_ms'] / 1000).round(1)

    print(summary.to_string(index=False))
    summary.to_csv(os.path.join(output_dir, 'table_13_resilience.csv'), index=False)

    # Latency / error analysis for R3, R4 (during stress)
    print("\nWpływ na latencję/błędy (R3, R4):")
    for test in ['R3', 'R4']:
        sub = df_res[(df_res['scenario'] == test) & (df_res['phase'].str.contains('with', na=False))]
        if not sub.empty:
            sub_clean = sub.copy()
            sub_clean['latency_ms_num'] = pd.to_numeric(sub_clean['latency_ms'], errors='coerce')
            sub_clean['http_status_num'] = pd.to_numeric(sub_clean['http_status'], errors='coerce')
            for variant in sub_clean['variant'].unique():
                v = sub_clean[sub_clean['variant'] == variant]
                p95 = v['latency_ms_num'].quantile(0.95)
                err_rate = (v['http_status_num'] >= 500).mean() * 100
                print(f"  {test} {variant}: p95={p95:.0f}ms, error_rate={err_rate:.1f}%")
    return summary


def analyze_deployments(df_dep, output_dir):
    """Tabela 14: metryki DORA."""
    if df_dep.empty:
        print("Brak danych wdrożeniowych")
        return None

    print("\n" + "=" * 70)
    print("TABELA 14: Metryki DORA")
    print("=" * 70)

    df_dep['duration_ms_num'] = pd.to_numeric(df_dep['duration_ms'], errors='coerce')
    df_dep['success_bool'] = df_dep['success'].astype(str).str.lower() == 'true'

    summary = df_dep.groupby(['variant', 'phase']).agg(
        duration_median_ms=('duration_ms_num', 'median'),
        duration_mean_ms=('duration_ms_num', 'mean'),
        n_count=('phase', 'count'),
        success_rate=('success_bool', 'mean'),
    ).reset_index()

    summary['duration_median_s'] = (summary['duration_median_ms'] / 1000).round(1)
    summary['failure_rate'] = (1 - summary['success_rate']).round(3)

    print(summary.to_string(index=False))
    summary.to_csv(os.path.join(output_dir, 'table_14_dora.csv'), index=False)
    return summary


def main():
    parser = argparse.ArgumentParser(description='Analiza wyników eksperymentów (praca licencjacka)')
    parser.add_argument('results_dir', nargs='?', default='./load-tests/results',
                        help='Katalog z wynikami (domyślnie: ./load-tests/results)')
    parser.add_argument('--output', default=None, help='Katalog wyjściowy (domyślnie: results_dir/analysis)')
    args = parser.parse_args()

    results_dir = Path(args.results_dir).resolve()
    if not results_dir.exists():
        print(f"BŁĄD: katalog {results_dir} nie istnieje")
        sys.exit(1)

    output_dir = Path(args.output) if args.output else results_dir / 'analysis'
    output_dir.mkdir(parents=True, exist_ok=True)

    print(f"Katalog wejściowy: {results_dir}")
    print(f"Katalog wyjściowy: {output_dir}")

    df_k6 = load_k6_results(str(results_dir))
    df_res = load_resilience_results(str(results_dir))
    df_dep = load_deployment_results(str(results_dir))

    print(f"\nZnaleziono: {len(df_k6)} pomiarów k6, {len(df_res)} prób odporności, {len(df_dep)} pomiarów wdrożeń")

    if not df_k6.empty:
        analyze_load_tests(df_k6, str(output_dir))
    if not df_res.empty:
        analyze_resilience(df_res, str(output_dir))
    if not df_dep.empty:
        analyze_deployments(df_dep, str(output_dir))

    print(f"\nAnaliza zakończona. Pliki wyjściowe: {output_dir}/")
    print("Pliki do podstawienia w pracy:")
    print(f"  - table_12_latency.csv  → Tabela 12 (latencja)")
    print(f"  - table_12a_stats.csv   → Tabela 12a (odchylenia, test Manna-Whitneya)")
    print(f"  - table_13_resilience.csv → Tabela 13 (MTTR)")
    print(f"  - table_14_dora.csv     → Tabela 14 (metryki DORA)")


if __name__ == '__main__':
    main()

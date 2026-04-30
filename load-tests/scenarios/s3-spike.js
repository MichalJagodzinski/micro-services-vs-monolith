import http from 'k6/http';
import { check, sleep } from 'k6';
import { Trend, Counter, Rate } from 'k6/metrics';
import { randomIntBetween, randomString } from 'https://jslib.k6.io/k6-utils/1.4.0/index.js';

export const httpDuration = new Trend('http_duration_ms', true);
export const errorsTotal = new Counter('errors_total');
export const errorRate = new Rate('error_rate');

const BASE_URL = __ENV.BASE_URL || 'http://localhost:8080';
const VARIANT = __ENV.VARIANT || 'unknown';
const REPETITION = __ENV.REPETITION || '1';
const PEAK = parseInt(__ENV.PEAK || '5000');     // peak RPS during spike

export const options = {
  scenarios: {
    s3_spike: {
      executor: 'ramping-arrival-rate',
      startRate: 100,
      timeUnit: '1s',
      preAllocatedVUs: 200,
      maxVUs: Math.max(2000, PEAK),
      stages: [
        { duration: '5m',  target: 100 },
        { duration: '5m',  target: 500 },
        { duration: '5m',  target: 2000 },
        { duration: '3m',  target: PEAK },
        { duration: '5m',  target: PEAK },
        { duration: '5m',  target: 1000 },
        { duration: '7m',  target: 100 },
      ],
    },
  },
  thresholds: {
    'http_reqs': ['count>500000'],
    'error_rate': ['rate<0.20'],
  },
  tags: {
    scenario: 'S3',
    variant: VARIANT,
    repetition: REPETITION,
  },
};

export function setup() {
  console.log(`\n=== S3 SPIKE setup: variant=${VARIANT}, rep=${REPETITION}, peak=${PEAK} RPS ===`);

  let healthOk = false;
  for (let i = 0; i < 30; i++) {
    const res = http.get(`${BASE_URL}/actuator/health`, { timeout: '3s' });
    if (res.status === 200) { healthOk = true; break; }
    sleep(3);
  }
  if (!healthOk) throw new Error(`Backend at ${BASE_URL} not healthy after 90s`);

  let warmupOk = 0;
  for (let i = 0; i < 5; i++) {
    const res = http.post(`${BASE_URL}/api/orders`, JSON.stringify({
      customerId: `warmup-${i}`, productId: 'p1', quantity: 1, unitPrice: 9.99,
    }), { headers: { 'Content-Type': 'application/json' }, timeout: '10s' });
    if (res.status === 200 || res.status === 201) warmupOk++;
    sleep(1);
  }
  if (warmupOk === 0) throw new Error('Warmup failed');

  const ids = [];
  for (let i = 0; i < 100; i++) {
    const res = http.post(`${BASE_URL}/api/orders`, JSON.stringify({
      customerId: `setup-cust-${i}`,
      productId: `prod-${randomIntBetween(1, 100)}`,
      quantity: randomIntBetween(1, 5),
      unitPrice: 19.99,
    }), { headers: { 'Content-Type': 'application/json' }, timeout: '10s' });
    if (res.status === 201 || res.status === 200) {
      try { const body = JSON.parse(res.body); if (body.id) ids.push(body.id); } catch (e) {}
    }
  }
  console.log(`[setup] Created ${ids.length}/100 orders`);
  if (ids.length === 0) throw new Error('Setup failed to create any orders');
  return { orderIds: ids };
}

export default function (data) {
  const isRead = Math.random() < 0.7;  // 70/30 during spike

  if (isRead && data.orderIds && data.orderIds.length > 0) {
    const id = data.orderIds[randomIntBetween(0, data.orderIds.length - 1)];
    const start = Date.now();
    const res = http.get(`${BASE_URL}/api/orders/${id}`, { tags: { type: 'read' }, timeout: '10s' });
    httpDuration.add(Date.now() - start, { type: 'read' });
    const ok = check(res, { 'read ok': (r) => r.status === 200 });
    errorRate.add(!ok);
    if (!ok) errorsTotal.add(1, { type: 'read' });
  } else {
    const start = Date.now();
    const res = http.post(`${BASE_URL}/api/orders`, JSON.stringify({
      customerId: `cust-${randomString(8)}`,
      productId: `prod-${randomIntBetween(1, 100)}`,
      quantity: randomIntBetween(1, 10),
      unitPrice: parseFloat((Math.random() * 100 + 5).toFixed(2)),
    }), {
      headers: { 'Content-Type': 'application/json' },
      tags: { type: 'write' },
      timeout: '10s',
    });
    httpDuration.add(Date.now() - start, { type: 'write' });
    const ok = check(res, { 'write ok': (r) => r.status === 201 || r.status === 200 });
    errorRate.add(!ok);
    if (!ok) errorsTotal.add(1, { type: 'write' });
  }
}

export function handleSummary(data) {
  const stamp = new Date().toISOString().replace(/[:.]/g, '-');
  return {
    [`results/S3_${VARIANT}_rep${REPETITION}_${stamp}.json`]: JSON.stringify(data, null, 2),
    stdout: textSummary(data),
  };
}

function textSummary(data) {
  const m = data.metrics;
  const get = (key, stat) => m[key]?.values?.[stat]?.toFixed(2) ?? 'N/A';
  return `
============================================================
S3 - SPIKE - variant=${VARIANT} - rep=${REPETITION}
============================================================
Total requests: ${get('http_reqs', 'count')}
Avg RPS:        ${get('http_reqs', 'rate')} req/s
p50 latency:    ${get('http_duration_ms', 'med')} ms
p95 latency:    ${get('http_duration_ms', 'p(95)')} ms
p99 latency:    ${get('http_duration_ms', 'p(99)')} ms
Error rate:     ${(parseFloat(get('error_rate', 'rate')) * 100).toFixed(2)}%
============================================================
`;
}

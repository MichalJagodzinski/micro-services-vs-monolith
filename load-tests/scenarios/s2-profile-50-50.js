import http from 'k6/http';
import { check, group, sleep } from 'k6';
import { Trend, Counter, Rate } from 'k6/metrics';
import { randomIntBetween, randomString } from 'https://jslib.k6.io/k6-utils/1.4.0/index.js';

export const httpDuration = new Trend('http_duration_ms', true);
export const errorsTotal = new Counter('errors_total');
export const errorRate = new Rate('error_rate');

const BASE_URL = __ENV.BASE_URL || 'http://localhost:8080';
const VARIANT = __ENV.VARIANT || 'unknown';
const REPETITION = __ENV.REPETITION || '1';
const DURATION = __ENV.DURATION || '30m';
const RATE = parseInt(__ENV.RATE || '300');

export const options = {
  scenarios: {
    s2_profile: {
      executor: 'constant-arrival-rate',
      rate: RATE,
      timeUnit: '1s',
      duration: DURATION,
      preAllocatedVUs: Math.max(50, Math.floor(RATE * 0.5)),
      maxVUs: Math.max(150, RATE),
    },
  },
  thresholds: {
    'http_duration_ms{type:read}': ['p(95)<500'],
    'http_duration_ms{type:write}': ['p(95)<800'],
    'error_rate': ['rate<0.05'],
  },
  tags: {
    scenario: 'S2',
    variant: VARIANT,
    repetition: REPETITION,
  },
};

export function setup() {
  console.log(`\n=== S2 setup: variant=${VARIANT}, rep=${REPETITION}, base=${BASE_URL}, duration=${DURATION}, rate=${RATE} ===`);

  // Wait for backend health
  let healthOk = false;
  for (let i = 0; i < 30; i++) {
    const res = http.get(`${BASE_URL}/actuator/health`, { timeout: '3s' });
    if (res.status === 200) { healthOk = true; break; }
    sleep(3);
  }
  if (!healthOk) throw new Error(`Backend at ${BASE_URL} not healthy after 90s`);

  // Warmup
  let warmupOk = 0;
  for (let i = 0; i < 5; i++) {
    const res = http.post(`${BASE_URL}/api/orders`, JSON.stringify({
      customerId: `warmup-${i}`, productId: 'p1', quantity: 1, unitPrice: 9.99,
    }), { headers: { 'Content-Type': 'application/json' }, timeout: '10s' });
    if (res.status === 200 || res.status === 201) warmupOk++;
    sleep(1);
  }
  if (warmupOk === 0) throw new Error('Warmup failed');
  console.log(`[setup] Warm-up: ${warmupOk}/5 succeeded`);

  // Pre-create orders
  const ids = [];
  for (let i = 0; i < 50; i++) {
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
  console.log(`[setup] Created ${ids.length}/50 orders`);
  if (ids.length === 0) throw new Error('Setup failed to create any orders');
  return { orderIds: ids };
}

export default function (data) {
  const isRead = Math.random() < 0.5;  // 50/50

  if (isRead && data.orderIds && data.orderIds.length > 0) {
    group('read', () => {
      const id = data.orderIds[randomIntBetween(0, data.orderIds.length - 1)];
      const start = Date.now();
      const res = http.get(`${BASE_URL}/api/orders/${id}`, { tags: { type: 'read' }, timeout: '10s' });
      httpDuration.add(Date.now() - start, { type: 'read' });
      const ok = check(res, { 'read ok': (r) => r.status === 200 });
      errorRate.add(!ok);
      if (!ok) errorsTotal.add(1, { type: 'read' });
    });
  } else {
    group('write', () => {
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
    });
  }
}

export function handleSummary(data) {
  const stamp = new Date().toISOString().replace(/[:.]/g, '-');
  return {
    [`results/S2_${VARIANT}_rep${REPETITION}_${stamp}.json`]: JSON.stringify(data, null, 2),
    stdout: textSummary(data),
  };
}

function textSummary(data) {
  const m = data.metrics;
  const get = (key, stat) => m[key]?.values?.[stat]?.toFixed(2) ?? 'N/A';
  return `
============================================================
S2 - Profile 50/50 - variant=${VARIANT} - rep=${REPETITION}
============================================================
RPS:           ${get('http_reqs', 'rate')} req/s
p50 latency:   ${get('http_duration_ms', 'med')} ms
p95 latency:   ${get('http_duration_ms', 'p(95)')} ms
p99 latency:   ${get('http_duration_ms', 'p(99)')} ms
Error rate:    ${(parseFloat(get('error_rate', 'rate')) * 100).toFixed(2)}%
============================================================
`;
}

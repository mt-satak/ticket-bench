// Shared helpers for the k6 scenarios (docs/PLAN.md「k6 シナリオ」).
import http from 'k6/http';
import exec from 'k6/execution';

export const BASE = (__ENV.BASE_URL || '').replace(/\/+$/, '');

if (!BASE) {
  throw new Error('BASE_URL is required, e.g. k6 run -e BASE_URL=http://127.0.0.1:8000 k6/01_read.js');
}

// Laravel Cloud's WAF may flag a default library User-Agent, so identify the benchmark explicitly.
export const USER_AGENT = 'ticket-bench-k6/1.0 (+https://github.com/mt-satak/ticket-bench)';

export const JSON_HEADERS = { 'Content-Type': 'application/json', Accept: 'application/json' };

// Resets the database to the seed before a scenario. Skipped (with a warning) when BENCH_TOKEN is not set.
export function resetData() {
  const token = __ENV.BENCH_TOKEN;

  if (!token) {
    console.warn('BENCH_TOKEN is not set: skipping POST /api/bench/reset');
    return;
  }

  const res = http.post(`${BASE}/api/bench/reset`, null, {
    headers: { 'X-Bench-Token': token, Accept: 'application/json' },
    tags: { name: 'setup: reset' },
  });

  if (res.status !== 200) {
    throw new Error(`POST /api/bench/reset failed: ${res.status} ${res.body}`);
  }
}

// The seeded ticket code, e.g. event 2's first ticket is 00000000-0000-4000-8000-000000000201.
export function seedCode(eventId, n) {
  return `00000000-0000-4000-8000-${String(eventId * 100 + n).padStart(12, '0')}`;
}

export function randomInt(min, max) {
  return min + Math.floor(Math.random() * (max - min + 1));
}

// "10m", "90s", "1m30s" -> seconds.
export function seconds(duration) {
  let total = 0;
  for (const [, value, unit] of String(duration).matchAll(/(\d+)(h|m|s)/g)) {
    total += Number(value) * { h: 3600, m: 60, s: 1 }[unit];
  }
  return total;
}

// A ramping-arrival-rate load from `start` to `max` requests per second over `duration`.
// Each request is tagged with the target rate at the time it was sent, rounded down to `bucket`,
// so the summary shows p95 per load level (e.g. http_req_duration{rate_bucket:200}).
export function rampingLoad({ start, max, duration, bucket, preAllocatedVUs, maxVUs }) {
  const thresholds = {};
  for (let rate = Math.floor(start / bucket) * bucket; rate <= max; rate += bucket) {
    // Always passes: thresholds only make k6 report the tagged sub-metrics.
    thresholds[`http_req_duration{rate_bucket:${rate}}`] = ['p(95)>=0'];
  }

  return {
    scenario: {
      executor: 'ramping-arrival-rate',
      startRate: start,
      timeUnit: '1s',
      preAllocatedVUs,
      maxVUs,
      stages: [{ target: max, duration }],
    },
    thresholds,
    bucketOf() {
      const elapsed = (Date.now() - exec.scenario.startTime) / 1000;
      const rate = start + (max - start) * Math.min(elapsed / seconds(duration), 1);
      return String(Math.floor(rate / bucket) * bucket);
    },
  };
}

export const SUMMARY_TREND_STATS = ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max', 'count'];

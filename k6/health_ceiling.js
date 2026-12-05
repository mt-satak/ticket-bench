// Extra check (not one of the PLAN scenarios): GET /api/health, which touches neither the DB nor the CPU-heavy code,
// ramping from 100 to 3,000 requests per second over 3 minutes. If this also levels off where the real scenarios did,
// the ceiling is in front of the app (HTTP handling or the platform), not in the app's own work.
import http from 'k6/http';
import { check } from 'k6';
import { BASE, USER_AGENT, SUMMARY_TREND_STATS, rampingLoad } from './lib/common.js';

const load = rampingLoad({
  start: Number(__ENV.START_RATE || 100),
  max: Number(__ENV.MAX_RATE || 3000),
  duration: __ENV.DURATION || '3m',
  bucket: Number(__ENV.BUCKET || 100),
  preAllocatedVUs: Number(__ENV.PRE_VUS || 200),
  maxVUs: Number(__ENV.MAX_VUS || 2000),
});

export const options = {
  scenarios: { health: load.scenario },
  thresholds: load.thresholds,
  summaryTrendStats: SUMMARY_TREND_STATS,
  userAgent: USER_AGENT,
};

export default function () {
  const res = http.get(`${BASE}/api/health`, {
    tags: { rate_bucket: load.bucketOf(), name: 'GET /api/health' },
  });
  check(res, { 'health 200': (r) => r.status === 200 });
}

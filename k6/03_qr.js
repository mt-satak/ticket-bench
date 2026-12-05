// Scenario 3: QR generation. Random seeded tickets (event 2-51, n 1-10),
// ramping from 10 to 500 requests per second over 5 minutes (docs/PLAN.md).
import http from 'k6/http';
import { check } from 'k6';
import { BASE, USER_AGENT, SUMMARY_TREND_STATS, randomInt, rampingLoad, resetData, seedCode } from './lib/common.js';

const load = rampingLoad({
  start: Number(__ENV.START_RATE || 10),
  max: Number(__ENV.MAX_RATE || 500),
  duration: __ENV.DURATION || '5m',
  bucket: Number(__ENV.BUCKET || 10),
  preAllocatedVUs: Number(__ENV.PRE_VUS || 100),
  maxVUs: Number(__ENV.MAX_VUS || 1000),
});

export const options = {
  scenarios: { qr: load.scenario },
  thresholds: load.thresholds,
  summaryTrendStats: SUMMARY_TREND_STATS,
  userAgent: USER_AGENT,
};

export function setup() {
  resetData();
}

export default function () {
  const code = seedCode(randomInt(2, 51), randomInt(1, 10));
  const res = http.get(`${BASE}/api/tickets/${code}/qr.png`, {
    tags: { rate_bucket: load.bucketOf(), name: 'GET /api/tickets/{code}/qr.png' },
  });

  check(res, {
    'qr 200': (r) => r.status === 200,
    'qr is png': (r) => (r.headers['Content-Type'] || '').startsWith('image/png'),
  });
}

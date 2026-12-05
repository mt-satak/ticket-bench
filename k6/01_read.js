// Scenario 1: reads. 80% event list (page 1-3), 20% event detail (id 1-52),
// ramping from 50 to 2,000 requests per second over 10 minutes (docs/PLAN.md).
import http from 'k6/http';
import { check } from 'k6';
import { BASE, USER_AGENT, SUMMARY_TREND_STATS, randomInt, rampingLoad, resetData } from './lib/common.js';

const load = rampingLoad({
  start: Number(__ENV.START_RATE || 50),
  max: Number(__ENV.MAX_RATE || 2000),
  duration: __ENV.DURATION || '10m',
  bucket: Number(__ENV.BUCKET || 50),
  preAllocatedVUs: Number(__ENV.PRE_VUS || 200),
  maxVUs: Number(__ENV.MAX_VUS || 2000),
});

export const options = {
  scenarios: { read: load.scenario },
  thresholds: load.thresholds,
  summaryTrendStats: SUMMARY_TREND_STATS,
  userAgent: USER_AGENT,
};

export function setup() {
  resetData();
}

export default function () {
  const tags = { rate_bucket: load.bucketOf() };

  if (Math.random() < 0.8) {
    const res = http.get(`${BASE}/api/events?page=${randomInt(1, 3)}`, {
      tags: { ...tags, name: 'GET /api/events' },
    });
    check(res, { 'list 200': (r) => r.status === 200 });
  } else {
    const res = http.get(`${BASE}/api/events/${randomInt(1, 52)}`, {
      tags: { ...tags, name: 'GET /api/events/{id}' },
    });
    check(res, { 'detail 200': (r) => r.status === 200 });
  }
}

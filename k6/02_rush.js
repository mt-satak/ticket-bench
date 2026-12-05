// Scenario 2: rush. 500 VUs apply for the hot event (capacity 100) at once, each with its own email.
// Exactly 100 requests must get 201 and the rest 409 (docs/PLAN.md).
import http from 'k6/http';
import { check } from 'k6';
import { Counter } from 'k6/metrics';
import { BASE, USER_AGENT, JSON_HEADERS, SUMMARY_TREND_STATS, resetData } from './lib/common.js';

const HOT_EVENT_ID = 1;
const CAPACITY = 100;
const VUS = Number(__ENV.VUS || 500);

const created = new Counter('tickets_created');
const soldOut = new Counter('tickets_sold_out');
const unexpected = new Counter('tickets_unexpected');

export const options = {
  scenarios: {
    rush: { executor: 'per-vu-iterations', vus: VUS, iterations: 1, maxDuration: '2m' },
  },
  thresholds: {
    tickets_created: [`count==${Math.min(VUS, CAPACITY)}`],
    tickets_unexpected: ['count==0'],
  },
  summaryTrendStats: SUMMARY_TREND_STATS,
  userAgent: USER_AGENT,
};

export function setup() {
  resetData();
}

export default function () {
  const res = http.post(
    `${BASE}/api/events/${HOT_EVENT_ID}/tickets`,
    JSON.stringify({ name: `user${__VU}`, email: `user${__VU}@example.com` }),
    { headers: JSON_HEADERS, tags: { name: 'POST /api/events/{id}/tickets' } },
  );

  if (res.status === 201) {
    created.add(1);
  } else if (res.status === 409) {
    soldOut.add(1);
  } else {
    unexpected.add(1);
    console.error(`unexpected ${res.status}: ${res.body}`);
  }

  check(res, { 'created or sold out': (r) => r.status === 201 || r.status === 409 });
}

export function teardown() {
  const res = http.get(`${BASE}/api/events/${HOT_EVENT_ID}`, { tags: { name: 'teardown: event' } });
  console.log(`event ${HOT_EVENT_ID} remaining after the rush: ${res.json('data.remaining')} (expected 0)`);
}

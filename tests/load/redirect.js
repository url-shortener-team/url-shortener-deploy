// Load test of a redirect without a password: GET /{short_code} -> 302 through
// edge, Redirect and Link (spec 11: p95 <= 300 ms at 50 RPS, warm cache).
//
//   make test-load                       # 10 s warm-up, then 60 s at 50 RPS
//   make test-load RATE=200 DURATION=30s # headroom
//
// setup() creates its own user and link. A constant arrival rate keeps RATE
// requests per second even if responses slow down; iterations k6 could not
// start in time are counted as dropped and fail the run.
import http from 'k6/http';
import { check, fail } from 'k6';

const APP = __ENV.APP_URL || 'http://localhost:8080';
const SHORT = __ENV.SHORT_URL_BASE || 'http://localhost:8081';
const RATE = Number(__ENV.RATE || 50);
const DURATION = __ENV.DURATION || '60s';
const WARMUP = __ENV.WARMUP || '10s';
const TARGET = 'https://example.com/load';

const load = (duration, phase, startTime = '0s') => ({
  executor: 'constant-arrival-rate',
  rate: RATE,
  timeUnit: '1s',
  duration,
  startTime,
  preAllocatedVUs: Math.max(20, RATE),
  maxVUs: Math.max(100, RATE * 4),
  tags: { phase },
});

export const options = {
  maxRedirects: 0, // measure the 302 itself, not the target site
  discardResponseBodies: true,
  scenarios: {
    warmup: load(WARMUP, 'warmup'),
    measure: load(DURATION, 'measure', WARMUP),
  },
  thresholds: {
    'http_req_duration{phase:measure}': ['p(95)<300'],
    'checks{phase:measure}': ['rate==1'],
    dropped_iterations: ['count==0'],
  },
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
};

function post(path, body, headers) {
  const res = http.post(APP + path, JSON.stringify(body), {
    headers: { 'Content-Type': 'application/json', ...headers },
    responseType: 'text',
  });
  if (res.status < 200 || res.status > 299) fail(`POST ${path}: ${res.status} ${String(res.body).slice(0, 300)}`);
  return res.json();
}

export function setup() {
  const run = `${Date.now()}${Math.floor(Math.random() * 1000)}`;
  // Auth checks CSRF like a browser sends it: exact Origin and X-CSRF-Protection.
  const browser = { Origin: APP, 'X-CSRF-Protection': '1' };
  const user = { username: `e2e_load_${run}`, password: `e2e-password-${run}-long` };
  post('/api/v1/auth/register', user, browser);
  const { access_token: token } = post('/api/v1/auth/login', user, browser);
  const code = `Load${run}`;
  post('/api/v1/links', { original_url: TARGET, short_code: code }, { Authorization: `Bearer ${token}` });
  return { url: `${SHORT}/${code}` };
}

export default function ({ url }) {
  const res = http.get(url, { tags: { name: 'GET /{short_code}' } });
  check(res, { '302 to the original URL': (r) => r.status === 302 && r.headers.Location === TARGET });
}

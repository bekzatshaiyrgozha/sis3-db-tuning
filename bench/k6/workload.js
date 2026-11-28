// Mixed workload from SIS #1: read-heavy (~40:1), three request types, open model (constant arrival rate),
// so a slow server cannot hide latency by "slowing down the client" (coordinated omission).
import http from 'k6/http';
import { check } from 'k6';
import { SharedArray } from 'k6/data';

const BASE = __ENV.BASE_URL || 'http://app:8080';
const STEP = __ENV.STEP || 'adhoc';
const DURATION = __ENV.DURATION || '60s';
const RATE_GET = Number(__ENV.RATE_GET || 200);   // GET /images/{id} per second
const RATE_LIST = Number(__ENV.RATE_LIST || 5);   // list sessions per second (each walks 1..40 pages)
const RATE_POST = Number(__ENV.RATE_POST || 5);   // uploads per second

// "id,owner_id" lines exported from the seeded table (scripts/export_sample.sh)
const sample = new SharedArray('sample', () =>
  open('/bench/data/sample.csv').trim().split('\n').map((l) => l.split(',')));

const scenario = (exec, rate) => ({
  executor: 'constant-arrival-rate', exec, rate, timeUnit: '1s', duration: DURATION,
  preAllocatedVUs: Math.max(20, rate), maxVUs: 600,
});

export const options = {
  summaryTrendStats: ['avg', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
  scenarios: {
    get_by_id: scenario('getById', RATE_GET),
    list: scenario('listMine', RATE_LIST),
    upload: scenario('upload', RATE_POST),
  },
  // thresholds that always pass: they only make k6 export per-scenario sub-metrics
  thresholds: {
    'http_req_duration{scenario:get_by_id}': ['max>=0'],
    'http_req_duration{scenario:list}': ['max>=0'],
    'http_req_duration{scenario:upload}': ['max>=0'],
    'http_req_failed{scenario:get_by_id}': ['rate>=0'],
    'http_req_failed{scenario:list}': ['rate>=0'],
    'http_req_failed{scenario:upload}': ['rate>=0'],
  },
};

const params = { timeout: '10s' };
const pick = () => sample[Math.floor(Math.random() * sample.length)];

export function getById() {
  const res = http.get(`${BASE}/api/v1/images/${pick()[0]}`, { ...params, tags: { name: 'GET /images/{id}' } });
  check(res, { 'get 200/404': (r) => r.status === 200 || r.status === 404 });
}

// Infinite-scroll user: 60% look at page 1 only, 30% scroll 2-5 pages, 10% scroll deep (10-40 pages).
export function listMine() {
  const owner = pick()[1];
  const r = Math.random();
  const depth = r < 0.6 ? 1 : r < 0.9 ? 2 + Math.floor(Math.random() * 4) : 10 + Math.floor(Math.random() * 31);
  let cursor = '';
  for (let p = 0; p < depth; p++) {
    const res = http.get(`${BASE}/api/v1/users/${owner}/images?limit=20${cursor ? `&cursor=${cursor}` : ''}`,
      { ...params, tags: { name: 'GET /users/{id}/images' } });
    if (!check(res, { 'list 200': (x) => x.status === 200 })) return;
    const next = res.json('nextCursor');
    if (!next) return;
    cursor = next;
  }
}

let lastKey = null;
function uuidv4() {
  return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (c) => {
    const v = (Math.random() * 16) | 0;
    return (c === 'x' ? v : (v & 0x3) | 0x8).toString(16);
  });
}

// 5% of uploads are client retries with the same Idempotency-Key -> must return 200 with the same id.
export function upload() {
  const key = lastKey && Math.random() < 0.05 ? lastKey : uuidv4();
  lastKey = key;
  const owner = pick()[1];
  const res = http.post(`${BASE}/api/v1/images`,
    JSON.stringify({ contentType: 'image/jpeg', sizeBytes: 300000, width: 1920, height: 1080 }),
    { ...params, tags: { name: 'POST /images' },
      headers: { 'Content-Type': 'application/json', 'X-User-Id': owner, 'Idempotency-Key': key } });
  check(res, { 'upload 201/200': (x) => x.status === 201 || x.status === 200 });
}

function fmt(m) {
  if (!m) return 'n/a';
  const v = m.values;
  return `p50=${v.med.toFixed(1)}ms p95=${v['p(95)'].toFixed(1)}ms p99=${v['p(99)'].toFixed(1)}ms max=${v.max.toFixed(0)}ms`;
}

export function handleSummary(data) {
  const m = data.metrics;
  const lines = [`step=${STEP}`];
  for (const s of ['get_by_id', 'list', 'upload']) {
    const fail = m[`http_req_failed{scenario:${s}}`];
    lines.push(`${s.padEnd(10)} ${fmt(m[`http_req_duration{scenario:${s}}`])} errors=${fail ? (fail.values.rate * 100).toFixed(2) : 'n/a'}%`);
  }
  lines.push(`total http_reqs=${m.http_reqs.values.count} rps=${m.http_reqs.values.rate.toFixed(1)}` +
    ` dropped_iterations=${m.dropped_iterations ? m.dropped_iterations.values.count : 0}`);
  return {
    stdout: lines.join('\n') + '\n',
    [`/results/k6/${STEP}.json`]: JSON.stringify(data, null, 1),
  };
}

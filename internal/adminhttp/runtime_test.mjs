import test from 'node:test';
import assert from 'node:assert/strict';
import { cpuPercent, recentTraffic } from './web/runtime-chart.js';
import { series } from './web/runtime-quality.js';

test('audio charts keep measured zeros, gaps and lower bounds distinct', () => {
  const sample = (value, above = false) => ({ down_loss: { value, above, samples: 2 } });
  const points = [sample(0), sample(1), {}, sample(2), sample(10, true), sample(3)];
  assert.deepEqual(series(points, 'down_loss'), {
    runs: [[[0, 0], [1, 1]], [[3, 2]], [[5, 3]]], bounds: [[4, 10]],
  });
  assert.deepEqual(series(points, 'up_loss'), { runs: [], bounds: [] });
});

const idle = { total: 0, client_errors: 0, server_errors: 0 };
const busy = { total: 20, client_errors: 3, server_errors: 1 };

test('no full interval, idle and short history have different meanings', () => {
  assert.equal(recentTraffic(null), null);
  const http = { interval_seconds: 5, history: [] };
  assert.equal(recentTraffic(http), null);
  http.history.push(idle);
  assert.equal(recentTraffic(http).rate, 0);
  assert.equal(recentTraffic(http).errorRate, null);
  http.history.push(busy);
  const result = recentTraffic(http);
  assert.equal(result.duration, 10);
  assert.equal(result.rate, 2);
  assert.equal(result.errorRate, 5);
  assert.equal(result.client, 3);
});

test('minute totals exclude older intervals retained for the five minute chart', () => {
  const http = { interval_seconds: 5, history: [...Array(48).fill(busy), ...Array(12).fill(idle)] };
  assert.equal(recentTraffic(http).duration, 60);
  assert.equal(recentTraffic(http).total, 0);
  assert.equal(recentTraffic(http, 300).total, 960);
  assert.equal(recentTraffic(http, 300).points.length, 60);
});

test('CPU needs consecutive samples from the same process and may exceed one core', () => {
  const first = { started_at: 10, sampled_at_ms: 20000, cpu_ms: 1234 };
  const next = { ...first, sampled_at_ms: 25000, cpu_ms: 8734 };
  assert.equal(cpuPercent(first, next), 150);
  assert.equal(cpuPercent(first, { ...next, cpu_ms: first.cpu_ms }), 0);
  assert.equal(cpuPercent(null, next), null);
  assert.equal(cpuPercent(first, null), null);
  for (const change of [{ started_at: 11 }, { cpu_ms: 0 }, { cpu_ms: null },
    { sampled_at_ms: 20000 }, { sampled_at_ms: 19999 }, { sampled_at_ms: 35000 }]) {
    assert.equal(cpuPercent(first, { ...next, ...change }), null);
  }
});

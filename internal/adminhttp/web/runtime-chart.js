// Rates use complete server intervals, including idle intervals. The browser
// can open late, skip a poll or switch tabs without changing the denominator.
export function recentTraffic(http, seconds = 60) {
  if (!(http?.interval_seconds > 0)) return null;
  const points = http.history.slice(-Math.ceil(seconds / http.interval_seconds));
  if (!points.length) return null;
  let total = 0, client = 0, server = 0;
  for (const p of points) {
    total += p.total;
    client += p.client_errors;
    server += p.server_errors;
  }
  const duration = points.length * http.interval_seconds;
  return { points, duration, total, client, server, rate: total / duration, errorRate: total ? server * 100 / total : null };
}

// Process CPU is cumulative across cores. Do not bridge a restart, clock
// change, very short manual refresh, or stale sample.
export function cpuPercent(before, after) {
  if (before?.cpu_ms == null || after?.cpu_ms == null || before.started_at !== after.started_at) return null;
  const elapsed = after.sampled_at_ms - before.sampled_at_ms;
  const used = after.cpu_ms - before.cpu_ms;
  return elapsed >= 1000 && elapsed < 15000 && used >= 0 ? used * 100 / elapsed : null;
}

const $ = id => document.getElementById(id);
export function svg(tag, attrs) {
  const el = document.createElementNS('http://www.w3.org/2000/svg', tag);
  for (const [key, value] of Object.entries(attrs)) el.setAttribute(key, String(value));
  return el;
}

function labels(id, values) {
  $(id).replaceChildren(...values.map(value => {
    const span = document.createElement('span');
    span.textContent = value;
    return span;
  }));
}

function tickStep(peak) {
  const base = 10 ** Math.floor(Math.log10(Math.max(1, peak / 4)));
  return base * [1, 2, 3, 4, 5, 6, 8, 10].find(n => n * base * 4 >= peak);
}

export function createTrend({ tr, number, time }) {
  const cursor = $('trend-cursor');
  const plot = $('trend-svg');
  const ranges = document.querySelectorAll('.trend-range button[data-seconds]');
  let seconds = 300, http = null, points = [], selectedEnd = null, step = 1;
  const x = i => points.length === 1 ? 300 : i * 600 / (points.length - 1);
  const y = value => 160 - value * 40 / step;
  const end = i => http.end_at - (points.length - 1 - i) * http.interval_seconds;

  function inspect(i) {
    if (!points.length) return;
    const point = points[i];
    const period = time(end(i) - http.interval_seconds) + ' – ' + time(end(i));
    cursor.value = i;
    cursor.setAttribute('aria-valuetext', tr('point', { time: period, total: number(point.total),
      client: number(point.client_errors), server: number(point.server_errors) }));
    $('trend-total').textContent = number(point.total);
    $('trend-4xx').textContent = number(point.client_errors);
    $('trend-5xx').textContent = number(point.server_errors);
    $('trend-time').textContent = period;
    $('trend-guide').setAttribute('x1', x(i));
    $('trend-guide').setAttribute('x2', x(i));
    $('trend-selected').setAttribute('cx', x(i));
    $('trend-selected').setAttribute('cy', y(point.total));
  }

  function select(i) {
    if (!points.length) return;
    selectedEnd = end(i);
    inspect(i);
  }
  function latest() {
    selectedEnd = null;
    inspect(points.length - 1);
  }
  cursor.addEventListener('input', () => select(cursor.valueAsNumber));
  function inspectPointer(event) {
    const rect = cursor.getBoundingClientRect();
    const fraction = Math.min(1, Math.max(0, (event.clientX - rect.left) / rect.width));
    select(Math.round(fraction * (points.length - 1)));
  }
  // The native slider thumb only covers a narrow strip. Make the whole plot
  // tappable, keeping the slider for keyboard and assistive technology.
  cursor.addEventListener('pointerdown', event => {
    cursor.focus({ preventScroll: true });
    inspectPointer(event);
  });
  cursor.addEventListener('pointermove', inspectPointer);
  cursor.addEventListener('pointerleave', event => {
    if (event.pointerType === 'mouse' && document.activeElement !== cursor) latest();
  });
  cursor.addEventListener('blur', latest);
  for (const button of ranges) button.addEventListener('click', () => {
    seconds = Number(button.dataset.seconds);
    selectedEnd = null;
    draw(http);
  });

  function draw(next) {
    if (next?.end_at < http?.end_at) selectedEnd = null;
    http = next;
    points = recentTraffic(http, seconds)?.points ?? [];
    for (const button of ranges) button.setAttribute('aria-pressed', String(Number(button.dataset.seconds) === seconds));
    $('trend-chart').hidden = !points.length;
    $('trend-note').textContent = !http ? tr('unavailable') : !points.length ? tr('collecting') :
      tr('trendNote', { seconds: http.interval_seconds });
    if (!points.length) {
      for (const id of ['trend-total', 'trend-4xx', 'trend-5xx', 'trend-time']) $(id).textContent = '—';
      selectedEnd = null;
      return;
    }
    const last = points.length - 1;
    step = tickStep(Math.max(...points.map(p => p.total)));
    labels('trend-y', [4, 3, 2, 1, 0].map(n => number(n * step)));
    labels('trend-x', points.length === 1 ? [time(end(0))] : [time(end(0)), time((end(0) + end(last)) / 2), time(end(last))]);
    const nodes = [svg('path', { d: 'M0 0H600 M0 40H600 M0 80H600 M0 120H600 M0 160H600', class: 'trend-grid' })];
    for (const field of ['total', 'client_errors', 'server_errors']) {
      if (field !== 'total' && !points.some(p => p[field])) continue;
      const line = points.map((p, i) => x(i) + ',' + y(p[field])).join(' ');
      if (field === 'total' && last > 0) {
        nodes.push(svg('polygon', { points: '0,160 ' + line + ' 600,160', class: 'trend-area' }));
      }
      if (last > 0) nodes.push(svg('polyline', { points: line, class: 'trend-line ' + field }));
      // Even one error should be visible when the total dwarfs the error series.
      if (field !== 'total') points.forEach((p, i) => {
        if (p[field]) nodes.push(svg('circle', { cx: x(i), cy: y(p[field]), r: 3.5, class: 'marker ' + field }));
      });
    }
    nodes.push(svg('line', { id: 'trend-guide', y1: 0, y2: 160 }));
    nodes.push(svg('circle', { id: 'trend-selected', r: 4.5 }));
    plot.replaceChildren(...nodes);
    cursor.max = last;
    cursor.disabled = last === 0;
    const i = points.findIndex((_, i) => end(i) === selectedEnd);
    if (i < 0) latest();
    else inspect(i);
  }
  return draw;
}

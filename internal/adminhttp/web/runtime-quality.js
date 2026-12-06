import { svg } from './runtime-chart.js';

const $ = id => document.getElementById(id);
const directions = ['up', 'down'];
const metrics = ['loss', 'jitter', 'rtt'];

// A missed report breaks the line. A percentile beyond the last bucket
// has only a lower bound, drawn separately as an upward triangle.
export function series(points, key) {
  const runs = [], bounds = [];
  let run;
  points.forEach((point, i) => {
    const sample = point?.[key];
    if (!Number.isFinite(sample?.value) || sample.above) {
      if (sample?.above) bounds.push([i, sample.value]);
      run = null;
      return;
    }
    if (!run) { run = []; runs.push(run); }
    run.push([i, sample.value]);
  });
  return { runs, bounds };
}

export function createQuality({ t, number, percent, time, date, node }) {
  const tr = (key, args) => t('admin.quality.' + key, args);
  const samples = count => t('admin.runtime.sampleCount', { count: number(count) });
  let report, range = 'short', selected = null;
  const buttons = $('quality-range').querySelectorAll('button');
  const charts = metrics.map(createChart);
  const reset = $('quality-reset');
  reset.addEventListener('click', () => { select(null); buttons[range === 'short' ? 0 : 1].focus({ preventScroll: true }); });
  for (const button of buttons) button.addEventListener('click', () => {
    range = button.dataset.window;
    selected = null;
    draw(report);
  });

  function format(sample, metric) {
    if (!sample?.samples) return '—';
    const n = sample.value;
    if (metric === 'loss') return percent(n);
    return (sample.above ? '> ' : sample.samples > 1 && n > 0 ? '≈ ' : '') + (n > 0 && n < .01 ? '<0.01' : number(n)) + ' ms';
  }
  function detail(s, metric) {
    if (!s) return '';
    const mean = metric === 'loss' || s.samples === 1 ? '' : tr('mean', { value: number(s.mean ?? 0) }) + ' · ';
    return mean + samples(s.samples);
  }
  function panel(title, rows, note) {
    const box = node('section', null, 'panel runtime-panel');
    const list = node('dl');
    for (const [key, value, detail] of rows) {
      const row = node('div', null, 'runtime-row');
      const dd = node('dd', value);
      if (detail) dd.append(node('small', detail));
      row.append(node('dt', tr(key)), dd);
      list.append(row);
    }
    box.append(node('h3', tr(title)), list, node('p', note, 'runtime-note'));
    return box;
  }

  function details(w, lastEvent) {
    const c = w.connections, e = w.events;
    const attempts = c ? c.success + c.failure : 0;
    const stages = ['publish', 'subscribe', 'start'].map(key => {
      const s = w.values[key];
      return [key, format(s, key), detail(s, key)];
    });
    const reasons = Object.entries(e?.reasons ?? {}).map(([key, n]) => tr(key) + ' ' + number(n)).join(' · ');
    $('quality-details').replaceChildren(
      panel('timing', stages, tr('timingNote')),
      panel('connections', [
        ['success', number(c?.success)], ['failure', number(c?.failure)],
        ['failureRate', attempts ? percent(c.failure * 100 / attempts) : '—'],
        ['signalFailure', number(c?.signal_failure)], ['active', number(c?.active)], ['resumes', number(c?.estimated_resumes)],
      ], tr('estimate')),
      panel('events', [
        ['aborted', number(e?.aborted)], ['abnormal', number(e?.abnormal), reasons],
        ['unknown', number(e?.unknown)], ['rejoined', number(e?.rejoined)],
        ['lastRejoin', date(e?.last_rejoin_at), e?.last_rejoin_at ? tr('gap', { seconds: number(e.last_gap_seconds ?? 0) }) : null],
      ], lastEvent ? tr('lastEvent', { time: date(lastEvent) }) : tr('waitingEvents')),
    );
  }

  function createChart(key) {
    const row = node('section', null, 'quality-chart');
    const summary = node('div', null, 'quality-summary');
    const title = node('h4');
    summary.append(title);
    const readings = directions.map(dir => {
      const line = node('div', null, dir);
      const label = node('span'), value = node('strong'), count = node('small');
      line.append(label, value, count);
      summary.append(line);
      return { label, value, count };
    });
    const graph = node('div', null, 'quality-graph');
    const axis = node('div', null, 'quality-y'), times = node('div', null, 'quality-x');
    const plot = node('div', null, 'quality-plot');
    const image = svg('svg', { viewBox: '0 0 600 100', preserveAspectRatio: 'none', 'aria-hidden': true });
    const guide = svg('line', { y1: 0, y2: 100, class: 'quality-guide' });
    const empty = node('span', null, 'quality-empty');
    const cursor = node('input');
    cursor.type = 'range';
    cursor.min = '0';
    cursor.step = '1';
    const inspect = event => {
      const rect = cursor.getBoundingClientRect();
      const fraction = Math.max(0, Math.min(1, (event.clientX - rect.left) / rect.width));
      select(Math.round(fraction * Number(cursor.max)));
    };
    cursor.addEventListener('input', () => select(cursor.valueAsNumber));
    cursor.addEventListener('pointerdown', inspect);
    cursor.addEventListener('pointermove', inspect);
    cursor.addEventListener('pointerleave', e => {
      if (e.pointerType === 'mouse' && document.activeElement !== cursor) select(null);
    });
    cursor.addEventListener('keydown', e => { if (e.key === 'Escape') select(null); });
    plot.append(image, empty, cursor);
    graph.append(axis, plot, times);
    row.append(summary, graph);
    $('quality-charts').append(row);
    return { key, title, readings, image, guide, cursor, empty, axis, times };
  }

  const x = (i, length) => 600 * i / Math.max(1, length - 1);
  function plot(chart, w, end) {
    const { key, title, image, guide, cursor, empty, axis, times } = chart;
    const points = w.history, last = points.length - 1;
    const values = points.flatMap(p => directions.map(d => p?.[d + '_' + key]?.value ?? 0));
    const peak = Math.max(...values, key === 'loss' ? .1 : 1);
    const unit = 10 ** Math.floor(Math.log10(peak));
    const top = Math.ceil(peak / unit) * unit;
    const y = v => 100 - 100 * v / top;
    const xy = ([i, v]) => x(i, points.length) + ',' + y(v);
    title.textContent = tr(key);
    const hasData = directions.some(d => w.values[d + '_' + key]?.samples);
    empty.hidden = hasData;
    empty.textContent = tr('empty');
    cursor.disabled = !hasData;
    cursor.max = last;
    cursor.setAttribute('aria-label', tr('inspect', { name: tr(key) }));
    axis.replaceChildren(...[top, top / 2, 0].map(v => node('span', hasData ? number(v) : '—')));
    times.replaceChildren(...[last, last / 2, 0].map(n => node('span', time(end - Math.round(n) * w.interval_seconds))));
    image.replaceChildren(svg('path', { d: 'M0 0H600 M0 50H600 M0 100H600', class: 'trend-grid' }));
    for (const dir of directions) {
      const { runs, bounds } = series(points, dir + '_' + key);
      for (const run of runs) {
        image.append(svg('polyline', { points: run.map(xy).join(' '), class: 'trend-line ' + dir }));
        for (const [i, v] of run.length === 1 ? run : [run[0], run.at(-1)]) {
          image.append(svg('circle', { cx: x(i, points.length), cy: y(v), r: 3, class: dir }));
        }
      }
      for (const [i, v] of bounds) {
        image.append(svg('path', { d: 'M' + xy([i, v]) + 'l-5 5h10z', class: dir }));
      }
    }
    image.append(guide);
  }

  function select(i) {
    const live = report?.livekit, w = live?.[range];
    if (!w) return;
    const last = w.history.length - 1;
    selected = i == null ? null : live.end_at - (last - i) * w.interval_seconds;
    const values = i == null ? w.values : w.history[i];
    const period = i == null ? tr('summary') : time(selected - w.interval_seconds) + ' – ' + time(selected);
    $('quality-period').textContent = period;
    reset.hidden = i == null;
    for (const chart of charts) {
      const { guide, cursor, key, readings } = chart;
      const spoken = [];
      directions.forEach((dir, j) => {
        const s = values?.[dir + '_' + key];
        readings[j].label.textContent = tr(dir);
        readings[j].value.textContent = format(s, key);
        readings[j].count.textContent = detail(s, key);
        spoken.push(tr(dir) + ' ' + format(s, key) + ' ' + readings[j].count.textContent);
      });
      guide.setAttribute('visibility', i == null ? 'hidden' : 'visible');
      for (const attr of ['x1', 'x2']) guide.setAttribute(attr, x(i ?? last, last + 1));
      cursor.value = i ?? last;
      cursor.setAttribute('aria-valuetext', [period, ...spoken].join(' · '));
    }
  }

  function draw(next) {
    report = next;
    const live = report?.livekit;
    const state = !report ? 'waiting' : live?.status ?? 'disabled';
    const badge = $('quality-status');
    badge.textContent = tr(state);
    badge.className = 'pill ' + (state === 'ok' ? 'enabled' : ['starting', 'baseline', 'waiting', 'disabled'].includes(state) ? 'neutral' : 'warning');
    $('quality-body').hidden = !live;
    $('quality-range').hidden = !live;
    if (!live) {
      selected = null;
      $('quality-source').textContent = report ? tr('enable') : t('admin.runtime.unavailable');
      return;
    }
    const w = live[range];
    for (const button of buttons) button.setAttribute('aria-pressed', String(button.dataset.window === range));
    $('quality-source').textContent = tr('source', { time: date(live.success_at), covered: number(w.covered_seconds / 60),
      total: range === 'hour' ? 60 : 5, attempt: live.attempt_at ? time(live.attempt_at) : '—' });
    $('quality-chart-note').textContent = tr('note', { seconds: w.interval_seconds });
    details(w, live.last_event_at);
    for (const chart of charts) plot(chart, w, live.end_at);
    const i = selected == null ? -1 : w.history.length - 1 - Math.round((live.end_at - selected) / w.interval_seconds);
    select(i >= 0 && i < w.history.length ? i : null);
  }
  return draw;
}

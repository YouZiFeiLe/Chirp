import { getLocale, setText, t } from '/assets/i18n.js';
import { cpuPercent, createTrend, recentTraffic, svg } from './runtime-chart.js';
import { createQuality } from './runtime-quality.js';

const $ = id => document.getElementById(id);
const tr = (key, params) => t(`admin.runtime.${key}`, params);
const date = sec => sec ? new Date(sec * 1000).toLocaleString(getLocale()) : '—';
const time = sec => new Date(sec * 1000).toLocaleTimeString(getLocale(), { hourCycle: 'h23' });
const number = n => Number.isFinite(n) ? n.toLocaleString(getLocale(), { maximumFractionDigits: 2 }) : '—';
const percent = n => n == null ? '—' : (n > 0 && n < 0.01 ? '<0.01' : number(n)) + '%';
const pair = (a, b) => a + ' / ' + b;
const ms = (v, key) => v?.samples ? (v[key] > 0 && v[key] < 10 ? '<0.01' : number(v[key] / 1000)) : '—';
function bytes(n) {
  if (n == null) return '—';
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  let i = 0;
  while (n >= 1024 && i < units.length - 1) { n /= 1024; i++; }
  return number(n) + ' ' + units[i];
}
function node(tag, text, cls) {
  const el = document.createElement(tag);
  if (text != null) el.textContent = text;
  if (cls) el.className = cls;
  return el;
}

function panel(title, rows, note) {
  const box = node('section', null, 'panel runtime-panel');
  const list = node('dl');
  for (const [key, value] of rows) {
    const row = node('div', null, 'runtime-row');
    row.append(node('dt', tr(key)), node('dd', value));
    list.append(row);
  }
  box.append(node('h3', tr(title)), list);
  if (note) box.append(node('p', note, 'runtime-note'));
  return box;
}

function headline(id, value, unit = '') {
  const target = $(id);
  target.replaceChildren(value);
  if (unit && value !== '—') target.append(node('span', unit));
}

function summary(v) {
  const recent = recentTraffic(v.http);
  const latency = v.http?.latency;
  headline('request-rate', number(recent?.rate), 'req/s');
  $('request-total').textContent = recent ? tr('volume', { seconds: recent.duration, count: number(recent.total) }) : '—';
  headline('error-rate', percent(recent?.errorRate));
  $('error-rate').classList.toggle('has-errors', recent?.server > 0);
  $('error-total').textContent = recent ? tr('errors', { seconds: recent.duration, client: number(recent.client), server: number(recent.server) }) : '—';
  headline('api-p95', ms(latency, 'p95_us'), 'ms');
  $('api-p99').textContent = latency?.samples ? 'P99  ' + ms(latency, 'p99_us') + ' ms · ' + tr('sampleCount', { count: number(latency.samples) }) : tr('noSamples');
  headline('group-members', number(v.groups?.participants));
  $('group-summary').textContent = tr('groupSummary', { rooms: number(v.groups?.active_rooms), waiting: number(v.groups?.waiting) });
}

function capacity(label, used, limit, format, warnAt = 1) {
  const row = node('div', null, 'capacity-row');
  const ratio = used != null && limit > 0 ? used / limit : null;
  const head = node('div');
  head.append(node('span', tr(label)), node('strong', ratio == null ? '—' : percent(100 * ratio)));
  row.append(head);
  if (ratio != null) {
    const bar = node('meter');
    bar.max = limit;
    bar.value = used;
    bar.setAttribute('aria-label', tr(label));
    bar.setAttribute('aria-valuetext', pair(format(used), format(limit)));
    row.classList.toggle('at-limit', ratio >= warnAt);
    row.append(bar);
  }
  row.append(node('span', pair(format(used), format(limit))));
  return row;
}

function latencies(v) {
  const rows = [
    ['http', v.http?.latency], ['ordinary', v.transfers?.join_latency],
    ['smooth', v.groups?.commit_latency], ['lease', v.groups?.lease_latency],
    ['snapshot', v.authority?.snapshot_latency], ['directory', v.directory_latency],
    ['writerWait', v.store.writer_wait],
  ];
  const max = Math.max(1, ...rows.map(([, value]) => value?.p99_us ?? 0));
  $('latency-rows').replaceChildren(...rows.map(([key, value]) => {
    const row = node('tr');
    const label = node('th', tr(key));
    label.scope = 'row';
    const graph = node('td', null, 'latency-plot');
    if (value?.samples) {
      const bar = svg('svg', { viewBox: '0 0 100 8', preserveAspectRatio: 'none', 'aria-hidden': true });
      for (const field of ['p99_us', 'p95_us']) {
        bar.append(svg('rect', { width: 100 * value[field] / max, height: 8, class: field }));
      }
      graph.append(bar);
    }
    row.append(label, graph, node('td', ms(value, 'p95_us')), node('td', ms(value, 'p99_us')),
      node('td', value ? pair(number(value.samples), number(value.count)) : '—'));
    return row;
  }));
}

function metrics(v, cpu) {
  const { store: s, groups: g, authority: a, transfers: f, database: db, authorization_database: auth, http } = v;
  const files = f?.limit > 0 ? f : null;
  summary(v);
  latencies(v);
  $('runtime-capacity').replaceChildren(
    capacity('quota', s.reserved_bytes, s.quota_bytes, bytes, 0.9),
    capacity('transferSlots', files?.in_flight, files?.limit, number),
    capacity('pool', s.in_use_connections, s.max_connections, number),
  );
  const uptime = v.uptime_seconds;
  const hits = a?.cache_hits + a?.cache_misses;
  $('runtime-stats').replaceChildren(
    panel('http', [
      ['inFlight', number(http?.in_flight)], ['streams', number(http?.streams)],
      ['responses', number(http?.totals.total)], ['httpErrors', pair(number(http?.totals.client_errors), number(http?.totals.server_errors))],
      ['interrupted', number(http?.interrupted)],
    ], tr('httpScope')),
    panel('process', [
      ['cpuUsage', cpu == null && v.cpu_ms != null ? tr('nextSample') : percent(cpu)],
      ['cpu', v.cpu_ms == null ? '—' : number(v.cpu_ms / 1000) + ' s'],
      ['goMemory', bytes(v.go_memory_bytes)], ['heap', bytes(v.heap_bytes)],
      ['gc', number(v.gc_cycles)], ['goroutines', number(v.goroutines)],
      ['uptime', tr('duration', { days: Math.floor(uptime / 86400), hours: Math.floor(uptime / 3600) % 24, minutes: Math.floor(uptime / 60) % 60 })],
      ['started', date(v.started_at)],
    ]),
    panel('calls', [
      ['rooms', pair(number(g?.active_rooms), number(g?.participants))],
      ['admissions', pair(number(s.admissions), number(s.reservations))],
      ['joining', pair(number(g?.pending_joins), number(g?.waiting))],
      ['rotating', pair(number(g?.rotating_rooms), number(g?.suspended_rooms))],
      ['rotations', pair(number(g?.rotations_completed), number(g?.rotation_timeouts))],
      ['pauses', number(g?.authority_pauses)], ['commits', number(g?.joins_committed)],
      ['directoryFailures', number(v.directory?.failures)], ['directoryFailedAt', date(v.directory?.last_failure_at)],
      ['directorySuccess', date(v.directory?.last_full_success_at)],
    ]),
    panel('storage', [
      ['business', pair(bytes(db.bytes), bytes(db.wal_bytes))], ['businessFree', bytes(db.free_bytes)],
      ['authSize', pair(bytes(auth.bytes), bytes(auth.wal_bytes))], ['authFree', bytes(auth.free_bytes)],
      ['connections', pair(number(s.in_use_connections), number(s.open_connections))],
      ['waits', pair(number(s.wait_count), number(s.wait_ms) + ' ms')],
      ['checkpoint', number(s.checkpoint?.pending_frames)], ['checked', date(s.checkpoint?.checked_at)],
    ]),
    panel('files', [
      ['fileFree', bytes(v.attachment_free_bytes)], ['deliveries', pair(number(s.uploads), number(s.deliveries))],
      ['activeFiles', number(files?.active_files)], ['removal', number(files?.pending_removal)],
      ['traffic', pair(bytes(files?.uploaded_bytes), bytes(files?.downloaded_bytes))],
      ['busy', pair(number(files?.busy), number(files?.slots_full))],
    ]),
    panel('authority', [
      ['health', a ? t('common.available') : t('common.unavailable')],
      ['accounts', pair(number(a?.accounts), number(a?.records))], ['historyBytes', bytes(a?.account_bytes)],
      ['limits', pair(number(a?.ordinary_version_limit), bytes(a?.ordinary_byte_limit))],
      ['near', number(a?.near_version_limit)], ['nearBytes', number(a?.near_byte_limit)],
      ['cache', pair(number(a?.cache_hits), number(a?.cache_misses))],
      ['hitRate', percent(hits ? 100 * a.cache_hits / hits : null)],
    ]),
  );
}

function warnings(v) {
  if (!v) return [];
  const messages = [];
  const missing = [];
  if (!v.http) missing.push(tr('http'));
  if (!v.groups) missing.push(tr('calls'));
  if (!v.authority) missing.push(tr('authority'));
  if (!v.transfers?.limit) missing.push(tr('files'));
  if (v.store.maintenance.active && v.media_participants == null) missing.push(tr('media'));
  if (missing.length) messages.push(tr('missing', { names: missing.join(' · ') }));
  if (v.livekit && !['starting', 'baseline', 'ok'].includes(v.livekit.status)) messages.push(t('admin.quality.warning'));
  for (const [name, free] of [['businessFree', v.database.free_bytes], ['authFree', v.authorization_database.free_bytes], ['fileFree', v.attachment_free_bytes]]) {
    if (free != null && free < 2 ** 30) messages.push(tr('diskWarning', { name: tr(name), size: bytes(free) }));
  }
  if (v.store.quota_bytes > 0 && v.store.reserved_bytes >= v.store.quota_bytes * 0.9) messages.push(tr('quotaWarning'));
  if (v.authority?.near_version_limit || v.authority?.near_byte_limit) messages.push(tr('historyWarning'));
  if (v.groups?.suspended_rooms) messages.push(tr('suspendedWarning', { count: number(v.groups.suspended_rooms) }));
  if (v.transfers?.limit > 0 && v.transfers.in_flight >= v.transfers.limit) messages.push(tr('fullWarning'));
  if (v.store.needs_attention) messages.push(tr('attentionWarning', { count: number(v.store.needs_attention) }));
  return messages;
}

// Mirror the inputs to drainStatus so a nonzero reservation or open file is
// visible even when the media count is zero. Only the server decides readiness.
function maintenanceCounts(v) {
  const s = v?.store;
  const f = v?.transfers?.limit ? v.transfers : null;
  const active = s?.maintenance.active;
  const counts = s ? [
    ['activeAdmissions', s.admissions], ['reservations', s.reservations], ['participants', v.groups?.participants],
    ['preparing', v.groups?.pending_joins], ['waiting', v.groups?.waiting], ['uploads', s.uploads],
    ['distributing', s.deliveries], ['activeChunks', f?.in_flight], ['activeFiles', f?.active_files],
    ['cleanup', s.unfinished_operations],
  ] : [];
  if (active) counts.push(['media', v.media_participants]);
  $('maintenance-counts').replaceChildren(...counts.map(([key, value]) => {
    const row = node('div');
    row.classList.toggle('blocking', Boolean(active && value !== 0));
    row.append(node('dt', tr(key)), node('dd', number(value)));
    return row;
  }));
  $('maintenance-since').textContent = active ? tr('since', { time: date(s.maintenance.started_at) }) : '';
}

function operation(item) {
  const row = node('article', null, 'operation-item');
  const head = node('div');
  head.append(node('strong', tr(item.kind)), node('span', tr(item.status), 'pill ' + (item.status === 'completed' ? 'enabled' : 'warning')));
  const stage = (ok) => tr(ok ? 'done' : 'unfinished');
  const target = [item.room_id, item.member_id].filter(Boolean).join(' · ');
  row.append(head, node('p', target), node('p', tr('stages', {
    database: stage(item.database_committed), group: stage(item.group_done), media: stage(item.media_done),
  })), node('p', tr('attempts', { count: item.attempts, targets: item.target_count, time: date(item.updated_at) }), 'operation-meta'),
  node('p', item.id, 'operation-meta'));
  if (item.last_failure_at) row.append(node('p', tr('lastFailure', { time: date(item.last_failure_at) }), 'operation-meta'));
  if (item.status === 'pending' && item.next_retry_at) row.append(node('p', tr('nextAttempt', { time: date(item.next_retry_at) }), 'operation-meta'));
  if (item.status === 'needs_attention') {
    const retry = node('button', tr('retry'), 'button secondary');
    retry.type = 'button';
    retry.dataset.retry = item.id;
    row.append(retry);
  }
  return row;
}

export function initRuntime({ api, confirm, mutate, toast, canEdit }) {
  let report = null, operations = null, sampled = 0, sequence = 0, loading = false, previous = '';
  let revision = -1, cpu = null, rendered, language;
  const drawTrend = createTrend({ tr, number, time });
  const drawQuality = createQuality({ t, number, percent, time, date, node });
  const views = document.querySelectorAll('.runtime-nav button');
  function showView(id) {
    for (const button of views) {
      const target = button.getAttribute('aria-controls');
      button.setAttribute('aria-pressed', String(target === id));
      $(target).hidden = target !== id;
    }
  }
  for (const button of views) button.addEventListener('click', () => showView(button.getAttribute('aria-controls')));
  $('maintenance-banner').querySelector('a').addEventListener('click', () => showView('runtime-maintenance'));
  function observeWindow(window) {
    if (!window || window.revision < revision) return;
    revision = window.revision;
    $('maintenance-banner').hidden = !window.active;
    if (report && report.store.maintenance.revision < revision) {
      report = null;
      render();
    }
  }
  const visible = () => !document.hidden && (location.hash === '#system' || (location.hash === '#main' && !$('view-system').hidden));
  const enabled = () => Boolean(report) && canEdit() && performance.now() - sampled < 15000;
  function updateButtons() {
    for (const el of document.querySelectorAll('#maintenance-form input, #maintenance-form button')) el.disabled = !enabled();
    for (const el of document.querySelectorAll('#operation-list button')) el.disabled = !canEdit();
  }
  function clock() {
    const w = report?.store.maintenance;
    if (!w?.active) { $('maintenance-clock').textContent = ''; return; }
    const left = w.deadline_at - report.server_time - Math.floor((performance.now() - sampled) / 1000);
    const remaining = left > 0 ? Math.floor(left / 60) + ':' + String(left % 60).padStart(2, '0') : tr('elapsed');
    $('maintenance-clock').textContent = tr('deadline', { time: date(w.deadline_at), remaining });
  }
  function render() {
    const s = report?.store;
    const drain = report?.drain;
    const active = s?.maintenance.active;
    const badge = $('drain-status');
    badge.textContent = drain ? tr(drain) : '—';
    badge.className = 'pill ' + (!drain ? 'neutral' : drain === 'ready' || drain === 'off' ? 'enabled' : 'warning');
    setText('#maintenance-save', active ? 'admin.runtime.reschedule' : 'admin.runtime.start');
    $('maintenance-stop').hidden = !active;
    clock();
    const pending = $('operation-count');
    const failed = !$('operations-error').hidden;
    pending.hidden = !failed && !s?.unfinished_operations;
    pending.textContent = failed ? '!' : number(s?.unfinished_operations);
    pending.title = failed ? tr('operationsFailed') : tr('unfinished');
    $('runtime-empty').hidden = Boolean(report) || !$('runtime-error').hidden;
    $('runtime-empty').textContent = sampled ? tr('stale') : t('common.loadingEllipsis');
    if (rendered !== report || language !== getLocale()) {
      maintenanceCounts(report);
      const alerts = warnings(report);
      const warningBox = $('capacity-warnings');
      const message = alerts.join('\n');
      if (warningBox.textContent !== message) warningBox.textContent = message;
      warningBox.hidden = !message;
      $('runtime-dashboard').hidden = !report;
      $('runtime-sample').textContent = report ? tr('sampled', { time: time(report.server_time) }) : tr('unavailable');
      $('runtime-sample').classList.toggle('current', Boolean(report));
      if (report) metrics(report, cpu);
      drawTrend(report?.http);
      drawQuality(report);
      rendered = report;
      language = getLocale();
    }
    const signature = JSON.stringify([getLocale(), operations]);
    if (signature !== previous) {
      previous = signature;
      const focus = document.activeElement?.dataset?.retry;
      const list = $('operation-list');
      list.replaceChildren(...(operations?.length ? operations.map(operation) : [node('p', operations ? tr('empty') : '—')]));
      updateButtons();
      if (focus) [...list.querySelectorAll('button')].find(el => el.dataset.retry === focus)?.focus({ preventScroll: true });
    }
    updateButtons();
  }
  async function refresh(force = false) {
    if (!visible() || (!force && (loading || document.querySelector('dialog[open]')))) return;
    if (report && performance.now() - sampled >= 15000) { report = null; render(); }
    const id = ++sequence;
    loading = true;
    // A slow or unavailable media lookup must not hide cleanup progress.
    async function read(path, target, apply) {
      try {
        const value = await api(path);
        if (id !== sequence) return;
        apply(value);
        $(target).hidden = true;
      } catch (error) {
        if (id !== sequence) return;
        apply(null);
        setText($(target), error);
        $(target).hidden = false;
      }
      render();
    }
    try {
      await Promise.all([
        read('/runtime', 'runtime-error', next => {
          observeWindow(next?.store.maintenance);
          cpu = cpuPercent(report, next);
          report = next && next.store.maintenance.revision >= revision ? next : null;
          sampled = performance.now();
        }),
        read('/operations', 'operations-error', next => { operations = next?.operations ?? null; }),
      ]);
    } finally {
      if (id === sequence) loading = false;
    }
  }
  function change(minutes) {
    if (!enabled()) return;
    const revision = report.store.maintenance.revision;
    const label = minutes === 0 ? 'admin.runtime.stop' : report.store.maintenance.active ? 'admin.runtime.reschedule' : 'admin.runtime.start';
    confirm({ title: label, label, danger: false,
      description: minutes ? { key: 'admin.runtime.confirm', params: { minutes } } : 'admin.runtime.confirmStop',
      action: async () => {
        try {
          observeWindow(await api('/maintenance', 'PUT', { revision, minutes }));
          $('confirm-dialog').close();
          toast('admin.runtime.updated');
        } finally { await refresh(true); }
      },
    });
  }
  $('maintenance-form').addEventListener('submit', event => {
    event.preventDefault();
    change($('maintenance-minutes').valueAsNumber);
  });
  $('maintenance-stop').addEventListener('click', () => change(0));
  $('operation-list').addEventListener('click', event => {
    const id = event.target.closest('button')?.dataset.retry;
    if (!id || !canEdit()) return;
    mutate(async () => {
      await api('/operations/' + encodeURIComponent(id) + '/retry', 'POST', {});
      toast('admin.runtime.retried');
      await refresh(true);
    }, { errorTarget: '#operations-error' });
  });
  window.addEventListener('chirp:languagechange', render);
  window.addEventListener('hashchange', () => refresh(true));
  document.addEventListener('visibilitychange', () => {
    ++sequence;
    loading = false;
    report = null;
    operations = null;
    render();
    refresh(true);
  });
  $('refresh-button').addEventListener('click', () => refresh(true));
  setInterval(() => {
    if (!visible()) return;
    // Do not leave a stale ready badge visible during a long request or dialog.
    if (report && performance.now() - sampled >= 15000) {
      report = null;
      render();
    } else clock();
  }, 1000);
  setInterval(() => refresh(), 5000);
  refresh();
  return { updateButtons, observeWindow };
}

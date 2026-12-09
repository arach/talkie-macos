(() => {
  'use strict';
  const EXPECTED_SCHEMA = 'talkie.meeting.digest/3';
  const DEFAULT_IDENTITY_LIMIT = 3;
  const root = document.querySelector('#tape');
  const config = window.__TALKIE_TAPE_CONFIG__ || {};
  let activeIndex = 0;
  let activeVoice = null;

  const esc = value => String(value ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const fmt = seconds => `${Math.floor(seconds / 60)}:${String(Math.round(seconds % 60)).padStart(2, '0')}`;
  const x = (seconds, duration) => Math.max(0, Math.min(100, seconds / duration * 100));
  // Seconds between labelled ticks. A fixed minute worked on the short
  // meetings this was built against and falls apart past twenty: a
  // ninety-minute recording drew a hundred labels into the same strip, which
  // renders as a grey smear rather than a scale. Step up with duration so a
  // ruler always carries roughly eight to fifteen legible marks.
  // The theme band. Walks passages in order emitting one cell per theme
  // spanning the passages it claims, and a blank cell for any passage no
  // theme claimed — so the band always has exactly as many columns as the
  // strip below it and the two stay aligned while they scroll together.
  const themeRow = (digest, esc, fmt) => {
    const themes = Array.isArray(digest.themes) ? digest.themes : [];
    if (!themes.length) return '';
    const startsAt = new Map(themes.filter(t => t.passages?.length).map(t => [t.passages[0], t]));
    const claimed = new Set(themes.flatMap(t => t.passages || []));
    let cells = '';
    for (let i = 0; i < digest.passages.length; i++) {
      const theme = startsAt.get(i);
      if (theme) {
        const span = theme.passages.length;
        cells += `<div class="theme" style="grid-column:span ${span}"${theme.summary ? ` title="${esc(theme.summary)}"` : ''}><b>${esc(theme.title)}</b><small>${fmt(theme.start)}–${fmt(theme.end)}</small></div>`;
        i += span - 1;
      } else if (!claimed.has(i)) {
        cells += '<div class="theme gap"></div>';
      }
    }
    return `<nav class="themes" aria-label="Meeting themes">${cells}</nav>`;
  };
  const tickStep = duration =>
    duration > 5400 ? 900 : duration > 2700 ? 600 : duration > 1200 ? 300 : duration > 600 ? 120 : 60;

  async function loadDigest() {
    if (window.__TALKIE_DIGEST__) return window.__TALKIE_DIGEST__;
    const requested = new URLSearchParams(location.search).get('digest');
    if (!requested && window.__TALKIE_FIXTURE__) return window.__TALKIE_FIXTURE__;
    const response = await fetch(requested);
    if (!response.ok) throw new Error(`Digest load failed (${response.status})`);
    return response.json();
  }

  function validate(digest) {
    if (digest?.schema !== EXPECTED_SCHEMA) throw new Error(`Expected ${EXPECTED_SCHEMA}`);
    if (!Number.isFinite(digest.duration) || !Array.isArray(digest.passages) || !Array.isArray(digest.voices)) throw new Error('Digest is missing timeline fields');
  }

  function filtered(turn) { return activeVoice && turn.voice !== activeVoice; }

  function tapeSVG(digest, mini) {
    const identityLimit = config.identityLimit ?? DEFAULT_IDENTITY_LIMIT;
    const remote = digest.voices.filter(v => v.id !== 'local');
    const splitRoom = remote.length <= identityLimit;
    const lanes = splitRoom ? Math.max(remote.length, 1) : 1;
    const center = mini ? 12 : 38;
    const localHeight = mini ? 7 : 24;
    const laneHeight = mini ? 3 : 10;
    const laneGap = mini ? 1 : 3;
    const height = mini ? 28 : center + 5 + lanes * (laneHeight + laneGap) + 7;
    const lane = id => splitRoom ? Math.max(0, remote.findIndex(v => v.id === id)) : 0;
    const allTurns = digest.passages.flatMap(p => p.turns.map(t => ({...t, passage:p.index})));
    const rects = allTurns.map(t => {
      const local = t.voice === 'local';
      const y = local ? center - localHeight - 2 : center + 4 + lane(t.voice) * (laneHeight + laneGap);
      const h = local ? localHeight : laneHeight;
      const opacity = filtered(t) ? .13 : (local ? .95 : splitRoom ? .82 : Math.min(.92, .55 + .1 * remote.length));
      return `<rect x="${x(t.start,digest.duration)}" y="${y}" width="${Math.max(x(t.end,digest.duration)-x(t.start,digest.duration),.18)}" height="${h}" rx=".7" fill="${local?'var(--amber)':'var(--room)'}" opacity="${opacity}"/>`;
    }).join('');
    const pauses = digest.pauses.map(p => p.end == null ? '' : `<g><rect x="${x(p.start,digest.duration)}" width="${Math.max(x(p.end,digest.duration)-x(p.start,digest.duration),.25)}" height="${height}" fill="url(#splice)"/><line x1="${x(p.start,digest.duration)}" x2="${x(p.start,digest.duration)}" y2="${height}" stroke="var(--amber)" stroke-opacity=".6" stroke-dasharray="2 3" vector-effect="non-scaling-stroke"/></g>`).join('');
    const hits = mini ? '' : digest.passages.map(p => `<rect class="passage-hit" data-passage="${p.index}" tabindex="0" role="button" aria-label="Play passage ${p.index+1} at ${fmt(p.start)}" x="${x(p.start,digest.duration)}" width="${Math.max(x(p.end,digest.duration)-x(p.start,digest.duration),.5)}" height="${height}" fill="transparent"/>`).join('');
    const playhead = Number.isFinite(config.currentTime) ? `<line x1="${x(config.currentTime,digest.duration)}" x2="${x(config.currentTime,digest.duration)}" y2="${height}" stroke="var(--amber)" stroke-width="1.5" vector-effect="non-scaling-stroke"/>` : '';
    const grat = mini ? '' : `<rect width="100" height="${height}" fill="url(#grat)"/>`;
    return `<svg class="tape-svg" viewBox="0 0 100 ${height}" style="height:${height}px" preserveAspectRatio="none" role="img" aria-label="Two-track meeting tape: you above the signal line, room below"><defs><pattern id="splice" width="4" height="4" patternUnits="userSpaceOnUse" patternTransform="rotate(45)"><rect width="4" height="4" fill="#fff" fill-opacity=".025"/><line y2="4" stroke="var(--amber)" stroke-opacity=".35" stroke-width="1"/></pattern><pattern id="grat" width="5" height="8" patternUnits="userSpaceOnUse"><line x1="0" x2="0" y2="8" stroke="var(--grat)" stroke-width=".18"/></pattern></defs><rect width="100" height="${height}" fill="var(--screen)"/>${grat}${pauses}<line x2="100" y1="${center}" y2="${center}" stroke="var(--amber)" stroke-opacity=".45" vector-effect="non-scaling-stroke"/>${rects}${playhead}${hits}</svg>`;
  }

  function render(digest) {
    const mini = config.mode === 'mini';
    root.className = `instrument ${mini ? 'mini' : 'detail'}`;
    const p = digest.passages[activeIndex] || digest.passages[0];
    const voiceMap = Object.fromEntries(digest.voices.map(v => [v.id, v.label]));
    root.innerHTML = `<div class="bay">${mini ? '' : `<header class="rail"><strong>TAPE</strong><span class="hint">YOU ABOVE · ROOM BELOW</span><span class="count">${digest.passages.length} PASSAGES · ${digest.voices.length} VOICES</span></header><nav class="voice-filters" aria-label="Filter tape by voice"><button class="voice-filter" data-voice="" aria-pressed="${activeVoice===null}">ALL VOICES</button>${digest.voices.map(v=>`<button class="voice-filter" data-voice="${esc(v.id)}" aria-pressed="${activeVoice===v.id}">${esc(v.label)}<em>${Math.round(v.share*100)}%</em></button>`).join('')}</nav>`}<div class="screen">${tapeSVG(digest,mini)}</div>${mini ? '' : `<div class="ruler">${(step=>Array.from({length:Math.floor(digest.duration/step)+1},(_,i)=>`<span class="tick" style="left:${x(i*step,digest.duration)}%"><label>${fmt(i*step)}</label></span>`).join(''))(tickStep(digest.duration))}</div><div class="strip">${themeRow(digest,esc,fmt)}<nav class="passages" style="--passage-count:${digest.passages.length}" aria-label="Meeting passages">${digest.passages.map(q=>`<button class="passage ${q.index===p.index?'active':''}" data-passage="${q.index}"><i>${String(q.index+1).padStart(2,'0')}</i><b>${esc(q.title || q.excerpt)}</b><small>${fmt(q.start)}–${fmt(q.end)}</small></button>`).join('')}</nav></div><section class="readout"><div class="readout-head"><h2>${esc(p.title || p.excerpt)}</h2><time>${fmt(p.start)}–${fmt(p.end)}</time><span class="voice-count">${p.voices.length} ${p.voices.length===1?'VOICE':'VOICES'}</span></div>${p.summary?`<p>${esc(p.summary)}</p>`:''}<div class="turns">${p.turns.filter(t=>!filtered(t)).map(t=>`<div class="turn ${t.voice==='local'?'you':''}"><strong>${esc(voiceMap[t.voice]||t.voice)}</strong><span>${esc(t.text)}</span></div>`).join('')}</div></section>`}</div>`;
    bind(digest);
  }

  function select(digest,index,seek) {
    activeIndex = Number(index);
    render(digest);
    const passage = digest.passages[activeIndex];
    if (seek && passage && window.webkit?.messageHandlers?.meetingTape) window.webkit.messageHandlers.meetingTape.postMessage({seconds:passage.start});
  }
  function bind(digest) {
    root.querySelectorAll('[data-passage]').forEach(el => {
      el.addEventListener('click',()=>select(digest,el.dataset.passage,true));
      el.addEventListener('mouseenter',()=>select(digest,el.dataset.passage,false));
      el.addEventListener('keydown',e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();select(digest,el.dataset.passage,true)}});
    });
    root.querySelectorAll('[data-voice]').forEach(el=>el.addEventListener('click',()=>{activeVoice=el.dataset.voice||null;render(digest)}));
  }

  loadDigest().then(digest => { validate(digest); window.meetingTape = { setCurrentTime(seconds) { config.currentTime = Number(seconds); render(digest); } }; render(digest); }).catch(error => { root.innerHTML = `<p class="error">TAPE UNAVAILABLE · ${esc(error.message)}</p>`; });
})();

// The page on which a person decides about explored cases. Served live it saves every change; opened as a file it only
// shows. Everything from the app or the agent is put in as text, never as markup.
import DesignSystem
import Foundation

public enum CaseReviewPage {
  /// `state`: the case set as JSON.
  public static func html(title: String, state: String, live: Bool = false) -> String {
    // Inside a script element only "<" can end it early.
    let safe = state.replacingOccurrences(of: "<", with: "\\u003c").replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    let nonce = UUID().uuidString
    return """
      <!doctype html>
      <html lang="en">
      <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <meta name="color-scheme" content="light dark">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src 'self' file: data:; connect-src 'self'; style-src 'unsafe-inline'; script-src 'nonce-\(nonce)'">
      <link rel="icon" href="data:,">
      <title>\(escapeMarkup(title))</title>
      <style>
      \(DSCSS.tokens)
      \(DSCSS.components)
      \(css)
      </style>
      </head>
      <body>
      <main class="ds-page ds-stack" id="page"></main>
      <script nonce="\(nonce)">
      const LIVE = \(live);
      let S = \(safe);
      \(script)
      </script>
      </body>
      </html>

      """
  }

  private static let css = """
    .cr-bar { position: sticky; top: 0; z-index: 2; display: flex; flex-wrap: wrap; align-items: center; gap: var(--space-3); padding: var(--space-3) var(--space-4); }
    .cr-bar .cr-count { flex: 1 1 240px; }
    .cr-area { margin: var(--space-6) 0 0; }
    .cr-case { padding: var(--space-4); display: grid; gap: var(--space-3); }
    .cr-case--rejected { opacity: 0.65; }
    .cr-top { display: flex; flex-wrap: wrap; align-items: center; gap: var(--space-2); }
    .cr-top input { flex: 1 1 260px; font-weight: 600; font-size: var(--text-headline-size); }
    .cr-cols { display: grid; grid-template-columns: repeat(auto-fit, minmax(260px, 1fr)); gap: var(--space-4); }
    .cr-case label { display: grid; align-content: start; gap: var(--space-1); color: var(--color-text-muted); font-size: var(--text-label-size); }
    .cr-case input, .cr-case textarea, .cr-case select { font: inherit; color: var(--color-text); background: var(--color-background); border: 1px solid var(--color-border);
      border-radius: var(--radius-md); padding: var(--space-2); width: 100%; box-sizing: border-box; }
    .cr-case textarea { resize: vertical; line-height: 1.5; font-size: var(--text-body-size); }
    .cr-case select { width: auto; }
    .cr-case textarea.ds-mono { font-family: var(--font-mono); font-size: var(--text-mono-size); }
    .cr-shots { display: flex; gap: var(--space-2); overflow-x: auto; padding-bottom: var(--space-2); }
    .cr-shots a { flex: none; } .cr-shots img { height: 220px; border: 1px solid var(--color-border); border-radius: var(--radius-md); display: block; }
    .cr-note { margin: 0; padding: var(--space-2) var(--space-3); border-radius: var(--radius-md); background: var(--color-warn-tint); color: var(--color-warn); }
    .cr-bad { background: var(--color-fail-tint); color: var(--color-fail); } .cr-good { background: var(--color-pass-tint); color: var(--color-pass); }
    .cr-buttons { display: flex; flex-wrap: wrap; gap: var(--space-2); align-items: center; }
    .ds-button { padding: var(--space-2) var(--space-4); }
    .ds-button[aria-pressed="true"], .cr-main { background: var(--color-accent); color: var(--color-accent-text); border-color: var(--color-accent); }
    .ds-button[aria-pressed="true"]:hover, .cr-main:hover { background: var(--color-accent); filter: brightness(1.1); }
    .ds-button:focus-visible, input:focus-visible, textarea:focus-visible, select:focus-visible, a:focus-visible { outline: 2px solid var(--color-accent); outline-offset: 2px; }
    """

  private static let script = #"""
    const T = new URLSearchParams(location.search).get('t') || '';
    const page = document.getElementById('page');
    let problem = '', finished = false;
    function el(tag, props, ...kids) {
      const e = document.createElement(tag);
      for (const [k, v] of Object.entries(props || {})) {
        if (k === 'on') for (const [n, f] of Object.entries(v)) e.addEventListener(n, f);
        else if (k in e && k !== 'list') e[k] = v; else e.setAttribute(k, v);
      }
      for (const k of kids.flat()) if (k !== null && k !== undefined && k !== '') e.append(k);
      return e;
    }
    const picture = n => LIVE ? `/screens/${n}?t=${encodeURIComponent(T)}` : `screens/${n}`;
    // One request at a time, in order: a decision never overtakes the text typed before it.
    let chain = Promise.resolve();
    function send(path, body) {
      chain = chain.then(async () => {
        try {
          const r = await fetch(`${path}?t=${encodeURIComponent(T)}`, { method: 'POST', body: JSON.stringify(body || {}) });
          if (r.status === 409) { problem = await r.text(); bar(); return; }
          if (!r.ok) throw new Error(await r.text());
          S = await r.json(); problem = '';
          if (path === '/done') finished = true;
        } catch (e) {
          problem = e instanceof TypeError ? 'Not saved: Understudy is no longer listening. Your earlier changes are kept. Ask your agent to open the review again, or run “understudy discover review”.' : `Not saved: ${e.message}`;
        }
        bar();
      });
      return chain;
    }
    function count(d) { return S.cases.filter(c => c.decision === d).length; }
    const barHost = el('div', { className: 'ds-card cr-bar' });
    function bar() {
      const open = count('undecided'), yes = count('approved'), no = count('rejected');
      const passed = S.cases.filter(c => c.result && c.result.passed).length;
      barHost.replaceChildren(...[
        el('div', { className: 'cr-count', role: 'status' }, `${yes} approved, ${no} rejected, ${open} undecided`, passed ? `. ${passed} written and replayed.` : ''),
        LIVE && open ? el('button', { className: 'ds-button', type: 'button', on: { click: async () => {
          for (const c of S.cases.filter(c => c.decision === 'undecided')) await send('/case', { id: c.id, decision: 'approved' });
          draw(); } } }, `Approve the other ${open}`) : null,
        LIVE ? el('button', { className: 'ds-button cr-main', type: 'button', disabled: !yes && !no, on: { click: async () => { await send('/done'); } } },
          open ? `Done, leave out ${open} undecided` : 'Done') : null,
        finished && !problem ? el('p', { className: 'cr-note cr-good' }, 'Saved. Your agent goes on by itself; if it has stopped, tell it to continue. You can close this page.') : null,
        problem ? el('p', { className: 'cr-note cr-bad', role: 'alert' }, problem) : null,
        LIVE ? null : el('span', { className: 'ds-muted' }, 'Read only. To decide, run “understudy discover review”.')].filter(Boolean));
    }
    function area(label, value, rows, mono, save) {
      return el('label', {}, label, el('textarea', { value, rows, readOnly: !LIVE, className: mono ? 'ds-mono' : '', spellcheck: !mono, on: { change: e => save(e.target.value) } }));
    }
    const lines = s => s.split('\n').map(x => x.trim()).filter(Boolean);
    function card(c) {
      const save = x => { finished = false; return send('/case', { id: c.id, ...x }); };
      const box = el('article', { className: 'ds-card cr-case' + (c.decision === 'rejected' ? ' cr-case--rejected' : ''), id: c.id });
      const decide = (d, text) => el('button', { className: 'ds-button', type: 'button', disabled: !LIVE, 'aria-pressed': String(c.decision === d), on: { click: async () => {
        await save({ decision: c.decision === d ? 'undecided' : d }); const n = S.cases.find(x => x.id === c.id); box.replaceWith(card(n)); } } }, text);
      const r = c.result, shots = c.pictures.concat(r && r.picture ? [r.picture] : []);
      box.append(...[
        el('div', { className: 'cr-top' }, el('span', { className: 'ds-muted ds-num' }, c.id),
          el('input', { value: c.title, readOnly: !LIVE, 'aria-label': 'Title', on: { change: e => save({ title: e.target.value }) } }),
          el('select', { 'aria-label': 'Priority', disabled: !LIVE, on: { change: e => save({ priority: Number(e.target.value) }) } },
            [[1, 'High priority'], [2, 'Medium priority'], [3, 'Low priority']].map(([v, t]) => el('option', { value: v, selected: v === c.priority }, t))),
          el('span', { className: 'ds-status ' + (c.walked ? 'ds-status--passed' : 'ds-status--skipped') }, c.walked ? 'Done in the app' : c.addedByReviewer ? 'Added by you' : c.amended ? 'Changed by you' : 'Not done in the app')),
        c.why ? el('p', { style: 'margin:0' }, c.why) : null,
        r ? el('p', { className: 'cr-note ' + (r.passed ? 'cr-good' : 'cr-bad') }, (r.passed ? 'Playbook written: ' : 'Playbook written, but it fails: ') + r.message + ' ' + r.playbook) : null,
        ...(r ? r.weak : c.weak).map(w => el('p', { className: 'cr-note' }, 'Weak check: ' + w)),
        ...c.doubts.map(d => el('p', { className: 'cr-note' }, 'The agent is unsure: ' + d)),
        shots.length ? el('div', { className: 'cr-shots', tabIndex: 0, 'aria-label': 'Screens' }, shots.map((p, i) => el('a', { href: picture(p), target: '_blank', rel: 'noreferrer' },
          el('img', { src: picture(p), loading: 'lazy', alt: `Screen ${i + 1} of ${shots.length}`, title: c.steps[i] || '' })))) : null,
        el('div', { className: 'cr-cols' },
          area('Steps, one per line. Plain words are fine.', c.steps.join('\n'), Math.max(4, c.steps.length + 1), true, v => save({ steps: lines(v) })),
          el('div', { style: 'display:grid;gap:12px;align-content:start' }, area('Expected result', c.expected, 2, false, v => save({ expected: v })),
            area('Comment for the agent', c.comment || '', 2, false, v => save({ comment: v })))),
        el('div', { className: 'cr-buttons' }, decide('approved', 'Approve'), decide('rejected', 'Reject'))].filter(Boolean));
      return box;
    }
    function adder() {
      const t = el('input', { placeholder: 'For example: saving without a name is refused', 'aria-label': 'What to test' });
      const x = el('input', { placeholder: 'What should be seen at the end', 'aria-label': 'Expected result' });
      return el('section', { className: 'ds-card cr-case' }, el('h2', {}, 'Add a case'), el('div', { className: 'cr-cols' }, el('label', {}, 'What to test', t), el('label', {}, 'Expected result', x)),
        el('div', { className: 'cr-buttons' }, el('button', { className: 'ds-button', type: 'button', on: { click: async () => {
          if (!t.value.trim()) { t.focus(); return; }
          await send('/case', { title: t.value, expected: x.value }); if (!problem) draw(); } } }, 'Add')));
    }
    function draw() {
      const areas = [...new Set(S.cases.map(c => c.area))];
      page.replaceChildren(...[
        el('header', {}, el('h1', {}, 'Review the test cases'), el('p', { className: 'ds-muted' }, `${S.app}, ${S.platform === 'ios' ? 'iOS' : 'Android'}. Approve what should become a test. Nothing is written for a case you don’t approve.`), S.summary ? el('p', {}, S.summary) : null),
        barHost,
        ...areas.flatMap(a => [el('h2', { className: 'cr-area' }, a), ...S.cases.filter(c => c.area === a).sort((x, y) => x.priority - y.priority).map(card)]),
        S.cases.length ? null : el('p', { className: 'ds-card ds-empty' }, 'No cases yet.'),
        LIVE ? adder() : null].filter(Boolean));
      bar();
    }
    draw();
    """#
}

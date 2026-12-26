// GENERATED from design/tokens.json and design/components.css by scripts/gen-design.py. Do not edit.

/// Which part of the engine resolved a step. Raw values match `Lane` in the core contract.
public enum DSLane: String, CaseIterable, Sendable {
  case l0 = "L0", l0h = "L0h", l1 = "L1", l2 = "L2", l3 = "L3", l4 = "L4"
  public var title: String {
    switch self {
    case .l0: return "Memory"
    case .l0h: return "Heuristic"
    case .l1: return "Tree"
    case .l2: return "Vision"
    case .l3: return "Judge"
    case .l4: return "Planner"
    }
  }
  public var detail: String {
    switch self {
    case .l0: return "Replayed from decision memory. No model call."
    case .l0h: return "Deterministic label and identifier matching. No model call."
    case .l1: return "A text model chose the action from the accessibility tree."
    case .l2: return "A vision model located the target on the screenshot."
    case .l3: return "A model judged an assertion the deterministic check could not settle."
    case .l4: return "Multi-step reasoning by a planning model."
    }
  }
}

/// Run / step status. Always shown as shape + word + colour.
public enum DSStatus: String, CaseIterable, Sendable {
  case passed, failed, error, skipped, running
  public var label: String {
    switch self {
    case .passed: return "Passed"
    case .failed: return "Failed"
    case .error: return "Error"
    case .skipped: return "Skipped"
    case .running: return "Running"
    }
  }
  /// 16x16 path, fill-rule evenodd, for HTML.
  public var svgPath: String {
    switch self {
    case .passed: return "M8 1a7 7 0 1 0 0 14A7 7 0 1 0 8 1ZM5.5 7.1L7 8.6L10.6 5L11.7 6.1L7 10.8L4.4 8.2Z"
    case .failed: return "M5.1 1h5.8L15 5.1v5.8L10.9 15H5.1L1 10.9V5.1ZM5.9 4.8L4.8 5.9L6.9 8L4.8 10.1L5.9 11.2L8 9.1L10.1 11.2L11.2 10.1L9.1 8L11.2 5.9L10.1 4.8L8 6.9Z"
    case .error: return "M8 1.2L15.6 14.6H.4ZM7.1 5.8v4.4h1.8V5.8ZM7.1 11.2V13h1.8v-1.8Z"
    case .skipped: return "M8 1a7 7 0 1 0 0 14A7 7 0 1 0 8 1ZM8 2.6a5.4 5.4 0 1 1 0 10.8A5.4 5.4 0 1 1 8 2.6ZM4.8 7.2v1.6h6.4V7.2Z"
    case .running: return "M8 1a7 7 0 1 0 0 14A7 7 0 1 0 8 1ZM8 2.6a5.4 5.4 0 1 1 0 10.8A5.4 5.4 0 1 1 8 2.6ZM8 4.4v7.2a3.6 3.6 0 0 0 0-7.2Z"
    }
  }
}

/// CSS for HTML output, compiled in so it is available without locating a resource bundle.
public enum DSCSS {
  public static let tokens = #"""
/* GENERATED from design/tokens.json by scripts/gen-design.py. Do not edit. */
:root {
  --font-sans: system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif;
  --font-mono: ui-monospace, 'SF Mono', SFMono-Regular, Menlo, Consolas, monospace;
  --text-caption-size: 0.6875rem;
  --text-caption-line: 0.875rem;
  --text-caption-weight: 400;
  --text-label-size: 0.75rem;
  --text-label-line: 1rem;
  --text-label-weight: 500;
  --text-body-size: 0.8125rem;
  --text-body-line: 1.125rem;
  --text-body-weight: 400;
  --text-headline-size: 0.9375rem;
  --text-headline-line: 1.25rem;
  --text-headline-weight: 600;
  --text-title-size: 1.25rem;
  --text-title-line: 1.625rem;
  --text-title-weight: 600;
  --text-metric-size: 1.5rem;
  --text-metric-line: 1.75rem;
  --text-metric-weight: 600;
  --text-mono-size: 0.75rem;
  --text-mono-line: 1.125rem;
  --text-mono-weight: 400;
  --text-mono-small-size: 0.6875rem;
  --text-mono-small-line: 0.875rem;
  --text-mono-small-weight: 500;
  --space-1: 4px;
  --space-2: 8px;
  --space-3: 12px;
  --space-4: 16px;
  --space-5: 20px;
  --space-6: 24px;
  --space-8: 32px;
  --space-10: 40px;
  --space-12: 48px;
  --radius-sm: 4px;
  --radius-md: 6px;
  --radius-lg: 10px;
  --radius-pill: 999px;
  --motion-fast: 120ms;
  --motion-base: 180ms;
  --motion-slow: 260ms;
  --ease-standard: cubic-bezier(0.2, 0, 0, 1);
  --ease-exit: cubic-bezier(0.4, 0, 1, 1);
}
:root, [data-theme="light"] {
  --color-background: #F4F5F7;
  --color-surface: #FFFFFF;
  --color-surface-raised: #ECEEF1;
  --color-border: #D6DAE0;
  --color-text: #181B20;
  --color-text-muted: #535B67;
  --color-accent: #1F5C99;
  --color-accent-text: #FFFFFF;
  --color-pass: #0A6E51;
  --color-fail: #B32D1A;
  --color-warn: #805300;
  --color-skipped: #565E6A;
  --color-running: #14628F;
  --color-pass-tint: #E6F0EE;
  --color-fail-tint: #F7EAE8;
  --color-warn-tint: #F2EEE6;
  --color-skipped-tint: #EEEFF0;
  --color-running-tint: #E8EFF4;
  --lane-L0: #44546A;
  --lane-L0-tint: #ECEEF0;
  --lane-L0h: #0A6478;
  --lane-L0h-tint: #E6F0F2;
  --lane-L1: #2B50AE;
  --lane-L1-tint: #EAEEF7;
  --lane-L2: #5F3E9E;
  --lane-L2-tint: #EFECF5;
  --lane-L3: #8C3270;
  --lane-L3-tint: #F4EAF1;
  --lane-L4: #7C4420;
  --lane-L4-tint: #F2ECE9;
  --elevation-raised: 0 1px 2px rgb(0 0 0 / 0.08);
  --elevation-overlay: 0 8px 24px rgb(0 0 0 / 0.16);
}
@media (prefers-color-scheme: dark) {
  :root:not([data-theme="light"]) {
    --color-background: #15171A;
    --color-surface: #1C1F23;
    --color-surface-raised: #262A2F;
    --color-border: #353A42;
    --color-text: #E7EAEE;
    --color-text-muted: #A0A8B4;
    --color-accent: #78B0E8;
    --color-accent-text: #0B1724;
    --color-pass: #4FCB9C;
    --color-fail: #FF8670;
    --color-warn: #E6B455;
    --color-skipped: #A3ABB6;
    --color-running: #62BDF0;
    --color-pass-tint: #233734;
    --color-fail-tint: #3C2D2E;
    --color-warn-tint: #38342A;
    --color-skipped-tint: #2F3338;
    --color-running-tint: #263540;
    --lane-L0: #AEBED4;
    --lane-L0-tint: #30353C;
    --lane-L0h: #5FCBDD;
    --lane-L0h-tint: #25373D;
    --lane-L1: #95B1FF;
    --lane-L1-tint: #2D3342;
    --lane-L2: #C4A8F5;
    --lane-L2-tint: #343240;
    --lane-L3: #EC9DD1;
    --lane-L3-tint: #39313B;
    --lane-L4: #E4A97F;
    --lane-L4-tint: #383230;
    --elevation-raised: 0 1px 2px rgb(0 0 0 / 0.35);
    --elevation-overlay: 0 8px 24px rgb(0 0 0 / 0.50);
  }
}
[data-theme="dark"] {
  --color-background: #15171A;
  --color-surface: #1C1F23;
  --color-surface-raised: #262A2F;
  --color-border: #353A42;
  --color-text: #E7EAEE;
  --color-text-muted: #A0A8B4;
  --color-accent: #78B0E8;
  --color-accent-text: #0B1724;
  --color-pass: #4FCB9C;
  --color-fail: #FF8670;
  --color-warn: #E6B455;
  --color-skipped: #A3ABB6;
  --color-running: #62BDF0;
  --color-pass-tint: #233734;
  --color-fail-tint: #3C2D2E;
  --color-warn-tint: #38342A;
  --color-skipped-tint: #2F3338;
  --color-running-tint: #263540;
  --lane-L0: #AEBED4;
  --lane-L0-tint: #30353C;
  --lane-L0h: #5FCBDD;
  --lane-L0h-tint: #25373D;
  --lane-L1: #95B1FF;
  --lane-L1-tint: #2D3342;
  --lane-L2: #C4A8F5;
  --lane-L2-tint: #343240;
  --lane-L3: #EC9DD1;
  --lane-L3-tint: #39313B;
  --lane-L4: #E4A97F;
  --lane-L4-tint: #383230;
  --elevation-raised: 0 1px 2px rgb(0 0 0 / 0.35);
  --elevation-overlay: 0 8px 24px rgb(0 0 0 / 0.50);
}
"""#
  public static let components = #"""
/* HTML component styles, shared by the run report and design/preview.html.
   Hand-written. Colours come ONLY from tokens.css variables (gen-design.py rejects literal colours).
   After editing, run scripts/gen-design.py so the report picks the change up. */

*, *::before, *::after { box-sizing: border-box; }
html { -webkit-text-size-adjust: 100%; text-size-adjust: 100%; color-scheme: light dark; }
:root[data-theme="light"] { color-scheme: light; }
:root[data-theme="dark"] { color-scheme: dark; }
body {
  margin: 0;
  background: var(--color-background);
  color: var(--color-text);
  font-family: var(--font-sans);
  font-size: var(--text-body-size);
  line-height: var(--text-body-line);
  overflow-wrap: break-word;
}
::selection { background: var(--color-accent); color: var(--color-accent-text); }
a { color: var(--color-accent); text-underline-offset: 2px; }
a:focus-visible, button:focus-visible, summary:focus-visible, [tabindex]:focus-visible {
  outline: 2px solid var(--color-accent); outline-offset: 2px; border-radius: var(--radius-sm);
}
h1, h2, h3 { margin: 0; text-wrap: balance; }
h1 { font-size: var(--text-title-size); line-height: var(--text-title-line); font-weight: var(--text-title-weight); }
h2 { font-size: var(--text-headline-size); line-height: var(--text-headline-line); font-weight: var(--text-headline-weight); }
h3 { font-size: var(--text-body-size); line-height: var(--text-body-line); font-weight: 600; }
.ds-muted { color: var(--color-text-muted); }
.ds-mono { font-family: var(--font-mono); font-size: var(--text-mono-size); line-height: var(--text-mono-line); }
.ds-num { font-variant-numeric: tabular-nums; }
.ds-sr { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); white-space: nowrap; }

.ds-page { max-width: 1180px; margin: 0 auto; padding: var(--space-6) var(--space-4) var(--space-12); }
.ds-stack { display: flex; flex-direction: column; gap: var(--space-4); }
.ds-row { display: flex; flex-wrap: wrap; align-items: center; gap: var(--space-2) var(--space-3); }

/* Status badge: shape + word + colour, never colour alone. */
.ds-status {
  display: inline-flex; align-items: center; gap: var(--space-1);
  padding: 2px var(--space-2) 2px 6px;
  border-radius: var(--radius-pill);
  font-size: var(--text-label-size); line-height: var(--text-label-line); font-weight: 600;
  white-space: nowrap;
}
.ds-status svg, .ds-icon { width: 13px; height: 13px; flex: none; fill: currentColor; }
.ds-status--passed  { color: var(--color-pass);    background: var(--color-pass-tint); }
.ds-status--failed  { color: var(--color-fail);    background: var(--color-fail-tint); }
.ds-status--error   { color: var(--color-warn);    background: var(--color-warn-tint); }
.ds-status--skipped { color: var(--color-skipped); background: var(--color-skipped-tint); }
.ds-status--running { color: var(--color-running); background: var(--color-running-tint); }

.ds-lane {
  display: inline-block; min-width: 34px; text-align: center;
  padding: 1px 6px;
  border-radius: var(--radius-sm);
  font-family: var(--font-mono); font-size: var(--text-mono-small-size); line-height: var(--text-mono-small-line);
  font-weight: var(--text-mono-small-weight);
  white-space: nowrap;
}
.ds-lane--L0  { color: var(--lane-L0);  background: var(--lane-L0-tint); }
.ds-lane--L0h { color: var(--lane-L0h); background: var(--lane-L0h-tint); }
.ds-lane--L1  { color: var(--lane-L1);  background: var(--lane-L1-tint); }
.ds-lane--L2  { color: var(--lane-L2);  background: var(--lane-L2-tint); }
.ds-lane--L3  { color: var(--lane-L3);  background: var(--lane-L3-tint); }
.ds-lane--L4  { color: var(--lane-L4);  background: var(--lane-L4-tint); }

.ds-card {
  background: var(--color-surface);
  border: 1px solid var(--color-border);
  border-radius: var(--radius-lg);
  box-shadow: var(--elevation-raised);
}
.ds-card__body { padding: var(--space-4); }

.ds-button {
  display: inline-flex; align-items: center; gap: var(--space-2);
  padding: var(--space-1) var(--space-3);
  border: 1px solid var(--color-border); border-radius: var(--radius-md);
  background: var(--color-surface); color: var(--color-text);
  font: var(--text-label-weight) var(--text-label-size) / var(--text-label-line) var(--font-sans);
  text-decoration: none; cursor: pointer;
  transition: background-color var(--motion-fast) var(--ease-standard);
}
.ds-button:hover { background: var(--color-surface-raised); }
.ds-button:disabled { color: var(--color-text-muted); cursor: default; opacity: 0.6; }

/* A strip of metrics separated by hairlines, not a grid of boxes. */
.ds-metrics { display: flex; flex-wrap: wrap; margin: 0; padding: 0; }
.ds-metric { padding: var(--space-3) var(--space-5) var(--space-3) var(--space-4); min-width: 116px; flex: 1 1 116px; }
.ds-metric dt { font-size: var(--text-label-size); line-height: var(--text-label-line); color: var(--color-text-muted); }
.ds-metric dd {
  margin: var(--space-1) 0 0;
  font-size: var(--text-metric-size); line-height: var(--text-metric-line); font-weight: var(--text-metric-weight);
  font-variant-numeric: tabular-nums;
}
.ds-metric small { display: block; font-size: var(--text-caption-size); line-height: var(--text-caption-line); color: var(--color-text-muted); font-weight: 400; }

.ds-empty { padding: var(--space-10) var(--space-4); text-align: center; color: var(--color-text-muted); }
.ds-empty h2 { color: var(--color-text); margin-bottom: var(--space-1); }

/* ---------- run report ---------- */

.rp-head { display: flex; flex-wrap: wrap; justify-content: space-between; align-items: flex-start; gap: var(--space-3) var(--space-6); padding: var(--space-4) var(--space-4) var(--space-3); }
.rp-head__title { display: flex; flex-wrap: wrap; align-items: center; gap: var(--space-2) var(--space-3); }
.rp-head__path { color: var(--color-text-muted); margin-top: var(--space-1); overflow-wrap: anywhere; }
.rp-facts { display: grid; grid-template-columns: auto auto; gap: 2px var(--space-4); margin: 0; font-size: var(--text-label-size); line-height: var(--text-label-line); }
.rp-facts dt { color: var(--color-text-muted); }
.rp-facts dd { margin: 0; overflow-wrap: anywhere; }
.rp-head + .ds-metrics { border-top: 1px solid var(--color-border); }

.rp-failures { border-color: var(--color-fail); }
.rp-failures h2 { padding: var(--space-3) var(--space-4) 0; }
.rp-failures ul { list-style: none; margin: 0; padding: var(--space-2) var(--space-4) var(--space-3); }
.rp-failures li + li { margin-top: var(--space-2); }
.rp-kind { color: var(--color-fail); font-weight: 600; }

.rp-split { display: grid; grid-template-columns: minmax(0, 3fr) minmax(0, 2fr); gap: var(--space-4); }
.rp-split h2 { margin-bottom: var(--space-3); }
.rp-bar { display: flex; gap: 2px; height: 10px; border-radius: var(--radius-sm); overflow: hidden; background: var(--color-surface-raised); }
.rp-bar span { display: block; min-width: 4px; }
.rp-bar .L0 { background: var(--lane-L0); }
.rp-bar .L0h { background: var(--lane-L0h); }
.rp-bar .L1 { background: var(--lane-L1); }
.rp-bar .L2 { background: var(--lane-L2); }
.rp-bar .L3 { background: var(--lane-L3); }
.rp-bar .L4 { background: var(--lane-L4); }
.rp-legend { list-style: none; margin: var(--space-3) 0 0; padding: 0; display: grid; grid-template-columns: repeat(auto-fill, minmax(190px, 1fr)); gap: var(--space-2) var(--space-4); }
.rp-legend li { display: flex; align-items: center; gap: var(--space-2); }
.rp-latency { width: 100%; border-collapse: collapse; }
.rp-latency th, .rp-latency td { padding: var(--space-1) 0; text-align: right; border-bottom: 1px solid var(--color-border); font-weight: 400; }
.rp-latency thead th { color: var(--color-text-muted); font-size: var(--text-label-size); }
.rp-latency th[scope="row"] { text-align: left; color: var(--color-text-muted); }
.rp-latency tbody tr:last-child > * { border-bottom: 0; }

.rp-scenario { overflow: hidden; }
.rp-scenario__head { display: flex; flex-wrap: wrap; align-items: center; gap: var(--space-2) var(--space-3); padding: var(--space-3) var(--space-4); }
.rp-scenario__head h2 { flex: 1 1 200px; }
.rp-scroll { overflow-x: auto; }
.rp-steps { width: 100%; border-collapse: collapse; }
.rp-steps th, .rp-steps td { padding: var(--space-2) var(--space-3); border-top: 1px solid var(--color-border); vertical-align: top; text-align: left; }
.rp-steps thead th { background: var(--color-surface-raised); color: var(--color-text-muted); font-size: var(--text-label-size); line-height: var(--text-label-line); font-weight: 500; white-space: nowrap; }
.rp-steps .rp-n { width: 1%; color: var(--color-text-muted); text-align: right; padding-right: var(--space-1); }
.rp-steps .rp-time { text-align: right; white-space: nowrap; width: 1%; }
.rp-steps .rp-tight { width: 1%; white-space: nowrap; }
.rp-steps tr.is-failed > td { background: var(--color-fail-tint); }
.rp-steps tr.is-error > td { background: var(--color-warn-tint); }
.rp-steps tr.is-skipped .rp-step { color: var(--color-text-muted); }
.rp-steps tr:target > td { box-shadow: inset 0 2px 0 var(--color-accent), inset 0 -2px 0 var(--color-accent); }
.rp-step { min-width: 260px; }
.rp-step__line { font-family: var(--font-mono); font-size: var(--text-mono-size); line-height: var(--text-mono-line); }
.rp-kw { font-weight: 700; }
.rp-sub { display: block; margin-top: 2px; color: var(--color-text-muted); font-size: var(--text-caption-size); line-height: var(--text-caption-line); }
.rp-msg { display: block; margin-top: var(--space-1); white-space: pre-wrap; overflow-wrap: anywhere; max-width: 68ch; }
.rp-shot { width: 1%; }
.rp-shot a { display: block; width: 32px; border-radius: var(--radius-sm); }
.rp-shot img { display: block; width: 32px; height: auto; max-height: 70px; object-fit: cover; object-position: top; border: 1px solid var(--color-border); border-radius: var(--radius-sm); }

.rp-env summary { cursor: pointer; padding: var(--space-3) var(--space-4); font-weight: 600; }
.rp-env dl { padding: 0 var(--space-4) var(--space-3); }
.rp-foot { color: var(--color-text-muted); font-size: var(--text-caption-size); }

@media (max-width: 760px) {
  .rp-split { grid-template-columns: minmax(0, 1fr); }
  .ds-page { padding-inline: var(--space-3); }
  .rp-steps thead { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); }
  .rp-steps, .rp-steps tbody { display: block; width: 100%; }
  .rp-steps tr { display: flex; flex-wrap: wrap; align-items: center; gap: var(--space-1) var(--space-2); padding: var(--space-3); border-top: 1px solid var(--color-border); }
  .rp-steps td { display: block; border: 0; padding: 0; }
  .rp-steps tr > td[class] { width: auto; }
  .rp-steps td:empty { display: none; }
  .rp-steps tr.is-failed { background: var(--color-fail-tint); }
  .rp-steps tr.is-error { background: var(--color-warn-tint); }
  .rp-steps tr.is-failed > td, .rp-steps tr.is-error > td { background: none; }
  .rp-steps .rp-n { display: none; }
  .rp-steps td.rp-step { flex: 1 0 100%; min-width: 0; order: -1; }
  .rp-steps .rp-time::before { content: attr(data-label) " "; color: var(--color-text-muted); }
  .rp-shot { flex-basis: 100%; }
}

@media (prefers-reduced-motion: reduce) { * { transition: none !important; animation: none !important; } }

@media print {
  :root { color-scheme: light; }
  .ds-card { box-shadow: none; }
  .rp-steps tr { break-inside: avoid; }
}
"""#
}

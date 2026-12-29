// One self-contained HTML file. All styling comes from the design tokens (DSCSS); no script.
import DesignSystem
import Foundation
import UnderstudyCore

enum HTMLReport {
  /// Report files written next to this one, only when they exist (`--report allure,otel`).
  static func otherFiles(_ runDir: URL) -> [String] {
    var out = ["junit.xml", "ctrf.json", "summary.md"]
    let fm = FileManager.default
    if fm.fileExists(atPath: runDir.appendingPathComponent(ReportWriter.allureFolderName).path) { out.append("\(ReportWriter.allureFolderName)/ (Allure)") }
    if fm.fileExists(atPath: runDir.appendingPathComponent(ReportWriter.otelFileName).path) { out.append("\(ReportWriter.otelFileName) (OpenTelemetry)") }
    return out
  }

  static func render(_ r: RunResult, runDir: URL) -> String {
    let title = escapeMarkup(r.featureName.isEmpty ? r.playbookId : r.featureName)
    var body = header(r, title: title)
    body += blockedBanner(r)
    body += warnings(r)
    body += plan(r)
    body += failures(r)
    body += summaries(r)
    if r.scenarios.isEmpty {
      body += """
        <div class="ds-card ds-empty"><h2>No scenarios ran</h2><p>The run ended before the first scenario. \
        Check events.jsonl in this folder for the reason.</p></div>

        """
    }
    for (i, scenario) in r.scenarios.enumerated() {
      body += section(scenario, number: i + 1, runDir: runDir)
    }
    body += toolSection("Setup", "setup", r.setupCalls)
    body += toolSection("Teardown", "teardown", r.teardownCalls)
    body += environment(r)
    var footer = "\(escapeMarkup(r.tool)) run \(escapeMarkup(r.runId)). "
      + "Screenshots are linked from the steps folder next to this file."
    let more = otherFiles(runDir)
    if !more.isEmpty { footer += " Also in this folder: " + more.joined(separator: ", ") + "." }
    body += "<p class=\"rp-foot\">\(footer)</p>\n"

    return """
      <!doctype html>
      <html lang="en">
      <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <meta name="color-scheme" content="light dark">
      <title>\(statusOf(r.status).label): \(title)</title>
      <style>
      \(DSCSS.tokens)
      \(DSCSS.components)
      </style>
      </head>
      <body>
      <main class="ds-page ds-stack">
      \(body)</main>
      </body>
      </html>

      """
  }

  // MARK: - Pieces

  static func statusOf(_ s: Status) -> DSStatus {
    switch s {
    case .passed: return .passed
    case .failed: return .failed
    case .skipped: return .skipped
    case .error: return .error
    }
  }

  private static func badge(_ s: Status) -> String {
    let d = statusOf(s)
    return "<span class=\"ds-status ds-status--\(d.rawValue)\"><svg viewBox=\"0 0 16 16\" aria-hidden=\"true\">"
      + "<path fill-rule=\"evenodd\" d=\"\(d.svgPath)\"/></svg>\(d.label)</span>"
  }

  private static func chip(_ lane: DSLane) -> String {
    "<span class=\"ds-lane ds-lane--\(lane.rawValue)\" title=\"\(escapeMarkup("\(lane.title): \(lane.detail)"))\">\(lane.rawValue)</span>"
  }

  private static func platformName(_ p: Platform) -> String {
    p == .ios ? "iOS" : "Android"
  }

  private static func header(_ r: RunResult, title: String) -> String {
    let started = DateFormatter()
    started.locale = Locale(identifier: "en_US_POSIX")
    started.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
    let facts: [(String, String)] = [
      ("Device", "\(r.device.name), \(platformName(r.device.platform)) \(r.device.osVersion)"),
      ("Policy", r.modelPolicy),
      ("Started", started.string(from: r.startedAt)),
      ("Playbook", r.playbookId),
    ]
    let scenariosPassed = r.scenarios.filter { $0.status == .passed }.count
    let steps = r.allSteps
    let stepsPassed = steps.filter { $0.status == .passed }.count
    let metrics: [(String, String, String?)] = [
      ("Duration", DSFormat.duration(r.durationMs), nil),
      ("Scenarios passed", "\(scenariosPassed) of \(r.scenarios.count)", nil),
      ("Steps passed", "\(stepsPassed) of \(steps.count)", nil),
      ("Model calls", "\(r.modelCalls)", r.modelCalls == 0 ? "no model was called" : nil),
      ("Memory hits", "\(r.memoryHits)", nil),
    ]

    var html = "<header class=\"ds-card\">\n<div class=\"rp-head\">\n<div>\n"
    html += "<div class=\"rp-head__title\"><h1>\(title)</h1>\(badge(r.status))\(r.needsReview ? "<span class=\"ds-muted\">needs review</span>" : "")\(r.blocked != nil ? "<span class=\"ds-muted\">blocked</span>" : "")</div>\n"
    html += "<div class=\"rp-head__path ds-mono\">\(escapeMarkup(ISO29119Report.relPlaybook(r.playbookPath)))</div>\n</div>\n"
    html += "<dl class=\"rp-facts\">"
    html += facts.map { "<dt>\($0.0)</dt><dd>\(escapeMarkup($0.1))</dd>" }.joined()
    html += "</dl>\n</div>\n<dl class=\"ds-metrics\">\n"
    for (label, value, note) in metrics {
      html += "<div class=\"ds-metric\"><dt>\(label)</dt><dd>\(value)"
      if let note { html += "<small>\(note)</small>" }
      html += "</dd></div>\n"
    }
    html += "</dl>\n</header>\n"
    return html
  }

  private static func anchor(_ scenario: Int, _ step: Int) -> String { "s\(scenario)-\(step)" }

  private static func warnings(_ r: RunResult) -> String {
    guard let w = r.warnings, !w.isEmpty else { return "" }
    return "<section class=\"ds-card rp-failures\" aria-labelledby=\"warnings\">\n<h2 id=\"warnings\">Don\u{2019}t rely on this result yet</h2>\n<ul>\n"
      + w.map { "<li><span class=\"rp-msg\">\(escapeMarkup($0))</span></li>\n" }.joined() + "</ul>\n</section>\n"
  }

  private static func blockedBanner(_ r: RunResult) -> String {
    guard let b = r.blocked else { return "" }
    return "<section class=\"ds-card rp-failures\" aria-labelledby=\"blocked\">\n<h2 id=\"blocked\">Blocked: the app was not judged</h2>\n<ul>\n"
      + "<li><span class=\"rp-kind\">\(escapeMarkup(b.kind.rawValue))</span><span class=\"rp-msg\">\(escapeMarkup(b.message))</span></li>\n</ul>\n</section>\n"
  }

  private static func plan(_ r: RunResult) -> String {
    guard let p = r.plan, !p.items.isEmpty else { return "" }
    var html = "<section class=\"ds-card ds-card__body\" aria-labelledby=\"plan\">\n<h2 id=\"plan\">Plan</h2>\n<ul>\n"
    for i in p.items {
      let mark = i.satisfied == true ? "\u{2713}" : i.satisfied == false ? "\u{2717}" : "\u{00B7}"
      html += "<li><span class=\"ds-mono\">\(mark) \(escapeMarkup(i.predicate.raw))</span> <span class=\"rp-kind\">\(i.strategy.rawValue)</span> "
      html += "<span class=\"rp-msg\">\(escapeMarkup(i.detail))</span>"
      if let e = i.error, !i.detail.contains(e) { html += "<span class=\"rp-msg\">\(escapeMarkup(e))</span>" }
      if let ms = i.durationMs { html += " <span class=\"ds-muted ds-num\">\(DSFormat.duration(ms))</span>" }
      html += toolCalls(i.toolCalls)
      html += "</li>\n"
    }
    return html + "</ul>\n</section>\n"
  }

  private static func toolSection(_ title: String, _ id: String, _ calls: [ToolCallRecord]?) -> String {
    guard let calls, !calls.isEmpty else { return "" }
    return "<section class=\"ds-card ds-card__body\" aria-labelledby=\"\(id)\">\n<h2 id=\"\(id)\">\(title)</h2>\n\(toolCalls(calls))</section>\n"
  }

  /// Request and response of each call, redacted by the catalogue before they were stored.
  private static func toolCalls(_ calls: [ToolCallRecord]?) -> String {
    guard let calls, !calls.isEmpty else { return "" }
    var html = "<details class=\"rp-sub\"><summary>\(calls.count) tool call\(calls.count == 1 ? "" : "s")</summary>\n<dl class=\"rp-facts\">\n"
    for c in calls {
      html += "<dt>\(escapeMarkup(c.tool)) (\(c.purpose.rawValue), \(c.ok ? "ok" : "failed"), \(DSFormat.duration(c.durationMs)))</dt>"
      html += "<dd class=\"ds-mono\">request \(escapeMarkup(c.argumentsJSON))"
      if let x = c.resultJSON { html += "<br>response \(escapeMarkup(String(x.prefix(2000))))" }
      if let x = c.error { html += "<br>error \(escapeMarkup(x))" }
      if let x = c.policy { html += "<br>policy \(escapeMarkup(x))" }
      html += "</dd>\n"
    }
    return html + "</dl></details>\n"
  }

  private static func failures(_ r: RunResult) -> String {
    var items = ""
    for (i, scenario) in r.scenarios.enumerated() {
      for step in scenario.steps where step.status == .failed || step.status == .error {
        let kind = step.deviation == .none ? statusOf(step.status).label : step.deviation.rawValue
        items += "<li><a href=\"#\(anchor(i + 1, step.index))\">\(escapeMarkup(scenario.name)), step \(step.index)</a>: "
        items += "<span class=\"rp-kind\">\(escapeMarkup(kind))</span>"
        items += "<span class=\"rp-msg ds-mono\">\(escapeMarkup("\(step.keyword) \(step.text)"))</span>"
        if let message = step.message { items += "<span class=\"rp-msg\">\(escapeMarkup(message))</span>" }
        items += "</li>\n"
      }
    }
    if items.isEmpty { return "" }
    return "<section class=\"ds-card rp-failures\" aria-labelledby=\"failures\">\n"
      + "<h2 id=\"failures\">What went wrong</h2>\n<ul>\n\(items)</ul>\n</section>\n"
  }

  private static func summaries(_ r: RunResult) -> String {
    let steps = r.allSteps
    let counts = laneCounts(steps)
    let total = counts.reduce(0) { $0 + $1.count }
    guard total > 0 || stepLatency(steps) != nil else { return "" }

    var html = "<div class=\"rp-split\">\n<section class=\"ds-card ds-card__body\" aria-labelledby=\"lanes\">\n"
    html += "<h2 id=\"lanes\">How steps were resolved</h2>\n"
    if total > 0 {
      html += "<div class=\"rp-bar\" aria-hidden=\"true\">"
      html += counts.map { "<span class=\"\($0.lane.rawValue)\" style=\"flex:\($0.count)\"></span>" }.joined()
      html += "</div>\n<ul class=\"rp-legend\">\n"
      for c in counts {
        html += "<li>\(chip(c.lane))<span>\(c.lane.title)</span>"
        html += "<span class=\"ds-muted ds-num\">\(c.count) of \(total)</span></li>\n"
      }
      html += "</ul>\n"
    } else {
      html += "<p class=\"ds-muted\">No step reached a lane.</p>\n"
    }
    html += "</section>\n<section class=\"ds-card ds-card__body\" aria-labelledby=\"latency\">\n"
    html += "<h2 id=\"latency\">Latency</h2>\n<table class=\"rp-latency ds-num\">\n"
    html += "<thead><tr><td></td><th scope=\"col\">p50</th><th scope=\"col\">p95</th><th scope=\"col\">Max</th></tr></thead>\n<tbody>\n"
    for (name, summary) in [("Step duration", stepLatency(steps)), ("Settle time", settleLatency(steps))] {
      guard let s = summary else { continue }
      html += "<tr><th scope=\"row\">\(name)</th><td>\(DSFormat.duration(s.p50))</td>"
      html += "<td>\(DSFormat.duration(s.p95))</td><td>\(DSFormat.duration(s.max))</td></tr>\n"
    }
    html += "</tbody>\n</table>\n</section>\n</div>\n"
    return html
  }

  private static func section(_ s: ScenarioResult, number: Int, runDir: URL) -> String {
    var html = "<section class=\"ds-card rp-scenario\" aria-labelledby=\"sc\(number)\">\n"
    html += "<div class=\"rp-scenario__head\"><h2 id=\"sc\(number)\">\(escapeMarkup(s.name))</h2>"
    if !s.tags.isEmpty {
      let tags = s.tags.map { $0.hasPrefix("@") ? $0 : "@\($0)" }.joined(separator: " ")
      html += "<span class=\"ds-mono ds-muted\">\(escapeMarkup(tags))</span>"
    }
    html += "<span class=\"ds-muted ds-num\">\(DSFormat.duration(s.durationMs))</span>\(badge(s.status))</div>\n"
    html += "<div class=\"rp-scroll\">\n<table class=\"rp-steps\">\n"
    html += "<caption class=\"ds-sr\">Steps of \(escapeMarkup(s.name))</caption>\n"
    html += "<thead><tr><th scope=\"col\" class=\"rp-n\">#</th><th scope=\"col\">Step</th><th scope=\"col\">Lane</th>"
    html += "<th scope=\"col\" class=\"rp-time\">Duration</th><th scope=\"col\" class=\"rp-time\">Settle</th>"
    html += "<th scope=\"col\">Status</th><th scope=\"col\">Screen</th></tr></thead>\n<tbody>\n"
    for step in s.steps {
      html += row(step, scenario: number, runDir: runDir)
    }
    html += "</tbody>\n</table>\n</div>\n</section>\n"
    return html
  }

  private static func row(_ step: StepResult, scenario: Int, runDir: URL) -> String {
    let ran = step.status != .skipped
    var html = "<tr id=\"\(anchor(scenario, step.index))\" class=\"is-\(step.status.rawValue)\">"
    html += "<td class=\"rp-n ds-num\">\(step.index)</td>"
    html += "<td class=\"rp-step\"><span class=\"rp-step__line\"><span class=\"rp-kw\">\(escapeMarkup(step.keyword))</span> "
    html += "\(escapeMarkup(step.text))</span>"
    if let by = step.resolvedBy { html += "<span class=\"rp-sub\">Resolved by \(escapeMarkup(by))</span>" }
    html += toolCalls(step.toolCalls)
    if let message = step.message {
      let kind = step.deviation == .none ? "" : "<span class=\"rp-kind\">\(step.deviation.rawValue)</span>: "
      html += "<span class=\"rp-msg\">\(kind)\(escapeMarkup(message))</span>"
    }
    if let path = relativeArtifactPath(step.crashReportPath, runDir: runDir) {
      html += "<span class=\"rp-sub\"><a href=\"\(urlPath(path))\" target=\"_blank\" rel=\"noopener\">Crash report</a></span>"
    }
    for i in step.interruptions ?? [] {
      guard let path = relativeArtifactPath(i.screenshotPath, runDir: runDir) else { continue }
      let src = urlPath(path)
      html += "<span class=\"rp-sub\">Pop-up before \u{201C}\(escapeMarkup(i.button))\u{201D} was pressed:</span>"
      html += "<span class=\"rp-shot\"><a href=\"\(src)\" target=\"_blank\" rel=\"noopener\">"
      html += "<img src=\"\(src)\" alt=\"\(escapeMarkup("Pop-up: \(i.text)"))\" width=\"32\"></a></span>"
    }
    html += "</td><td class=\"rp-tight\">"
    if let lane = step.lane, let ds = DSLane(rawValue: lane.rawValue) { html += chip(ds) }
    html += "</td><td class=\"rp-time ds-num\" data-label=\"Duration\">\(ran ? DSFormat.duration(step.durationMs) : "")</td>"
    html += "<td class=\"rp-time ds-num ds-muted\" data-label=\"Settle\">\(step.settleMs.map(DSFormat.duration) ?? "")</td>"
    html += "<td class=\"rp-tight\">\(badge(step.status))</td><td class=\"rp-shot\">"
    if let path = relativeArtifactPath(step.screenshotPath, runDir: runDir) {
      let src = urlPath(path)
      let alt = escapeMarkup("Screen after step \(step.index): \(step.keyword) \(step.text)")
      html += "<a href=\"\(src)\" target=\"_blank\" rel=\"noopener\"><img src=\"\(src)\" alt=\"\(alt)\" width=\"32\"></a>"
    }
    html += "</td></tr>\n"
    return html
  }

  private static func environment(_ r: RunResult) -> String {
    let env = r.reportableEnvironment
    if env.isEmpty { return "" }
    var html = "<details class=\"ds-card rp-env\">\n<summary>Environment</summary>\n<dl class=\"rp-facts\">\n"
    html += env.map { "<dt>\(escapeMarkup($0.key))</dt><dd class=\"ds-mono\">\(escapeMarkup($0.value))</dd>\n" }.joined()
    html += "</dl>\n</details>\n"
    return html
  }
}

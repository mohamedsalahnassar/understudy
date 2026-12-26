import Foundation

/// Number formatting shared by every report, so the same duration reads the same everywhere.
public enum DSFormat {
  /// "412 ms", "1.24 s", "12.4 s", "2 min 05 s".
  public static func duration(_ ms: Double) -> String {
    let ms = ms.isFinite ? max(0, ms) : 0
    if ms < 999.5 { return "\(Int(ms.rounded())) ms" }
    if ms < 9_995 { return fixed(ms / 1000, 2) + " s" }
    if ms < 59_950 { return fixed(ms / 1000, 1) + " s" }
    let total = Int((ms / 1000).rounded())
    return "\(total / 60) min \(total % 60 < 10 ? "0" : "")\(total % 60) s"
  }

  private static func fixed(_ v: Double, _ digits: Int) -> String {
    String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), v)
  }
}

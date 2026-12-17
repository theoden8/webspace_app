// The text tor's control port and log speak, read without a tor: what
// TorControllerPlugin takes from a reply, an event or a log line. Pure, so
// tool/swift_tests runs it on Linux (TorControlParsingTests). Both Runners
// compile it from here, as they do the plugin.

import Foundation

extension TorControllerPlugin {
  /// `"127.0.0.1:41337"`, sometimes quoted. A `unix:/path` form can only
  /// appear if someone sets `socksURL`, which we never do.
  static func parseSocksEndpoint(_ raw: String?) -> (host: String, port: Int)? {
    let trimmed = raw?.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) ?? ""
    let parts = trimmed.split(separator: ":")
    guard parts.count == 2, let port = Int(parts[1]), port > 0 else { return nil }
    return (String(parts[0]), port)
  }

  /// Split a control-port async event line into a log severity and its
  /// message, or nil when it is not a log event. A `STATUS_*` line is one
  /// such: it belongs to the status observer, not the log.
  static func parseLogEvent(_ line: String) -> (severity: String, message: String)? {
    for severity in ["NOTICE", "WARN", "ERR"] {
      guard line.hasPrefix(severity) else { continue }
      let rest = line.dropFirst(severity.count)
      if rest.isEmpty { return (severity.lowercased(), "") }
      guard rest.hasPrefix(" ") else { continue }
      return (severity.lowercased(), String(rest.dropFirst()))
    }
    return nil
  }

  /// Parse `NOTICE BOOTSTRAP PROGRESS=45 TAG=loading_descriptors
  /// SUMMARY="Loading relay descriptors"`, the form `GETINFO
  /// status/bootstrap-phase` answers with.
  static func parseBootstrapPhase(_ line: String)
    -> (pct: Int, tag: String?, summary: String?)?
  {
    guard line.contains("BOOTSTRAP") else { return nil }
    let fields = parseKeyValues(line)
    guard let progress = fields["PROGRESS"], let pct = Int(progress) else { return nil }
    return (pct, fields["TAG"], fields["SUMMARY"])
  }

  /// `KEY=value KEY="quoted value"` pairs off one control-port line. Bare
  /// words are skipped. Quoted so a `SUMMARY` keeps its spaces, which is
  /// the whole reason this is not a `split(separator: " ")`.
  static func parseKeyValues(_ line: String) -> [String: String] {
    var fields: [String: String] = [:]
    var key = ""
    var value = ""
    var readingKey = true
    var quoted = false
    var escaped = false

    func flush() {
      if !readingKey, !key.isEmpty { fields[key] = value }
      key = ""
      value = ""
      readingKey = true
      quoted = false
    }

    for character in line {
      if readingKey {
        switch character {
        case "=": readingKey = false
        case " ": key = ""
        default: key.append(character)
        }
        continue
      }
      if escaped {
        value.append(character)
        escaped = false
        continue
      }
      switch character {
      case "\\" where quoted:
        escaped = true
      case "\"":
        if quoted {
          flush()
        } else if value.isEmpty {
          quoted = true
        }
      case " " where !quoted:
        flush()
      default:
        value.append(character)
      }
    }
    flush()
    return fields
  }

  /// Split one of tor's log lines into a severity and its message.
  ///
  /// `Sep 15 16:29:42.123 [notice] Opening Socks listener on 127.0.0.1:0`.
  /// The timestamp goes: every entry in the app log already carries one.
  static func parseTorLogLine(_ line: String) -> (severity: String, message: String) {
    guard let open = line.firstIndex(of: "["),
      let close = line[open...].firstIndex(of: "]")
    else { return ("notice", line) }
    let level = String(line[line.index(after: open)..<close])
    let rest = String(line[line.index(after: close)...])
      .trimmingCharacters(in: .whitespaces)
    let message = rest.isEmpty ? line : rest
    switch level {
    case "err": return ("err", message)
    case "warn": return ("warn", message)
    default: return ("notice", message)
    }
  }
}

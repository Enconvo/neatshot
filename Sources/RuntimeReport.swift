import Foundation

/// A runtime run succeeds only when its independently collected groups also succeeded.
enum RuntimeReport {
    static func succeeded(_ report: [String: Any], requiring groups: [String] = []) -> Bool {
        guard report["status"] as? String == "passed",
              groups.allSatisfy({ report[$0] as? String == "passed" }) else { return false }
        return report.allSatisfy { key, value in
            if key.hasSuffix("Status") { return value as? String == "passed" }
            if key.hasSuffix("Failures") { return (value as? [Any])?.isEmpty == true }
            return true
        }
    }
}

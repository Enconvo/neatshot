import Foundation

func runRuntimeReportChecks() {
    let groups = ["captureFlowStatus", "annotationStatus", "videoEditorStatus"]
    var report: [String: Any] = ["status": "passed", "captureFlowStatus": "passed", "annotationStatus": "failed",
                               "videoEditorStatus": "passed", "annotationFailures": ["eyedropper timed out"]]
    check(!RuntimeReport.succeeded(report, requiring: groups), "a collected annotation failure fails the whole runtime run")
    report["annotationStatus"] = "passed"
    check(!RuntimeReport.succeeded(report), "a failure list cannot be hidden by a passed group status")
    report["annotationFailures"] = [String]()
    check(RuntimeReport.succeeded(report, requiring: groups), "a run with all required groups passed succeeds")
    report.removeValue(forKey: "captureFlowStatus")
    check(!RuntimeReport.succeeded(report, requiring: groups), "a full run cannot pass with a missing required group")
    check(RuntimeReport.succeeded(["status": "passed", "scope": "latency"]), "a focused runtime run needs only the groups it runs")
    check(!RuntimeReport.succeeded(["status": "incomplete"]), "an interrupted run cannot pass")
}

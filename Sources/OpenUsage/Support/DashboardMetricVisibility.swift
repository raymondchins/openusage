/// Missing metrics after a successful response are unavailable, not a zero or a login error.
/// Keep initial placeholders and failures visible. Never change saved metric enablement, so a
/// window automatically returns when a later response supplies it again.
enum DashboardMetricVisibility {
    static func shouldShow(hasData: Bool, hasSnapshot: Bool, hasError: Bool) -> Bool {
        hasData || !hasSnapshot || hasError
    }
}

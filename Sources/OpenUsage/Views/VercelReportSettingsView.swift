import SwiftUI

struct VercelReportSettingsView: View {
    @AppStorage("openusage.vercelPaidReportsEnabled") private var enabled = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Daily Paid Usage Report", isOn: $enabled)
            Text("$0.005 per query, at most once per 24 hours (about $0.15/month). Includes 30 completed UTC days by model. Refresh cannot bypass the daily cap. Turning this off stops future report queries.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(12).cardSurface()
    }
}

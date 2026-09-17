import SwiftUI

struct DashboardCostSection: View {
    let providerIDs: Set<String>?
    @State private var tab = "Total Cost"

    init(providerIDs: Set<String>? = nil) {
        self.providerIDs = providerIDs
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DashboardPillPicker(options: ["Total Cost", "Local Cost", "API Cost"], selection: $tab, label: { $0 })
            TotalSpendCard(
                apiUsage: tab == "API Cost",
                combined: tab == "Total Cost",
                showsPeriodPicker: false,
                providerIDs: providerIDs
            )
        }
    }
}

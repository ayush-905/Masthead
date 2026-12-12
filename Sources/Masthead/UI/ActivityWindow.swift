import MastheadCore
import SwiftUI

/// Every decision made in the notch (and requests left to the terminal), newest first.
struct ActivityView: View {
    struct Row: Identifiable {
        let id: Int
        let entry: ActivityEntry
    }

    let log: ActivityLog?
    @State private var rows: [Row] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Activity").font(.title2.weight(.semibold))
                Text("last 500 decisions").foregroundStyle(.secondary)
                Spacer()
                Button("Refresh") { load() }
            }
            if log == nil {
                Text("The activity log could not be opened; see the app log.").foregroundStyle(.secondary)
            }
            Table(rows) {
                TableColumn("Time") { row in
                    Text(row.entry.date.formatted(.dateTime.day().month(.abbreviated).hour().minute())).monospacedDigit()
                }
                .width(min: 110, ideal: 120)
                TableColumn("Project") { row in Text(row.entry.project) }
                    .width(min: 80, ideal: 110)
                TableColumn("Request") { row in
                    Text(row.entry.requestText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(row.entry.rawRequestText)
                }
                .width(min: 180, ideal: 300)
                TableColumn("Risk") { row in
                    Text(row.entry.risk.label).foregroundStyle(row.entry.risk.color)
                }
                .width(min: 70, ideal: 80)
                TableColumn("Decision") { row in
                    Text(row.entry.decisionText)
                        .help(row.entry.decisionNote ?? "")
                }
                .width(min: 90, ideal: 110)
            }
        }
        .padding(16)
        .frame(minWidth: 860, minHeight: 400)
        .onAppear { load() }
    }

    private func load() {
        rows = (log?.recent(limit: 500) ?? []).enumerated().map { Row(id: $0.offset, entry: $0.element) }
    }
}

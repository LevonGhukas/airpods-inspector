import DiagnosticsCore
import SwiftUI

struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model
    @State private var filter: Classification?

    var body: some View {
        if let result = model.result {
            let shown = result.findings.filter { filter == nil || $0.classification == filter }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Overall:").foregroundStyle(.secondary)
                        ClassificationBadge(classification: result.overall)
                        Spacer()
                        Picker("Show", selection: $filter) {
                            Text("All (\(result.findings.count))").tag(Classification?.none)
                            ForEach(Classification.allCases, id: \.self) { classification in
                                let count = result.findings.filter { $0.classification == classification }.count
                                Text("\(classification.displayName) (\(count))").tag(Classification?.some(classification))
                            }
                        }
                        .frame(maxWidth: 360)
                    }
                    Text("Each finding lists its evidence with timestamps and data source. Confidence describes how strongly the evidence supports the classification, not how serious the problem is.")
                        .font(.callout).foregroundStyle(.secondary)
                    ForEach(shown) { finding in
                        FindingRow(finding: finding, startExpanded: false)
                    }
                }
                .padding(24)
            }
        } else {
            LoadingPlaceholder()
        }
    }
}

struct FindingRow: View {
    let finding: Finding
    @State private var expanded: Bool

    init(finding: Finding, startExpanded: Bool) {
        self.finding = finding
        _expanded = State(initialValue: startExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: finding.classification.symbol).foregroundStyle(finding.classification.color)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(finding.title).font(.body.weight(.medium)).multilineTextAlignment(.leading)
                        Text("\(finding.classification.displayName) · confidence \(finding.confidence.displayName.lowercased())")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    Text(finding.rationale).textSelection(.enabled)
                    section("Evidence") {
                        ForEach(Array(finding.evidence.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(item.observedAt.map { $0.shortStamp } ?? "—")
                                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                                    .frame(width: 150, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.statement).textSelection(.enabled)
                                    Text("\(item.source.displayName) · \(item.source.reliability.displayName)")
                                        .font(.caption2).foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                    if !finding.possibleExplanations.isEmpty {
                        section("Possible explanations") { bullets(finding.possibleExplanations) }
                    }
                    if !finding.nextSteps.isEmpty {
                        section("What would help confirm") { bullets(finding.nextSteps) }
                    }
                    Text("Rule \(finding.ruleID)").font(.caption2.monospaced()).foregroundStyle(.tertiary)
                }
                .padding(.leading, 28)
                .font(.callout)
            }
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 10)
                .fill(finding.classification.color)
                .frame(width: 4)
        }
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func bullets(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(items, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•")
                    Text(item).textSelection(.enabled)
                }
            }
        }
    }
}

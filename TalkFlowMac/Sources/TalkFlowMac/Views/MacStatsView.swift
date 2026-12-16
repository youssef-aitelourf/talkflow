import Charts
import SwiftUI
import TalkFlowCore

/// Account statistics fed by `GET /v1/stats` (cached for offline use).
struct MacStatsTabView: View {
    @Bindable var viewModel: MacDictationViewModel

    var body: some View {
        Group {
            if let stats = viewModel.serverStats {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let message = viewModel.statsErrorMessage {
                            Label("Hors ligne : données en cache. \(message)", systemImage: "wifi.slash")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        tiles(stats)
                        chartCard(stats)
                        HStack(alignment: .top, spacing: 14) {
                            usageCard(stats)
                            breakdownCard("Appareils", items: stats.byDevice, name: StatsFormatting.deviceName)
                        }
                        HStack(alignment: .top, spacing: 14) {
                            breakdownCard("Applications", items: stats.byApp, name: { $0 })
                            breakdownCard("Modèles", items: stats.byModel, name: { $0 })
                            breakdownCard("Styles", items: stats.byStyle, name: Self.styleName)
                        }
                    }
                    .padding(24)
                }
            } else if viewModel.isLoadingStats {
                ProgressView("Chargement…")
            } else if !viewModel.isServerLoggedIn {
                ContentUnavailableView(
                    "Connecte-toi",
                    systemImage: "person.crop.circle",
                    description: Text("Les statistiques viennent de ton compte TalkFlow (Réglages › Compte).")
                )
            } else {
                ContentUnavailableView(
                    "Statistiques indisponibles",
                    systemImage: "chart.bar",
                    description: Text(viewModel.statsErrorMessage ?? "Réessaie dans un instant.")
                )
            }
        }
        .navigationTitle("Stats")
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await viewModel.refreshServerStats() }
                } label: {
                    Label("Actualiser", systemImage: "arrow.clockwise")
                }
                .disabled(viewModel.isLoadingStats || !viewModel.isServerLoggedIn)
            }
        }
        .task { await viewModel.refreshServerStats() }
    }

    // MARK: - Sections

    private func tiles(_ stats: ServerStats) -> some View {
        let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]
        return LazyVGrid(columns: columns, spacing: 12) {
            tile("Mots", "\(stats.totalWords)", "text.alignleft")
            tile("Dictées", "\(stats.totalDictations)", "waveform")
            tile("Aujourd'hui", "\(stats.wordsToday) mots", "sun.max")
            tile("Cette semaine", "\(stats.wordsThisWeek) mots", "calendar")
            tile("Vitesse moyenne", stats.avgWPM.map(StatsFormatting.wordsPerMinute) ?? "—", "speedometer")
            tile("Temps gagné", StatsFormatting.timeSaved(seconds: stats.timeSavedSeconds), "clock.badge.checkmark")
            tile("Série en cours", StatsFormatting.days(stats.currentStreakDays), "flame")
            tile("Meilleure série", StatsFormatting.days(stats.longestStreakDays), "trophy")
            tile("Latence moyenne", stats.avgLatencyMs.map { StatsFormatting.latency(ms: $0) } ?? "—", "bolt")
        }
    }

    private func tile(_ label: String, _ value: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(label, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .minimumScaleFactor(0.7)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.35)))
    }

    private func chartCard(_ stats: ServerStats) -> some View {
        card("Mots sur 30 jours") {
            let points = stats.daily.compactMap { point in
                point.day().map { (day: $0, words: point.words) }
            }
            if points.isEmpty {
                Text("Pas encore de données.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Chart(points, id: \.day) { point in
                    BarMark(
                        x: .value("Jour", point.day, unit: .day),
                        y: .value("Mots", point.words)
                    )
                    .foregroundStyle(Color.indigo.gradient)
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                    }
                }
                .frame(height: 180)
            }
        }
    }

    private func usageCard(_ stats: ServerStats) -> some View {
        card("Consommation") {
            usageRow("Tokens en entrée", StatsFormatting.tokens(stats.tokens.input))
            usageRow("Tokens en sortie", StatsFormatting.tokens(stats.tokens.output))
            usageRow("Tokens au total", StatsFormatting.tokens(stats.tokens.total))
            usageRow("Coût estimé", StatsFormatting.cost(usd: stats.estimatedCostUSD))
        }
    }

    private func usageRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.subheadline)
    }

    @ViewBuilder
    private func breakdownCard(
        _ title: String,
        items: [ServerStatsBreakdownItem],
        name: @escaping (String) -> String
    ) -> some View {
        if !items.isEmpty {
            card(title) {
                ForEach(items) { item in
                    HStack {
                        Text(name(item.key)).lineLimit(1)
                        Spacer()
                        Text("\(item.words) mots · \(item.dictations)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.35)))
    }

    private static func styleName(_ key: String) -> String {
        DictationStyle(rawValue: key)?.displayName ?? key
    }
}

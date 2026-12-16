import Charts
import AppKit
import SwiftUI

struct SettingsView: View {
    private enum SettingsTab: String, CaseIterable {
        case dashboard = "ダッシュボード"
        case analysis = "分析・アラート"
        case permissions = "権限・一般"
        case customization = "カスタマイズ"
    }

    private enum HistoryTab: String, CaseIterable {
        case today = "当日"
        case past = "過去日"
        case month = "月別"
    }

    @State private var selectedTab: SettingsTab = .dashboard
    @State private var selectedHistoryTab: HistoryTab = .today
    @EnvironmentObject var model: AppModel
    @State private var selectedHistoryDate = Calendar.current.date(
        byAdding: .day,
        value: -1,
        to: Calendar.current.startOfDay(for: Date())
    ) ?? Date()
    @State private var selectedHistorySamples: [TypingSample] = []
    @State private var selectedMonth = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
    @State private var confirmsHistoryDeletion = false
    @State private var showsHistoryCalendar = false
    @State private var showsMonthPicker = false
    @State private var displayedMonthYear = Calendar.current.component(.year, from: Date())

    var body: some View {
        VStack(spacing: 0) {
            Picker("ページ", selection: $selectedTab) {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 24)
            .padding(.top, 12)

            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 620, minHeight: 600)
        .alert("すべての履歴を削除しますか？", isPresented: $confirmsHistoryDeletion) {
            Button("削除", role: .destructive) {
                model.clearTypingHistory()
                selectedHistorySamples.removeAll()
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("打鍵履歴と日別集計を削除します。設定と画像は残ります。この操作は取り消せません。")
        }
        .onReceive(NotificationCenter.default.publisher(for: .showTypingQuietDashboard)) { _ in
            selectedTab = .dashboard
            selectedHistoryTab = .today
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .dashboard:
            settingsScroll {
                header
                if let warning = model.inputWarning ?? (model.signalMissing ? "音声入力が小さすぎるため計測を休止しています。" : nil) {
                    HStack {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("権限・一般を開く") { selectedTab = .permissions }
                    }
                } else if model.isMeasuringAmbientBaseline {
                    Text("環境音を測定中です。約3秒間、静かにしてください。")
                        .foregroundStyle(.secondary)
                } else if model.isMeasurementPaused {
                    Text("周囲の音が大きいため、計測を休止しています。")
                        .foregroundStyle(.secondary)
                }
                Picker("履歴の表示", selection: $selectedHistoryTab) {
                    ForEach(HistoryTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                switch selectedHistoryTab {
                case .today:
                    historyAnalytics
                    liveAnalysis
                case .past:
                    historyBrowser
                case .month:
                    monthlyHistory
                }
            }
        case .analysis:
            settingsScroll {
                analysisReport
                alertSettings
                historyManagement
            }
        case .permissions:
            settingsScroll {
                permissions
                GroupBox("音声入力") { InputControls().padding(8) }
                general
                privacy
                Button("アプリを終了") {
                    model.quit()
                }
                .keyboardShortcut("q", modifiers: .command)
            }
        case .customization:
            settingsScroll {
                characterSettings
            }
        }
    }

    private func settingsScroll<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22, content: content)
                .padding(24)
                .frame(maxWidth: 720, alignment: .leading)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("TypingNoiseMonitor")
                .font(.largeTitle.bold())
            Text("キーボード入力の音量をマイクで計測して打鍵の強さを測定します。")
                .foregroundStyle(.secondary)
        }
    }

    private var general: some View {
        GroupBox("一般") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("ログイン時に TypingNoiseMonitor を起動", isOn: Binding(
                    get: { model.launchAtLoginEnabled },
                    set: { model.setLaunchAtLogin($0) }
                ))
                Text("有効にすると、Macの起動後にメニューバーへ常駐します。アプリを /Applications に置いてから有効にしてください。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Version \(model.appVersion)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
        }
    }

    private var characterSettings: some View {
        GroupBox("音量アラート") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    ZStack(alignment: .topTrailing) {
                        CharacterImageView(url: model.characterImageURL)
                            .frame(width: 88, height: 88)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        if model.characterImageURL != nil {
                            Button {
                                model.clearCharacterImage()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.title3)
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.55))
                            }
                            .buttonStyle(.plain)
                            .padding(4)
                            .accessibilityLabel("既定の画像に戻す")
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("アラート画像")
                            .font(.headline)
                        Button("画像を選ぶ…") { model.chooseCharacterImage() }
                    }
                }

                Text("メインメッセージ")
                    .font(.headline)
                HStack(spacing: 8) {
                    TextField("メインメッセージ", text: $model.characterMessage)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        model.characterMessage = "キーボードが少し元気です"
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("既定のメッセージに戻す")
                    .accessibilityLabel("既定のメッセージに戻す")
                }
            }
            .padding(8)
        }
    }

    private var permissions: some View {
        GroupBox("権限") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    permissionBadge(model.inputPermission == .granted)
                    Text("キーボード監視（Input Monitoring）")
                    Spacer()
                    if model.inputPermission != .granted {
                        Button(model.inputPermission == .denied ? "システム設定" : "許可") {
                            model.inputPermission == .denied ? model.openInputMonitoringSettings() : model.requestInputMonitoring()
                        }
                    }
                }
                HStack {
                    permissionBadge(model.microphonePermission == .granted)
                    Text("マイク")
                    Spacer()
                    if model.microphonePermission != .granted {
                        Button("許可を要求") {
                            model.requestMicrophone()
                        }
                    }
                }
            }
            .padding(8)
        }
    }

    private var liveAnalysis: some View {
        GroupBox("直近10秒の分析") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 28) {
                    analyticsMetric("平均", model.recentSamples.isEmpty ? "—" : Int(model.recentAverage).description)
                    analyticsMetric("中央値", model.recentSamples.isEmpty ? "—" : Int(model.recentMedian).description)
                    analyticsMetric("Peak", model.recentSamples.isEmpty ? "—" : Int(model.recentPeak).description)
                    analyticsMetric("Loud", "\(model.recentLoudCount)回")
                    Spacer()
                }
            }
            .padding(8)
        }
    }

    private var historyAnalytics: some View {
        GroupBox("打鍵の傾向") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 26) {
                    analyticsMetric("最小", model.todayMinimum.map { Int($0).description } ?? "—")
                    analyticsMetric("平均", model.todayKeystrokeCount == 0 ? "—" : Int(model.todayAverage).description)
                    analyticsMetric("Peak", model.todayKeystrokeCount == 0 ? "—" : Int(model.todayPeak).description)
                    analyticsMetric("Loud", "\(model.todayLoudCount)回")
                    analyticsMetric("打鍵数", "\(model.todayKeystrokeCount)")
                    Spacer()
                }

                if model.chartSamples.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "chart.xyaxis.line")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                        Text("まだデータがありません")
                            .font(.headline)
                        Text("監視を開始すると、打鍵ごとの強度をこの画面で確認できます。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 180)
                } else {
                    KeystrokeChart(
                        samples: model.chartSamples,
                        loudScore: model.alertConfiguration.loudScore,
                        ambientBaselineDB: model.ambientBaselineDB
                    )
                }
            }
            .padding(8)
        }
    }

    private func monthlyGraph(buckets: [GraphBucket]) -> some View {
        Chart {
            ForEach(buckets) { bucket in
                BarMark(
                    x: .value("日", bucket.start, unit: .day),
                    y: .value("平均", bucket.averageScore)
                )
                .foregroundStyle(.blue.gradient)

                PointMark(
                    x: .value("日", bucket.start, unit: .day),
                    y: .value("最大", bucket.peakScore)
                )
                .symbolSize(28)
                .foregroundStyle(.red)
            }
            loudRule
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 10)) { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.day())
            }
        }
        .modifier(GraphStyle())
    }

    private var loudRule: some ChartContent {
        RuleMark(y: .value("Loud基準", model.alertConfiguration.loudScore))
            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            .foregroundStyle(.secondary)
    }

    private func dailyBuckets(for stats: [MinuteTypingStats]) -> [GraphBucket] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: stats) { stat in
            calendar.dateInterval(of: .day, for: stat.minuteStart)?.start ?? stat.minuteStart
        }
        return grouped.map { start, values in
            let totalKeystrokes = values.reduce(0) { $0 + $1.keystrokeCount }
            let scoreTotal = values.reduce(0.0) { $0 + $1.scoreTotal }
            return GraphBucket(
                start: start,
                averageScore: totalKeystrokes > 0 ? scoreTotal / Double(totalKeystrokes) : 0,
                peakScore: values.map(\.peakScore).max() ?? 0
            )
        }
        .sorted { $0.start < $1.start }
    }

    private func analyticsMetric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.monospacedDigit())
        }
    }

    private var alertSettings: some View {
        GroupBox("アラート") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Loud判定")
                        .frame(width: 120, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { model.alertConfiguration.loudScore },
                            set: { model.setLoudScore($0) }
                        ),
                        in: 0...100,
                        step: 1
                    )
                    Text("\(Int(model.alertConfiguration.loudScore))")
                        .monospacedDigit()
                        .frame(width: 32, alignment: .trailing)
                }
                HStack {
                    Text("到達数リミット")
                    Picker("到達数リミット", selection: $model.alertConfiguration.notificationCount) {
                        ForEach(1...10, id: \.self) { count in
                            Text("\(count)回").tag(count)
                        }
                    }
                    .labelsHidden()
                    Spacer()
                }
                HStack {
                    Label("直近10分のLoud判定", systemImage: "bell.badge")
                    Spacer()
                    Text("\(model.loudEventsInLastTenMinutes) / \(model.alertConfiguration.notificationCount)回")
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(8)
        }
    }

    private var analysisReport: some View {
        GroupBox("分析レポート") {
            VStack(alignment: .leading, spacing: 8) {
                Text("打鍵ごとの強度・周波数帯比・スペクトル重心・打鍵間隔を CSV で書き出します。\n音声、入力文字、キーコード、キーボード識別子は含みません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("CSVレポートを書き出す…") {
                    model.exportAnalysisReport()
                }
            }
            .padding(8)
        }
    }

    private var historyBrowser: some View {
        GroupBox("過去日の打鍵記録") {
            VStack(alignment: .leading, spacing: 14) {
                Button {
                    showsHistoryCalendar.toggle()
                } label: {
                    Label(
                        selectedHistoryDate.formatted(.dateTime.year().month().day()),
                        systemImage: "calendar"
                    )
                }
                .popover(isPresented: $showsHistoryCalendar, arrowEdge: .bottom) {
                    HistoryCalendar(
                        selection: $selectedHistoryDate,
                        latestDate: yesterday
                    ) {
                        showsHistoryCalendar = false
                    }
                }

                if selectedHistorySamples.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "calendar.badge.exclamationmark")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                        Text("記録がありません")
                            .font(.headline)
                        Text("選択した日の打鍵記録は保存されていません。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    KeystrokeChart(
                        samples: selectedHistorySamples,
                        loudScore: model.alertConfiguration.loudScore,
                        ambientBaselineDB: model.ambientBaselineDB,
                        isLive: false
                    )
                    .id(selectedHistoryDate)
                }
            }
            .padding(8)
        }
        .onAppear { selectLatestPastHistory() }
        .onChange(of: selectedHistoryDate) { _ in loadSelectedHistory() }
        .onChange(of: model.historyRevision) { _ in selectLatestPastHistory() }
    }

    private var monthlyHistory: some View {
        GroupBox("月別の打鍵記録") {
            VStack(alignment: .leading, spacing: 14) {
                Button {
                    displayedMonthYear = Calendar.current.component(.year, from: selectedMonth)
                    showsMonthPicker = true
                } label: {
                    Label(selectedMonth.formatted(.dateTime.year().month()), systemImage: "calendar")
                }
                .popover(isPresented: $showsMonthPicker, arrowEdge: .bottom) {
                    monthPicker
                }

                HStack(spacing: 14) {
                    Label("日平均", systemImage: "square.fill")
                        .foregroundStyle(.blue)
                    Label("日最大", systemImage: "circle.fill")
                        .foregroundStyle(.red)
                }
                .font(.caption)

                if selectedMonthBuckets.isEmpty {
                    Text("この月の記録はありません")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    monthlyGraph(buckets: selectedMonthBuckets)
                }
            }
            .padding(8)
        }
        .onChange(of: model.historyRevision) { _ in
            selectedMonth = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
        }
    }

    private var monthPicker: some View {
        VStack(spacing: 12) {
            HStack {
                Button {
                    displayedMonthYear -= 1
                } label: {
                    Image(systemName: "chevron.left")
                }
                .accessibilityLabel("前年")
                .disabled(displayedMonthYear <= 1)
                Spacer()
                Text("\(String(displayedMonthYear))年")
                    .font(.headline.monospacedDigit())
                Spacer()
                Button {
                    displayedMonthYear += 1
                } label: {
                    Image(systemName: "chevron.right")
                }
                .accessibilityLabel("翌年")
                .disabled(displayedMonthYear >= 9999)
            }
            .buttonStyle(.borderless)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 8) {
                ForEach(1...12, id: \.self) { month in
                    let selected = Calendar.current.component(.year, from: selectedMonth) == displayedMonthYear
                        && Calendar.current.component(.month, from: selectedMonth) == month
                    let current = Calendar.current.component(.year, from: Date()) == displayedMonthYear
                        && Calendar.current.component(.month, from: Date()) == month
                    Button {
                        if let date = Calendar.current.date(from: DateComponents(year: displayedMonthYear, month: month, day: 1)) {
                            selectedMonth = date
                            showsMonthPicker = false
                        }
                    } label: {
                        Text("\(month)月")
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .foregroundStyle(selected ? Color.white : (current ? Color.black : Color.primary))
                            .background(selected ? Color.blue : (current ? Color.white : Color.clear), in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(String(displayedMonthYear))年\(month)月")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .padding(16)
        .frame(width: 280)
        .background(popoverSurface)
    }

    private var selectedMonthBuckets: [GraphBucket] {
        guard let interval = Calendar.current.dateInterval(of: .month, for: selectedMonth) else { return [] }
        let stats = model.statistics(since: interval.start).filter { $0.minuteStart < interval.end }
        return dailyBuckets(for: stats)
    }

    private var historyManagement: some View {
        GroupBox("履歴データ") {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("すべての履歴を削除")
                        .font(.headline)
                    Text("打鍵履歴と日別集計だけを削除します。設定と画像は残ります。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("履歴を削除…", role: .destructive) {
                    confirmsHistoryDeletion = true
                }
            }
            .padding(8)
        }
    }

    private var yesterday: Date {
        Calendar.current.date(
            byAdding: .day,
            value: -1,
            to: Calendar.current.startOfDay(for: Date())
        ) ?? Date()
    }

    private func loadSelectedHistory() {
        selectedHistorySamples = model.typingHistory(for: selectedHistoryDate)
    }

    private func selectLatestPastHistory() {
        let today = Calendar.current.startOfDay(for: Date())
        for date in model.typingHistoryDates where date < today {
            let samples = model.typingHistory(for: date)
            guard !samples.isEmpty else { continue }
            selectedHistoryDate = date
            selectedHistorySamples = samples
            return
        }

        selectedHistoryDate = yesterday
        selectedHistorySamples.removeAll()
    }

    private var privacy: some View {
        GroupBox("Privacy") {
            VStack(alignment: .leading, spacing: 6) {
                Label("音声ファイルは保存しません", systemImage: "waveform.badge.minus")
                Label("キーコード・入力文字・パスワードは保存しません", systemImage: "keyboard.badge.ellipsis")
                Label("クラウド送信は行いません", systemImage: "icloud.slash")
                Text("このMacには、打鍵時刻・強度・音響特徴量などの派生値と集計値を90日間保存します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
        }
    }

    private func permissionBadge(_ granted: Bool) -> some View {
        Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
            .foregroundStyle(granted ? .green : .orange)
    }

}

private struct GraphBucket: Identifiable {
    let start: Date
    let averageScore: Double
    let peakScore: Double

    var id: Date { start }
}

private struct KeystrokeChart: View {
    let samples: [TypingSample]
    let loudScore: Double
    let ambientBaselineDB: Double?
    var isLive = true
    @State private var followsLatest = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            chartHeader
            HStack(alignment: .bottom, spacing: 5) {
                levelAxis
                ZStack(alignment: .bottom) {
                    referenceLines
                        .allowsHitTesting(false)
                    VirtualizedKeystrokePlot(
                        samples: samples,
                        loudScore: loudScore,
                        ambientBaselineDB: ambientBaselineDB,
                        isLive: isLive,
                        followsLatest: $followsLatest
                    )
                }
                .frame(height: KeystrokeChartLayout.chartHeight)
            }
        }
    }

    private var chartHeader: some View {
        HStack(spacing: 12) {
            legend("通常打鍵", .blue)
            legend("Loud判定", .red)
            Spacer()
            if isLive {
                Button(followsLatest ? "最新を追従中" : "最新へ戻る") {
                    followsLatest = true
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
        }
    }

    private var levelAxis: some View {
        VStack(spacing: 0) {
            ForEach(Array(stride(from: 100, through: 0, by: -10)), id: \.self) { level in
                Text("\(level)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(level == Int(loudScore) ? .red : .secondary)
                    .frame(width: 24, height: 18, alignment: .trailing)
            }
        }
        .frame(height: KeystrokeChartLayout.chartHeight)
    }

    private var referenceLines: some View {
        ZStack(alignment: .bottom) {
            ForEach(Array(stride(from: 10, through: 100, by: 10)), id: \.self) { level in
                horizontalLine(color: .gray.opacity(0.22), height: 1, level: Double(level))
            }
            horizontalLine(color: .red.opacity(0.8), height: 1.5, level: loudScore)
        }
    }

    private func horizontalLine(color: Color, height: CGFloat, level: Double) -> some View {
        Rectangle()
            .fill(color)
            .frame(height: height)
            .offset(y: -KeystrokeChartLayout.chartHeight * CGFloat(level) / 100)
    }

    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Rectangle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(title)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

}

private enum KeystrokeChartLayout {
    static let chartHeight: CGFloat = 180
    static let barAreaHeight: CGFloat = 164
    static let bucketWidth: CGFloat = 10
    static let bucketSpacing: CGFloat = 2
    static let timeLabelWidth: CGFloat = 48
    static let minimumGapWidth: CGFloat = 6
    static let barWidth: CGFloat = 4
    static let leadingPadding: CGFloat = 2
}

private struct SoundBucket: Equatable {
    let start: Date
    let ambient: Double?
    let typingScore: Double
    let previousSectionBucketCount: Int?
    let startsSection: Bool
}

private final class SoundBucketCache {
    private(set) var buckets: [SoundBucket] = []
    private(set) var generation = 0
    private var ambientValues: [Double] = []
    private var processedSampleCount = 0
    private var firstTimestamp: Date?
    private var lastProcessedTimestamp: Date?
    private var currentSectionBucketCount = 0

    func update(with samples: [TypingSample]) -> Bool {
        guard !samples.isEmpty else {
            let changed = !buckets.isEmpty
            reset()
            return changed
        }

        let canAppend = processedSampleCount <= samples.count
            && firstTimestamp == samples.first?.timestamp
            && (processedSampleCount == 0
                || lastProcessedTimestamp == samples[processedSampleCount - 1].timestamp)

        if !canAppend {
            reset()
        }

        guard processedSampleCount < samples.count else { return false }
        for sample in samples.dropFirst(processedSampleCount) {
            ingest(sample)
        }
        processedSampleCount = samples.count
        firstTimestamp = samples.first?.timestamp
        lastProcessedTimestamp = samples.last?.timestamp
        return true
    }

    private func ingest(_ sample: TypingSample) {
        let second = Date(timeIntervalSinceReferenceDate: floor(sample.timestamp.timeIntervalSinceReferenceDate))

        if let last = buckets.last, last.start == second {
            if let ambient = sample.ambientDB {
                ambientValues.append(ambient)
            }
            buckets[buckets.count - 1] = SoundBucket(
                start: last.start,
                ambient: median(ambientValues),
                typingScore: max(last.typingScore, sample.score),
                previousSectionBucketCount: last.previousSectionBucketCount,
                startsSection: last.startsSection
            )
            return
        }

        let hasGapBefore = buckets.last.map { second.timeIntervalSince($0.start) > 2 } ?? false
        let previousSectionBucketCount = hasGapBefore ? currentSectionBucketCount : nil
        currentSectionBucketCount = hasGapBefore ? 1 : currentSectionBucketCount + 1
        let values = sample.ambientDB.map { [$0] } ?? []
        ambientValues = values
        buckets.append(SoundBucket(
            start: second,
            ambient: median(values),
            typingScore: sample.score,
            previousSectionBucketCount: previousSectionBucketCount,
            startsSection: buckets.isEmpty || hasGapBefore
        ))
    }

    private func reset() {
        generation += 1
        buckets.removeAll(keepingCapacity: true)
        ambientValues.removeAll(keepingCapacity: true)
        processedSampleCount = 0
        firstTimestamp = nil
        lastProcessedTimestamp = nil
        currentSectionBucketCount = 0
    }

    private func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}

/// Vertical wheel/trackpad input pans the timeline horizontally, including momentum.
private final class KeystrokeScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
              let documentView,
              documentView.frame.width > contentSize.width else {
            super.scrollWheel(with: event)
            return
        }
        let maximumX = max(0, documentView.frame.width - contentSize.width)
        // Precise devices already report points; ordinary wheels report lines.
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 20
        let x = min(maximumX, max(0, contentView.bounds.minX - event.scrollingDeltaY * scale))
        contentView.scroll(to: NSPoint(x: x, y: 0))
        reflectScrolledClipView(contentView)
    }
}

private struct VirtualizedKeystrokePlot: NSViewRepresentable {
    let samples: [TypingSample]
    let loudScore: Double
    let ambientBaselineDB: Double?
    let isLive: Bool
    @Binding var followsLatest: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(followsLatest: $followsLatest)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = KeystrokeScrollView()
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.horizontalScrollElasticity = .automatic

        let documentView = KeystrokeTimelineDocumentView()
        documentView.cache = context.coordinator.cache
        documentView.frame = NSRect(
            x: 0,
            y: 0,
            width: 1,
            height: KeystrokeChartLayout.chartHeight
        )
        scrollView.documentView = documentView
        context.coordinator.attach(scrollView: scrollView, documentView: documentView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.followsLatest = $followsLatest
        let dataChanged = coordinator.cache.update(with: samples)
        coordinator.documentView?.update(
            dataChanged: dataChanged,
            loudScore: loudScore,
            ambientBaselineDB: ambientBaselineDB
        )
        coordinator.resizeDocument(toAtLeast: scrollView.contentSize.width)

        let startedFollowing = followsLatest && !coordinator.wasFollowingLatest
        coordinator.wasFollowingLatest = followsLatest
        if followsLatest && (dataChanged || startedFollowing) {
            DispatchQueue.main.async { [weak scrollView, weak coordinator] in
                guard let scrollView, let coordinator else { return }
                guard coordinator.followsLatest.wrappedValue else { return }
                coordinator.scrollToEnd(scrollView)
            }
        }
    }

    final class Coordinator {
        var cache = SoundBucketCache()
        var followsLatest: Binding<Bool>
        var wasFollowingLatest = false
        weak var documentView: KeystrokeTimelineDocumentView?
        private weak var scrollView: NSScrollView?
        private var boundsObserver: NSObjectProtocol?
        private var isProgrammaticScroll = false

        init(followsLatest: Binding<Bool>) {
            self.followsLatest = followsLatest
        }

        deinit {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
        }

        func attach(scrollView: NSScrollView, documentView: KeystrokeTimelineDocumentView) {
            self.scrollView = scrollView
            self.documentView = documentView
            scrollView.contentView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                self?.scrollPositionChanged()
            }
        }

        func resizeDocument(toAtLeast viewportWidth: CGFloat) {
            guard let documentView else { return }
            let size = NSSize(
                width: max(viewportWidth, documentView.contentWidth),
                height: KeystrokeChartLayout.chartHeight
            )
            if documentView.frame.size != size {
                let wasProgrammatic = isProgrammaticScroll
                isProgrammaticScroll = true
                documentView.setFrameSize(size)
                isProgrammaticScroll = wasProgrammatic
            }
        }

        func scrollToEnd(_ scrollView: NSScrollView) {
            guard let documentView else { return }
            isProgrammaticScroll = true
            resizeDocument(toAtLeast: scrollView.contentSize.width)
            let maximumX = max(0, documentView.frame.width - scrollView.contentSize.width)
            scrollView.contentView.scroll(to: NSPoint(x: maximumX, y: 0))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            isProgrammaticScroll = false
        }

        private func scrollPositionChanged() {
            guard !isProgrammaticScroll, let scrollView, let documentView else { return }
            let maximumX = max(0, documentView.frame.width - scrollView.contentSize.width)
            let isAtEnd = maximumX - scrollView.contentView.bounds.minX <= 2
            if followsLatest.wrappedValue != isAtEnd {
                followsLatest.wrappedValue = isAtEnd
            }
        }
    }
}

private final class KeystrokeTimelineDocumentView: NSView {
    private struct Placement {
        let bucketIndex: Int
        let itemStart: CGFloat
        let itemEnd: CGFloat
        let gapStart: CGFloat?
        let gapWidth: CGFloat
        let barStart: CGFloat
    }

    var cache = SoundBucketCache()
    private var placements: [Placement] = []
    private var loudScore: Double = 70
    private var ambientBaselineDB: Double?
    private(set) var contentWidth: CGFloat = 1

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    private var cacheGeneration: Int?

    func update(dataChanged: Bool, loudScore: Double, ambientBaselineDB: Double?) {
        let styleChanged = self.loudScore != loudScore || self.ambientBaselineDB != ambientBaselineDB
        guard dataChanged || styleChanged else { return }
        self.loudScore = loudScore
        self.ambientBaselineDB = ambientBaselineDB
        if dataChanged {
            let canExtend = cacheGeneration == cache.generation
                && placements.count <= cache.buckets.count
            if canExtend {
                appendPlacements(from: placements.count)
            } else {
                rebuildPlacements()
            }
            cacheGeneration = cache.generation
        }
        setNeedsDisplay(visibleRect)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !placements.isEmpty else { return }

        let drawingRect = dirtyRect.intersection(visibleRect)
        guard !drawingRect.isEmpty else { return }
        let visibleStart = drawingRect.minX - KeystrokeChartLayout.timeLabelWidth
        var low = 0
        var high = placements.count
        while low < high {
            let middle = (low + high) / 2
            if placements[middle].itemEnd < visibleStart {
                low = middle + 1
            } else {
                high = middle
            }
        }

        var index = low
        while index < placements.count, placements[index].itemStart <= drawingRect.maxX {
            draw(placements[index])
            index += 1
        }
    }

    private func rebuildPlacements() {
        placements.removeAll(keepingCapacity: true)
        appendPlacements(from: 0)
    }

    private func appendPlacements(from startIndex: Int) {
        guard startIndex < cache.buckets.count else {
            contentWidth = placements.last.map { $0.itemEnd + 1 } ?? 1
            return
        }

        var x = placements.last.map { $0.itemEnd + KeystrokeChartLayout.bucketSpacing }
            ?? KeystrokeChartLayout.leadingPadding
        for index in startIndex..<cache.buckets.count {
            let bucket = cache.buckets[index]
            let itemStart = x
            var gapStart: CGFloat?
            var gapWidth: CGFloat = 0
            if let previousCount = bucket.previousSectionBucketCount {
                gapStart = x
                gapWidth = compressedGapWidth(after: previousCount)
                x += gapWidth + KeystrokeChartLayout.bucketSpacing
            }
            let barStart = x
            let itemEnd = barStart + KeystrokeChartLayout.bucketWidth
            placements.append(Placement(
                bucketIndex: index,
                itemStart: itemStart,
                itemEnd: itemEnd,
                gapStart: gapStart,
                gapWidth: gapWidth,
                barStart: barStart
            ))
            x = itemEnd + KeystrokeChartLayout.bucketSpacing
        }
        contentWidth = max(1, (placements.last?.itemEnd ?? 0) + 1)
    }

    private func compressedGapWidth(after bucketCount: Int) -> CGFloat {
        let sectionWidth = CGFloat(bucketCount) * KeystrokeChartLayout.bucketWidth
            + CGFloat(max(0, bucketCount - 1)) * KeystrokeChartLayout.bucketSpacing
        let distanceWithoutGap = sectionWidth + KeystrokeChartLayout.bucketSpacing * 2
        return max(
            KeystrokeChartLayout.minimumGapWidth,
            KeystrokeChartLayout.timeLabelWidth - distanceWithoutGap
        )
    }

    private func draw(_ placement: Placement) {
        let bucket = cache.buckets[placement.bucketIndex]

        if let gapStart = placement.gapStart {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
            let text = NSAttributedString(string: "…", attributes: attributes)
            let size = text.size()
            text.draw(at: NSPoint(
                x: gapStart + (placement.gapWidth - size.width) / 2,
                y: (KeystrokeChartLayout.chartHeight - size.height) / 2
            ))
        }

        if bucket.startsSection {
            NSColor.separatorColor.withAlphaComponent(0.45).setFill()
            alignedRect(NSRect(
                x: placement.barStart,
                y: 0,
                width: 1,
                height: KeystrokeChartLayout.chartHeight
            )).fill()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
            NSAttributedString(
                string: bucket.start.formatted(.dateTime.hour().minute().second()),
                attributes: attributes
            ).draw(at: alignedPoint(NSPoint(x: placement.barStart + 3, y: 6)))
        }

        let hasAmbient = bucket.ambient != nil
        let ambientX = hasAmbient ? placement.barStart + 0.5 : placement.barStart + 3
        if let ambient = bucket.ambient {
            let fraction: CGFloat = if let baseline = ambientBaselineDB {
                CGFloat(AmbientNoisePolicy.displayLevel(
                    ambientDB: ambient,
                    baselineDB: baseline
                ) / 100)
            } else { 0.25 }
            drawBar(x: ambientX, fraction: fraction, color: NSColor.systemGray.withAlphaComponent(0.5))
        }

        let typingX = hasAmbient ? placement.barStart + 5.5 : placement.barStart + 3
        let typingColor = bucket.typingScore >= loudScore ? NSColor.systemRed : NSColor.systemBlue
        drawBar(
            x: typingX,
            fraction: CGFloat(min(1, max(0, bucket.typingScore / 100))),
            color: typingColor
        )
    }

    private func drawBar(x: CGFloat, fraction: CGFloat, color: NSColor) {
        let height = min(
            KeystrokeChartLayout.barAreaHeight,
            max(3, KeystrokeChartLayout.chartHeight * fraction)
        )
        color.setFill()
        NSBezierPath(
            roundedRect: alignedRect(NSRect(
                x: x,
                y: KeystrokeChartLayout.chartHeight - height,
                width: KeystrokeChartLayout.barWidth,
                height: height
            )),
            xRadius: 1,
            yRadius: 1
        ).fill()
    }

    private func alignedRect(_ rect: NSRect) -> NSRect {
        backingAlignedRect(
            rect,
            options: [.alignMinXNearest, .alignWidthNearest, .alignMinYNearest, .alignHeightNearest]
        )
    }

    private func alignedPoint(_ point: NSPoint) -> NSPoint {
        alignedRect(NSRect(
            origin: point,
            size: NSSize(width: 1, height: 1)
        )).origin
    }
}

private struct HistoryCalendar: View {
    @Binding var selection: Date
    let latestDate: Date
    let onSelection: () -> Void
    @State private var displayedMonth: Date
    private let calendar = Calendar.current

    init(selection: Binding<Date>, latestDate: Date, onSelection: @escaping () -> Void) {
        _selection = selection
        self.latestDate = latestDate
        self.onSelection = onSelection
        _displayedMonth = State(initialValue: Calendar.current.dateInterval(of: .month, for: selection.wrappedValue)!.start)
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button { moveMonth(-1) } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("前月")
                Spacer()
                Text(displayedMonth.formatted(.dateTime.year().month())).font(.headline)
                Spacer()
                Button { moveMonth(1) } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("翌月")
                    .disabled(calendar.isDate(displayedMonth, equalTo: Date(), toGranularity: .month))
            }
            .buttonStyle(.borderless)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 7), spacing: 3) {
                ForEach(0..<7) { index in
                    Text(calendar.veryShortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + index) % 7])
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(0..<leadingDays, id: \.self) { _ in
                    Color.clear.frame(height: 28)
                }
                ForEach(1...dayCount, id: \.self) { day in
                    dayButton(day)
                }
            }
        }
        .padding(12)
        .frame(width: 252)
        .background(popoverSurface)
    }

    private var leadingDays: Int {
        (calendar.component(.weekday, from: displayedMonth) - calendar.firstWeekday + 7) % 7
    }

    private var dayCount: Int {
        calendar.range(of: .day, in: .month, for: displayedMonth)?.count ?? 30
    }

    private func moveMonth(_ amount: Int) {
        if let date = calendar.date(byAdding: .month, value: amount, to: displayedMonth) {
            displayedMonth = date
        }
    }

    private func dayButton(_ day: Int) -> some View {
        let date = calendar.date(byAdding: .day, value: day - 1, to: displayedMonth)!
        let selected = calendar.isDate(date, inSameDayAs: selection)
        let today = calendar.isDateInToday(date)
        let enabled = date <= calendar.startOfDay(for: latestDate)
        return Button {
            selection = date
            onSelection()
        } label: {
            Text("\(day)")
                .font(.callout.monospacedDigit())
                .frame(maxWidth: .infinity, minHeight: 28)
                .foregroundStyle(selected ? Color.white : (today ? Color.black : (enabled ? Color.primary : Color.secondary)))
                .background(selected ? Color.blue : (today ? Color.white : Color.clear), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(date.formatted(.dateTime.year().month().day()))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private var popoverSurface: some View {
    Color(nsColor: .windowBackgroundColor)
        .overlay(Color.primary.opacity(0.04))
}

private struct GraphStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 25, 50, 75, 100])
            }
            .frame(height: 220)
    }
}

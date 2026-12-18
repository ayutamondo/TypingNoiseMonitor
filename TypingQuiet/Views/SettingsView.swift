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
                    Text("周囲の音が大きいため計測を一時停止中です。環境音が安定すると自動で再開します。")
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
                        loudScore: model.alertConfiguration.loudScore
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

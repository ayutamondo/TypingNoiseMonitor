import AppKit
import SwiftUI

struct KeystrokeChart: View {
    let samples: [TypingSample]
    let loudScore: Double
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
            legend("環境音", .gray)
                .help("打鍵直前の環境音。−62〜−12 dBFSを0〜100に換算。赤線は打鍵の判定用です。")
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
            loudScore: loudScore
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
    private(set) var contentWidth: CGFloat = 1

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    private var cacheGeneration: Int?

    func update(dataChanged: Bool, loudScore: Double) {
        let styleChanged = self.loudScore != loudScore
        guard dataChanged || styleChanged else { return }
        self.loudScore = loudScore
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
            let fraction = CGFloat(AmbientNoisePolicy.displayLevel(ambientDB: ambient) / 100)
            drawBar(x: ambientX, fraction: fraction, color: NSColor.systemGray.withAlphaComponent(0.82))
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

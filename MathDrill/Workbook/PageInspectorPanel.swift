import SwiftUI
import SwiftData
import PencilKit

enum InspectorTab: String, CaseIterable, Identifiable {
    case grading
    case hint

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grading: return "채점"
        case .hint: return "힌트"
        }
    }
}

/// Review mode: the one problem being re-solved.
struct ReviewTarget: Equatable {
    let numberLabel: String
    let problemKey: String
}

/// What the panel asks of the workbook screen.
struct PageInspectorActions {
    /// Starts (or retries) grading the page — or only the review target in review mode.
    var grade: () -> Void
    /// Zooms the canvas to the box and blinks it.
    var focus: (NormalizedRect) -> Void
    var close: () -> Void
    /// The ink as it is right now (saved first) and the canonical page size it lives in.
    var currentInk: () -> (drawing: PKDrawing, pageSize: CGSize)
    /// v1.1: opens a variant test (AI twin problem) for this problem; nil hides the button.
    var openVariant: ((PageProblemResult) -> Void)? = nil
}

/// Side panel (landscape) / bottom drawer (portrait) of the workbook: [채점 | 힌트].
/// Holds exactly one `KaTeXView` (selected problem's detail, or the hint text).
struct PageInspectorPanel: View {
    let book: StudyBook
    let work: PageWork?
    let pageIndex: Int
    let reviewTarget: ReviewTarget?
    @Binding var tab: InspectorTab
    @Binding var focusedResultID: UUID?
    @Binding var isCollapsed: Bool
    /// Portrait drawer: can collapse to its header.
    let isCompact: Bool
    let actions: PageInspectorActions

    @Environment(\.modelContext) private var modelContext

    @State private var mathHeight: CGFloat = 40
    @State private var dismissedOffsetPages: Set<Int> = []

    @State private var hintTargetMode: HintTargetMode = .recent
    @State private var chipNumber: String?
    @State private var typedNumber = ""
    /// The number "방금 쓴 곳" resolved to (locally or by the model); later levels reuse it.
    @State private var recentNumber: String?
    @State private var requestingLevel: Int?
    @State private var hintError: String?

    private var center: PageGradingCenter { PageGradingCenter.shared }

    var body: some View {
        // Progressive saves bump `revision`; reading it here refreshes the list while ③ is still running.
        let _ = center.revision
        VStack(spacing: 0) {
            header
            if !isCollapsed {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        switch tab {
                        case .grading: gradingTab
                        case .hint: hintTab
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background(Color(.systemBackground))
        .onAppear(perform: prepareHintTarget)
        .onChange(of: pageIndex) { _, _ in
            recentNumber = nil
            chipNumber = nil
            hintError = nil
            prepareHintTarget()
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Picker("패널", selection: $tab) {
                ForEach(InspectorTab.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 200)
            .onChange(of: tab) { _, _ in
                if isCollapsed { isCollapsed = false }
            }

            if let work, center.isGrading(pageKey: work.pageKey) {
                ProgressView()
                    .controlSize(.small)
            }
            Spacer()
            if isCompact {
                Button {
                    isCollapsed.toggle()
                } label: {
                    Image(systemName: isCollapsed ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(.borderless)
            }
            Button(action: actions.close) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Grading tab

    private var displayedGrading: PageGrading? {
        guard let work else { return nil }
        if let reviewTarget {
            return work.latestReviewGrading(problemKey: reviewTarget.problemKey)
        }
        return work.latestPageGrading
    }

    private var isGradingNow: Bool {
        guard let work else { return false }
        return center.isGrading(pageKey: work.pageKey)
    }

    @ViewBuilder
    private var gradingTab: some View {
        if let work, let stage = center.stage(for: work.pageKey) {
            HStack(spacing: 8) {
                ProgressView()
                Text(stage.label)
                    .font(.callout)
            }
        }
        if let work, let failure = center.failure(for: work.pageKey) {
            Banner(tint: .red, systemImage: "exclamationmark.triangle.fill") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("채점 실패: \(failure)")
                        .font(.callout)
                    HStack {
                        Button("다시 시도", action: actions.grade)
                            .buttonStyle(.borderedProminent)
                        Button("닫기") { center.dismissFailure(pageKey: work.pageKey) }
                            .buttonStyle(.bordered)
                    }
                }
            }
        }

        if let grading = displayedGrading {
            gradingSummary(grading)
            offsetBanner(grading)
            resultList(grading)
        } else if !isGradingNow {
            VStack(alignment: .leading, spacing: 8) {
                Text(reviewTarget.map { "\($0.numberLabel)번을 새로 풀고 채점하세요." } ?? "아직 이 페이지를 채점하지 않았습니다.")
                    .foregroundStyle(.secondary)
                Button(action: actions.grade) {
                    Label(reviewTarget.map { "\($0.numberLabel)번 채점" } ?? "이 페이지 채점", systemImage: "checkmark.seal")
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder
    private func gradingSummary(_ grading: PageGrading) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(grading.summaryText)
                    .font(.headline)
                Spacer()
                if !isGradingNow {
                    Button(action: actions.grade) {
                        Label("다시 채점", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            Text(callsText(grading))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        if grading.isWithoutAnswerKey {
            Banner(tint: .blue, systemImage: "info.circle.fill") {
                Text("정답표 없이 채점했습니다(참고용). 정답표를 넣으면 더 정확해요.")
                    .font(.caption)
            }
        }
        if grading.status == .partial, !isGradingNow {
            Banner(tint: .orange, systemImage: "exclamationmark.circle.fill") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(grading.errorMessage ?? "일부 문항을 분석하지 못했습니다.")
                        .font(.caption)
                    Button("남은 문항 다시 채점", action: actions.grade)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        if grading.status == .failed, !isGradingNow, let message = grading.errorMessage,
           let work, center.failure(for: work.pageKey) == nil {
            Banner(tint: .red, systemImage: "exclamationmark.triangle.fill") {
                Text("지난 채점 실패: \(message)")
                    .font(.caption)
            }
        }
    }

    /// "이번 채점: 추출 1 · 채점 1" — session counts when known, else the models that ran.
    private func callsText(_ grading: PageGrading) -> String {
        let tally = center.tally(for: grading.id)
        var parts: [String] = []
        if tally.total > 0 {
            parts.append("이번 채점 \(tally.text)")
        }
        let models = [grading.extractModel, grading.tutorModel].compactMap { $0?.nilIfEmpty }
        if !models.isEmpty {
            parts.append(models.joined(separator: " → "))
        }
        parts.append(grading.createdAt.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: " · ")
    }

    // MARK: pageOffset suggestion

    private func offsetSuggestion(_ grading: PageGrading) -> (printed: Int, offset: Int)? {
        guard reviewTarget == nil, !dismissedOffsetPages.contains(pageIndex),
              let key = book.answerKey, key.pageOffset == nil,
              key.entries.contains(where: { $0.pageNumber != nil }),
              let raw = grading.printedPage?.precomposedStringWithCompatibilityMapping,
              let range = raw.range(of: #"[0-9]+"#, options: .regularExpression),
              let printed = Int(raw[range]), printed > 0 else { return nil }
        return (printed, pageIndex + 1 - printed)
    }

    @ViewBuilder
    private func offsetBanner(_ grading: PageGrading) -> some View {
        if let suggestion = offsetSuggestion(grading) {
            Banner(tint: .teal, systemImage: "book.pages") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("인쇄 \(suggestion.printed)쪽 = PDF \(pageIndex + 1)쪽 → 오프셋 \(suggestion.offset)로 저장할까요?")
                        .font(.callout)
                    Text("정답표에서 번호가 겹칠 때 쪽 번호로 구분하는 데 씁니다.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("저장") { saveOffset(suggestion.offset) }
                            .buttonStyle(.borderedProminent)
                        Button("무시") { dismissedOffsetPages.insert(pageIndex) }
                            .buttonStyle(.bordered)
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func saveOffset(_ offset: Int) {
        guard var key = book.answerKey else { return }
        key.pageOffset = offset
        book.answerKey = key
        AnswerKeyBinder.rebindAll(book: book)
        try? modelContext.save()
    }

    // MARK: Results

    @ViewBuilder
    private func resultList(_ grading: PageGrading) -> some View {
        let all = grading.results ?? []
        let attempted = grading.attemptedResults
        if attempted.isEmpty {
            Text(isGradingNow ? "문항을 찾는 중…" : "풀이한 문항을 찾지 못했습니다.")
                .foregroundStyle(.secondary)
        }
        VStack(spacing: 6) {
            ForEach(attempted) { result in
                ResultRow(result: result,
                          isSelected: focusedResultID == result.id,
                          isAnalyzing: result.isPending && isGradingNow)
                    .contentShape(Rectangle())
                    .onTapGesture { select(result) }
                if focusedResultID == result.id {
                    resultDetail(result)
                }
            }
        }
        if all.count > attempted.count {
            Text("풀지 않은 문항 \(all.count - attempted.count)개는 채점·복습에서 제외했습니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func select(_ result: PageProblemResult) {
        if focusedResultID == result.id {
            focusedResultID = nil
            return
        }
        focusedResultID = result.id
        if let box = result.focusBox {
            actions.focus(box)
        }
    }

    @ViewBuilder
    private func resultDetail(_ result: PageProblemResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if result.answerKeySuspect {
                Banner(tint: .orange, systemImage: "exclamationmark.triangle.fill") {
                    Text("⚠ 정답표 확인 필요 — 풀이는 맞는 것 같은데 정답표와 다르거나, 정답표가 문제와 맞지 않을 수 있어요. 확인 후 직접 판정해 주세요.")
                        .font(.caption)
                }
            }
            if result.attributionIssue {
                Banner(tint: .orange, systemImage: "questionmark.circle.fill") {
                    Text("필기 귀속 불확실 — 다른 문항의 풀이가 섞였을 수 있어요.")
                        .font(.caption)
                }
            }
            if result.isPending {
                if isGradingNow {
                    Label("분석 중…", systemImage: "hourglass")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Banner(tint: .red, systemImage: "exclamationmark.triangle.fill") {
                        HStack {
                            Text("분석 실패")
                                .font(.callout)
                            Spacer()
                            Button("다시 시도", action: actions.grade)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                if let tier = result.tier {
                    TagLabel(text: tier.label, color: tier == .fast ? .green : .blue)
                }
                if result.userOverrideRaw != nil {
                    TagLabel(text: "직접 판정", color: .purple)
                }
                if result.isOvertime {
                    TagLabel(text: "시간초과", color: .red)
                }
                if result.hintsUsed > 0 {
                    TagLabel(text: "힌트 \(result.hintsUsed)단계", color: .teal)
                }
            }

            KaTeXView(text: detailText(result), height: $mathHeight)
                .frame(height: max(30, mathHeight))
                .padding(.horizontal, 6)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 8))

            verdictButtons(result)
            deepButtons(result)
            variantButton(result)
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    private func detailText(_ result: PageProblemResult) -> String {
        var lines: [String] = []
        let student = result.studentAnswer?.nilIfEmpty ?? "(최종 답 없음)"
        if let official = result.officialAnswer?.nilIfEmpty {
            lines.append("내 답: \(student) · 정답: \(official)")
        } else {
            lines.append("내 답: \(student) · 정답표 없음")
        }
        lines.append("풀이 \(ElapsedTimeBadge.format(result.solveSeconds)) · 멈춤 \(result.stallCount)회")
        func section(_ title: String, _ body: String?) {
            guard let body = body?.nilIfEmpty else { return }
            lines.append("")
            lines.append("■ \(title)")
            lines.append(body)
        }
        section("오류 줄", result.errorLine)
        section("진단", result.diagnosis)
        section("숏컷 해설", result.shortcutSolution)
        section("시간 피드백", result.timeFeedback)
        let tags = result.conceptTags
        if !tags.isEmpty {
            lines.append("")
            lines.append("개념: " + tags.joined(separator: ", "))
        }
        if let deepModel = result.deepModel?.nilIfEmpty {
            lines.append("")
            lines.append("정밀 재진단: \(deepModel)")
        }
        return lines.joined(separator: "\n")
    }

    private func verdictButtons(_ result: PageProblemResult) -> some View {
        HStack(spacing: 6) {
            Button {
                setOverride(.correct, on: result)
            } label: {
                Label("맞았어요", systemImage: result.userOverrideRaw == PageVerdict.correct.rawValue ? "checkmark.circle.fill" : "circle")
            }
            .tint(.green)
            Button {
                setOverride(.wrong, on: result)
            } label: {
                Label("틀렸어요", systemImage: result.userOverrideRaw == PageVerdict.wrong.rawValue ? "xmark.circle.fill" : "xmark.circle")
            }
            .tint(.red)
            Button {
                result.markedUneasy.toggle()
                commitChange(of: result)
            } label: {
                Label("찝찝 △", systemImage: result.markedUneasy ? "triangle.fill" : "triangle")
            }
            .tint(.yellow)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(result.isPending && isGradingNow)
    }

    /// Tapping the active choice again clears it (back to the model's verdict).
    private func setOverride(_ verdict: PageVerdict, on result: PageProblemResult) {
        result.userOverrideRaw = result.userOverrideRaw == verdict.rawValue ? nil : verdict.rawValue
        commitChange(of: result)
    }

    private func commitChange(of result: PageProblemResult) {
        ReviewScheduler.apply(result: result, in: modelContext)
        try? modelContext.save()
        center.didSave()
    }

    /// v1.1: re-test the problem on an AI-made twin (numbers / conditions changed) on blank paper.
    @ViewBuilder
    private func variantButton(_ result: PageProblemResult) -> some View {
        if let openVariant = actions.openVariant, reviewTarget == nil, result.attempted, !result.isPending {
            Button {
                openVariant(result)
            } label: {
                Label("변형 풀기 (숫자·조건 바꾼 쌍둥이)", systemImage: "shuffle")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func deepButtons(_ result: PageProblemResult) -> some View {
        if APIConfiguration.deepModelIfSet() != nil, result.attempted, !(result.isPending && isGradingNow) {
            HStack(spacing: 8) {
                if center.deepInFlight.contains(result.id) {
                    ProgressView()
                        .controlSize(.small)
                    Text("정밀 재진단 중…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        center.deepRegrade(result, book: book, context: modelContext)
                    } label: {
                        Label(result.deepAt == nil ? "Opus 정밀 재진단" : "Opus로 다시", systemImage: "sparkle.magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            if let failure = center.deepFailures[result.id] {
                HStack {
                    Text("정밀 재진단 실패: \(failure)")
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                    Button {
                        center.dismissDeepFailure(result.id)
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    // MARK: - Hint tab

    enum HintTargetMode: String, CaseIterable, Identifiable {
        case recent
        case chip
        case typed

        var id: String { rawValue }

        var title: String {
            switch self {
            case .recent: return "방금 쓴 곳"
            case .chip: return "번호 선택"
            case .typed: return "직접 입력"
            }
        }
    }

    private func prepareHintTarget() {
        if let reviewTarget, chipNumber == nil {
            hintTargetMode = .chip
            chipNumber = reviewTarget.numberLabel
        }
    }

    /// Printed numbers known on this page: the latest grading's problems, earlier hints and the review target.
    private var numberChips: [String] {
        var seen = Set<String>()
        var labels: [String] = []
        func add(_ label: String) {
            let key = AnswerKey.normalizeNumber(label)
            guard !key.isEmpty, seen.insert(key).inserted else { return }
            labels.append(label)
        }
        if let reviewTarget { add(reviewTarget.numberLabel) }
        for result in work?.latestPageGrading?.sortedResults ?? [] {
            add(result.numberLabel)
        }
        for hint in (work?.hints ?? []).sorted(by: { $0.createdAt < $1.createdAt }) {
            add(hint.numberLabel)
        }
        return labels
    }

    private var targetNumber: String? {
        switch hintTargetMode {
        case .recent: return recentNumber
        case .chip: return chipNumber
        case .typed: return typedNumber.nilIfEmpty
        }
    }

    @ViewBuilder
    private var hintTab: some View {
        Picker("대상", selection: $hintTargetMode) {
            ForEach(HintTargetMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .onChange(of: hintTargetMode) { _, _ in hintError = nil }

        switch hintTargetMode {
        case .recent:
            if let recentNumber {
                HStack {
                    Text("대상: \(recentNumber)번 (방금 쓴 곳)")
                        .font(.callout)
                    Spacer()
                    Button("다시 찾기") { self.recentNumber = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            } else {
                Text("최근 3분 동안 쓴 필기(없으면 마지막 15획)가 있는 문항에 힌트를 줍니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .chip:
            if numberChips.isEmpty {
                Text("채점하면 이 페이지의 번호가 여기에 나타납니다. '방금 쓴 곳'이나 '직접 입력'을 쓰세요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(numberChips, id: \.self) { label in
                            Button("\(label)번") { selectChip(label) }
                                .buttonStyle(.bordered)
                                .tint(isSelectedChip(label) ? Color.accentColor : Color.gray)
                                .controlSize(.small)
                        }
                    }
                }
            }
        case .typed:
            TextField("문항 번호 (예: 12, 12(1), 유제3)", text: $typedNumber)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }

        hintLevels

        if let hintError {
            Text(hintError)
                .font(.caption)
                .foregroundStyle(.red)
        }
        Text("정답은 보내지 않습니다. 3단계(슈퍼 힌트)까지 쓰면 맞혀도 복습에 들어갑니다.")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }

    private func isSelectedChip(_ label: String) -> Bool {
        guard let chipNumber else { return false }
        return AnswerKey.normalizeNumber(chipNumber) == AnswerKey.normalizeNumber(label)
    }

    private func selectChip(_ label: String) {
        chipNumber = label
        hintError = nil
        let key = AnswerKey.normalizeNumber(label)
        if let box = work?.latestPageGrading?.results?.first(where: { $0.normalizedNumber == key })?.focusBox {
            actions.focus(box)
        }
    }

    @ViewBuilder
    private var hintLevels: some View {
        let number = targetNumber
        let cached = number.map { PageHintService.cachedHints(work: work, normalizedNumber: AnswerKey.normalizeNumber($0)) } ?? [:]
        let revealed = cached.keys.max() ?? 0

        if !cached.isEmpty {
            let text = cached.keys.sorted().compactMap { level -> String? in
                guard let hint = cached[level] else { return nil }
                return "💡 \(level)단계 · \(PageHintService.title(for: level))\n\(hint.content)"
            }.joined(separator: "\n\n")
            KaTeXView(text: text, height: $mathHeight)
                .frame(height: max(30, mathHeight))
                .padding(.horizontal, 6)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
            if let latest = cached[revealed] {
                Text("\(revealed)단계 · \(latest.model)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            if revealed < PageHintService.maxLevel {
                let next = revealed + 1
                Button {
                    requestHint(level: next, deep: false)
                } label: {
                    HStack {
                        if requestingLevel == next { ProgressView().controlSize(.small) }
                        Text("💡 \(next)단계 · \(PageHintService.title(for: next)) 받기")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(requestingLevel != nil || work == nil)
            }
            if revealed > 0 {
                HStack(spacing: 8) {
                    Button("다시 받기") { requestHint(level: revealed, deep: false) }
                    if APIConfiguration.deepModelIfSet() != nil {
                        Button("Opus로 다시") { requestHint(level: revealed, deep: true) }
                    }
                    if requestingLevel == revealed {
                        ProgressView().controlSize(.small)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(requestingLevel != nil)
            }
        }
    }

    private func requestHint(level: Int, deep: Bool) {
        guard let work, requestingLevel == nil else { return }
        hintError = nil
        let ink = actions.currentInk()
        var label = targetNumber
        var box: NormalizedRect?

        if hintTargetMode == .recent && label == nil {
            guard let recent = PageHintService.recentWritingBox(drawing: ink.drawing, pageSize: ink.pageSize) else {
                hintError = PageHintService.HintError.noRecentInk.localizedDescription
                return
            }
            box = recent
            label = PageHintService.localNumber(for: recent, in: work.latestPageGrading)?.numberLabel
        } else if let label {
            let key = AnswerKey.normalizeNumber(label)
            box = work.latestPageGrading?.results?.first(where: { $0.normalizedNumber == key })?.focusBox
        }
        guard label != nil || box != nil else {
            hintError = PageHintService.HintError.unknownNumber.localizedDescription
            return
        }

        let modelOverride = deep ? APIConfiguration.deepModelIfSet() : nil
        let mode = hintTargetMode
        requestingLevel = level
        Task {
            do {
                let hint = try await PageHintService.requestHint(level: level,
                                                                 numberLabel: label,
                                                                 targetBox: box,
                                                                 book: book,
                                                                 work: work,
                                                                 drawing: ink.drawing,
                                                                 context: modelContext,
                                                                 modelOverride: modelOverride)
                switch mode {
                case .recent: recentNumber = hint.numberLabel
                case .chip: chipNumber = hint.numberLabel
                case .typed: break
                }
            } catch {
                hintError = error.localizedDescription
            }
            requestingLevel = nil
        }
    }
}

// MARK: - Pieces

private struct ResultRow: View {
    let result: PageProblemResult
    let isSelected: Bool
    let isAnalyzing: Bool

    var body: some View {
        let verdict = result.displayVerdict
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .stroke((verdict ?? .pending).tint, lineWidth: 2)
                    .frame(width: 30, height: 30)
                if isAnalyzing {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Text((verdict ?? .pending).mark)
                        .font(.headline.weight(.heavy))
                        .foregroundStyle((verdict ?? .pending).tint)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("\(result.numberLabel)번")
                    .font(.body.weight(.semibold))
                Text(subtitle(verdict))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if result.answerKeySuspect {
                Text("⚠")
            }
            if result.markedUneasy {
                TagLabel(text: "찝찝", color: .yellow)
            }
            Text(ElapsedTimeBadge.format(result.solveSeconds))
                .font(.caption.monospacedDigit())
                .foregroundStyle(result.isOvertime ? Color.red : Color.secondary)
        }
        .padding(8)
        .background(isSelected ? Color.accentColor.opacity(0.12) : Color(.secondarySystemBackground).opacity(0.6),
                    in: RoundedRectangle(cornerRadius: 10))
    }

    private func subtitle(_ verdict: PageVerdict?) -> String {
        if isAnalyzing { return "분석 중…" }
        if result.isPending { return "분석 실패 · 다시 시도" }
        let answer = result.studentAnswer?.nilIfEmpty.map { "답 \($0)" } ?? "최종 답 없음"
        return "\(verdict?.label ?? "") · \(answer)"
    }
}

private struct Banner<Content: View>: View {
    let tint: Color
    let systemImage: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            content()
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}

import SwiftUI
import SwiftData

struct StudySettingsSection: View {
    @AppStorage(PrefKey.overtimeDefaultMinutes) private var overtimeDefaultMinutes = 3
    @AppStorage(PrefKey.overtimeMultiStepMinutes) private var overtimeMultiStepMinutes = 8
    @AppStorage(PrefKey.sendOCRTextOnly) private var sendOCRTextOnly = false
    @AppStorage(PrefKey.excludeHighlighterInGrading) private var excludeHighlighterInGrading = true
    @AppStorage(PrefKey.excludeRedInkInGrading) private var excludeRedInkInGrading = false
    @AppStorage(PrefKey.showTimer) private var showTimer = true
    @AppStorage(PrefKey.fastGradeWithOCRModel) private var fastGradeWithOCRModel = true

    var body: some View {
        Section {
            Stepper("시간초과 기준(기본·객관식): \(overtimeDefaultMinutes)분",
                    value: $overtimeDefaultMinutes, in: 1...60)
            Stepper("시간초과 기준(서술형): \(overtimeMultiStepMinutes)분",
                    value: $overtimeMultiStepMinutes, in: 1...90)
            Toggle("힌트·채점 때 OCR 텍스트만 전송", isOn: $sendOCRTextOnly)
            Toggle("채점 이미지에서 형광펜 제외", isOn: $excludeHighlighterInGrading)
            Toggle("채점 이미지에서 빨간펜 제외 (스스로 채점한 표시)", isOn: $excludeRedInkInGrading)
            Toggle("빠른 채점 (OCR 모델 1차)", isOn: $fastGradeWithOCRModel)
            Toggle("풀이 중 타이머 표시", isOn: $showTimer)
        } header: {
            Text("풀이 기본값")
        } footer: {
            Text("""
            OCR 텍스트만 전송을 켜도 OCR 텍스트가 없거나 그림이 있는 문제는 이미지를 보냅니다.
            빠른 채점: 빠른 정답표가 연결된 비서술형 문제는 OCR 모델이 필기에서 최종 답만 읽고(정답은 보내지 않음) 앱이 직접 비교합니다. \
            확실히 같을 때만 바로 정답 처리하고, 다르거나 애매하거나 찝찝 △·시간초과면 튜터 모델이 채점합니다. \
            빠른 정답은 풀이 과정을 검사하지 않습니다.
            """)
        }
    }
}

struct CanvasSettingsSection: View {
    @AppStorage(PrefKey.canvasInputMode) private var inputModeRaw = CanvasInputMode.auto.rawValue
    @AppStorage(PrefKey.canvasShowDiagnostics) private var showDiagnostics = false

    var body: some View {
        Section {
            Picker("입력 모드", selection: $inputModeRaw) {
                ForEach(CanvasInputMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode.rawValue)
                }
            }
            Toggle("필기 진단 HUD", isOn: $showDiagnostics)
        } header: {
            Text("필기")
        } footer: {
            Text("""
            자동: 문제집을 열 때마다 손가락·펜 모두 필기로 시작하고, Apple Pencil 터치가 감지되면 그때부터 손가락은 스크롤만 합니다. \
            서드파티 펜(손가락으로 인식됨)도 막히지 않습니다. 문제집 화면 툴바의 입력 모드 칩으로 그 자리에서 바꿀 수 있습니다.
            필기 진단 HUD: 캔버스 왼쪽 위에 실제로 들어온 터치 종류, 필기 정책, 줌 배율, 획 수를 보여 줍니다. 필기가 안 될 때 원인을 찾는 용도입니다.
            """)
        }
    }
}

struct BreakSettingsSection: View {
    @AppStorage(PrefKey.breakEnabled) private var breakEnabled = false
    @AppStorage(PrefKey.breakInterval) private var breakInterval = 5
    @AppStorage(PrefKey.breakMinutes) private var breakMinutes = 5
    @AppStorage(PrefKey.breakForceLock) private var breakForceLock = false
    @AppStorage(PrefKey.breakReportCount) private var breakReportCount = 5

    var body: some View {
        Section {
            Toggle("휴식 컨트롤러 사용", isOn: $breakEnabled)
            Group {
                Stepper("\(breakInterval)페이지마다", value: $breakInterval, in: 1...50)
                Stepper("휴식 \(breakMinutes)분", value: $breakMinutes, in: 1...30)
                Toggle("강제 잠금 (3초 길게 눌러 비상 해제)", isOn: $breakForceLock)
                Stepper("휴식 화면 리포트: 최대 \(breakReportCount)페이지", value: $breakReportCount, in: 1...20)
            }
            .disabled(!breakEnabled)
        } header: {
            Text("휴식 컨트롤러")
        } footer: {
            Text("""
            한 페이지에서 새 획 20개 이상 + 필기 1분 이상(또는 채점)을 하고 다른 페이지로 넘어가면 1장으로 셉니다. \
            같은 페이지는 한 번의 휴식 주기 안에서 한 번만 셉니다. 남은 휴식 시간은 앱을 닫아도 유지됩니다.
            """)
        }
    }
}

struct UsageSettingsSection: View {
    @State private var monthKey = TokenUsageLog.monthKey(for: Date())

    private var recentMonthKeys: [String] {
        let calendar = Calendar.current
        return (0..<6).compactMap { offset in
            calendar.date(byAdding: .month, value: -offset, to: Date()).map { TokenUsageLog.monthKey(for: $0) }
        }
    }

    var body: some View {
        Section("토큰 사용량") {
            Picker("월", selection: $monthKey) {
                ForEach(recentMonthKeys, id: \.self) { key in
                    Text(key).tag(key)
                }
            }
            MonthlyUsageRows(monthKey: monthKey)
                .id(monthKey)
        }
    }
}

private struct MonthlyUsageRows: View {
    @Query private var logs: [TokenUsageLog]

    init(monthKey: String) {
        let key = monthKey
        _logs = Query(filter: #Predicate<TokenUsageLog> { log in log.monthKey == key },
                      sort: \TokenUsageLog.createdAt,
                      order: .reverse)
    }

    private struct PurposeTotal: Identifiable {
        let purpose: APICallPurpose
        let calls: Int
        let tokens: Int
        var id: String { purpose.rawValue }
    }

    private var purposeTotals: [PurposeTotal] {
        APICallPurpose.allCases.compactMap { purpose in
            let matching = logs.filter { $0.purposeRaw == purpose.rawValue }
            guard !matching.isEmpty else { return nil }
            let tokens = matching.reduce(0) { $0 + $1.totalTokens }
            return PurposeTotal(purpose: purpose, calls: matching.count, tokens: tokens)
        }
    }

    var body: some View {
        let promptTotal = logs.reduce(0) { $0 + $1.promptTokens }
        let completionTotal = logs.reduce(0) { $0 + $1.completionTokens }
        LabeledContent("호출", value: "\(logs.count)회")
        LabeledContent("입력 토큰", value: promptTotal.formatted())
        LabeledContent("출력 토큰", value: completionTotal.formatted())
        ForEach(purposeTotals) { total in
            LabeledContent(total.purpose.label, value: "\(total.calls)회 · \(total.tokens.formatted()) 토큰")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

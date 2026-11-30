import SwiftUI
import SwiftData

/// Full-screen break. With the hard lock on, resuming stays disabled until the timer ends;
/// a 3-second long press is the emergency exit.
struct BreakOverlayView: View {
    let controller: BreakController

    @Environment(\.modelContext) private var modelContext
    @AppStorage(PrefKey.breakForceLock) private var hardLock = false
    @State private var report: BreakReport?
    @State private var pageReport: PageBreakReport?
    @State private var isPressingEmergency = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = controller.remainingSeconds(now: context.date)
            let isLocked = hardLock && remaining > 0
            VStack(spacing: 28) {
                Spacer()
                Image(systemName: "cup.and.saucer.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.teal)
                Text(remaining > 0 ? "휴식 시간" : "휴식 끝")
                    .font(.largeTitle.bold())
                Text(ElapsedTimeBadge.format(remaining))
                    .font(.system(size: 72, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(remaining > 0 ? Color.primary : Color.green)
                Text("눈을 쉬고, 물 한 잔 마시고, 어깨를 펴 보세요.")
                    .foregroundStyle(.secondary)

                if let pageReport {
                    pageReportCard(pageReport)
                } else if let report {
                    reportCard(report)
                }

                Button {
                    controller.endBreak()
                } label: {
                    Label(remaining > 0 ? "휴식 건너뛰고 다시 시작" : "다시 시작",
                          systemImage: isLocked ? "lock.fill" : "play.fill")
                        .frame(minWidth: 220)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isLocked)

                if isLocked {
                    emergencyUnlock
                }
                Spacer()
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(.systemBackground))
        .interactiveDismissDisabled(true)
        .task(id: GradingCenter.shared.completedCount) {
            pageReport = PageBreakReport.make(pageIDs: controller.reportPageIDs, context: modelContext)
            report = BreakReport.make(attemptIDs: controller.reportAttemptIDs, context: modelContext)
        }
    }

    private func pageReportCard(_ report: PageBreakReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("방금 \(report.pageCount)장")
                .font(.headline)
            LabeledContent("문항", value: report.verdictText)
            LabeledContent("필기", value: ElapsedTimeBadge.format(report.writingSeconds))
            if let title = report.longestTitle {
                LabeledContent("가장 오래 걸린 곳", value: "\(title) · \(ElapsedTimeBadge.format(report.longestSeconds))")
            }
        }
        .padding(16)
        .frame(maxWidth: 420)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func reportCard(_ report: BreakReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("직전 \(report.attemptCount)문제")
                .font(.headline)
            LabeledContent("정답률", value: report.accuracyText)
            LabeledContent("평균 시간", value: ElapsedTimeBadge.format(report.averageSeconds))
            if let title = report.longestTitle {
                LabeledContent("가장 오래 걸린 문제", value: "\(title) · \(ElapsedTimeBadge.format(report.longestSeconds))")
            }
        }
        .padding(16)
        .frame(maxWidth: 420)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var emergencyUnlock: some View {
        VStack(spacing: 8) {
            Text(isPressingEmergency ? "계속 누르고 있으세요…" : "비상 해제: 3초 길게 누르기")
                .font(.callout.bold())
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(isPressingEmergency ? Color.red.opacity(0.25) : Color.red.opacity(0.1), in: Capsule())
                .foregroundStyle(.red)
                .onLongPressGesture(minimumDuration: 3, perform: {
                    controller.endBreak()
                }, onPressingChanged: { pressing in
                    isPressingEmergency = pressing
                })
            Text("앱 밖으로 나가는 것까지 막으려면 설정 › 손쉬운 사용 › 사용법 유도(Guided Access)를 켜고 측면 버튼을 세 번 누르세요.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
        }
    }
}

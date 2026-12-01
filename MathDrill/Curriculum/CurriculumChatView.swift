import SwiftUI
import SwiftData
import PhotosUI
import UIKit

/// The 커리 coach chat (pushed from the curriculum tab): talk through the schedule, attach a timetable photo, and
/// apply the coach's `<plan_update>` proposals to the exam plan with one tap. Math only.
struct CurriculumChatView: View {
    let plan: ExamPlan

    @Environment(\.modelContext) private var modelContext
    @State private var draft = ""
    @State private var attachments: [Attachment] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var isPickerPresented = false
    @State private var isLoadingPhotos = false
    @State private var useDeep = false
    @State private var isConfirmingReset = false
    @State private var alertMessage: String?
    @FocusState private var isInputFocused: Bool

    private var service: CurriculumChatService { CurriculumChatService.shared }
    private var planner: CurriculumService { CurriculumService.shared }

    struct Attachment: Identifiable {
        let id = UUID()
        let jpeg: Data
        let thumbnail: UIImage
    }

    private static let quickPrompts = [
        "시간표 사진으로 매일 플랜 짜줘",
        "오늘 시간 줄여서 큐 조정",
        "허니팟 위주로 남은 일정 재편"
    ]

    private var messages: [ChatEntry] { service.messages(for: plan.id) }

    private var isSendingHere: Bool { service.sendingPlanID == plan.id }

    private var canSend: Bool {
        !service.isSending && !isLoadingPhotos
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    private var currentState: ExamPlanState {
        ExamPlanState(examDate: plan.examDate,
                      dailyBudgetMinutes: plan.dailyBudgetMinutes,
                      scheduleNotes: plan.scheduleNotes,
                      dailySchedule: plan.dailySchedule,
                      latestPlan: plan.latestPlan)
    }

    var body: some View {
        let entries = messages
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if entries.isEmpty {
                        introCard
                    }
                    ForEach(entries) { entry in
                        bubble(entry, isLast: entry.id == entries.last?.id)
                            .id(entry.id)
                    }
                    if isSendingHere {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("코치가 텔레메트리를 보고 답하는 중…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .id("typing")
                    }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: entries.count) { _, _ in
                if let lastID = entries.last?.id {
                    withAnimation { proxy.scrollTo(lastID, anchor: .bottom) }
                }
            }
            .onChange(of: isSendingHere) { _, sending in
                if sending { withAnimation { proxy.scrollTo("typing", anchor: .bottom) } }
            }
        }
        .safeAreaInset(edge: .bottom) { inputBar }
        .navigationTitle("수학 코치")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .photosPicker(isPresented: $isPickerPresented,
                      selection: $pickerItems,
                      maxSelectionCount: CurriculumChatService.maxImages,
                      matching: .images)
        .onChange(of: pickerItems) { _, items in loadPicked(items) }
        .onAppear { service.loadIfNeeded(plan.id) }
        .confirmationDialog("대화를 지울까요?", isPresented: $isConfirmingReset, titleVisibility: .visible) {
            Button("대화 초기화", role: .destructive) { service.reset(planID: plan.id) }
            Button("취소", role: .cancel) {}
        } message: {
            Text("대화 기록과 첨부 사진이 지워집니다. 이미 적용한 플랜·일정은 그대로입니다.")
        }
        .alert("알림", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if CurriculumChatService.hasDeepModel {
                Button {
                    useDeep.toggle()
                } label: {
                    Text(useDeep ? "Opus" : "Sonnet")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background((useDeep ? Color.purple : Color.accentColor).opacity(0.18), in: Capsule())
                }
                .accessibilityLabel(useDeep ? "정밀 모델 사용 중" : "튜터 모델 사용 중")
            }
            Button {
                isConfirmingReset = true
            } label: {
                Label("대화 초기화", systemImage: "trash")
            }
            .disabled(entriesAreEmpty || isSendingHere)
        }
    }

    private var entriesAreEmpty: Bool { messages.isEmpty }

    // MARK: - Intro

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(plan.title) · \(plan.dDayLabel)")
                .font(.headline)
            Text("시험 시간표 사진을 올리거나 일정을 말해 주세요. 코치가 MathDrill 기록(풀이 시간·채점·힌트·복습)을 보고 날짜별 수학 플랜을 짜고, [이 플랜 적용]으로 커리 탭에 바로 넣습니다. 다른 과목 공부는 짜지 않고, 그 과목 시험날엔 수학 시간만 줄입니다.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if !CurriculumChatService.isConfigured {
                Text("설정에서 API 주소·키와 튜터 모델을 입력해야 코치를 쓸 수 있습니다.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.quickPrompts, id: \.self) { prompt in
                        Button(prompt) { useQuickPrompt(prompt) }
                            .buttonStyle(.bordered)
                            .font(.callout)
                    }
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func useQuickPrompt(_ prompt: String) {
        draft = prompt
        if prompt.contains("사진") && attachments.isEmpty {
            isPickerPresented = true
        } else {
            isInputFocused = true
        }
    }

    // MARK: - Bubbles

    @ViewBuilder
    private func bubble(_ entry: ChatEntry, isLast: Bool) -> some View {
        switch entry.role {
        case .user:
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 6) {
                    if !entry.imagePaths.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(entry.imagePaths, id: \.self) { path in
                                ChatPhotoThumbnail(relativePath: path)
                            }
                        }
                    }
                    Text(entry.text)
                        .padding(10)
                        .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                        .textSelection(.enabled)
                }
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                Text(Self.rendered(entry.text))
                    .foregroundStyle(entry.isError ? Color.red : Color.primary)
                    .textSelection(.enabled)
                if let proposal = entry.proposal {
                    proposalCard(proposal, entry: entry)
                }
                if let error = entry.proposalError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if isLast && !isSendingHere {
                    retryButtons(entry)
                }
                if let model = entry.model {
                    Text(model)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    @ViewBuilder
    private func retryButtons(_ entry: ChatEntry) -> some View {
        if entry.isError {
            Button {
                retry(instruction: nil)
            } label: {
                Label("다시 시도", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
        } else if entry.truncated {
            Button {
                retry(instruction: CurriculumChatService.shorterInstruction)
            } label: {
                Label("짧게 다시", systemImage: "scissors")
            }
            .buttonStyle(.bordered)
        } else if entry.proposalError != nil {
            Button {
                retry(instruction: CurriculumChatService.formatInstruction)
            } label: {
                Label("형식 맞춰 다시", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
        }
    }

    private func proposalCard(_ proposal: PlanProposal, entry: ChatEntry) -> some View {
        let lines = PlanProposalSummary.lines(proposal, current: currentState)
        let isApplied = entry.appliedAtEpoch != nil
        return VStack(alignment: .leading, spacing: 6) {
            Label("플랜 변경 제안", systemImage: "calendar.badge.clock")
                .font(.subheadline.bold())
            ForEach(lines, id: \.self) { line in
                Text("• " + line)
                    .font(.callout)
            }
            if !proposal.notes.isEmpty {
                Text(proposal.notes.joined(separator: "\n"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let applied = entry.appliedAt {
                Label("적용됨 ✓ \(applied.formatted(.dateTime.month().day().hour().minute()))", systemImage: "checkmark.seal.fill")
                    .font(.callout.bold())
                    .foregroundStyle(.green)
            } else {
                Button {
                    if let error = service.apply(messageID: entry.id, plan: plan, context: modelContext) {
                        alertMessage = error
                    }
                } label: {
                    Label("이 플랜 적용", systemImage: "checkmark.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isApplied || planner.isPlanning || service.isSending)
                if planner.isPlanning {
                    Text("커리 재계산 중에는 적용할 수 없습니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    /// Inline markdown (bold, lists as text); falls back to plain text.
    private static func rendered(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    // MARK: - Input

    private var inputBar: some View {
        VStack(spacing: 6) {
            if !attachments.isEmpty || isLoadingPhotos {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { attachment in
                            ZStack(alignment: .topTrailing) {
                                Image(uiImage: attachment.thumbnail)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                Button {
                                    attachments.removeAll { $0.id == attachment.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, .black.opacity(0.6))
                                }
                                .offset(x: 6, y: -6)
                            }
                        }
                        if isLoadingPhotos {
                            ProgressView()
                                .frame(width: 56, height: 56)
                        }
                    }
                    .padding(.top, 6)
                    .padding(.horizontal, 4)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    isPickerPresented = true
                } label: {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.title3)
                }
                .disabled(attachments.count >= CurriculumChatService.maxImages || isLoadingPhotos)
                .accessibilityLabel("사진 첨부")

                TextField("일정이나 질문을 적어 주세요", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.roundedBorder)
                    .focused($isInputFocused)

                Button {
                    send()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title)
                }
                .disabled(!canSend || !CurriculumChatService.isConfigured)
                .accessibilityLabel("보내기")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - Actions

    private func send() {
        let text = draft
        let images = attachments.map(\.jpeg)
        draft = ""
        attachments = []
        isInputFocused = false
        let target = plan
        let deep = useDeep
        Task {
            await service.send(text: text, images: images, useDeep: deep, plan: target, context: modelContext)
        }
    }

    private func retry(instruction: String?) {
        let target = plan
        let deep = useDeep
        Task {
            await service.retry(plan: target, useDeep: deep, instruction: instruction, context: modelContext)
        }
    }

    private func loadPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        pickerItems = []
        let room = CurriculumChatService.maxImages - attachments.count
        guard room > 0 else { return }
        isLoadingPhotos = true
        Task {
            defer { isLoadingPhotos = false }
            var failures = 0
            for item in items.prefix(room) {
                guard let data = try? await item.loadTransferable(type: Data.self) else {
                    failures += 1
                    continue
                }
                let prepared = await Task.detached(priority: .userInitiated) { () -> Attachment? in
                    guard let image = UIImage(data: data),
                          let jpeg = ImageEncoder.jpegData(image) else { return nil }
                    let thumbnail = ImageEncoder.flattened(image, maxLongSide: 160)
                    return Attachment(jpeg: jpeg, thumbnail: thumbnail)
                }.value
                if let prepared {
                    attachments.append(prepared)
                } else {
                    failures += 1
                }
            }
            if failures > 0 {
                alertMessage = "사진 \(failures)장을 불러오지 못했습니다."
            }
        }
    }
}

/// A stored chat photo, decoded off the main thread.
private struct ChatPhotoThumbnail: View {
    let relativePath: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color(.tertiarySystemFill)
            }
        }
        .frame(width: 72, height: 72)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: relativePath) {
            image = await ProblemImageLoader.load(relativePath: relativePath, maxLongSide: 240)
        }
    }
}

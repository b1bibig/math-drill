import SwiftUI
import SwiftData
import PDFKit

/// Full-screen entry for photo recon: a new shelf book, or more pages at the end of an existing recon book.
struct ReconFlowView: View {
    /// nil = make a new book.
    let appendBook: StudyBook?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var session: ReconSession?

    var body: some View {
        NavigationStack {
            Group {
                if let session {
                    ReconReviewView(session: session, appendBook: appendBook) { dismiss() }
                } else {
                    ReconSourcePickerView(target: target,
                                          appendTitle: appendBook?.title,
                                          onStart: start,
                                          onResume: resume)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { close() }
                }
            }
        }
        .onDisappear { session?.cancel() }
    }

    private var target: ReconTarget {
        appendBook.map { .append(bookID: $0.id) } ?? .newBook
    }

    private func start(_ job: ReconJob) {
        let session = ReconSession(job: job, context: modelContext)
        self.session = session
        session.runPending()
    }

    /// Resumed jobs open in review without calling anything; remaining pages run only after a confirm there.
    private func resume(_ job: ReconJob) {
        session = ReconSession(job: job, context: modelContext)
    }

    private func close() {
        session?.cancel()
        dismiss()
    }
}

/// The finished A4 PDF, checked page by page before it goes on the shelf.
struct ReconPDFPreviewSheet: View {
    let pdf: Data
    let pageCount: Int
    let appendBook: StudyBook?
    let onRegister: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ReconPlanning.defaultTitle(for: Date())
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                    .padding(16)
                Divider()
                ReconPDFKitView(data: pdf)
            }
            .navigationTitle("PDF 확인 (\(pageCount)쪽)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("돌아가기") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(appendBook == nil ? "서재에 등록" : "이어붙이기") { register() }
                    }
                }
            }
            .alert("등록 실패", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("확인", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .interactiveDismissDisabled(isSaving)
    }

    @ViewBuilder
    private var header: some View {
        if let appendBook {
            Text("‘\(appendBook.title)’ 끝(\(appendBook.pageCount + 1)쪽부터)에 \(pageCount)쪽을 이어붙입니다. 기존 쪽의 필기·채점 기록은 그대로 유지됩니다.")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("책 제목").font(.headline)
                TextField("제목", text: $title)
                    .textFieldStyle(.roundedBorder)
                Text("쪽 나눔이 이상하면 돌아가서 HTML을 고친 뒤 다시 만드세요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func register() {
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await onRegister(title)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct ReconPDFKitView: UIViewRepresentable {
    let data: Data

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .secondarySystemBackground
        view.document = PDFDocument(data: data)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

import SwiftUI
import SwiftData

enum ProblemDisplayMode: String, CaseIterable {
    case original
    case whitened
    case ocr

    var label: String {
        switch self {
        case .original: return "원본"
        case .whitened: return "미백"
        case .ocr: return "OCR"
        }
    }
}

/// Top half of the solve screen: the cropped problem with original / whitened / OCR(KaTeX) views.
struct ProblemPaneView: View {
    let problem: ProblemItem
    @Binding var mode: ProblemDisplayMode

    @Environment(\.modelContext) private var modelContext
    @State private var original: UIImage?
    @State private var whitened: UIImage?
    @State private var isTranscribing = false
    @State private var errorMessage: String?
    @State private var katexHeight: CGFloat = 120

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.white)
        .task(id: problem.imageRelativePath) {
            original = await ProblemImageLoader.load(relativePath: problem.imageRelativePath)
            whitened = nil
            if mode == .whitened { await loadWhitened() }
        }
        .task(id: mode) {
            if mode == .whitened { await loadWhitened() }
        }
        .alert("OCR 실패", isPresented: errorBinding) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(problem.displayTitle)
                .font(.headline)
            if problem.isMultiStep {
                TagLabel(text: "서술형", color: .purple)
            }
            Spacer()
            Picker("보기", selection: $mode) {
                ForEach(ProblemDisplayMode.allCases, id: \.self) { item in
                    Text(item.label).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 240)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground))
    }

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .original:
            imageContent(original)
        case .whitened:
            imageContent(whitened ?? original)
        case .ocr:
            ocrContent
        }
    }

    @ViewBuilder
    private func imageContent(_ image: UIImage?) -> some View {
        if let image {
            ZoomableImageView(image: image)
        } else {
            ProgressView()
        }
    }

    @ViewBuilder
    private var ocrContent: some View {
        if let latex = problem.latexMarkdown, !latex.isEmpty {
            ScrollView {
                KaTeXView(text: latex, height: $katexHeight)
                    .frame(height: katexHeight)
                    .padding(12)
            }
        } else {
            VStack(spacing: 12) {
                Text("이 문항에는 OCR 텍스트가 없습니다.")
                    .foregroundStyle(.secondary)
                Button {
                    transcribe()
                } label: {
                    if isTranscribing {
                        ProgressView()
                    } else {
                        Label("OCR 실행", systemImage: "text.viewfinder")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isTranscribing || original == nil)
            }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func loadWhitened() async {
        guard whitened == nil, let source = original else { return }
        let key = "problem-" + problem.id.uuidString
        whitened = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            FlatFieldWhitener.whitenedCached(source, cacheKey: key)
        }.value
    }

    private func transcribe() {
        guard let image = original else { return }
        isTranscribing = true
        Task {
            defer { isTranscribing = false }
            do {
                let client = try OpenAIClient.fromSettings()
                let model = try APIConfiguration.requireOCRModel()
                let result = try await ProblemTranscriber.transcribe(problem: image, client: client, model: model)
                UsageRecorder.record(result, purpose: .ocr, in: modelContext)
                problem.latexMarkdown = ProblemTranscriber.cleaned(result.text)
                try? modelContext.save()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

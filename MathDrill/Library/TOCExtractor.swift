import SwiftUI
import SwiftData

/// Reads a book's table of contents from 1-3 photographed/printed TOC pages with the OCR model (Haiku Vision).
/// The result is only a draft: the student checks it in `TOCEditorView` before anything is saved.
@MainActor
enum TOCExtractor {
    static let maxPages = 3
    static let imageLongSide: CGFloat = 1600
    static let jpegQuality: CGFloat = 0.7
    static let maxTokens = 4000

    enum ExtractError: LocalizedError {
        case pageRender
        case truncated
        case empty

        var errorDescription: String? {
            switch self {
            case .pageRender: return "목차 페이지를 렌더링하지 못했습니다."
            case .truncated: return "응답이 잘렸습니다. 목차 페이지를 나눠서(한 번에 1~2장) 다시 시도하세요."
            case .empty: return "목차를 찾지 못했습니다. 목차 페이지를 맞게 골랐는지 확인하세요."
            }
        }
    }

    static let systemPrompt = """
    You read 1-3 page images showing the table of contents (목차) of a Korean math workbook.
    Return ONLY one JSON object, no code fences:
    {"units":[{"chapter":"","title":"","printed_page":12}]}
    - One entry per smallest unit that has its own printed page number (중단원 or 소단원), in book order across all
      images (first image first).
    - chapter: the enclosing larger unit (대단원) as printed, "" if none. title: the unit name as printed, without
      numbering dots, leader dots or the page number.
    - printed_page: the page number printed next to that unit, as an integer.
    - Leave out front and back matter (머리말, 구성과 특징, 차례, 정답과 해설, 빠른 정답) and anything without a page number.
    - Never invent units or page numbers. If an image is not a table of contents, contribute nothing for it.
    """

    /// Sends the chosen pages (PDF page indexes) and returns a draft TOC whose PDF pages use `pageOffset`
    /// (the existing TOC's, else the answer key's) when one is known.
    static func extract(book: StudyBook, pageIndexes: [Int], context: ModelContext) async throws -> BookTOC {
        let model = try APIConfiguration.requireOCRModel()
        let client = try OpenAIClient.fromSettings()
        var parts: [ChatContentPart] = []
        for (order, index) in pageIndexes.prefix(maxPages).enumerated() {
            guard let image = await PageImageStore.shared.image(pdfRelativePath: book.pdfRelativePath,
                                                                cacheKey: book.id.uuidString,
                                                                pageIndex: index,
                                                                longSide: imageLongSide,
                                                                whitened: book.whitenByDefault),
                  let jpeg = ImageEncoder.jpegData(image, maxLongSide: imageLongSide, quality: jpegQuality) else {
                throw ExtractError.pageRender
            }
            parts.append(.text("[목차 이미지 \(order + 1)]"))
            parts.append(.jpeg(jpeg))
        }
        parts.append(.text("이 목차의 단원과 인쇄된 쪽 번호를 JSON으로만 답하세요."))

        let result = try await client.chat(model: model,
                                           messages: [.system(systemPrompt), .user(parts)],
                                           maxTokens: maxTokens)
        UsageRecorder.record(result, purpose: .tocExtract, in: context)
        guard !result.wasTruncated else { throw ExtractError.truncated }
        let reply = try LenientJSON.decode(RawTOCReply.self, from: result.text)
        return makeDraft(from: reply.units, book: book)
    }

    static func makeDraft(from raw: [RawTOCUnit], book: StudyBook) -> BookTOC {
        let offset = book.toc?.pageOffset ?? book.answerKey?.pageOffset
        let last = max(0, book.pageCount - 1)
        var units: [TOCUnit] = []
        for item in raw {
            guard let title = item.title, let printed = item.printedPage, printed > 0 else { continue }
            let pdfPage = printed + (offset ?? 0)
            let unit = TOCUnit(chapter: item.chapter,
                               title: title,
                               printedStart: printed,
                               startIndex: min(max(0, pdfPage - 1), last))
            units.append(unit)
        }
        return BookTOC(pageOffset: offset, units: units)
    }
}

struct RawTOCReply: Decodable {
    let units: [RawTOCUnit]

    private enum CodingKeys: String, CodingKey { case units }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        units = (try? container.decodeIfPresent([RawTOCUnit].self, forKey: .units)) ?? []
    }
}

struct RawTOCUnit: Decodable {
    let chapter: String?
    let title: String?
    let printedPage: Int?

    private enum CodingKeys: String, CodingKey {
        case chapter, title
        case printedPage = "printed_page"
        case page
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        chapter = LenientField.string(container, .chapter)
        title = LenientField.string(container, .title)
        printedPage = LenientField.int(container, .printedPage) ?? LenientField.int(container, .page)
    }
}

/// Thumbnail grid: pick up to three TOC pages, then extract.
struct TOCPagePickerView: View {
    let book: StudyBook
    let onExtracted: (BookTOC) -> Void

    @Environment(\.modelContext) private var modelContext
    @State private var selected: [Int] = []
    @State private var shownCount = 24
    @State private var isExtracting = false
    @State private var errorMessage: String?

    private let columns = [GridItem(.adaptive(minimum: 110, maximum: 150), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("목차가 인쇄된 페이지를 최대 \(TOCExtractor.maxPages)장 순서대로 고르세요. OCR 모델이 단원명과 인쇄 쪽 번호를 읽고, 저장 전에 직접 고칠 수 있습니다.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(0..<min(shownCount, book.pageCount), id: \.self) { index in
                        thumbnail(index)
                    }
                }
                if shownCount < book.pageCount {
                    Button("페이지 더 보기") {
                        shownCount = min(book.pageCount, shownCount + 24)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(16)
        }
        .navigationTitle("목차 페이지 선택")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isExtracting {
                    ProgressView()
                } else {
                    Button("추출 (\(selected.count))") { extract() }
                        .disabled(selected.isEmpty)
                }
            }
        }
        .alert("목차 추출 실패", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func thumbnail(_ index: Int) -> some View {
        let order = selected.firstIndex(of: index)
        return Button {
            toggle(index)
        } label: {
            VStack(spacing: 4) {
                PageThumbnail(book: book, pageIndex: index)
                    .overlay(alignment: .topTrailing) {
                        if let order {
                            Text("\(order + 1)")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(Color.accentColor, in: Circle())
                                .padding(4)
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(order == nil ? Color.clear : Color.accentColor, lineWidth: 3)
                    }
                Text("p.\(index + 1)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .disabled(isExtracting)
    }

    private func toggle(_ index: Int) {
        if let position = selected.firstIndex(of: index) {
            selected.remove(at: position)
        } else if selected.count < TOCExtractor.maxPages {
            selected.append(index)
        }
    }

    private func extract() {
        let pages = selected
        isExtracting = true
        Task {
            defer { isExtracting = false }
            do {
                let draft = try await TOCExtractor.extract(book: book, pageIndexes: pages, context: modelContext)
                guard !draft.units.isEmpty else { throw TOCExtractor.ExtractError.empty }
                onExtracted(draft)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// One page thumbnail (shared cache with the library covers).
struct PageThumbnail: View {
    let book: StudyBook
    let pageIndex: Int
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(.secondarySystemBackground))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .padding(3)
            } else {
                ProgressView()
            }
        }
        .aspectRatio(0.72, contentMode: .fit)
        .task(id: pageIndex) {
            image = await PageImageStore.shared.image(pdfRelativePath: book.pdfRelativePath,
                                                      cacheKey: book.id.uuidString,
                                                      pageIndex: pageIndex,
                                                      longSide: PageImageStore.thumbnailLongSide,
                                                      whitened: false)
        }
    }
}

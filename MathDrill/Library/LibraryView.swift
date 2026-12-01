import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import VisionKit

struct LibraryView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StudyBook.createdAt, order: .reverse) private var books: [StudyBook]

    @State private var isImporterPresented = false
    @State private var isScannerPresented = false
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var bookPendingDeletion: StudyBook?
    @State private var bookForSettings: StudyBook?
    @State private var isReconPresented = false
    @State private var bookForReconAppend: StudyBook?

    private let columns = [GridItem(.adaptive(minimum: 180, maximum: 240), spacing: 20)]

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("서재")
                .toolbar { toolbarContent }
                .navigationDestination(for: StudyBook.self) { book in
                    PDFWorkbookView(book: book)
                }
        }
        .fileImporter(isPresented: $isImporterPresented,
                      allowedContentTypes: [.pdf],
                      allowsMultipleSelection: true) { result in
            handleImport(result)
        }
        .fullScreenCover(isPresented: $isScannerPresented) {
            DocumentScanner { outcome in
                isScannerPresented = false
                handleScan(outcome)
            }
            .ignoresSafeArea()
        }
        .sheet(item: $bookForSettings) { book in
            BookSettingsSheet(book: book)
        }
        .fullScreenCover(isPresented: $isReconPresented) {
            ReconFlowView(appendBook: nil)
        }
        .fullScreenCover(item: $bookForReconAppend) { book in
            ReconFlowView(appendBook: book)
        }
        .alert("오류", isPresented: errorBinding) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .confirmationDialog("이 책을 삭제할까요?",
                            isPresented: deletionBinding,
                            titleVisibility: .visible) {
            Button("삭제", role: .destructive) { deletePendingBook() }
            Button("취소", role: .cancel) { bookPendingDeletion = nil }
        } message: {
            Text("PDF, 페이지 필기, 잘라낸 문제, 풀이·채점·복습·변형 테스트 기록이 모두 삭제되고 시험 범위에서도 빠집니다.")
        }
    }

    @ViewBuilder
    private var content: some View {
        if books.isEmpty {
            ContentUnavailableView("책이 없습니다",
                                   systemImage: "books.vertical",
                                   description: Text("파일 앱에서 PDF를 가져오거나, 문서를 스캔하거나, 문제집 사진을 AI로 조판하세요."))
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 24) {
                    ForEach(books) { book in
                        NavigationLink(value: book) {
                            BookCardView(book: book)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                bookForSettings = book
                            } label: {
                                Label("책 설정 (역할·목차·목표 시간)", systemImage: "slider.horizontal.3")
                            }
                            if ReconPlanning.canAppend(to: book.sourceKind) {
                                Button {
                                    bookForReconAppend = book
                                } label: {
                                    Label("사진 AI 조판으로 쪽 이어붙이기", systemImage: "text.badge.plus")
                                }
                            }
                            Button(role: .destructive) {
                                bookPendingDeletion = book
                            } label: {
                                Label("삭제", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(24)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if isWorking {
                ProgressView()
            }
            Button {
                isReconPresented = true
            } label: {
                Label("사진 AI 조판", systemImage: "wand.and.stars")
            }
            .disabled(isWorking)

            Button {
                isScannerPresented = true
            } label: {
                Label("스캔", systemImage: "doc.viewfinder")
            }
            .disabled(!VNDocumentCameraViewController.isSupported || isWorking)

            Button {
                isImporterPresented = true
            } label: {
                Label("PDF 가져오기", systemImage: "square.and.arrow.down")
            }
            .disabled(isWorking)
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private var deletionBinding: Binding<Bool> {
        Binding(get: { bookPendingDeletion != nil }, set: { if !$0 { bookPendingDeletion = nil } })
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let urls):
            var failures: [String] = []
            for url in urls {
                do {
                    let imported = try PDFImporter.importPDF(from: url)
                    insertBook(imported, kind: .importedPDF)
                } catch {
                    failures.append(error.localizedDescription)
                }
            }
            if !failures.isEmpty {
                errorMessage = failures.joined(separator: "\n")
            }
        }
    }

    private func handleScan(_ outcome: DocumentScanner.Outcome) {
        switch outcome {
        case .cancelled:
            return
        case .failed(let message):
            errorMessage = message
        case .finished(let images):
            isWorking = true
            Task {
                let result = await Task.detached(priority: .userInitiated) { () -> Result<PDFImporter.Imported, Error> in
                    Result { try PDFImporter.makePDF(from: images) }
                }.value
                isWorking = false
                switch result {
                case .success(let imported):
                    insertBook(imported, kind: .scannedPDF)
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func insertBook(_ imported: PDFImporter.Imported, kind: BookSourceKind) {
        let book = StudyBook(title: imported.title,
                             sourceKind: kind,
                             pdfRelativePath: imported.relativePath,
                             pageCount: imported.pageCount)
        modelContext.insert(book)
        try? modelContext.save()
    }

    private func deletePendingBook() {
        guard let book = bookPendingDeletion else { return }
        bookPendingDeletion = nil
        BookFileCleaner.deleteFiles(of: book)
        // Page-based review items have no relationship to the book, so cascade misses them.
        let bookID: UUID? = book.id
        let reviews = FetchDescriptor<ReviewItem>(predicate: #Predicate<ReviewItem> { item in item.bookID == bookID })
        for item in (try? modelContext.fetch(reviews)) ?? [] where item.problem == nil {
            FileStore.delete(item.reviewDrawingRelativePath)
            modelContext.delete(item)
        }
        // v1.1 records reference the book by id only (no relationship), so no cascade reaches them either.
        VariantStore.deleteAll(bookID: book.id, in: modelContext)
        ExamPlanStore.removeBook(book.id, in: modelContext)
        let pdfPath = book.pdfRelativePath
        modelContext.delete(book)
        try? modelContext.save()
        ExamAnalysisService.refreshPlanSummary(context: modelContext)
        try? modelContext.save()
        Task { await PageImageStore.shared.forget(pdfRelativePath: pdfPath) }
    }
}

enum BookFileCleaner {
    static func deleteFiles(of book: StudyBook) {
        for problem in book.problems {
            deleteFiles(of: problem)
        }
        for page in book.pages ?? [] {
            for grading in page.gradings ?? [] {
                FileStore.delete(grading.snapshotDrawingRelativePath)
            }
            for hint in page.hints ?? [] {
                FileStore.delete(hint.drawingSnapshotRelativePath)
            }
        }
        FileStore.delete(PageWork.drawingFolder(bookID: book.id))
        FileStore.delete(book.pdfRelativePath)
    }

    static func deleteFiles(of problem: ProblemItem) {
        FileStore.delete(problem.imageRelativePath)
        FileStore.delete(problem.drawingRelativePath)
        for attempt in problem.attempts {
            FileStore.delete(attempt.drawingSnapshotRelativePath)
        }
        for hint in problem.hints {
            FileStore.delete(hint.drawingSnapshotRelativePath)
        }
    }
}

private struct BookCardView: View {
    let book: StudyBook
    @State private var cover: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(.secondarySystemBackground))
                if let cover {
                    Image(uiImage: cover)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .padding(6)
                } else {
                    Image(systemName: "doc.richtext")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
            }
            .aspectRatio(0.72, contentMode: .fit)

            Text(book.title)
                .font(.headline)
                .lineLimit(2)
            HStack(spacing: 6) {
                if book.sourceKind == .reconstructedPDF {
                    TagLabel(text: "AI 조판", color: .purple)
                }
                if let role = book.role {
                    TagLabel(text: role.label, color: role.tint)
                } else {
                    TagLabel(text: "역할 미지정", color: .secondary)
                }
                if let toc = book.toc, !toc.units.isEmpty {
                    TagLabel(text: "목차 \(toc.units.count)", color: .teal)
                }
                if let target = book.targetSecondsPerProblem {
                    TagLabel(text: "⏱ \(ElapsedTimeBadge.format(target))", color: .indigo)
                }
            }
            Text("\(book.pageCount)쪽 · 푼 쪽 \(book.pageIndexesWithInk.count) · 최근 p.\(book.lastPageIndex + 1)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task(id: book.id) {
            cover = await PageImageStore.shared.image(pdfRelativePath: book.pdfRelativePath,
                                                      cacheKey: book.id.uuidString,
                                                      pageIndex: 0,
                                                      longSide: PageImageStore.thumbnailLongSide,
                                                      whitened: false)
        }
    }
}

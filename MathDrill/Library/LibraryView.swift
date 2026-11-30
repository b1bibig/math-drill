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

    private let columns = [GridItem(.adaptive(minimum: 180, maximum: 240), spacing: 20)]

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("서재")
                .toolbar { toolbarContent }
                .navigationDestination(for: StudyBook.self) { book in
                    BookDetailView(book: book)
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
            Text("PDF, 잘라낸 문제, 필기, 풀이 기록이 모두 삭제됩니다.")
        }
    }

    @ViewBuilder
    private var content: some View {
        if books.isEmpty {
            ContentUnavailableView("책이 없습니다",
                                   systemImage: "books.vertical",
                                   description: Text("파일 앱에서 PDF를 가져오거나 문서를 스캔하세요."))
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 24) {
                    ForEach(books) { book in
                        NavigationLink(value: book) {
                            BookCardView(book: book)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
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
        let pdfPath = book.pdfRelativePath
        modelContext.delete(book)
        try? modelContext.save()
        Task { await PageImageStore.shared.forget(pdfRelativePath: pdfPath) }
    }
}

enum BookFileCleaner {
    static func deleteFiles(of book: StudyBook) {
        for problem in book.problems {
            deleteFiles(of: problem)
        }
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
            Text("\(book.pageCount)쪽 · 문제 \(book.problems.count)개")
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

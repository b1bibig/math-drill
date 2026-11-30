import SwiftUI
import SwiftData

struct BookDetailView: View {
    @Bindable var book: StudyBook

    enum Tab: String, CaseIterable {
        case pages
        case problems

        var label: String {
            switch self {
            case .pages: return "페이지"
            case .problems: return "문제"
            }
        }
    }

    @State private var tab: Tab = .pages
    @State private var isBatchSheetPresented = false

    var body: some View {
        Group {
            switch tab {
            case .pages:
                PageGridView(book: book)
            case .problems:
                ProblemListView(book: book)
            }
        }
        .navigationTitle(book.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("보기", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { item in
                        Text(item.label).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isBatchSheetPresented = true
                } label: {
                    Label("범위 일괄 분할", systemImage: "rectangle.split.3x1")
                }
            }
        }
        .navigationDestination(for: PageRoute.self) { route in
            PageDetailView(book: book, initialPageIndex: route.pageIndex)
        }
        .navigationDestination(for: SolveRoute.self) { route in
            SolveView(problems: book.sortedProblems, startProblemID: route.problemID)
        }
        .sheet(isPresented: $isBatchSheetPresented) {
            BatchSegmentationSheet(book: book)
        }
        .onAppear { book.lastOpenedAt = Date() }
    }
}

struct PageRoute: Hashable {
    let pageIndex: Int
}

struct SolveRoute: Hashable {
    let problemID: UUID
}

private struct PageGridView: View {
    let book: StudyBook

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 16)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(0..<book.pageCount, id: \.self) { index in
                    NavigationLink(value: PageRoute(pageIndex: index)) {
                        PageThumbnailCell(book: book, pageIndex: index)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
        }
    }
}

private struct PageThumbnailCell: View {
    let book: StudyBook
    let pageIndex: Int
    @State private var image: UIImage?

    private var pageProblems: [ProblemItem] {
        book.problems(onPage: pageIndex)
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                thumbnail
                badge
            }
            Text("\(pageIndex + 1)쪽")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task(id: pageIndex) {
            image = await PageImageStore.shared.image(pdfRelativePath: book.pdfRelativePath,
                                                      cacheKey: book.id.uuidString,
                                                      pageIndex: pageIndex,
                                                      longSide: PageImageStore.thumbnailLongSide,
                                                      whitened: false)
        }
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .shadow(radius: 1)
        } else {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(.secondarySystemBackground))
                .aspectRatio(0.72, contentMode: .fit)
                .overlay(ProgressView())
        }
    }

    @ViewBuilder
    private var badge: some View {
        let problems = pageProblems
        if !problems.isEmpty {
            let needsReview = problems.contains { !$0.isReviewed }
            Text(needsReview ? "검수 \(problems.count)" : "\(problems.count)")
                .font(.caption2.bold())
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(needsReview ? Color.orange : Color.accentColor, in: Capsule())
                .foregroundStyle(.white)
                .padding(4)
        }
    }
}

private struct ProblemListView: View {
    let book: StudyBook

    var body: some View {
        let problems = book.sortedProblems
        if problems.isEmpty {
            ContentUnavailableView("잘라낸 문제가 없습니다",
                                   systemImage: "scissors",
                                   description: Text("페이지를 열어 드래그로 자르거나 AI 분할을 사용하세요."))
        } else {
            List(problems) { problem in
                NavigationLink(value: SolveRoute(problemID: problem.id)) {
                    ProblemRowView(problem: problem)
                }
            }
            .listStyle(.plain)
        }
    }
}

private struct ProblemRowView: View {
    let problem: ProblemItem
    @State private var image: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Color(.secondarySystemBackground)
                }
            }
            .frame(width: 120, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 4))

            VStack(alignment: .leading, spacing: 4) {
                Text(problem.displayTitle).font(.headline)
                HStack(spacing: 6) {
                    if problem.isMultiStep { TagLabel(text: "서술형", color: .purple) }
                    if !problem.isReviewed { TagLabel(text: "검수 필요", color: .orange) }
                    if problem.isUneasy { TagLabel(text: "찝찝 △", color: .yellow) }
                    if !problem.attempts.isEmpty { TagLabel(text: "시도 \(problem.attempts.count)", color: .gray) }
                }
            }
        }
        .task(id: problem.imageRelativePath) {
            image = await ProblemImageLoader.load(relativePath: problem.imageRelativePath, maxLongSide: 360)
        }
    }
}

struct TagLabel: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}

enum ProblemImageLoader {
    /// Decodes (and optionally downsizes) a stored crop off the main thread.
    static func load(relativePath: String, maxLongSide: CGFloat? = nil) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = FileStore.read(relativePath), let image = UIImage(data: data) else { return nil }
            guard let maxLongSide else { return image }
            return ImageEncoder.flattened(image, maxLongSide: maxLongSide)
        }.value
    }
}

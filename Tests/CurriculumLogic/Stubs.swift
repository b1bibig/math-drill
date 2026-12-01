// Minimal stand-ins so the model + curriculum logic compiles on Linux (no SwiftData / UIKit / PencilKit there).
import Foundation

struct Predicate<T> { init(_ body: (T) -> Bool) {} }
enum SortOrder { case forward, reverse }
struct SortDescriptor<T> { init<V>(_ keyPath: KeyPath<T, V>, order: SortOrder = .forward) {} }
struct FetchDescriptor<T> {
    var fetchLimit: Int?
    init(predicate: Predicate<T>? = nil, sortBy: [SortDescriptor<T>] = []) {}
}
final class ModelContext {
    func fetch<T>(_ descriptor: FetchDescriptor<T>) throws -> [T] { [] }
    func insert<T>(_ model: T) {}
    func delete<T>(_ model: T) {}
    func save() throws {}
}
enum KeychainStore { static func loadAPIKey() -> String? { nil } }
enum ElapsedTimeBadge { static func format(_ seconds: Double) -> String { "" } }
enum PageHintService { static let maxLevel = 3 }
extension ProblemItem { var isDeleted: Bool { false } }
extension ReviewReason { var label: String { rawValue } }
enum ImageEncoder { static func dataURL(forJPEG data: Data) -> String { "" } }

final class UIImage { func jpegData(compressionQuality: CGFloat) -> Data? { nil }; func draw(in rect: CGRect) {} }
extension ImageEncoder { static func jpegData(_ image: UIImage, maxLongSide: CGFloat = 1500, quality: CGFloat = 0.7) -> Data? { nil } }
actor PageImageStore { static let shared = PageImageStore(); func image(pdfRelativePath: String, cacheKey: String, pageIndex: Int, longSide: CGFloat, whitened: Bool) -> UIImage? { nil } }
struct PKStroke {}
struct PKDrawing { var strokes: [PKStroke] = []; var bounds: CGRect { .zero }; init() {}; func image(from rect: CGRect, scale: CGFloat) -> UIImage { UIImage() } }
struct InkFilter { static func fromSettings(cutoff: Date? = nil) -> InkFilter { InkFilter() } }
struct PageComposite { func pageJPEG(longSide: CGFloat = 2000, highlight: NormalizedRect? = nil) -> Data? { nil }; func cropJPEG(_ box: NormalizedRect, longSide: CGFloat = 1200) -> Data? { nil } }
enum PageCompositeRenderer {
    static func pageRender(book: StudyBook, pageIndex: Int) async -> UIImage? { nil }
    static func make(page: UIImage, drawing: PKDrawing, filter: InkFilter) -> PageComposite { PageComposite() }
    static func prepareInk(_ d: PKDrawing, filter: InkFilter) -> PKDrawing { d }
}
struct StrokeInterval {}
enum StrokeTimeline {
    struct Summary { var writingSeconds = 0.0; var stallSeconds = 0.0; var stallCount = 0; var firstStrokeAt: Date? }
    static func interval(of s: PKStroke) -> StrokeInterval { StrokeInterval() }
    static func summarize(_ i: [StrokeInterval], pauses: [DateInterval]) -> Summary { Summary() }
}
final class UIColor { static let white = UIColor(); func setFill() {} }
final class UIGraphicsImageRendererFormat { var scale: CGFloat = 1; var opaque = false }
final class UIGraphicsImageRendererContext { func fill(_ r: CGRect) {} }
final class UIGraphicsImageRenderer { init(size: CGSize, format: UIGraphicsImageRendererFormat) {}; func image(actions: (UIGraphicsImageRendererContext) -> Void) -> UIImage { UIImage() } }
enum UIUserInterfaceStyle { case light }
final class UITraitCollection { init(userInterfaceStyle: UIUserInterfaceStyle) {}; func performAsCurrent(_ b: () -> Void) { b() } }

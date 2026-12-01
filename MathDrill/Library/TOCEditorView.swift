import SwiftUI

/// Edits a draft table of contents before it is saved to `StudyBook.tocJSON`.
/// The student sees PDF page numbers as the app shows them (p.1 = first PDF page); a unit ends where the next
/// one starts, so only start pages are edited.
struct TOCEditorView: View {
    let pageCount: Int
    @Binding var draft: BookTOC
    let onSave: () -> Void

    private var issues: [String] {
        draft.issues(pageCount: pageCount)
    }

    private var resolved: [ResolvedTOCUnit] {
        draft.resolved(pageCount: pageCount)
    }

    var body: some View {
        Form {
            offsetSection
            unitsSection
            if !issues.isEmpty {
                Section("저장 전에 고칠 것") {
                    ForEach(issues, id: \.self) { issue in
                        Label(issue, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .navigationTitle("목차 편집")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("저장") { onSave() }
                    .disabled(!issues.isEmpty)
            }
            ToolbarItem(placement: .primaryAction) {
                EditButton()
            }
        }
    }

    // MARK: - Offset

    private var offsetSection: some View {
        Section {
            Toggle("인쇄 쪽과 PDF 쪽 차이 알고 있음", isOn: Binding(
                get: { draft.pageOffset != nil },
                set: { draft.pageOffset = $0 ? (draft.pageOffset ?? 0) : nil }
            ))
            if let offset = draft.pageOffset {
                Stepper("PDF 쪽 = 인쇄 쪽 \(offset >= 0 ? "+" : "−") \(abs(offset))",
                        value: Binding(get: { offset }, set: { draft.pageOffset = $0 }),
                        in: -50...200)
                Button {
                    applyOffset(offset)
                } label: {
                    Label("인쇄 쪽 번호로 PDF 시작 쪽 다시 계산", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(!draft.units.contains { $0.printedStart != nil })
            }
        } header: {
            Text("쪽 번호 맞추기")
        } footer: {
            Text("""
            표지·머리말 때문에 책에 인쇄된 쪽과 PDF 쪽이 다릅니다. 예: 인쇄 12쪽이 앱에서 p.16이면 +4. \
            빠른 정답표에 이미 맞춰 둔 값이 있으면 그 값으로 시작합니다. 아래 'PDF 시작 쪽'이 실제로 쓰이는 값입니다.
            """)
        }
    }

    private func applyOffset(_ offset: Int) {
        for index in draft.units.indices {
            guard let printed = draft.units[index].printedStart else { continue }
            draft.units[index].startIndex = min(max(0, printed + offset - 1), max(0, pageCount - 1))
        }
    }

    // MARK: - Units

    private var unitsSection: some View {
        Section {
            ForEach($draft.units) { $unit in
                unitRow($unit)
            }
            .onDelete { offsets in
                draft.units.remove(atOffsets: offsets)
            }
            .onMove { source, destination in
                draft.units.move(fromOffsets: source, toOffset: destination)
            }
            Button {
                addUnit()
            } label: {
                Label("단원 추가", systemImage: "plus")
            }
        } header: {
            Text("단원 \(draft.units.count)개 · 책 \(pageCount)쪽")
        } footer: {
            Text("각 단원은 다음 단원의 시작 쪽 바로 앞에서 끝나고, 마지막 단원은 책 끝까지입니다. 시작 쪽은 위에서 아래로 커져야 합니다.")
        }
    }

    private func unitRow(_ unit: Binding<TOCUnit>) -> some View {
        let id = unit.wrappedValue.id
        let range = resolved.first { $0.unit.id == id }?.range
        return VStack(alignment: .leading, spacing: 6) {
            TextField("대단원 (선택)", text: Binding(
                get: { unit.wrappedValue.chapter ?? "" },
                set: { unit.wrappedValue.chapter = $0.isEmpty ? nil : $0 }
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            TextField("단원 이름", text: unit.title)
                .font(.body.weight(.semibold))
            HStack(spacing: 16) {
                HStack(spacing: 4) {
                    Text("인쇄")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("–", text: Binding(
                        get: { unit.wrappedValue.printedStart.map(String.init) ?? "" },
                        set: { unit.wrappedValue.printedStart = LenientField.parseInt($0) }
                    ))
                    .keyboardType(.numberPad)
                    .frame(width: 56)
                    .textFieldStyle(.roundedBorder)
                }
                Stepper(value: Binding(
                    get: { unit.wrappedValue.startIndex + 1 },
                    set: { unit.wrappedValue.startIndex = min(max(0, $0 - 1), max(0, pageCount - 1)) }
                ), in: 1...max(1, pageCount)) {
                    Text("PDF 시작 p.\(unit.wrappedValue.startIndex + 1)")
                        .font(.callout.monospacedDigit())
                }
                if let range {
                    Text("~ p.\(range.upperBound + 1)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func addUnit() {
        let lastStart = draft.units.map(\.startIndex).max() ?? -1
        let start = min(lastStart + 1, max(0, pageCount - 1))
        draft.units.append(TOCUnit(title: "", startIndex: start))
    }
}

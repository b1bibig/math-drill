import SwiftUI
import SwiftData

struct SettingsView: View {
    var body: some View {
        Form {
            APISettingsSection()
            CanvasSettingsSection()
            StudySettingsSection()
            CurriculumSettingsSection()
            BreakSettingsSection()
            UsageSettingsSection()
            Section("저장 위치") {
                Text("PDF·페이지 필기·채점 스냅샷은 파일 앱의 'MathDrill › MathDrillData' 폴더에 보관됩니다.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("설정")
    }
}

private struct APISettingsSection: View {
    @Environment(\.modelContext) private var modelContext

    @AppStorage(PrefKey.baseURL) private var baseURL = ""
    @AppStorage(PrefKey.ocrModel) private var ocrModel = ""
    @AppStorage(PrefKey.tutorModel) private var tutorModel = ""
    @AppStorage(PrefKey.deepModel) private var deepModel = ""

    @State private var apiKeyInput = ""
    @State private var storedKeySuffix: String?
    @State private var isTesting = false
    @State private var testMessage: String?
    @State private var testSucceeded = false

    private var normalized: BaseURLNormalizer.Result? {
        BaseURLNormalizer.normalize(baseURL)
    }

    var body: some View {
        Section {
            TextField("API 주소 (예: https://example.com)", text: $baseURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            endpointPreview

            apiKeyRow

            TextField("OCR 모델 (① 답 추출·정답표 OCR, 예: Haiku)", text: $ocrModel)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("튜터 모델 (③ 채점·힌트, 예: Sonnet)", text: $tutorModel)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("정밀 모델 (선택 · 비우면 사용 안 함)", text: $deepModel)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            connectionTestRow
        } header: {
            Text("API (OpenAI 호환)")
        } footer: {
            Text("""
            API 키는 기기 Keychain에만 저장됩니다. 연결 테스트는 OCR 모델에 max_tokens 64로 짧게 요청합니다.
            정밀 모델(예: Opus급)을 넣으면 채점 패널에 [정밀 재진단], 힌트 탭에 [정밀 모델로 다시] 버튼이 생기고, 누를 때만 1회 호출합니다 \
            (회당 약 100~200원, 응답까지 최대 4분). 페이지 채점 1회는 ① 답 추출 1회(약 1~2원) + 필요한 문항만 ③ 튜터 채점입니다.
            """)
        }
        .onAppear(perform: refreshStoredKey)
    }

    @ViewBuilder
    private var endpointPreview: some View {
        if let normalized {
            Text("요청 주소: \(normalized.chatCompletionsURL.absoluteString)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if normalized.isPlainHTTP {
                Label("http:// 주소는 API 키와 이미지가 암호화되지 않은 채 전송됩니다. 가능하면 https를 쓰세요.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } else if !baseURL.trimmingCharacters(in: .whitespaces).isEmpty {
            Text("주소 형식을 확인하세요.")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private var apiKeyRow: some View {
        HStack {
            SecureField(storedKeySuffix == nil ? "API 키" : "새 API 키로 교체", text: $apiKeyInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if let storedKeySuffix {
                Text("저장됨 …\(storedKeySuffix)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("저장") {
                if KeychainStore.saveAPIKey(apiKeyInput) {
                    apiKeyInput = ""
                    refreshStoredKey()
                }
            }
            .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if storedKeySuffix != nil {
                Button("삭제", role: .destructive) {
                    KeychainStore.deleteAPIKey()
                    refreshStoredKey()
                }
            }
        }
        .buttonStyle(.borderless)
    }

    private var connectionTestRow: some View {
        HStack(spacing: 12) {
            Button {
                runConnectionTest()
            } label: {
                Label("연결 테스트", systemImage: "antenna.radiowaves.left.and.right")
            }
            .disabled(isTesting)
            if isTesting {
                ProgressView()
            }
            if let testMessage {
                Text(testMessage)
                    .font(.caption)
                    .foregroundStyle(testSucceeded ? Color.green : Color.red)
                    .lineLimit(3)
            }
        }
    }

    private func refreshStoredKey() {
        if let key = KeychainStore.loadAPIKey() {
            storedKeySuffix = String(key.suffix(4))
        } else {
            storedKeySuffix = nil
        }
    }

    private func runConnectionTest() {
        isTesting = true
        testMessage = nil
        Task {
            defer { isTesting = false }
            do {
                let client = try OpenAIClient.fromSettings()
                let model = try APIConfiguration.requireOCRModel()
                let result = try await client.chat(model: model,
                                                   messages: [.user([.text("ping")])],
                                                   maxTokens: 64)
                UsageRecorder.record(result, purpose: .connectionTest, in: modelContext)
                testSucceeded = true
                testMessage = "연결 성공 · \(result.model) · \(String(format: "%.1f", result.latencySeconds))초"
            } catch {
                testSucceeded = false
                testMessage = error.localizedDescription
            }
        }
    }
}

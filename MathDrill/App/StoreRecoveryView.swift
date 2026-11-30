import SwiftUI

struct StoreRecoveryView: View {
    let bootstrap: StoreBootstrap
    @State private var isConfirmingReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("데이터베이스를 열 수 없습니다", systemImage: "exclamationmark.triangle.fill")
                .font(.title2.bold())
                .foregroundStyle(.orange)
            Text("앱 업데이트 후 저장 형식이 맞지 않거나 파일이 손상되었을 수 있습니다. PDF·문제 이미지·필기 파일은 그대로 남아 있습니다.")
            ScrollView {
                Text(bootstrap.errorMessage ?? "")
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            .padding(8)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))

            if let message = bootstrap.backupMessage {
                Text(message).font(.callout)
            }

            HStack(spacing: 12) {
                Button("다시 시도") { bootstrap.load() }
                    .buttonStyle(.borderedProminent)
                Button("백업 후 새로 시작", role: .destructive) { isConfirmingReset = true }
                    .buttonStyle(.bordered)
            }
        }
        .padding(32)
        .frame(maxWidth: 640)
        .confirmationDialog(
            "기존 데이터베이스를 Backups 폴더로 옮기고 빈 상태로 시작할까요?",
            isPresented: $isConfirmingReset,
            titleVisibility: .visible
        ) {
            Button("백업 후 새로 시작", role: .destructive) { bootstrap.backupAndReset() }
            Button("취소", role: .cancel) {}
        }
    }
}

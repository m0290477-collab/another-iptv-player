import SwiftUI

/// Katalog yüklemesi başarısız olduğunda üç sekmenin (Canlı/Film/Dizi) boş ekran yerine
/// gösterdiği ortak hata durumu: mesaj + satır içi "Tekrar Dene". Eskiden hata yalnızca
/// Dashboard'daki tek seferlik alert'te görünüyor, OK'a basan kullanıcı çıkışsız boş
/// sekmelerle kalıyordu (tek kurtuluş Ayarlar → Tümünü Yenile'ydi).
struct CatalogLoadErrorView: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.largeTitle)
                .foregroundStyle(Ondo.gold)
            Text(L("catalog.load_failed.title"))
                .font(.headline)
                .foregroundStyle(Ondo.textPrimary)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Ondo.textSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(4)
            OndoPlayButton(title: L("common.try_again"), icon: "arrow.clockwise") {
                onRetry()
            }
            .padding(.top, 4)
        }
        .padding(24)
        .background(Ondo.surface, in: RoundedRectangle(cornerRadius: Ondo.cardRadius, style: .continuous))
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ondoBackground()
    }
}

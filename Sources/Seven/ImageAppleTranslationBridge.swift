import SwiftUI
import Translation

@available(macOS 15, *)
struct ImageAppleTranslationBridge: View {
    let host: ImageAppleTranslationHost

    var body: some View {
        if let batch = host.batch {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityHidden(true)
                .translationTask(
                    source: Locale.Language(identifier: batch.source),
                    target: Locale.Language(identifier: batch.target)
                ) { session in
                    await host.run(batch, using: session)
                }
                .id(batch.id)
        }
    }
}

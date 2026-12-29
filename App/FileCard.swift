import SwiftUI
#if SWIFT_PACKAGE
import ImponoCore
#endif

struct FileCard: View {
    let files: [FilePreview]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(files.indices.prefix(3), id: \.self) { i in
                let file = files[i]
                if files.count == 1 {
                    Text(verbatim: file.name).font(.system(size: 18, weight: .medium))
                        .lineLimit(3).truncationMode(.middle)
                    size(file)
                } else {
                    HStack(spacing: 6) {
                        Text(verbatim: file.name).font(.system(size: 14, weight: .medium))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        size(file)
                    }
                }
            }
            if files.count > 3 { Text(verbatim: "+\(files.count - 3)").font(.caption).opacity(0.75) }
        }
    }

    @ViewBuilder private func size(_ file: FilePreview) -> some View {
        if let label = file.sizeLabel(locale: Message.locale) {
            Text(verbatim: label).font(.system(size: 13)).monospacedDigit()
                .opacity(0.75).fixedSize().environment(\.layoutDirection, .leftToRight)
        }
    }
}

import SwiftUI
import LinkPresentation
import ImageIO
#if SWIFT_PACKAGE
import ImponoCore
#endif

extension Color {
    // Resolve against the hosting window's current appearance, including live changes.
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let n = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(n >> 16) / 255, green: CGFloat((n >> 8) & 255) / 255,
                           blue: CGFloat(n & 255) / 255, alpha: 1)
        })
    }

    static let mintInk = adaptive(0x006953, 0x69edc7)
    static let surface = adaptive(0xf2f5f8, 0x13161d)
    static let quiet = adaptive(0x4d5867, 0xb0bac9)
    static let warningInk = adaptive(0x934609, 0xffae51)
    static let linkInk = adaptive(0x006590, 0x58d5ff)
}

extension Kind {
    var tint: Color {
        switch self {
        case .text: .mintInk
        case .code: .warningInk
        case .link: .linkInk
        case .image: .adaptive(0x6944ab, 0xc5a6ff)
        case .color: .adaptive(0xab2259, 0xff719d)
        case .file: .adaptive(0x775600, 0xffda49)
        }
    }
}

struct Brand: View {
    let recording: Bool
    var size: CGFloat = 22

    static func symbol(recording: Bool) -> String {
        recording ? "clipboard.fill" : "clipboard"
    }

    static func menuIcon(recording: Bool, title: String, frame: Int? = nil) -> NSImage? {
        guard let base = NSImage(systemSymbolName: symbol(recording: recording), accessibilityDescription: title)?
            .withSymbolConfiguration(.preferringMonochrome()) else { return nil }
        base.isTemplate = true
        // Keep the menu slot fixed and leave room for a full-size rotating ring.
        let image = NSImage(size: NSSize(width: 19, height: 19), flipped: false) { rect in
            let scale = min(1, (frame == nil ? 18 : 10) / max(base.size.width, base.size.height))
            let size = CGSize(width: base.size.width * scale, height: base.size.height * scale)
            base.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                 width: size.width, height: size.height))
            guard let frame else { return true }
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let angle = -CGFloat(frame % 12) * .pi / 6
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(2.4)
            context.setLineCap(.round)
            context.addArc(center: center, radius: 8, startAngle: angle, endAngle: angle + .pi * 1.32, clockwise: false)
            context.strokePath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = title
        return image
    }

    var body: some View {
        Image(systemName: Self.symbol(recording: recording))
            .symbolRenderingMode(.monochrome)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(Color.mintInk)
            .accessibilityHidden(true)
    }
}

struct Overlay: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Brand(recording: model.recording).frame(width: 24, height: 26)
                ViewThatFits {
                    HStack(spacing: 9) {
                        Text(tr(.history)).font(.system(size: 17, weight: .semibold))
                        Text("\(model.filtered.count)").font(.caption.monospacedDigit().bold()).foregroundStyle(Color.quiet)
                            .padding(.horizontal, 7).padding(.vertical, 3).background(Color.primary.opacity(0.09), in: Capsule())
                    }
                    Color.clear.frame(width: 0)
                }
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(model.searching ? Color.mintInk : Color.quiet)
                    SearchField(model: model).frame(height: 20)
                    if !model.query.isEmpty {
                        Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    }
                }
                .padding(.horizontal, 10).frame(minWidth: 135, maxWidth: 340).frame(height: 32)
                .background(Color.adaptive(0xffffff, 0x151820), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(model.searching ? Color.mintInk : Color.primary.opacity(0.14)))
                ViewThatFits(in: .horizontal) {
                    filters(compact: false)
                    filters(compact: true)
                }
                Spacer(minLength: 0)
                if model.lockEnabled {
                    Button { model.lock() } label: { Image(systemName: "lock") }.help(tr(.lock))
                }
                Button { model.toggleCapture() } label: {
                    Image(systemName: model.paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(model.paused ? Color.warningInk : Color.primary)
                        .frame(width: 24, height: 28).contentShape(Rectangle())
                }
                .help(tr(model.paused ? .resume : .pause))
                .accessibilityLabel(tr(model.paused ? .resume : .pause))
                Button { model.openSettings() } label: { Image(systemName: "gearshape").font(.system(size: 16)) }
                    .help(tr(.settings))
                Button { model.dismiss() } label: { Image(systemName: "xmark").font(.system(size: 13, weight: .medium)) }
                    .help(tr(.close))
            }
            .padding(.horizontal, 21).frame(height: 62)
            if model.filtered.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: model.rows.isEmpty ? "clipboard" : "magnifyingglass")
                        .font(.system(size: 28)).foregroundStyle(Color.mintInk)
                    Text(model.rows.isEmpty ? tr(.empty) : tr(.noResults)).font(.headline)
                    Text(model.rows.isEmpty ? tr(.emptyTip) : tr(.retry))
                        .foregroundStyle(Color.quiet)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 13) {
                            ForEach(model.filtered) { row in
                                Card(row: row, model: model)
                                    .onTapGesture(count: 2) { select(row); model.paste(false) }
                                    .onTapGesture { select(row) }
                                    .id(row.id)
                            }
                        }.padding(.horizontal, 20).padding(.vertical, 4)
                    }.scrollIndicators(.hidden)
                    .onChange(of: model.selected) { _, id in
                        if let id { withAnimation(.easeOut(duration: 0.12)) { reader.scrollTo(id) } }
                    }
                }
            }
            HStack(spacing: 17) {
                if let issue = model.issue {
                    Button { model.issue = nil } label: {
                        Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(Color.warningInk).lineLimit(1)
                    }
                } else if model.paused {
                    Label(tr(.inactive), systemImage: "pause.circle").foregroundStyle(Color.warningInk)
                } else {
                    hint("← →", model.searching ? tr(.move) : tr(.navigate))
                    hint("esc", model.searching ? tr(.results) : tr(.close))
                }
                Spacer()
                if !CGPreflightPostEventAccess() {
                    Button(tr(.autoPaste)) { model.openSettings() }.foregroundStyle(Color.mintInk)
                }
                hint(model.shortcut(.plain).label, tr(.plain))
                hint(model.shortcut(.paste).label, tr(.paste))
            }
            .font(.system(size: 12)).foregroundStyle(Color.quiet)
            .padding(.horizontal, 22).frame(height: 46)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .background(LinearGradient(colors: [Color.adaptive(0xe5ebf1, 0x1e242d), .surface],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .overlay(alignment: .top) { Divider() }
        .environment(\.locale, Message.locale)
        .environment(\.layoutDirection, Message.rightToLeft ? .rightToLeft : .leftToRight)
    }

    func select(_ row: Summary) {
        model.searching = false
        model.selected = row.id
    }

    func filters(compact: Bool) -> some View {
        HStack(spacing: 5) {
            chip(nil, tr(.all), compact)
            ForEach(Kind.allCases, id: \.self) { kind in
                if kind != .file || model.filter == .file || model.rows.contains(where: { $0.kind == .file }) {
                    chip(kind, kind.filterTitle, compact)
                }
            }
        }.fixedSize()
    }

    func chip(_ kind: Kind?, _ title: String, _ compact: Bool) -> some View {
        let active = model.filter == kind
        return Button {
            model.selectFilter(active ? nil : kind)
        } label: {
            HStack(spacing: 5) {
                if let kind { Image(systemName: kind.icon).foregroundStyle(active ? Color.surface : kind.tint) }
                if !compact || kind == nil { Text(title) }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10).frame(height: 28)
            .foregroundStyle(active ? Color.surface : Color.primary.opacity(0.86))
            .background(active ? Color.mintInk : Color.primary.opacity(0.07), in: Capsule())
        }.fixedSize().help(title).accessibilityLabel(title)
    }

    func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: 6) {
            Text(key).fixedSize().fontWeight(.medium).foregroundStyle(Color.primary.opacity(0.9))
                .padding(.horizontal, 5).frame(height: 20)
                .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
            Text(text).lineLimit(2)
        }.fixedSize(horizontal: false, vertical: true)
    }
}

struct SearchField: NSViewRepresentable {
    @ObservedObject var model: Model
    final class Coordinator: NSObject, NSTextFieldDelegate {
        let model: Model
        init(_ model: Model) { self.model = model }
        @MainActor func controlTextDidBeginEditing(_ notification: Notification) { model.searching = true }
        @MainActor func controlTextDidEndEditing(_ notification: Notification) { model.searching = false }
        @MainActor func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { model.query = field.stringValue }
        }
    }
    final class Field: NSTextField {
        var clicked: () -> Void = {}
        override func mouseDown(with event: NSEvent) { clicked(); super.mouseDown(with: event) }
    }
    func makeCoordinator() -> Coordinator { Coordinator(model) }
    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        field.clicked = { model.searching = true }
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = .labelColor
        field.placeholderString = tr(.searchField)
        field.alignment = Message.rightToLeft ? .right : .left
        field.cell?.usesSingleLineMode = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }
    func updateNSView(_ field: Field, context: Context) {
        if field.stringValue != model.query { field.stringValue = model.query }
        if model.searching && field.currentEditor() == nil {
            field.window?.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
        } else if !model.searching && field.currentEditor() != nil {
            field.window?.makeFirstResponder(field.window)
        }
    }
}

/// Wake only when the displayed unit changes, including the exact 24-hour boundary.
struct ClipClock: TimelineSchedule {
    let copied: Date

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> some Sequence<Date> {
        sequence(first: startDate) { now in
            let age = now.timeIntervalSince(copied)
            guard age < 86400 else { return nil }
            if age < 0 { return copied }
            let step: TimeInterval = age < 60 ? 1 : (age < 3600 ? 60 : 3600)
            return copied.addingTimeInterval((floor(age / step) + 1) * step)
        }
    }

    func label(at now: Date, locale: Locale = Message.locale) -> String {
        let age = max(0, now.timeIntervalSince(copied))
        if age >= 86400 {
            return copied.formatted(.dateTime.year().month(.twoDigits).day().hour().minute().locale(locale))
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .abbreviated
        if age < 1 { formatter.dateTimeStyle = .named }
        if age < 60 { return formatter.localizedString(from: DateComponents(second: -Int(age))) }
        if age < 3600 { return formatter.localizedString(from: DateComponents(minute: -Int(age / 60))) }
        return formatter.localizedString(from: DateComponents(hour: -Int(age / 3600)))
    }
}

struct Card: View {
    let row: Summary
    @ObservedObject var model: Model
    @State private var image: NSImage?
    @State private var hovered = false

    var swatch: UInt32? { row.kind == .color ? Kind.rgb(row.text.trimmingCharacters(in: .whitespacesAndNewlines)) : nil }
    var ink: Color {
        guard let n = swatch else { return .primary }
        func linear(_ channel: UInt32) -> Double {
            let s = Double(channel & 255) / 255
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(n >> 16) + 0.7152 * linear(n >> 8) + 0.0722 * linear(n)
        return luminance > 0.179 ? .black : .white
    }

    var background: Color {
        if let n = swatch {
            return Color(red: Double(n >> 16) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
        }
        return row.kind == .code ? .adaptive(0xfff8ee, 0x1b1d29) : .adaptive(0xffffff, 0x2a2e38)
    }

    var body: some View {
        let selected = model.selected == row.id
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: row.kind.icon)
                Text(row.kind.title).fontWeight(.semibold)
                Spacer()
                if hovered {
                    Button { model.remove([row.id]) } label: { Image(systemName: "trash") }.help(tr(.remove))
                } else if selected {
                    Image(systemName: "checkmark.circle.fill")
                }
            }.font(.system(size: 12)).foregroundStyle(swatch == nil ? row.kind.tint : ink)
            preview.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).clipped()
            HStack(spacing: 6) {
                if row.receivedViaSync {
                    Path { path in
                        // Keep the three nodes hollow, even over color swatches.
                        for center in [CGPoint(x: 3.25, y: 8), CGPoint(x: 12.75, y: 3), CGPoint(x: 12.75, y: 13)] {
                            path.addEllipse(in: CGRect(x: center.x - 2.25, y: center.y - 2.25, width: 4.5, height: 4.5))
                        }
                        path.move(to: CGPoint(x: 5.25, y: 6.95))
                        path.addLine(to: CGPoint(x: 10.75, y: 4.05))
                        path.move(to: CGPoint(x: 5.25, y: 9.05))
                        path.addLine(to: CGPoint(x: 10.75, y: 11.95))
                    }
                    .stroke(lineWidth: 1.25)
                    .frame(width: 16, height: 16)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(tr(.receivedViaSync)).help(tr(.receivedViaSync))
                } else if let id = row.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 16, height: 16)
                }
                Text(row.source).lineLimit(1)
                Spacer(minLength: 0)
                TimelineView(ClipClock(copied: row.date)) { context in
                    Text(ClipClock(copied: row.date).label(at: context.date))
                }.fixedSize()
            }.font(.system(size: 11)).foregroundStyle(swatch == nil ? Color.quiet : ink.opacity(0.8))
        }
        .foregroundStyle(ink)
        .padding(15).frame(width: 246, height: 206)
        .background(background, in: RoundedRectangle(cornerRadius: 15))
        .contentShape(RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(Color.primary.opacity(hovered ? 0.23 : 0.08)))
        .overlay(RoundedRectangle(cornerRadius: 18).inset(by: -3).strokeBorder(Color.mintInk, lineWidth: selected ? 2 : 0))
        .onHover { hovered = $0 }
        .help(row.date.formatted(.dateTime.year().month(.wide).day().hour().minute().second().locale(Message.locale)))
        .task(id: row.id) {
            guard row.kind == .image, let clip = try? await model.vault.fetch(row.id),
                  !Task.isCancelled, let first = clip.items.first,
                  let data = Clipboard.imageTypes.compactMap({ first[$0.rawValue] }).first else { return }
            let thumbnail = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0,
                    [kCGImageSourceCreateThumbnailFromImageAlways: true,
                     kCGImageSourceCreateThumbnailWithTransform: true,
                     kCGImageSourceThumbnailMaxPixelSize: 480] as CFDictionary)
            }.value
            if let thumbnail { image = NSImage(cgImage: thumbnail, size: .zero) }
        }
    }

    @ViewBuilder var preview: some View {
        switch row.kind {
        case .color:
            Text(row.text.trimmingCharacters(in: .whitespacesAndNewlines)).font(.system(size: 27, weight: .bold, design: .monospaced))
        case .image:
            if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black.opacity(0.15), in: RoundedRectangle(cornerRadius: 7))
            } else { Image(systemName: "photo").font(.largeTitle).foregroundStyle(Color.quiet) }
        case .code:
            Text(String(row.text.prefix(600))).environment(\.layoutDirection, .leftToRight).font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Color.adaptive(0x673d16, 0xf2d4a8)).lineSpacing(3).lineLimit(6)
        case .link:
            if let url = URL(string: row.text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                WebPreview(url: url, enabled: model.previews)
            }
        case .file where !row.files.isEmpty:
            FileCard(files: row.files)
        case .text, .file:
            Text(row.text.isEmpty ? tr(.document) : String(row.text.prefix(600)))
                .font(.system(size: row.text.count < 50 ? 19 : 14, weight: .medium)).lineSpacing(3).lineLimit(6)
        }
    }
}

struct WebPreview: View {
    let url: URL
    let enabled: Bool
    @State private var metadata: LPLinkMetadata?
    @State private var requested = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let metadata {
                LinkTile(metadata: metadata).allowsHitTesting(false)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Text(url.host ?? tr(.link)).font(.headline).lineLimit(1)
                Text(url.absoluteString).font(.callout).foregroundStyle(Color.quiet).lineLimit(2)
                if failed { Text(tr(.unavailable)).font(.caption) }
                else if !enabled && !requested {
                    Button(tr(.preview)) { requested = true }.foregroundStyle(Color.linkInk)
                        .help(tr(.contact))
                } else { ProgressView().controlSize(.small) }
            }
        }
        .task(id: requested || enabled) {
            guard requested || enabled else { return }
            guard url.user == nil, url.password == nil, ["https", "http"].contains(url.scheme?.lowercased())
            else { failed = true; return }
            let provider = LPMetadataProvider()
            provider.timeout = 8
            do { metadata = try await provider.startFetchingMetadata(for: url) }
            catch { failed = true }
        }
    }
}

struct LinkTile: NSViewRepresentable {
    let metadata: LPLinkMetadata
    func makeNSView(context: Context) -> LPLinkView {
        let view = LPLinkView(metadata: metadata)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }
    func updateNSView(_ view: LPLinkView, context: Context) {}
}

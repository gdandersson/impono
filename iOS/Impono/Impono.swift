import SwiftUI
import LinkPresentation
import UniformTypeIdentifiers

@main
struct ImponoMobile: App {
    @StateObject private var model = MobileModel(board: .general)
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if model.locked {
                    Button { Task { await model.authenticate() } } label: {
                        Label(tr(.unlock), systemImage: "lock.fill")
                    }.buttonStyle(.borderedProminent)
                } else {
                    MobileHistory(model: model)
                        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in model.lastActivity = Date() })
                        .sheet(isPresented: $model.settings) {
                            MobilePreferences(model: model)
                                .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in model.lastActivity = Date() })
                                .overlay { if phase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() } }
                        }
                }
            }
            .id(model.language)
            .environment(\.locale, Message.locale)
            .environment(\.layoutDirection, Message.rightToLeft ? .rightToLeft : .leftToRight)
            .tint(.impono)
            .overlay { if phase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() } }
            .alert("Impono", isPresented: Binding(get: { model.issue != nil && !model.settings }, set: { if !$0 { model.issue = nil } })) {
                Button(tr(.done)) { model.issue = nil }
            } message: { Text(model.issue ?? "") }
            .onChange(of: phase) { _, value in if value == .background { model.secure() } }
            .task(id: phase) {
                guard phase == .active else { return }
                await model.refresh()
                var ticks = 0
                while !Task.isCancelled {
                    if model.protection && !model.locked && Date().timeIntervalSince(model.lastActivity) >= 60 {
                        model.secure()
                    }
                    await model.capture(automatic: true)
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                    ticks += 1
                    if ticks % 60 == 0 { await model.refresh() }
                }
            }
        }
    }
}

extension Color {
    static let impono = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.41, green: 0.93, blue: 0.78, alpha: 1)
            : UIColor(red: 0, green: 0.41, blue: 0.33, alpha: 1)
    })
}

struct MobileHistory: View {
    @Environment(\.colorScheme) var appearance
    @ObservedObject var model: MobileModel
    @State private var query = ""
    @State private var filter: Kind?
    @State private var selected: UUID?
    @FocusState private var editing: Bool
    @State private var copied: UUID?
    private var search: ClipSearch { ClipSearch(query, selected: filter) }
    private var rows: [Summary] {
        let term = search
        return model.rows.filter { $0.matches(query: term.text, filter: term.filter) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(tr(.searchField), text: $query).focused($editing)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .onSubmit { if let id = rows.first?.id { copy(id) } }
                    if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") } }
                }.padding(11).background(.quaternary, in: RoundedRectangle(cornerRadius: 13)).padding(.horizontal)
                ScrollView(.horizontal) {
                    HStack {
                        chip(nil)
                        ForEach(Kind.allCases, id: \.self) { chip($0) }
                    }.padding(.horizontal)
                }.scrollIndicators(.hidden)
                if rows.isEmpty {
                    ContentUnavailableView(model.rows.isEmpty ? tr(.empty) : tr(.noResults), systemImage: "clipboard",
                                           description: Text(model.rows.isEmpty ? tr(.mobileTip) : tr(.retry)))
                } else {
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(spacing: 12) {
                                ForEach(rows) { row in
                                    MobileCard(row: row, model: model, copied: copied == row.id)
                                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(selected == row.id ? Color.teal : .clear, lineWidth: 2))
                                        .contentShape(Rectangle()).onTapGesture { copy(row.id) }
                                        .contextMenu {
                                            Button(tr(.copy)) { copy(row.id) }
                                            Button(tr(.plainPaste)) { copy(row.id, true) }
                                            Button(tr(.remove), role: .destructive) { Task { await model.remove([row.id]) } }
                                        }
                                }
                            }.padding(.horizontal).padding(.bottom)
                        }.refreshable { await model.refresh() }
                        .onChange(of: selected) { _, value in if let value { reader.scrollTo(value) } }
                        .focusable().onKeyPress(keys: [.leftArrow, .rightArrow, .return, .tab]) { press in
                            guard !editing else { return .ignored }
                            if press.key == .return || press.key == .tab {
                                guard press.key == (model.useTab ? .tab : .return) else { return .ignored }
                                if let id = selected ?? rows.first?.id {
                                    copy(id, press.modifiers.contains(model.useOption ? .option : .shift))
                                }
                            } else {
                                selected = History.step(selected ?? rows.first?.id, by: (press.key == .rightArrow) != Message.rightToLeft ? 1 : -1, in: rows)
                            }
                            return .handled
                        }
                    }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(tr(.history))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Image(systemName: model.monitor ? "clipboard.fill" : "clipboard")
                        .foregroundStyle(Color.impono).accessibilityLabel("Impono")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if model.protection { Button { model.secure() } label: { Label(tr(.lock), systemImage: "lock") } }
                    Button { model.monitor.toggle() } label: {
                        Label(tr(model.monitor ? .pause : .resume), systemImage: model.monitor ? "pause.fill" : "play.fill")
                    }
                    Button { model.settings = true } label: { Label(tr(.settings), systemImage: "gearshape") }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button { Task { await model.capture() } } label: {
                    Label(tr(.saveClipboard), systemImage: "plus.square.on.square").frame(maxWidth: .infinity)
                        .foregroundStyle(appearance == .dark ? Color.black : Color.white)
                }.keyboardShortcut(KeyEquivalent(model.saveKey.first ?? "v"), modifiers: [.command, .shift])
                .buttonStyle(.borderedProminent).controlSize(.large).padding().background(.bar)
            }
        }
    }

    func chip(_ kind: Kind?) -> some View {
        Button(kind?.filterTitle ?? tr(.all)) { filter = kind; query = search.text; selected = nil }
            .font(.subheadline.weight(.semibold)).padding(.horizontal, 13).padding(.vertical, 7)
            .foregroundStyle(search.filter == kind ? (appearance == .dark ? Color.black : Color.white) : Color.primary)
            .background(search.filter == kind ? Color.impono : Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
    }

    func copy(_ id: UUID, _ plain: Bool = false) {
        Task {
            guard await model.copy(id, plain: plain) else { return }
            copied = id
            try? await Task.sleep(for: .seconds(1))
            if copied == id { copied = nil }
        }
    }
}

struct MobileCard: View {
    let row: Summary
    @ObservedObject var model: MobileModel
    let copied: Bool
    @State private var image: UIImage?
    @State private var preview: LPLinkMetadata?
    @State private var requested = false
    private var rgb: UInt32? { Kind.rgb(row.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
    private var surface: Color {
        guard let rgb else { return Color(uiColor: .secondarySystemGroupedBackground) }
        return Color(red: Double(rgb >> 16)/255, green: Double((rgb >> 8) & 255)/255, blue: Double(rgb & 255)/255)
    }
    private var ink: Color {
        guard let rgb else { return .primary }
        let brightness = Int(rgb >> 16)*299 + Int((rgb >> 8) & 255)*587 + Int(rgb & 255)*114
        return brightness > 140000 ? .black : .white
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(row.kind.title, systemImage: row.kind.icon).fontWeight(.semibold)
                Spacer()
                if copied { Image(systemName: "checkmark.circle.fill") }
                TimelineView(.periodic(from: .now, by: 30)) { tick in
                    if tick.date.timeIntervalSince(row.date) < 86400 { Text(row.date, style: .relative) }
                    else { Text(row.date.formatted(date: .numeric, time: .shortened)) }
                }
            }.font(.caption)
            if let image { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 180) }
            else if !row.text.isEmpty {
                Text(row.text).font(row.kind == .code ? .system(.callout, design: .monospaced) : .body).lineLimit(5)
            }
            if row.kind == .link {
                if let preview { LinkCard(metadata: preview).frame(height: 110) }
                else if !requested && !model.automatic { Button(tr(.preview)) { requested = true }.buttonStyle(.bordered) }
            }
            Text(row.source).font(.caption).opacity(0.8)
        }
        .foregroundStyle(ink).padding().background(surface, in: RoundedRectangle(cornerRadius: 18))
        .task(id: row.id) {
            if row.kind == .image, let clip = try? await model.vault.fetch(row.id) {
                for item in clip.items {
                    for (type, data) in item where UTType(type)?.conforms(to: .image) == true {
                        image = await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: 720, height: 480))
                        if image != nil { return }
                    }
                }
            }
        }
        .task(id: requested || model.automatic) {
            guard requested || model.automatic, row.kind == .link,
                  Kind.classify(row.text) == .link, let url = URL(string: row.text) else { return }
            let provider = LPMetadataProvider()
            provider.shouldFetchSubresources = true
            preview = try? await provider.startFetchingMetadata(for: url)
        }
    }
}

struct LinkCard: UIViewRepresentable {
    let metadata: LPLinkMetadata
    func makeUIView(context: Context) -> LPLinkView { LPLinkView(metadata: metadata) }
    func updateUIView(_ uiView: LPLinkView, context: Context) {}
}

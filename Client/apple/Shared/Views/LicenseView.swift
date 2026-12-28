import SwiftUI

struct LicenseView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selection = LicenseNotices.core
    @State private var loaded: LicenseNotices?
    @State private var pages = [String]()
    @State private var query = ""
    @State private var page = 0
    @FocusState private var searchFocused: Bool

    var body: some View {
        let visible = query.isEmpty ? pages : pages.filter { $0.localizedStandardContains(query) }
        let index = max(0, min(page, visible.count - 1))
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    #if os(macOS)
                    MacPageHeading(title: "许可声明", symbol: "doc.text")
                    #endif
                    #if os(iOS)
                    HStack(spacing: 10) {
                        SettingsArt(pose: .license, tint: ChirpTheme.danger.background, size: 40)
                        Text("组件").font(.body.weight(.medium))
                        Spacer(minLength: 4)
                        componentPicker
                            .labelsHidden()
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minHeight: 44)
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(ChirpTheme.secondary)
                            .accessibilityHidden(true)
                        searchField
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                        if !query.isEmpty {
                            Button("清除搜索", systemImage: "xmark.circle.fill") {
                                query = ""
                                searchFocused = true
                            }
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44).contentShape(.rect)
                            .foregroundStyle(ChirpTheme.secondary)
                            .padding(.vertical, -10).padding(.trailing, -10)
                        }
                    }
                    .chirpInput(isFocused: searchFocused) { searchFocused = true }
                    #else
                    componentPicker
                    searchField.chirpInput(isFocused: searchFocused) { searchFocused = true }
                    #endif
                }
                .padding().frame(maxWidth: .infinity, alignment: .leading)
                #if os(iOS)
                .background(ChirpTheme.canvas)
                #endif
                Divider()
                Group {
                    if loaded != selection {
                        ProgressView()
                    } else if pages.isEmpty {
                        Label("未能读取本机的许可声明。", systemImage: "doc.badge.ellipsis")
                            .foregroundStyle(ChirpTheme.secondary)
                    } else if visible.isEmpty {
                        #if os(iOS)
                        VStack(spacing: 14) {
                            Image(systemName: "doc.text.magnifyingglass").font(.largeTitle)
                                .foregroundStyle(ChirpTheme.secondary).accessibilityHidden(true)
                            Text("未找到匹配的页面").font(.headline)
                            Button("清除搜索") { query = "" }.phoneAction(.neutral)
                        }
                        #else
                        Label("未找到匹配的页面", systemImage: "magnifyingglass")
                            .foregroundStyle(ChirpTheme.secondary)
                        #endif
                    } else {
                        ScrollView {
                            noticeText(visible[index])
                                .font(.callout)
                                #if os(iOS)
                                .lineSpacing(3)
                                #endif
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                                .accessibilityIdentifier("license-text")
                        }
                        .id(visible[index])
                        #if os(iOS)
                        .id(query)
                        .scrollDismissesKeyboard(.immediately)
                        #endif
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                #if os(macOS)
                HStack {
                    navigation(index, count: visible.count)
                    Spacer()
                    Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
                }
                .macSheetFooter()
                #else
                if visible.count == 1 && !query.isEmpty {
                    Label("找到 1 页", systemImage: "doc.text.magnifyingglass")
                        .font(.subheadline.weight(.medium)).foregroundStyle(ChirpTheme.secondary)
                        .frame(minHeight: 44)
                        .phoneFooter()
                } else if visible.count > 1 {
                    navigation(index, count: visible.count).phoneFooter()
                }
                #endif
            }
            .foregroundStyle(ChirpTheme.ink)
            #if os(iOS)
            .navigationTitle("许可声明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("close-licenses")
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 640, minHeight: 400, idealHeight: 600)
        #endif
        .onChange(of: query) { page = 0 }
        .task(id: selection) {
            let item = selection
            pages = []
            page = 0
            query = ""
            let text = await Task.detached(priority: .userInitiated) {
                guard let url = item.url, let raw = try? String(contentsOf: url, encoding: .utf8) else { return [String]() }
                return LicenseNotices.pages(raw)
            }.value
            guard !Task.isCancelled, selection == item else { return }
            pages = text
            loaded = item
        }
    }

    private func noticeText(_ content: String) -> Text {
        #if os(iOS)
        guard !query.isEmpty else { return Text(verbatim: content) }
        return Text(Self.highlight(content, query: query))
        #else
        return Text(verbatim: content)
        #endif
    }

    #if os(iOS)
    static func highlight(_ content: String, query: String) -> AttributedString {
        guard !query.isEmpty else { return AttributedString(content) }
        // Use the same locale-aware matching as the page filter. Only style
        // the visible page so selecting and copying keeps the original text.
        var styled = AttributedString(content)
        var start = content.startIndex
        while start < content.endIndex,
              let match = content[start...].localizedStandardRange(of: query),
              match.upperBound > start {
            if let range = Range(match, in: styled) {
                styled[range].backgroundColor = ChirpTheme.warning.background
                styled[range].foregroundColor = ChirpTheme.warning.foreground
                styled[range].inlinePresentationIntent = .stronglyEmphasized
            }
            start = match.upperBound
        }
        return styled
    }
    #endif

    private var componentPicker: some View {
        Picker("组件", selection: $selection) {
            ForEach(LicenseNotices.allCases, id: \.self) { item in
                Text(verbatim: item.title).tag(item)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("license-component")
    }

    private var searchField: some View {
        TextField("筛选包含关键词的页面", text: $query,
                  prompt: Text("筛选包含关键词的页面").foregroundColor(ChirpTheme.muted))
            .focused($searchFocused)
            .accessibilityIdentifier("license-search")
    }

    @ViewBuilder private func navigation(_ index: Int, count: Int) -> some View {
        if count > 0 {
            #if os(iOS)
            let target: CGFloat = 44
            #else
            let target: CGFloat = 36
            #endif
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 14) {
                    Button("上一页", systemImage: "chevron.backward") { page = index - 1 }
                        .buttonStyle(ChirpGlassCircleStyle(side: target))
                        #if os(iOS)
                        .opacity(index == 0 ? 0.5 : 1)
                        #endif
                        .disabled(index == 0).accessibilityIdentifier("license-previous")
                    MessageText("第 \(index + 1) 页，共 \(count) 页")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit().multilineTextAlignment(.center)
                        .foregroundStyle(ChirpTheme.secondary)
                    Button("下一页", systemImage: "chevron.forward") { page = index + 1 }
                        .buttonStyle(ChirpGlassCircleStyle(side: target))
                        #if os(iOS)
                        .opacity(index + 1 == count ? 0.5 : 1)
                        #endif
                        .disabled(index + 1 == count).accessibilityIdentifier("license-next")
                }
            }
            #if os(iOS)
            .frame(maxWidth: .infinity)
            #endif
        }
    }
}

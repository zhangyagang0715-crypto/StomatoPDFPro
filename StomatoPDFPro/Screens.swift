import SwiftUI
import PDFKit

struct SearchScreen: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: AppSettings
    @State private var keyword = "即刻种植"
    @State private var englishKeyword = "immediate implant placement"
    @State private var fromYear = "2018"
    @State private var toYear = "2026"
    @State private var onlyOA = true
    @State private var useEuropePMC = true
    @State private var useSemanticScholar = true
    @State private var useOpenAlex = true
    @State private var useCrossref = true
    @State private var chinaOnly = false
    @State private var showYearRangePicker = false
    /// 用户手动编辑英文检索词时对应的中文词：手动值为准；
    /// 中文词再变化后手动值失效，重新自动转换，避免拿旧英文词检索。
    @State private var manualEnglishForKeyword: String?
    @State private var isConvertingKeyword = false
    @State private var keywordConversionTask: Task<Void, Never>?
    @State private var overviewTask: Task<Void, Never>?
    /// 中文词 → 英文检索词转换缓存，避免重复请求。
    @State private var keywordConversionCache: [String: String] = [:]
    private enum SearchField: Hashable { case keyword, englishKeyword, fromYear, toYear }
    @FocusState private var focusedField: SearchField?
    /// 中文概述缓存：paper.id -> (中文标题, 中文概述)，避免重复翻译。
    @State private var overviewCache: [String: (title: String, overview: String)] = [:]
    /// 检索代际：新检索开始后，旧的概述翻译任务自动停止，避免无谓请求触发限流。
    @State private var searchGeneration = 0
    @State private var papers: [DentalPaper] = []
    @State private var selectedIDs: Set<String> = []
    @State private var isSearching = false
    @State private var isBatchDownloading = false
    @State private var alertMessage: String?
    @State private var selectedPaper: DentalPaper?
    private let service = LiteratureService()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    searchPanel
                    if !papers.isEmpty {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("检索结果").font(.title3.bold())
                                Text("共 \(papers.count) 篇 · 中文概述自动翻译中/已生成 · 可选择文献批量下载").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(isBatchDownloading ? "下载中…" : "批量下载") { Task { await batchDownload() } }
                                .buttonStyle(.borderedProminent).disabled(isBatchDownloading)
                        }
                        ForEach(papers) { paper in
                            PaperResultCard(
                                paper: paper,
                                isSaved: library.contains(paper),
                                isSelected: selectedIDs.contains(paper.id),
                                localPDF: library.localURL(for: paper),
                                onSave: { library.toggle(paper) },
                                onSelect: { toggleSelection(paper) },
                                onOpen: {
                                    // 打开详情时取消列表概述队列，翻译资源让给详情页对照翻译。
                                    overviewTask?.cancel()
                                    selectedPaper = paper
                                }
                            )
                        }
                    } else if !isSearching {
                        ContentUnavailableView("开始检索口腔医学文献", systemImage: "doc.text.magnifyingglass", description: Text("支持中文或英文关键词，中文会自动转换成英文检索词。检索数据来自 Europe PMC、Semantic Scholar、OpenAlex 与 Crossref（含中文期刊），结果以数据库实际收录为准。"))
                            .padding(.top, 28)
                    }
                }
                .padding()
            }
            // 滑动页面即可收起键盘，避免数字键盘卡在检索界面。
            .scrollDismissesKeyboard(.interactively)
            .background(AppPalette.canvas)
            .navigationTitle("口腔文献翻译助手")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Image(systemName: "cross.case.fill").foregroundStyle(AppPalette.teal)
                }
                // 数字键盘没有回车键，给它加「完成」按钮收键盘。
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focusedField = nil }
                }
            }
            .overlay {
                if isSearching { ProgressView("正在检索学术数据库…").padding(20).background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 14)) }
            }
            .alert("提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
                Button("知道了", role: .cancel) { alertMessage = nil }
            } message: { Text(alertMessage ?? "") }
            .sheet(item: $selectedPaper, onDismiss: {
                // 详情关闭后恢复未完成的列表中文概述翻译（已译的走缓存不重复请求）。
                guard !papers.isEmpty else { return }
                let generation = searchGeneration
                overviewTask = Task { await translateOverviews(generation: generation) }
            }) { paper in PaperDetailScreen(paper: paper) }
        }
    }

    private var searchPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("智能文献检索").font(.headline)
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("输入中文或英文口腔医学关键词", text: $keyword)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .focused($focusedField, equals: .keyword)
                    .onSubmit { Task { await runSearch() } }
                    .onChange(of: keyword) { _, newValue in
                        scheduleKeywordConversion(for: newValue)
                    }
            }
            .padding(13).background(Color(uiColor: .secondarySystemBackground)).clipShape(RoundedRectangle(cornerRadius: 12))
            HStack {
                Image(systemName: "globe").foregroundStyle(.teal)
                TextField("英文检索词（中文自动转换，可手动改）", text: englishKeywordBinding)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .focused($focusedField, equals: .englishKeyword)
                if isConvertingKeyword {
                    ProgressView().controlSize(.small)
                }
                Button("术语转换") {
                    Task { await convertKeywordToEnglish(force: true) }
                }
                .font(.caption.weight(.semibold))
            }
            .padding(11).background(AppPalette.pale).clipShape(RoundedRectangle(cornerRadius: 10))
            Button { focusedField = nil; showYearRangePicker = true } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("发表年份").font(.caption).foregroundStyle(.secondary)
                        Text("\(fromYear) — \(toYear)").font(.body.weight(.semibold)).foregroundStyle(.primary)
                    }
                    Spacer()
                    Label("选择年份范围", systemImage: "calendar.badge.clock")
                        .font(.caption.weight(.semibold)).foregroundStyle(AppPalette.teal)
                }
                .padding(12).background(Color(uiColor: .secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 11))
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showYearRangePicker) {
                YearRangePickerView(fromYear: $fromYear, toYear: $toYear)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            Toggle("仅显示开放获取文献", isOn: $onlyOA).font(.subheadline)
            VStack(alignment: .leading, spacing: 6) {
                Text("数据源").font(.caption).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), alignment: .leading)],
                          alignment: .leading, spacing: 8) {
                    Toggle("Europe PMC", isOn: $useEuropePMC)
                    Toggle("Semantic Scholar", isOn: $useSemanticScholar)
                    Toggle("OpenAlex", isOn: $useOpenAlex)
                    Toggle("Crossref", isOn: $useCrossref)
                }
                .font(.caption).toggleStyle(.button)
            }
            Toggle("中国文献（中国机构发表，含华西口腔等）", isOn: $chinaOnly).font(.subheadline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    presetButton("华西口腔 · 种植", chinese: "华西口腔 种植",
                                 english: "West China Hospital of Stomatology dental implant", china: true)
                    presetButton("中国口腔种植", chinese: "中国 口腔种植",
                                 english: "China dental implant", china: true)
                    presetButton("牙周再生", chinese: "牙周再生",
                                 english: "periodontal regeneration", china: false)
                    presetButton("即刻种植", chinese: "即刻种植",
                                 english: "immediate implant placement", china: false)
                }
            }
            Button {
                focusedField = nil
                Task { await runSearch() }
            } label: {
                Label("检索学术文献", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
            }
            .buttonStyle(.borderedProminent)
            Text("数据源：Europe PMC · Semantic Scholar · OpenAlex · Crossref（谷歌学术无官方 API，以开放学术数据源替代；Crossref 覆盖中华口腔医学杂志等中文期刊）").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(16)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color(uiColor: .separator).opacity(0.35)))
    }

    private func presetButton(_ title: String, chinese: String, english: String, china: Bool) -> some View {
        Button(title) {
            keyword = chinese
            englishKeyword = english
            // 预设的英文词视为手动指定，自动转换不覆盖（中文词再变则失效）。
            manualEnglishForKeyword = chinese
            chinaOnly = china
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(AppPalette.pale).clipShape(Capsule())
    }

    /// 年份输入：可手动输入，也可点右侧子菜单选年份或快捷范围（近1/3/5/10年）。
    private func yearInput(_ title: String, value: Binding<String>, field: SearchField) -> some View {
        let currentYear = Calendar.current.component(.year, from: Date())
        var yearOptions = [2000, 2005, 2010, 2015, 2018, 2020, 2022, 2023, 2024, 2025, 2026]
        if !yearOptions.contains(currentYear) { yearOptions.append(currentYear) }
        return VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                TextField(String(currentYear), text: value)
                    .keyboardType(.numberPad)
                    .focused($focusedField, equals: field)
                Menu {
                    ForEach(yearOptions, id: \.self) { year in
                        Button {
                            value.wrappedValue = String(year)
                            focusedField = nil
                        } label: {
                            if value.wrappedValue == String(year) {
                                Label(String(year), systemImage: "checkmark")
                            } else {
                                Text(String(year))
                            }
                        }
                    }
                    Divider()
                    ForEach([1, 3, 5, 10], id: \.self) { span in
                        Button("近\(span)年") {
                            fromYear = String(currentYear - span)
                            toYear = String(currentYear)
                            focusedField = nil
                        }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(AppPalette.teal)
                        .padding(6).background(AppPalette.pale).clipShape(Circle())
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color(uiColor: .secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 9))
        }
    }

    /// 英文检索词的自定义绑定：用户手动编辑时记录对应的中文词，
    /// 自动转换不覆盖手动值；程序自动填充直接改 englishKeyword，不经此绑定。
    private var englishKeywordBinding: Binding<String> {
        Binding(
            get: { englishKeyword },
            set: { newValue in
                englishKeyword = newValue
                manualEnglishForKeyword = keyword
            }
        )
    }

    private static func containsChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
    }

    /// 中文词变化后防抖自动转换英文检索词，避免逐字输入时频繁请求。
    private func scheduleKeywordConversion(for newKeyword: String) {
        keywordConversionTask?.cancel()
        guard manualEnglishForKeyword != newKeyword else { return }
        keywordConversionTask = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            await convertKeywordToEnglish()
        }
    }

    /// 把中文检索词转成英文并填入英文框：
    /// 先查内置词典中→英最长匹配替换，剩余中文用谷歌翻译 zh→en（失败切 MyMemory）；
    /// 用户已手动改英文框（且中文词未变）时以手动为准，除非 force（点「术语转换」）。
    @MainActor private func convertKeywordToEnglish(force: Bool = false) async {
        let snapshot = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !snapshot.isEmpty else { return }
        if !force && manualEnglishForKeyword == snapshot { return }
        if !Self.containsChinese(snapshot) {
            // 纯英文输入时英文框同步为输入本身，不再残留旧检索词。
            if force || manualEnglishForKeyword != snapshot {
                englishKeyword = snapshot
            }
            return
        }
        if let cached = keywordConversionCache[snapshot] {
            englishKeyword = cached
            if force { manualEnglishForKeyword = nil }
            return
        }
        isConvertingKeyword = true
        defer { isConvertingKeyword = false }
        let segments = DentalDictionary.searchTermSegments(forChinese: snapshot)
        var parts: [String] = []
        for segment in segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if segment.needsTranslation {
                // 词典未覆盖的中文片段在线翻译；失败则保留中文片段
                // （Crossref 仍可用原始中文词检索），但绝不沿用旧英文词。
                let translated = try? await FreeTranslationService()
                    .translateToEnglish(text, priority: .high)
                parts.append((translated?.isEmpty == false) ? translated! : text)
            } else {
                parts.append(text)
            }
        }
        let converted = parts.joined(separator: " ")
            .components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
        guard !converted.isEmpty else { return }
        keywordConversionCache[snapshot] = converted
        // 转换期间中文词已变或用户已手动改英文框时，不覆盖当前输入。
        guard keyword.trimmingCharacters(in: .whitespacesAndNewlines) == snapshot else { return }
        if !force && manualEnglishForKeyword == snapshot { return }
        englishKeyword = converted
        if force { manualEnglishForKeyword = nil }
    }

    @MainActor private func runSearch() async {
        focusedField = nil
        overviewTask?.cancel()
        keywordConversionTask?.cancel()
        isSearching = true
        papers = []
        selectedIDs = []
        defer { isSearching = false }
        do {
            // 中文词先转英文（词典+在线翻译），确保不用残留的旧英文词检索；
            // 用户手动改过英文框则以手动值为准。
            await convertKeywordToEnglish()
            let original = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            let english = englishKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
            // 年份校验：非法输入回退默认范围，起始大于截止时自动交换。
            let currentYear = Calendar.current.component(.year, from: Date())
            var start = Int(fromYear) ?? (currentYear - 8)
            var end = Int(toYear) ?? currentYear
            if start > end { swap(&start, &end) }
            fromYear = String(start)
            toYear = String(end)
            var sources: Set<LiteratureSource> = []
            if useEuropePMC { sources.insert(.europePMC) }
            if useSemanticScholar { sources.insert(.semanticScholar) }
            if useOpenAlex { sources.insert(.openAlex) }
            if useCrossref { sources.insert(.crossref) }
            guard !sources.isEmpty else { alertMessage = "请至少选择一个数据源。"; return }
            papers = try await service.search(originalKeyword: original, englishKeyword: english,
                                              from: fromYear, to: toYear,
                                              onlyOA: onlyOA, sources: sources, chinaOnly: chinaOnly)
            // 列表先显示，中文标题与概述在后台低优先级并发翻译后回填，不阻塞检索，
            // 也不与详情页对照翻译抢资源（打开详情时会被取消、关闭后恢复）。
            searchGeneration += 1
            let generation = searchGeneration
            overviewTask = Task { await translateOverviews(generation: generation) }
        } catch { alertMessage = error.localizedDescription }
    }

    /// 自动把每篇标题+摘要（清理 HTML 后截断约 500 字符）合并成一次请求译成中文概述。
    /// 低优先级、最多 3 篇并发；失败回退英文显示，带缓存；
    /// 新检索或打开详情时任务被取消，详情关闭后可重新调用恢复。
    @MainActor private func translateOverviews(generation: Int) async {
        let snapshot = papers
        var nextIndex = 0
        await withTaskGroup(of: (String, (title: String, overview: String)?).self) { group in
            var inFlight = 0
            // 先填满 3 个并发槽（缓存命中的直接回填、不占槽）。
            while inFlight < 3 && nextIndex < snapshot.count {
                let paper = snapshot[nextIndex]
                nextIndex += 1
                if let cached = overviewCache[paper.id] {
                    applyOverview(cached, to: paper.id)
                    continue
                }
                inFlight += 1
                group.addTask { (paper.id, await Self.translateOverview(for: paper)) }
            }
            for await (id, entry) in group {
                inFlight -= 1
                guard generation == searchGeneration, !Task.isCancelled else {
                    group.cancelAll()
                    return
                }
                if let entry {
                    overviewCache[id] = entry
                    applyOverview(entry, to: id)
                }
                while inFlight < 3 && nextIndex < snapshot.count {
                    let paper = snapshot[nextIndex]
                    nextIndex += 1
                    if let cached = overviewCache[paper.id] {
                        applyOverview(cached, to: paper.id)
                        continue
                    }
                    inFlight += 1
                    group.addTask { (paper.id, await Self.translateOverview(for: paper)) }
                }
            }
        }
    }

    /// 单篇概述翻译（低优先级）；失败返回 nil，列表保留英文显示。
    private nonisolated static func translateOverview(
        for paper: DentalPaper
    ) async -> (title: String, overview: String)? {
        let translator = FreeTranslationService()
        let abstract = String((paper.cleanedAbstract ?? "").prefix(500))
        do {
            if abstract.isEmpty {
                let chineseTitle = try await translator.translateToChinese(paper.title, priority: .low)
                return (chineseTitle, "暂无摘要。")
            }
            // 标题与摘要合并一次请求（分隔标记拆分），请求数减半，降低限流概率。
            let combined = try await translator.translateToChinese(
                paper.title + "\n@@@\n" + abstract, priority: .low)
            let parts = combined.components(separatedBy: "@@@")
            if parts.count >= 2 {
                return (parts[0].trimmingCharacters(in: .whitespacesAndNewlines),
                        parts.dropFirst().joined(separator: " ")
                            .trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return (combined.trimmingCharacters(in: .whitespacesAndNewlines), abstract)
        } catch {
            return nil
        }
    }

    @MainActor private func applyOverview(_ entry: (title: String, overview: String), to id: String) {
        if let current = papers.firstIndex(where: { $0.id == id }) {
            papers[current].chineseTitle = entry.title
            papers[current].chineseOverview = entry.overview
        }
    }

    private func toggleSelection(_ paper: DentalPaper) {
        if selectedIDs.contains(paper.id) { selectedIDs.remove(paper.id) }
        else { selectedIDs.insert(paper.id) }
    }

    @MainActor private func batchDownload() async {
        let chosen = papers.filter { selectedIDs.contains($0.id) }
        guard !chosen.isEmpty else { alertMessage = "请先勾选需要下载的文献。"; return }
        isBatchDownloading = true
        defer { isBatchDownloading = false }
        var successes = 0
        for paper in chosen {
            do {
                let url = try await service.downloadPDF(for: paper)
                library.addDownloaded(url, for: paper)
                successes += 1
            } catch { }
        }
        alertMessage = "批量下载完成：成功 \(successes) 篇，共选择 \(chosen.count) 篇。失败的多为出版社限制直接下载，可在单篇详情里用浏览器打开原文。"
    }
}

struct YearRangePickerView: View {
    @Binding var fromYear: String
    @Binding var toYear: String
    @Environment(\.dismiss) private var dismiss
    @State private var start = Calendar.current.component(.year, from: Date()) - 8
    @State private var end = Calendar.current.component(.year, from: Date())
    private var currentYear: Int { Calendar.current.component(.year, from: Date()) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                HStack(spacing: 12) {
                    yearColumn(title: "起始年份", value: $start)
                    yearColumn(title: "截止年份", value: $end)
                }
                .frame(maxHeight: 190)
                HStack(spacing: 8) {
                    ForEach([1, 3, 5, 10, 20], id: \.self) { span in
                        Button("近\(span)年") {
                            end = currentYear
                            start = max(1900, currentYear - span)
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .background(AppPalette.pale).clipShape(Capsule())
                    }
                }
                Text("可通过滚轮选择任意年份；选择完成后返回检索页面。")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("自定义发表年份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        fromYear = String(min(start, end))
                        toYear = String(max(start, end))
                        dismiss()
                    }
                }
            }
            .onAppear {
                start = Int(fromYear) ?? max(1900, currentYear - 8)
                end = Int(toYear) ?? currentYear
            }
        }
    }

    private func yearColumn(title: String, value: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Picker(title, selection: value) {
                ForEach(1900...currentYear, id: \.self) { year in Text(String(year)).tag(year) }
            }
            .pickerStyle(.wheel)
            .clipped()
        }
        .frame(maxWidth: .infinity)
    }
}

struct PaperResultCard: View {
    let paper: DentalPaper
    let isSaved: Bool
    let isSelected: Bool
    let localPDF: URL?
    let onSave: () -> Void
    let onSelect: () -> Void
    let onOpen: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @State private var isDownloading = false
    @State private var showReader = false
    @State private var errorText: String?
    @State private var downloadFailed = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top) {
                Button(action: onSelect) {
                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                        .font(.title3).foregroundStyle(isSelected ? AppPalette.teal : .secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(paper.chineseTitle ?? paper.title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    if paper.chineseTitle != nil {
                        Text(paper.title).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Text("\(paper.journal) · \(paper.year)\(paper.source.map { " · " + $0 } ?? "")").font(.caption).foregroundStyle(.secondary)
                    Text(paper.authors).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                Button(action: onSave) {
                    Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(isSaved ? .orange : .secondary)
                }
            }
            if let abstract = paper.cleanedAbstract, !abstract.isEmpty {
                Text(abstract).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                if let overview = paper.chineseOverview, !overview.isEmpty {
                    Text(overview)
                        .font(.caption).foregroundStyle(.primary)
                        .lineLimit(5)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppPalette.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    Text("中文概述翻译中…").font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text("暂无摘要。").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                if paper.isOpenAccess == true {
                    Label("OA", systemImage: "lock.open.fill").font(.caption2).foregroundStyle(.green)
                }
                if paper.doi != nil { Text("DOI").font(.caption2).foregroundStyle(.blue) }
                Spacer()
                Button("详情") { onOpen() }.font(.caption.weight(.semibold))
                if let localPDF {
                    Button("阅读") { showReader = true }.font(.caption.weight(.semibold))
                        .sheet(isPresented: $showReader) { PDFReaderScreen(url: localPDF, title: paper.title) }
                } else {
                    Button(isDownloading ? "下载中" : "下载 PDF") { Task { await download() } }
                        .font(.caption.weight(.semibold)).disabled(isDownloading || !paper.canDownloadPDF)
                }
            }
        }
        .padding(14)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(Color(uiColor: .separator).opacity(0.35)))
        .alert("下载提示", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            if downloadFailed, let original = paper.originalURL {
                Button("在浏览器打开原文") { openURL(original); errorText = nil }
            }
            Button("确定", role: .cancel) { errorText = nil }
        } message: { Text(errorText ?? "") }
    }

    @MainActor private func download() async {
        isDownloading = true
        defer { isDownloading = false }
        do {
            let url = try await LiteratureService().downloadPDF(for: paper)
            library.addDownloaded(url, for: paper)
            downloadFailed = false
            errorText = "PDF 已保存到文献库。"
        } catch {
            downloadFailed = true
            errorText = error.localizedDescription
        }
    }
}

/// 中英文对照的一个翻译块（同一小标题下的一组句子）。
struct BilingualChunk: Identifiable {
    let id = UUID()
    let sectionTitle: String?
    let english: String
    var chinese: String?
}

struct PaperDetailScreen: View {
    let paper: DentalPaper
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.openURL) private var openURL
    @State private var chunks: [BilingualChunk] = []
    @State private var isTranslating = false
    @State private var translatedCount = 0
    @State private var translationError: String?
    @State private var message: String?
    @State private var downloadFailed = false
    @State private var isDownloading = false
    @State private var showReader = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let chineseTitle = paper.chineseTitle, !chineseTitle.isEmpty {
                        Text(chineseTitle).font(.title3.bold())
                        Text(paper.title).font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text(paper.title).font(.title3.bold())
                    }
                    Text("\(paper.journal) · \(paper.year)\(paper.source.map { " · " + $0 } ?? "")")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(paper.authors).font(.caption).foregroundStyle(.secondary)
                    if let doi = paper.doi { Text("DOI: \(doi)").font(.caption).foregroundStyle(.blue) }
                    Divider()
                    bilingualSection
                    downloadSection
                }.padding()
            }
            .navigationTitle("文献详情")
            .navigationBarTitleDisplayMode(.inline)
            .task { await generateBilingual() }
            .alert("提示", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                if downloadFailed, let original = paper.originalURL {
                    Button("在浏览器打开原文") { openURL(original); message = nil }
                }
                Button("确定", role: .cancel) { message = nil }
            } message: { Text(message ?? "") }
        }
    }

    /// 中英文对照摘要：打开详情即自动生成，逐段对照展示，带进度与重试。
    @ViewBuilder
    private var bilingualSection: some View {
        HStack {
            Text("中英文对照摘要").font(.headline)
            Spacer()
            if isTranslating {
                ProgressView().controlSize(.small)
                Text("翻译中 \(translatedCount)/\(chunks.count)")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !chunks.isEmpty {
                Button("重新翻译") { Task { await generateBilingual() } }
                    .font(.caption.weight(.semibold))
            }
        }
        if let translationError {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text(translationError).font(.caption).foregroundStyle(.secondary)
                    Button("重试翻译") { Task { await generateBilingual() } }
                        .font(.caption.weight(.semibold))
                }
            }
            .padding(10)
            .background(AppPalette.pale).clipShape(RoundedRectangle(cornerRadius: 10))
        }
        if chunks.isEmpty {
            Text("数据库未提供摘要。").font(.body).foregroundStyle(.secondary)
        } else {
            ForEach(Array(chunks.enumerated()), id: \.element.id) { index, chunk in
                if let title = chunk.sectionTitle,
                   index == 0 || chunks[index - 1].sectionTitle != title {
                    Text(title).font(.subheadline.bold()).foregroundStyle(AppPalette.teal)
                        .padding(.top, index == 0 ? 0 : 6)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(chunk.english).font(.body)
                    if let chinese = chunk.chinese {
                        Text(chinese).font(.body)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AppPalette.pale)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else if isTranslating {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("中文翻译生成中…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var downloadSection: some View {
        if let local = library.localURL(for: paper) {
            Button { showReader = true } label: {
                Label("打开 PDF 阅读器", systemImage: "doc.text.magnifyingglass").frame(maxWidth: .infinity).padding()
            }.buttonStyle(.borderedProminent)
                .sheet(isPresented: $showReader) { PDFReaderScreen(url: local, title: paper.title) }
        } else {
            if paper.canDownloadPDF {
                Button { Task { await download() } } label: {
                    Label(isDownloading ? "下载中…" : "下载开放获取 PDF",
                          systemImage: "arrow.down.circle").frame(maxWidth: .infinity).padding()
                }.buttonStyle(.borderedProminent).disabled(isDownloading)
            }
            if let original = paper.originalURL {
                Button { openURL(original) } label: {
                    Label("在浏览器打开原文", systemImage: "safari").frame(maxWidth: .infinity).padding()
                }.buttonStyle(.bordered)
            }
        }
    }

    /// 清理 HTML、按结构化小标题切分、逐段（约 900 字符一组句子）翻译成中英对照。
    /// 高优先级、最多 3 段并发（插队到列表概述之前）；翻译走免费兜底链
    /// （谷歌 8 秒超时/限流快速切 MyMemory）；失败保留英文并提示重试。
    @MainActor private func generateBilingual() async {
        let sections = paper.abstractSections
        var built: [BilingualChunk] = []
        for section in sections {
            for piece in AbstractText.sentenceChunks(of: section.english, maxLength: 900) {
                built.append(BilingualChunk(sectionTitle: section.title, english: piece, chinese: nil))
            }
        }
        chunks = built
        translatedCount = 0
        translationError = nil
        guard !built.isEmpty else { return }
        isTranslating = true
        defer { isTranslating = false }
        let englishChunks = built.map(\.english)
        var failures = 0
        var lastErrorMessage: String?
        var nextIndex = 0
        await withTaskGroup(of: (Int, String?, String?).self) { group in
            var inFlight = 0
            while inFlight < 3 && nextIndex < englishChunks.count {
                let index = nextIndex
                nextIndex += 1
                inFlight += 1
                group.addTask {
                    do {
                        let translated = try await TranslationService().translate(
                            englishChunks[index], settings: settings)
                        return (index, translated, nil)
                    } catch {
                        return (index, nil, error.localizedDescription)
                    }
                }
            }
            for await (index, translated, errorMessage) in group {
                inFlight -= 1
                if Task.isCancelled {
                    group.cancelAll()
                    return
                }
                if let translated {
                    chunks[index].chinese = translated
                    translatedCount += 1
                } else {
                    failures += 1
                    lastErrorMessage = errorMessage
                }
                while inFlight < 3 && nextIndex < englishChunks.count {
                    let next = nextIndex
                    nextIndex += 1
                    inFlight += 1
                    group.addTask {
                        do {
                            let translated = try await TranslationService().translate(
                                englishChunks[next], settings: settings)
                            return (next, translated, nil)
                        } catch {
                            return (next, nil, error.localizedDescription)
                        }
                    }
                }
            }
        }
        if Task.isCancelled { return }
        if failures > 0 {
            translationError = failures == chunks.count
                ? (lastErrorMessage ?? "翻译失败，请稍后重试。")
                : "有 \(failures) 段翻译失败，已显示英文原文，可点重试补齐。"
        }
    }

    @MainActor private func download() async {
        isDownloading = true
        defer { isDownloading = false }
        do {
            let url = try await LiteratureService().downloadPDF(for: paper)
            library.addDownloaded(url, for: paper)
            downloadFailed = false
            message = "PDF 下载成功。"
        } catch {
            downloadFailed = true
            message = error.localizedDescription
        }
    }
}

struct LibraryScreen: View {
    @EnvironmentObject private var library: LibraryStore
    var body: some View {
        NavigationStack {
            List {
                if library.savedPapers.isEmpty {
                    ContentUnavailableView("文献库还是空的", systemImage: "books.vertical", description: Text("在检索结果中点击书签即可收藏文献。"))
                } else {
                    ForEach(library.savedPapers) { paper in
                        NavigationLink {
                            PaperDetailScreen(paper: paper)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(paper.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text("\(paper.journal) · \(paper.year)").font(.caption).foregroundStyle(.secondary)
                                if library.localURL(for: paper) != nil {
                                    Label("已下载 PDF", systemImage: "checkmark.circle.fill").font(.caption2).foregroundStyle(.green)
                                }
                            }.padding(.vertical, 3)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { library.toggle(library.savedPapers[index]) }
                    }
                }
            }
            .navigationTitle("我的文献库")
            .toolbar { EditButton() }
        }
    }
}

struct GlossaryScreen: View {
    @StateObject private var store = GlossaryStore()
    @State private var search = ""
    @State private var english = ""
    @State private var chinese = ""
    @State private var showAdd = false
    @State private var showBuiltIn = true
    /// true = 英→中，false = 中→英。
    @State private var englishFirst = true

    var filteredCustom: [GlossaryTerm] {
        search.isEmpty ? store.terms : store.terms.filter {
            $0.english.localizedCaseInsensitiveContains(search) || $0.chinese.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("搜索中英文口腔术语或缩写（如 GBR）", text: $search)
                    Picker("词典", selection: $showBuiltIn) {
                        Text("内置词典（\(DentalDictionary.entries.count) 条）").tag(true)
                        Text("我的术语").tag(false)
                    }
                    .pickerStyle(.segmented)
                    Picker("方向", selection: $englishFirst) {
                        Text("英 → 中").tag(true)
                        Text("中 → 英").tag(false)
                    }
                    .pickerStyle(.segmented)
                }
                if showBuiltIn {
                    ForEach(DentalDictionary.categories, id: \.self) { category in
                        let terms = DentalDictionary.search(search).filter { $0.category == category }
                        if !terms.isEmpty {
                            Section(category) {
                                ForEach(terms) { term in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(englishFirst ? term.english : term.chinese)
                                            .font(.subheadline.weight(.semibold))
                                        HStack(spacing: 6) {
                                            Text(englishFirst ? term.chinese : term.english)
                                                .font(.subheadline).foregroundStyle(.secondary)
                                            if !term.abbreviation.isEmpty {
                                                Text(term.abbreviation).font(.caption2.weight(.bold))
                                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                                    .background(AppPalette.pale).clipShape(Capsule())
                                            }
                                        }
                                    }.padding(.vertical, 3)
                                }
                            }
                        }
                    }
                } else {
                    Section("我的术语") {
                        if filteredCustom.isEmpty {
                            Text("暂无自定义术语，点右上角 + 添加。").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(filteredCustom) { term in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(englishFirst ? term.english : term.chinese).font(.subheadline.weight(.semibold))
                                Text(englishFirst ? term.chinese : term.english)
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }.padding(.vertical, 3)
                        }
                        .onDelete { offsets in
                            let ids = offsets.map { filteredCustom[$0].id }
                            store.terms.removeAll { ids.contains($0.id) }
                        }
                    }
                }
            }
            .navigationTitle("口腔医学术语库")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { showAdd = true } label: { Image(systemName: "plus") } } }
            .sheet(isPresented: $showAdd) {
                NavigationStack {
                    Form {
                        TextField("英文术语", text: $english)
                        TextField("规范中文译名", text: $chinese)
                    }
                    .navigationTitle("添加术语")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { showAdd = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存") { store.add(english: english, chinese: chinese); english = ""; chinese = ""; showAdd = false }
                        }
                    }
                }.presentationDetents([.medium])
            }
        }
    }
}

struct SettingsScreen: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var testMessage: String?
    @State private var isTesting = false
    @State private var showKey = false

    var body: some View {
        NavigationStack {
            Form {
                Section("AI 翻译引擎") {
                    Picker("服务商", selection: Binding(get: { settings.provider }, set: { settings.select($0) })) {
                        ForEach(AIProvider.allCases) { provider in Text(provider.rawValue).tag(provider) }
                    }
                    if settings.provider == .googleTranslate {
                        Label("谷歌翻译免 API Key，开箱即用；限流时自动切换 MyMemory。", systemImage: "checkmark.circle.fill")
                            .font(.caption).foregroundStyle(.green)
                        Text("免费通道可能受网络环境和限流影响。中国大陆网络建议配置 DeepSeek、通义千问、Kimi 或智谱 GLM 的 API Key；文献详情和 PDF 翻译会使用当前选定服务商。")
                            .font(.caption2).foregroundStyle(.secondary)
                    } else {
                        TextField("模型名称", text: $settings.model).textInputAutocapitalization(.never)
                        TextField("API Base URL", text: $settings.baseURL).keyboardType(.URL).textInputAutocapitalization(.never)
                        if settings.provider.requiresAPIKey {
                            HStack {
                                Group {
                                    if showKey { TextField("API Key", text: $settings.apiKey) }
                                    else { SecureField("API Key", text: $settings.apiKey) }
                                }
                                Button(showKey ? "隐藏" : "显示") { showKey.toggle() }.font(.caption)
                            }
                            Text("API Key 保存在本机 iOS Keychain，不会写入工程源码。").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Text("提示：DeepSeek、通义千问、Kimi、智谱 GLM 均可配置为 OpenAI 兼容接口。API 调用可能产生费用，具体以服务商账户价格和额度为准。")
                        .font(.caption2).foregroundStyle(.secondary)
                    Button(isTesting ? "测试中…" : "测试翻译连接") { Task { await testConnection() } }
                        .disabled(isTesting)
                }
                Section("MyMemory 免费额度") {
                    TextField("联系邮箱（选填）", text: $settings.myMemoryEmail)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if settings.myMemoryEmailInvalid {
                        Text("邮箱格式不正确，将按匿名额度翻译；请检查后重新填写。")
                            .font(.caption).foregroundStyle(.red)
                    }
                    Text("MyMemory 兜底翻译无需注册或 API Key：匿名约 1000 词/天，填写有效邮箱后约 10000 词/天。邮箱会随翻译请求发送给 MyMemory（de 参数），介意可留空使用匿名额度。")
                        .font(.caption2).foregroundStyle(.secondary)
                    if !settings.myMemoryEmail.isEmpty {
                        Button("清除邮箱", role: .destructive) { settings.myMemoryEmail = "" }
                    }
                }
                Section("PDF 与翻译") {
                    Label("原始 PDF 下载后保存在本机", systemImage: "internaldrive")
                    Label("当前全文翻译导出为纯文本译稿", systemImage: "doc.text")
                    Label("原版排版回填、表格和图片区域识别属于后续增强模块", systemImage: "doc.richtext")
                }
                Section("数据与隐私") {
                    Text("检索使用 Europe PMC、Semantic Scholar、OpenAlex、Crossref 公共 API。翻译文本会发送至谷歌翻译、MyMemory 或你配置的 AI 服务商；若填写 MyMemory 联系邮箱，该邮箱也会随请求发送至 MyMemory。请勿上传含有患者身份信息的资料。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("关于") {
                    HStack { Text("版本"); Spacer(); Text("1.6.0 · iPhone").foregroundStyle(.secondary) }
                    HStack { Text("最低系统"); Spacer(); Text("iOS 17.0").foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("翻译引擎与设置")
            .alert("连接测试", isPresented: Binding(get: { testMessage != nil }, set: { if !$0 { testMessage = nil } })) {
                Button("确定", role: .cancel) { testMessage = nil }
            } message: { Text(testMessage ?? "") }
        }
    }

    @MainActor private func testConnection() async {
        isTesting = true
        defer { isTesting = false }
        do {
            let answer = try await TranslationService().translate("Dental implant", settings: settings, instruction: "Translate this phrase into Simplified Chinese. Return only the translation.")
            testMessage = "连接成功：\(answer)"
        } catch { testMessage = error.localizedDescription }
    }
}

struct PDFReaderScreen: View {
    let url: URL
    let title: String
    @State private var showTranslationAlert = false
    @State private var isTranslating = false
    @State private var translatedURL: URL?
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PDFKitView(url: url)
                if let translatedURL {
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("译文已导出：\(translatedURL.lastPathComponent)").font(.caption).lineLimit(1)
                    }.padding(8)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ShareLink(item: url) { Label("分享原始 PDF", systemImage: "square.and.arrow.up") }
                        Button(isTranslating ? "翻译中…" : "提取并翻译全文") { Task { await translatePDF() } }
                            .disabled(isTranslating)
                        if let translatedURL {
                            ShareLink(item: translatedURL) { Label("分享中文译稿", systemImage: "doc.text") }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .alert("全文翻译", isPresented: $showTranslationAlert) {
                Button("知道了", role: .cancel) { }
            } message: {
                Text(translatedURL == nil ? "翻译未完成，请检查 API 设置、PDF 文本是否可提取以及网络连接。" : "已生成中文文字译稿。当前版本不会将译文回填到原始 PDF 页面版式。")
            }
            .overlay {
                if isTranslating { ProgressView("正在提取并翻译 PDF…").padding().background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 12)) }
            }
        }
    }

    @MainActor private func translatePDF() async {
        isTranslating = true
        defer { isTranslating = false }
        do { translatedURL = try await TranslationService().translatePDF(at: url, settings: settings) }
        catch { translatedURL = nil }
        showTranslationAlert = true
    }
}

struct PDFKitView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePage
        view.displayDirection = .vertical
        view.usePageViewController(true, withViewOptions: nil)
        view.document = PDFDocument(url: url)
        return view
    }
    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document?.documentURL != url { uiView.document = PDFDocument(url: url) }
    }
}

enum DentalTermMapper {
    static let mapTable: [String: String] = [
        "即刻种植": "immediate implant placement",
        "延期种植": "delayed implant placement",
        "种植体周炎": "peri-implantitis",
        "骨结合": "osseointegration",
        "引导骨再生": "guided bone regeneration",
        "骨增量": "bone augmentation",
        "上颌窦底提升": "sinus floor elevation",
        "拔牙窝": "extraction socket",
        "软组织增量": "soft tissue augmentation",
        "角化黏膜": "keratinized mucosa"
    ]
    static func map(_ chinese: String) -> String {
        let key = chinese.trimmingCharacters(in: .whitespacesAndNewlines)
        if let mapped = mapTable[key] { return mapped }
        // 内置词典最长匹配替换（未命中部分保留中文，在线翻译由检索页补齐）。
        let converted = DentalDictionary.englishSearchTerm(forChinese: key)
        return converted.isEmpty ? chinese : converted
    }
}

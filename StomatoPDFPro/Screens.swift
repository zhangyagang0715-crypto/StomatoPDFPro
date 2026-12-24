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
    @State private var chinaOnly = false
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
                                onOpen: { selectedPaper = paper }
                            )
                        }
                    } else if !isSearching {
                        ContentUnavailableView("开始检索口腔医学文献", systemImage: "doc.text.magnifyingglass", description: Text("支持中文或英文关键词。检索数据来自 Europe PMC、Semantic Scholar 与 OpenAlex，结果以数据库实际收录为准。"))
                            .padding(.top, 28)
                    }
                }
                .padding()
            }
            .background(AppPalette.canvas)
            .navigationTitle("口腔文献翻译助手")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Image(systemName: "cross.case.fill").foregroundStyle(AppPalette.teal)
                }
            }
            .overlay {
                if isSearching { ProgressView("正在检索学术数据库…").padding(20).background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 14)) }
            }
            .alert("提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
                Button("知道了", role: .cancel) { alertMessage = nil }
            } message: { Text(alertMessage ?? "") }
            .sheet(item: $selectedPaper) { paper in PaperDetailScreen(paper: paper) }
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
                    .onSubmit { Task { await runSearch() } }
            }
            .padding(13).background(Color(uiColor: .secondarySystemBackground)).clipShape(RoundedRectangle(cornerRadius: 12))
            HStack {
                Image(systemName: "globe").foregroundStyle(.teal)
                TextField("英文检索词", text: $englishKeyword).font(.subheadline)
                Button("术语转换") { englishKeyword = DentalTermMapper.map(keyword) }
                    .font(.caption.weight(.semibold))
            }
            .padding(11).background(AppPalette.pale).clipShape(RoundedRectangle(cornerRadius: 10))
            HStack(spacing: 10) {
                yearInput("起始年份", value: $fromYear)
                yearInput("截止年份", value: $toYear)
            }
            Toggle("仅显示开放获取文献", isOn: $onlyOA).font(.subheadline)
            VStack(alignment: .leading, spacing: 6) {
                Text("数据源").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    Toggle("Europe PMC", isOn: $useEuropePMC)
                    Toggle("Semantic Scholar", isOn: $useSemanticScholar)
                    Toggle("OpenAlex", isOn: $useOpenAlex)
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
            Button { Task { await runSearch() } } label: {
                Label("检索学术文献", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
            }
            .buttonStyle(.borderedProminent)
            Text("数据源：Europe PMC · Semantic Scholar · OpenAlex（谷歌学术无官方 API，以开放学术数据源替代）").font(.caption2).foregroundStyle(.secondary)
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
            chinaOnly = china
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(AppPalette.pale).clipShape(Capsule())
    }

    private func yearInput(_ title: String, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField("2026", text: value).keyboardType(.numberPad)
                .padding(10).background(Color(uiColor: .secondarySystemBackground)).clipShape(RoundedRectangle(cornerRadius: 9))
        }
    }

    @MainActor private func runSearch() async {
        isSearching = true
        papers = []
        selectedIDs = []
        defer { isSearching = false }
        do {
            let hasChinese = keyword.range(of: "[\\u4e00-\\u9fff]", options: .regularExpression) != nil
            let term = hasChinese && !englishKeyword.isEmpty ? englishKeyword : keyword
            var sources: Set<LiteratureSource> = []
            if useEuropePMC { sources.insert(.europePMC) }
            if useSemanticScholar { sources.insert(.semanticScholar) }
            if useOpenAlex { sources.insert(.openAlex) }
            guard !sources.isEmpty else { alertMessage = "请至少选择一个数据源。"; return }
            papers = try await service.search(keyword: term, from: fromYear, to: toYear,
                                              onlyOA: onlyOA, sources: sources, chinaOnly: chinaOnly)
            // 列表先显示，中文标题与概述在后台逐篇翻译后回填，不阻塞检索。
            searchGeneration += 1
            let generation = searchGeneration
            Task { await translateOverviews(generation: generation) }
        } catch { alertMessage = error.localizedDescription }
    }

    /// 自动把每篇标题+摘要（清理 HTML 后截断约 500 字符）合并成一次请求译成中文概述。
    /// 请求经全局节流串行排队（间隔约 800ms），谷歌限流时自动退避并切 MyMemory；
    /// 失败回退英文显示，带缓存；新检索开始后旧任务自动停止。
    @MainActor private func translateOverviews(generation: Int) async {
        let translator = FreeTranslationService()
        for paper in papers {
            guard generation == searchGeneration, !Task.isCancelled else { return }
            if let cached = overviewCache[paper.id] {
                applyOverview(cached, to: paper.id)
                continue
            }
            let abstract = String((paper.cleanedAbstract ?? "").prefix(500))
            do {
                let chineseTitle: String
                let overview: String
                if abstract.isEmpty {
                    chineseTitle = try await translator.translateToChinese(paper.title)
                    overview = "暂无摘要。"
                } else {
                    // 标题与摘要合并一次请求（分隔标记拆分），请求数减半，降低限流概率。
                    let combined = try await translator.translateToChinese(
                        paper.title + "\n@@@\n" + abstract)
                    let parts = combined.components(separatedBy: "@@@")
                    if parts.count >= 2 {
                        chineseTitle = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                        overview = parts.dropFirst().joined(separator: " ")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        chineseTitle = combined.trimmingCharacters(in: .whitespacesAndNewlines)
                        overview = abstract
                    }
                }
                let entry = (title: chineseTitle, overview: overview)
                overviewCache[paper.id] = entry
                applyOverview(entry, to: paper.id)
            } catch {
                // 翻译失败（限流/断网）时保留英文显示，不打扰用户。
                continue
            }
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

    /// 清理 HTML、按结构化小标题切分、逐段（约 420 字符一组句子）翻译成中英对照。
    /// 翻译走免费兜底链（谷歌限流自动重试并切 MyMemory）；失败保留英文并提示重试。
    @MainActor private func generateBilingual() async {
        let sections = paper.abstractSections
        var built: [BilingualChunk] = []
        for section in sections {
            for piece in AbstractText.sentenceChunks(of: section.english) {
                built.append(BilingualChunk(sectionTitle: section.title, english: piece, chinese: nil))
            }
        }
        chunks = built
        translatedCount = 0
        translationError = nil
        guard !built.isEmpty else { return }
        isTranslating = true
        defer { isTranslating = false }
        let translator = FreeTranslationService()
        var failures = 0
        var lastError: Error?
        for index in chunks.indices {
            if Task.isCancelled { return }
            do {
                chunks[index].chinese = try await translator.translateToChinese(chunks[index].english)
                translatedCount += 1
            } catch {
                failures += 1
                lastError = error
            }
        }
        if failures > 0 {
            translationError = failures == chunks.count
                ? (lastError?.localizedDescription ?? "翻译失败，请稍后重试。")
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
                        Label("谷歌翻译免 API Key，开箱即用；限流时自动重试并切换 MyMemory 兜底。", systemImage: "checkmark.circle.fill")
                            .font(.caption).foregroundStyle(.green)
                        Text("谷歌通道为免费非官方端点，可能偶发限流；需要更稳定的专业译文时可切换到下方 AI 服务商并填写 Key。")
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
                    Button(isTesting ? "测试中…" : "测试翻译连接") { Task { await testConnection() } }
                        .disabled(isTesting)
                }
                Section("PDF 与翻译") {
                    Label("原始 PDF 下载后保存在本机", systemImage: "internaldrive")
                    Label("当前全文翻译导出为纯文本译稿", systemImage: "doc.text")
                    Label("原版排版回填、表格和图片区域识别属于后续增强模块", systemImage: "doc.richtext")
                }
                Section("数据与隐私") {
                    Text("检索使用 Europe PMC、Semantic Scholar、OpenAlex 公共 API。翻译时所选文本会发送至谷歌翻译或你配置的 AI 服务商。请勿上传含有患者身份信息的资料。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("关于") {
                    HStack { Text("版本"); Spacer(); Text("1.2.0 · iPhone").foregroundStyle(.secondary) }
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
        return mapTable[key] ?? DentalDictionary.english(forChinese: key) ?? chinese
    }
}

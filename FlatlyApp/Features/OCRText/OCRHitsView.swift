import SwiftUI
import FlatlyCore

struct OCRHitsView: View {
    let document: ScanDocument

    var body: some View {
        // The host observes saved data. Typing invalidates only the search child and never
        // decodes SwiftData OCR blobs or page images.
        let pages = document.orderedPages.map {
            OCRLineSearchIndex.SavedPage(id: $0.id, data: $0.ocrData, plainText: $0.ocrText)
        }
        OCRHitsSearch(document: document, pages: pages)
    }
}

private struct OCRHitsSearch: View {
    let document: ScanDocument
    let pages: [OCRLineSearchIndex.SavedPage]
    @State private var indexed: Indexed?
    private struct Indexed {
        let pages: [OCRLineSearchIndex.SavedPage]
        let index: OCRLineSearchIndex
    }
    private var index: OCRLineSearchIndex? {
        guard let indexed, indexed.pages == pages else { return nil }
        return indexed.index
    }
    @State private var query = ""
    @State private var response: Response?

    private struct Search: Equatable { let revision: UUID?; let term: String }
    private struct Response { let search: Search; let matches: OCRLineSearchIndex.Matches }
    private var search: Search { Search(revision: index?.revision, term: query.trimmingCharacters(in: .whitespacesAndNewlines)) }

    var body: some View {
        List {
            if let index {
                if index.searchablePages == 0 {
                    ContentUnavailableView("暂无可查找的文字", systemImage: "text.viewfinder",
                                           description: Text("请返回「提取文字」先提取扫描页文字。"))
                } else if search.term.isEmpty {
                    ContentUnavailableView("输入词语查找原文", systemImage: "magnifyingglass",
                                           description: Text("可查找已提取的 \(index.searchablePages) 页。点选结果，在原图上查看命中整行。"))
                } else if let response, response.search == search {
                    let matches = response.matches
                    if matches.hits.isEmpty {
                        ContentUnavailableView("未找到匹配行", systemImage: "magnifyingglass",
                                               description: Text("已查找 \(index.searchablePages) 页，可试试更短的词语。"))
                    } else {
                        Section {
                            Text("\(matches.groups.count) 页，命中 \(matches.hits.count) 行")
                                .accessibilityIdentifier("ocrHits.count")
                        }
                        ForEach(matches.groups) { group in
                            Section("第 \(group.pageNumber) 页") {
                                ForEach(group.range, id: \.self) { offset in
                                    let hit = matches.hits[offset]
                                    NavigationLink {
                                        OCRHitDetail(document: document, snapshot: pages, matches: matches, initial: offset)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text("第 \(hit.lineNumber) 行").font(.caption).foregroundStyle(.secondary)
                                            Text(verbatim: hit.text).lineLimit(3)
                                        }
                                    }
                                    .accessibilityIdentifier("ocrHits.result.\(hit.pageNumber).\(hit.lineNumber)")
                                }
                            }
                        }
                    }
                } else {
                    ProgressView("正在查找匹配行")
                }
            } else {
                ProgressView("正在读取已提取文字")
            }
        }
        .navigationTitle("在原图中查找")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "输入词语")
        .scrollDismissesKeyboard(.interactively)
        .task(id: pages) {
            indexed = nil
            response = nil
            guard let ready = try? await OCRLineSearchIndex.build(pages), !Task.isCancelled else { return }
            indexed = Indexed(pages: pages, index: ready)
        }
        .task(id: search) {
            let input = search
            guard let index, !input.term.isEmpty else { response = nil; return }
            do {
                try await Task.sleep(for: .milliseconds(150))
                let matches = try await index.matches(input.term)
                try Task.checkCancellation()
                response = Response(search: input, matches: matches)
            } catch { }
        }
    }
}

private struct OCRHitDetail: View {
    let document: ScanDocument
    let snapshot: [OCRLineSearchIndex.SavedPage]
    let matches: OCRLineSearchIndex.Matches
    @State private var position: Int

    init(document: ScanDocument, snapshot: [OCRLineSearchIndex.SavedPage], matches: OCRLineSearchIndex.Matches, initial: Int) {
        self.document = document
        self.snapshot = snapshot
        self.matches = matches
        _position = State(initialValue: initial)
    }

    var body: some View {
        Group {
            if document.deletedAt == nil,
               let hit = matches.hits.indices.contains(position) ? matches.hits[position] : nil,
               let page = document.orderedPages.first(where: { $0.id == hit.pageID }),
               snapshot.indices.contains(hit.pageNumber - 1), snapshot[hit.pageNumber - 1].data == page.ocrData,
               snapshot[hit.pageNumber - 1].plainText == page.ocrText, page.index == hit.pageNumber - 1,
               let group = matches.groups.first(where: { $0.id == hit.pageID }) {
                GeometryReader { geo in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            OCRHitCanvas(page: page, hits: matches.hits[group.range], selectedLine: hit.lineNumber)
                                .frame(height: min(460, max(180, geo.size.height * 0.59)))
                            Text("第 \(hit.pageNumber) 页 · 第 \(hit.lineNumber) 行").font(.headline)
                                .accessibilityIdentifier("ocrHits.location")
                            Text(verbatim: hit.text).textSelection(.enabled)
                            Text(hit.box == nil ? "此行没有可用的位置记录。" : "原图按整行标记，边框指示当前结果。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    }
                }
            } else {
                ContentUnavailableView("原页已更改", systemImage: "doc.badge.clock",
                                       description: Text("请返回查看更新后的匹配结果。"))
            }
        }
        .onChange(of: matches.hits.count) { _, count in position = min(position, max(0, count - 1)) }
        .navigationTitle("原图定位")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button { position -= 1 } label: { Label("上一行", systemImage: "chevron.left").frame(minHeight: 44) }
                    .disabled(position == 0).accessibilityIdentifier("ocrHits.previous")
                Spacer()
                Text("\(position + 1) / \(matches.hits.count)").monospacedDigit()
                Spacer()
                Button { position += 1 } label: {
                    HStack { Text("下一行"); Image(systemName: "chevron.right") }.frame(minHeight: 44)
                }.disabled(position + 1 == matches.hits.count).accessibilityIdentifier("ocrHits.next")
            }
            .padding(.horizontal).background(.bar)
        }
    }
}

private struct OCRHitCanvas: View {
    let page: ScanPage
    let hits: ArraySlice<OCRLineSearchIndex.Hit>
    let selectedLine: Int
    @Environment(AppServices.self) private var services
    @Environment(ImageCache.self) private var cache
    @State private var shown: PageVersion?
    @State private var pixels: CGSize?
    @State private var failed = false

    private struct PageVersion: Equatable { let id: UUID; let generation: Int }
    private var version: PageVersion { PageVersion(id: page.id, generation: cache.generation(for: page.id)) }
    private let dimension = 1600

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(uiColor: .secondarySystemBackground)
                if shown == version, let pixels {
                    let frame = OCRLineSearchIndex.pageRect(pixels: pixels, viewport: CGRect(origin: .zero, size: geo.size))
                    PageImageView(page: page, kind: .processed, maxDimension: dimension)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                    ForEach(hits, id: \.lineNumber) { hit in
                        if let box = hit.box, let rect = OCRLineSearchIndex.displayRect(box, on: frame) {
                            let selected = hit.lineNumber == selectedLine
                            Rectangle().fill(Color.yellow.opacity(selected ? 0.45 : 0.22))
                                .overlay {
                                    if selected { Rectangle().strokeBorder(Color.indigo, lineWidth: 2) }
                                }
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: rect.midY)
                                .zIndex(selected ? 2 : 1)
                        }
                    }
                } else if shown == version, failed {
                    Label("无法读取扫描图像", systemImage: "doc.questionmark")
                } else {
                    ProgressView()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(failed ? "无法读取扫描图像" : "第 \(page.index + 1) 页扫描图像")
        .task(id: version) {
            let target = version
            pixels = nil
            failed = false
            // Use the dimensions of the actual decoded pixels, even for old entries that
            // have no stored width or height. PageImageView reuses exactly this cached image.
            do {
                let image: CGImage
                if let cached = cache.image(pageID: target.id, kind: .processed, maxDimension: dimension) {
                    image = cached
                } else {
                    image = try await services.processor.loadImage(pageID: target.id, kind: .processed, maxDimension: dimension)
                    try Task.checkCancellation()
                    guard target == version else { return }
                    cache.store(image, pageID: target.id, kind: .processed, maxDimension: dimension)
                }
                try Task.checkCancellation()
                guard target == version else { return }
                pixels = CGSize(width: image.width, height: image.height)
                shown = target
            } catch {
                guard !Task.isCancelled, target == version else { return }
                failed = true
                shown = target
            }
        }
    }
}

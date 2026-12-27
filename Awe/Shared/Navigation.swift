// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 从通知点进来的单条作品
struct SinglePostScreen: View {
    var isFront = true
    @State private var model: FeedModel

    init(id: String, isFront: Bool) {
        self.isFront = isFront
        _model = State(initialValue: FeedModel { _ in ([try await AweClient.shared.post(id)], nil) })
    }

    var body: some View { WatchScreen(model: model, isFront: isFront) }
}

/// 分页列表的数据：主页、收藏、搜索结果共用
@MainActor
@Observable
final class Paged<Item: Identifiable & Sendable> {
    private(set) var items: [Item] = []
    private(set) var isLoading = false
    private(set) var error: AweError?
    private(set) var hasLoaded = false
    @ObservationIgnored private(set) var cursor: String?
    private(set) var hasMore = true
    @ObservationIgnored let fetch: (String?) async throws -> Page<Item>

    /// items：手上已经有的，先放上，往下划再接着拉
    init(_ items: [Item] = [], fetch: @escaping (String?) async throws -> Page<Item>) {
        self.fetch = fetch
        self.items = items
        hasLoaded = !items.isEmpty
        cursor = items.isEmpty ? nil : "more"
    }

    func loadMore() async {
        guard !isLoading, hasMore else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let p = try await fetch(cursor)
            // 同一批里也可能有重复的
            var seen = Set(items.map(\.id))
            items += p.items.filter { seen.insert($0.id).inserted }
            cursor = p.next
            hasMore = p.next != nil && !(p.items.isEmpty && hasLoaded)
            error = nil
            hasLoaded = true
        } catch is CancellationError {
        } catch { self.error = error as? AweError ?? .failed(error.localizedDescription); hasLoaded = true }
    }

    /// 换一批。新的来了才换掉旧的，中间不空着
    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        guard let p = try? await fetch(nil), !p.items.isEmpty else { return }
        var seen = Set<Item.ID>()
        let fresh = p.items.filter { seen.insert($0.id).inserted }
        withAnimation(.smooth(duration: 0.3)) { items = fresh }
        cursor = p.next
        hasMore = p.next != nil
        error = nil
        hasLoaded = true
    }

    func reload() async {
        items = []
        cursor = nil
        hasMore = true
        error = nil
        hasLoaded = false
        await loadMore()
    }

    func retry() async { error = nil; await loadMore() }
}

extension Paged where Item == Post {
    /// 从第几条起当成一条流来看、来听，拉到底了接着拉
    func feed(from i: Int, name: String) -> FeedModel {
        let m = FeedModel(posts: items, start: i, hasMore: hasMore) { _ in
            let before = Set(self.items.map(\.id))
            await self.loadMore()
            return (self.items.filter { !before.contains($0.id) }, self.hasMore ? "more" : nil)
        }
        m.name = name
        return m
    }
}

/// 主页、收藏里是一格格封面，搜索结果和「猜你想看」是卡片
struct PostGrid: View {
    let list: Paged<Post>
    enum Style {
        case covers, cards
        /// 图文笔记：宽屏上点开就带着正文和评论
        case notes
    }
    var style: Style = .covers
    var emptyText = "暂无作品"
    /// 这一批叫什么
    var name = "作品"
    @Namespace private var zoom
    @State private var shelf = Shelf()
    @Environment(Router.self) private var router

    var body: some View {
        Group {
            if style == .covers { covers } else {
                CardWall(posts: list.items, shelf: shelf, zoom: zoom, open: open) { await list.loadMore() }
                    .task { if style == .notes, !list.hasLoaded { await list.loadMore() } }
            }
        }
        // 先撑出高度再放提示：空网格高度是 0，提示会被压没
        .frame(maxWidth: .infinity, minHeight: list.items.isEmpty ? 320 : 0, alignment: .top)
        .overlay { if list.items.isEmpty { state } }
    }

    private func open(_ i: Int) {
        let list = list
        let model = list.feed(from: i, name: name)
        model.opensDetail = style == .notes
        router.open(.watch(model, zoom))
    }

    private var covers: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 118, maximum: 220), spacing: 2)], spacing: 2) {
            ForEach(Array(list.items.enumerated()), id: \.element.id) { i, post in
                Button { open(i) } label: { RemoteImage(url: post.poster, pixels: 500).aspectRatio(3 / 4, contentMode: .fit).contentShape(.rect) }
                    .buttonStyle(.plain)
                    .matchedTransitionSource(id: post.id, in: zoom) { $0.clipShape(.rect(cornerRadius: 0)) }
                    .accessibilityLabel(post.caption)
                    .onAppear { if post.id == list.items.last?.id { Task { await list.loadMore() } } }
            }
        }
    }

    @ViewBuilder private var state: some View {
        if let e = list.error {
            if case .needsLogin = e {
                ContentUnavailableView { Label("登录后查看", systemImage: "person.crop.circle") } actions: {
                    Button("登录") { router.showsLogin = true }.buttonStyle(.glass)
                }
            } else {
                ContentUnavailableView { Label("无法加载", systemImage: "wifi.exclamationmark") } description: { Text(e.localizedDescription) } actions: {
                    Button("重试") { Task { await list.retry() } }.buttonStyle(.glass)
                }
            }
        } else if list.hasLoaded, !list.isLoading {
            Text(emptyText).foregroundStyle(.secondary)
        } else { ProgressView() }
    }
}

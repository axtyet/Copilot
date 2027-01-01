import PhotosUI
import SwiftUI

/// 本集评论：点赞、回复、展开回复、发评论（文字、表情、一张图）
struct HGCommentPanel: View {
    let series: HGSeries
    let episode: HGEpisode
    var total: Int?
    let onClose: (() -> Void)?
    var fillsPane = false
    var trailingInset: CGFloat = 0
    var horizontalStatus = false
    /// 横屏侧滑面板：整块（含列表）右滑都能关；标题栏顶部让出状态栏，关闭键放左边不被信号 / 电量挡
    var swipeRightClosesAnywhere = false

    @State private var store = HGCommentStore()
    @State private var cover: Cover?
    @State private var showLogin = false
    @State private var target: HGCommentTarget?
    @State private var draft = ""
    @State private var picture: UIImage?

    private enum Cover: Identifiable {
        case composer(HGCommentComposer.Start), image(URL)
        var id: String { switch self { case .composer: "composer"; case .image(let u): u.absoluteString } }
    }

    private static let hint = "有趣评论千千万，不如你也来一条？"
    private var count: Int? { (total ?? store.total).map { $0 + store.added } }
    private var safeBottom: CGFloat {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.safeAreaInsets.bottom ?? 0
    }

    var body: some View {
        VStack(spacing: 0) {
            heading
            list
            inputBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(fillsPane ? Color(uiColor: .secondarySystemBackground) : .clear)
        .environment(\.colorScheme, .dark)
        .clipped()
        .modifier(DYPanelDismissGesture(isAtTop: false, allowsSwipeRight: swipeRightClosesAnywhere,
                                        onClose: swipeRightClosesAnywhere ? onClose : nil))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hg.comments.panel")
        .task(id: episode.vid) {
            target = nil; draft = ""; picture = nil
            await store.load(series: series.series_id, vid: episode.vid)
        }
        .fullScreenCover(item: $cover) { c in
            switch c {
            case .composer(let start):
                HGCommentComposer(text: $draft, picture: $picture,
                                  placeholder: target.map { "回复 \($0.name)" } ?? Self.hint, start: start, onSend: send)
                    .presentationBackground(.clear)
            case .image(let url): HGCommentImageViewer(url: url)
            }
        }
        .sheet(isPresented: $showLogin) { HGLoginSheet { showLogin = false }.presentationDetents([.large]) }
        .alert("没有成功", isPresented: Binding(get: { store.failure != nil }, set: { if !$0 { store.failure = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(store.failure ?? "") }
    }

    // MARK: - 列表

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if let error = store.error {
                    Text(error).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                } else if store.loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if store.items.isEmpty {
                    Text("本集还没有评论").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
                ForEach(store.items) { item in
                    VStack(alignment: .leading, spacing: 12) {
                        row(item, parent: nil)
                        thread(item).padding(.leading, 42)
                    }
                }
                if store.hasMore {
                    ProgressView().frame(maxWidth: .infinity).task(id: store.pageKey) { await store.loadMore() }
                }
            }
            .padding(.horizontal, 16).padding(.trailing, trailingInset).padding(.vertical, 16)
        }
        .accessibilityIdentifier("hg.comments.list")
    }

    private func row(_ item: HGReview, parent: HGReview?) -> some View {
        HGReviewRow(review: item, compact: parent != nil,
                    onLike: item.cid == nil ? nil : { signedIn { Task { await store.toggleLike(item, parent: parent) } } },
                    onReply: item.cid == nil ? nil : { reply(to: item, parent: parent) },
                    onImage: { cover = .image($0) })
    }

    @ViewBuilder private func thread(_ item: HGReview) -> some View {
        if let cid = item.cid {
            let t = store.threads[cid]
            if let t, t.open { ForEach(t.items) { row($0, parent: item) } }
            let left = max(0, (item.replies ?? 0) - (t?.open == true ? t?.items.count ?? 0 : 0))
            if t?.loading == true {
                ProgressView().controlSize(.small)
            } else if t?.open == true, t?.hasMore != true {
                threadButton("收起", icon: "chevron.up") { store.collapse(cid) }
            } else if left > 0 || t?.hasMore == true {
                threadButton(t?.open == true ? "展开更多回复" : "展开\(left)条回复", icon: "chevron.down") { Task { await store.expand(cid) } }
            }
        }
    }

    private func threadButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Rectangle().fill(.secondary.opacity(0.4)).frame(width: 22, height: 0.5)
                Text(title)
                Image(systemName: icon).font(.system(size: 9, weight: .semibold))
            }
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            .frame(minHeight: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 发评论

    private var inputBar: some View {
        HStack(spacing: 6) {
            Button { compose(.keyboard) } label: {
                Group {
                    if draft.isEmpty || target != nil { Text(Self.hint).foregroundStyle(.secondary) }
                    else { HGEmoji.text(draft, side: 18).foregroundStyle(.primary) }
                }
                .font(.subheadline).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .padding(.horizontal, 14)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
            }
            .accessibilityLabel("发评论")
            .accessibilityIdentifier("hg.comments.input")
            if store.sending {
                ProgressView().frame(width: 40, height: 40).accessibilityLabel("正在发送")
            } else {
                barIcon("photo", label: "图片") { compose(.photo) }
                barIcon("face.smiling", label: "表情") { compose(.emoji) }
            }
        }
        .buttonStyle(.plain)
        .disabled(store.sending)
        .padding(.leading, 16).padding(.trailing, 10 + trailingInset)
        .padding(.top, 8).padding(.bottom, max(8, safeBottom))
        .overlay(alignment: .top) { Divider() }
    }

    private func barIcon(_ name: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 21)).foregroundStyle(.primary)
                .frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private func signedIn(_ then: () -> Void) {
        if HGAPI.hasLogin { then() } else { showLogin = true }
    }

    private func aim(_ t: HGCommentTarget?) {
        if t != target { target = t; draft = ""; picture = nil }
    }

    private func compose(_ start: HGCommentComposer.Start) {
        signedIn { aim(nil); cover = .composer(start) }
    }

    private func reply(to item: HGReview, parent: HGReview?) {
        guard !store.sending, let cid = (parent ?? item).cid else { return }
        signedIn {
            aim(HGCommentTarget(comment: cid, reply: parent == nil ? nil : item, name: item.author.isEmpty ? "红果用户" : item.author))
            cover = .composer(.keyboard)
        }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines), pic = picture, to = target, vid = episode.vid
        Task {
            // 没发出去就留着草稿，点开还能接着发
            if await store.send(text, picture: pic, to: to), episode.vid == vid, target == to { draft = ""; picture = nil; target = nil }
        }
    }

    // MARK: - 标题栏

    private var title: some View {
        Text(count.map { $0 > 0 ? "\(DDMedia.count($0)) 条评论" : "评论" } ?? "评论")
            .font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("hg.comments.title")
    }

    @ViewBuilder private var closeButton: some View {
        if let onClose {
            Button(action: onClose) {
                Image(systemName: "xmark").font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭评论")
            .accessibilityIdentifier("hg.comments.close")
        }
    }

    private var heading: some View {
        VStack(spacing: 0) {
            Group {
                if horizontalStatus {
                    // 关闭键在左（右上角是信号 / 电量），整行压在状态栏下面
                    HStack(spacing: 4) { closeButton; title; Spacer(minLength: 0) }
                        .frame(minHeight: 44)
                        .padding(.top, DYDuoMetrics.windowSafeTop)
                } else {
                    ZStack(alignment: .trailing) { title.frame(maxWidth: .infinity); closeButton }
                        .frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 16)
            .padding(.trailing, trailingInset)
            Divider()
        }
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
        .modifier(DYPanelDismissGesture(allowsSwipeRight: true, onClose: onClose))
    }
}

/// 正在回复谁：comment 是楼主那条，reply 是楼里被回复的那条
struct HGCommentTarget: Equatable { let comment: String; let reply: HGReview?; let name: String }

@MainActor @Observable final class HGCommentStore {
    struct Thread { var items: [HGReview] = []; var cursor = ""; var hasMore = true; var open = false; var loading = false }

    private(set) var items: [HGReview] = []
    private(set) var total: Int?
    private(set) var added = 0
    private(set) var hasMore = false
    private(set) var loading = false
    private(set) var sending = false
    private(set) var error: String?
    private(set) var threads: [String: Thread] = [:]
    var failure: String?

    private var series = ""
    private var vid = ""
    private var cursor = ""
    /// 核心拿不到时退回旧接口，用它自己的翻页
    private var legacyNext: Int?
    var pageKey: String { "\(vid)|\(cursor)|\(legacyNext ?? -1)" }

    func load(series: String, vid: String) async {
        self.series = series; self.vid = vid
        items = []; threads = [:]; total = nil; added = 0; cursor = ""; legacyNext = nil; hasMore = false; error = nil
        loading = true
        do {
            let p = try await HGAPI.commentList(series: series, vid: vid)
            guard self.vid == vid, !Task.isCancelled else { return }
            items = unique(p.items); total = p.total; cursor = p.cursor; hasMore = p.hasMore
        } catch {
            do {
                let p = try await HGAPI.comments(series: series, vid: vid)
                guard self.vid == vid, !Task.isCancelled else { return }
                items = unique(p.items); total = p.total; cursor = p.cursor ?? ""; legacyNext = p.next ?? 0
                hasMore = p.hasMore == true && !p.items.isEmpty
            } catch {
                guard self.vid == vid, !Task.isCancelled else { return }
                self.error = "评论暂时打不开，稍后再试"
            }
        }
        loading = false
    }

    func loadMore() async {
        guard hasMore, !loading else { return }
        let key = pageKey
        do {
            if let next = legacyNext {
                let p = try await HGAPI.comments(series: series, vid: vid, offset: next, cursor: cursor.isEmpty ? nil : cursor)
                guard key == pageKey else { return }
                items += unique(p.items); cursor = p.cursor ?? ""; legacyNext = p.next ?? 0
                hasMore = p.hasMore == true && !p.items.isEmpty && key != pageKey
            } else {
                let p = try await HGAPI.commentList(series: series, vid: vid, cursor: cursor)
                guard key == pageKey else { return }
                items += unique(p.items); cursor = p.cursor
                hasMore = p.hasMore && !p.items.isEmpty && key != pageKey
            }
        } catch { if key == pageKey, !Task.isCancelled { hasMore = false } }
    }

    private func unique(_ new: [HGReview]) -> [HGReview] {
        var seen = Set(items.map(\.id))
        return new.filter { seen.insert($0.id).inserted }
    }

    func collapse(_ cid: String) { threads[cid]?.open = false }

    func expand(_ cid: String) async {
        var t = threads[cid] ?? Thread()
        guard !t.loading else { return }
        // 收起过的直接再打开，不重拉
        if !t.open, !t.items.isEmpty { t.open = true; threads[cid] = t; return }
        t.open = true; t.loading = true; threads[cid] = t
        let v = vid
        do {
            let p = try await HGAPI.commentReplies(series: series, vid: v, comment: cid, cursor: t.cursor)
            guard v == vid, var now = threads[cid] else { return }
            let seen = Set(now.items.map(\.id))
            now.items += p.items.filter { !seen.contains($0.id) }
            now.cursor = p.cursor; now.hasMore = p.hasMore && !p.items.isEmpty; now.loading = false
            threads[cid] = now
        } catch {
            guard v == vid else { return }
            threads[cid]?.loading = false
            if threads[cid]?.items.isEmpty == true { threads[cid]?.open = false }
            failure = error.localizedDescription
        }
    }

    func toggleLike(_ item: HGReview, parent: HGReview?) async {
        guard let cid = item.cid else { return }
        let on = item.liked != true
        setLike(cid, parent: parent?.cid, on: on)
        do { try await HGAPI.likeComment(cid, liked: on, isReply: parent != nil) }
        catch { setLike(cid, parent: parent?.cid, on: !on); failure = error.localizedDescription }
    }

    private func setLike(_ cid: String, parent: String?, on: Bool) {
        func flip(_ r: inout HGReview) {
            guard (r.liked == true) != on else { return }
            r.liked = on; r.likes = max(0, (r.likes ?? 0) + (on ? 1 : -1))
        }
        if let parent {
            if let i = threads[parent]?.items.firstIndex(where: { $0.cid == cid }) { flip(&threads[parent]!.items[i]) }
        } else if let i = items.firstIndex(where: { $0.cid == cid }) { flip(&items[i]) }
    }

    func send(_ text: String, picture: UIImage?, to: HGCommentTarget?) async -> Bool {
        guard !sending else { return false }
        sending = true; defer { sending = false }
        let v = vid
        do {
            let jpeg = try picture.map { img -> Data in
                guard let d = Self.jpeg(img) else { throw HGError.message("这张图片用不了，换一张试试") }
                return d
            }
            var r = try await HGAPI.sendComment(series: series, vid: v, text: text, jpeg: jpeg, comment: to?.comment, reply: to?.reply)
            guard v == vid else { return true }
            if r.author.isEmpty { r = r.named("我") }
            added += 1
            if let to {
                if to.reply != nil, r.replyTo == nil { r.replyTo = to.name }
                var t = threads[to.comment] ?? Thread()
                let known = items.first { $0.cid == to.comment }?.replies ?? 0
                if t.items.isEmpty, known == 0 { t.hasMore = false }
                t.items.append(r); t.open = true; threads[to.comment] = t
                if let i = items.firstIndex(where: { $0.cid == to.comment }) { items[i].replies = known + 1 }
            } else { items.insert(r, at: 0) }
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }

    /// 长边压到 2048，再转 JPEG
    private static func jpeg(_ img: UIImage) -> Data? {
        let k = min(1, 2048 / max(img.size.width, img.size.height, 1))
        let size = CGSize(width: img.size.width * k, height: img.size.height * k)
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
            .jpegData(compressionQuality: 0.85)
    }
}

private extension HGReview {
    func named(_ name: String) -> HGReview {
        HGReview(author: name, avatar: avatar, content: content, created_at: created_at, likes: likes, cid: cid, uid: uid,
                 liked: liked, replies: replies, images: images, replyTo: replyTo)
    }
}

private struct HGReviewRow: View {
    let review: HGReview
    let compact: Bool
    let onLike: (() -> Void)?
    let onReply: (() -> Void)?
    let onImage: (URL) -> Void

    private var liked: Bool { review.liked == true }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            HGCachedImage(url: review.avatar.flatMap(URL.init(string:))) { Color.primary.opacity(0.08) }
                .frame(width: compact ? 24 : 32, height: compact ? 24 : 32).clipShape(Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text((review.author.isEmpty ? "红果用户" : review.author) + (review.replyTo.map { " 回复 \($0)" } ?? ""))
                    .font(.caption.weight(.semibold)).foregroundStyle(.primary.opacity(0.6)).lineLimit(1)
                if !review.content.isEmpty {
                    HGEmoji.text(review.content, side: 19).font(.subheadline).foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(review.content)
                }
                ForEach(review.images ?? [], id: \.self) { picture($0) }
                HStack(spacing: 14) {
                    if let t = review.created_at, t > 0 { Text(Self.time(t / 1000)).foregroundStyle(.secondary) }
                    if let onReply {
                        Button(action: onReply) {
                            Text("回复").fontWeight(.medium).foregroundStyle(.primary.opacity(0.75))
                                .frame(minWidth: 36, minHeight: 26, alignment: .leading).contentShape(Rectangle())
                        }
                    }
                }
                .font(.caption2)
            }
            .contextMenu { Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = review.content } }
            Spacer(minLength: 4)
            Button { onLike?() } label: {
                VStack(spacing: 2) {
                    Image(systemName: liked ? "heart.fill" : "heart").font(.footnote)
                    Text(DDMedia.count(max(0, review.likes ?? 0))).font(.caption2)
                }
                .foregroundStyle(liked ? AnyShapeStyle(HGTheme.accent) : AnyShapeStyle(.secondary))
                .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle())
            }
            .disabled(onLike == nil)
            .accessibilityLabel(liked ? "取消点赞" : "点赞")
            .accessibilityValue("\(review.likes ?? 0)")
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func picture(_ p: HGReviewImage) -> some View {
        if let url = URL(string: p.url) {
            let ratio = p.width > 0 && p.height > 0 ? min(2, max(0.5, p.width / p.height)) : 1
            Button { onImage(url) } label: {
                Color.primary.opacity(0.08)
                    .overlay { HGCachedImage(url: url) { Color.clear } }
                    .frame(width: ratio >= 1 ? 140 : 140 * ratio, height: ratio >= 1 ? 140 / ratio : 140)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("评论图片")
        }
    }

    static func time(_ ts: Double) -> String {
        let d = Date().timeIntervalSince1970 - ts
        if d < 3600 { return "\(max(1, Int(d / 60)))分钟前" }
        if d < 86400 { return "\(Int(d / 3600))小时前" }
        if d < 86400 * 30 { return "\(Int(d / 86400))天前" }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: ts))
    }
}

private struct HGCommentImageViewer: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            HGCachedImage(url: url, fit: true) { ProgressView().tint(.white) }
        }
        .contentShape(Rectangle())
        .onTapGesture { dismiss() }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("关闭图片")
    }
}

/// 发评论输入栏，跟发弹幕那个同一套表情和输入框，多一个图片
struct HGCommentComposer: View {
    enum Start { case keyboard, emoji, photo }
    @Binding var text: String
    @Binding var picture: UIImage?
    let placeholder: String
    let start: Start
    let onSend: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var input = HGEmojiInput()
    @State private var showEmoji = false
    @State private var picking = false
    @State private var pick: PhotosPickerItem?
    @State private var badPicture = false

    private static let limit = 200
    private var count: Int { text.trimmingCharacters(in: .whitespacesAndNewlines).count }
    private var canSend: Bool { (count > 0 || picture != nil) && count <= Self.limit }
    private var scheme: ColorScheme {
        let w = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow
        return w?.traitCollection.userInterfaceStyle == .light ? .light : .dark
    }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.contentShape(Rectangle()).onTapGesture { dismiss() }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                if let picture { thumbnail(picture) }
                if badPicture { Text("这张图片打不开，换一张试试").font(.caption).foregroundStyle(HGTheme.accent) }
                inputRow
                HGEmojiQuickRow(input: input)
                if showEmoji { HGEmojiPanel(input: input) }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background {
                UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18, style: .continuous)
                    .fill(HGTheme.surface).ignoresSafeArea(edges: .bottom)
            }
        }
        .environment(\.colorScheme, scheme)
        .dyDisableVerticalToolbar()
        .photosPicker(isPresented: $picking, selection: $pick, matching: .images)
        .onAppear {
            if start == .emoji { showEmoji = true }
            if start == .photo { picking = true }
        }
        .onChange(of: input.focused) { _, on in if on { showEmoji = false } }
        .onChange(of: pick) { _, item in
            guard let item else { return }
            pick = nil
            Task {
                let img = (try? await item.loadTransferable(type: Data.self)).flatMap { UIImage(data: $0) }
                badPicture = img == nil
                if let img { picture = img }
            }
        }
    }

    private func thumbnail(_ img: UIImage) -> some View {
        Image(uiImage: img).resizable().scaledToFill().frame(width: 72, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Button { picture = nil } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 18)).foregroundStyle(.white, .black.opacity(0.6))
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("去掉图片")
            }
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            HStack(alignment: .bottom, spacing: 0) {
                HGEmojiTextView(text: $text, input: input, label: "评论内容", autoFocus: start == .keyboard, onSend: send)
                    .overlay(alignment: .leading) {
                        if text.isEmpty {
                            Text(placeholder).font(.system(size: 16)).foregroundStyle(HGTheme.textTertiary).lineLimit(1)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                if count > Self.limit {
                    Text("\(count)/\(Self.limit)").font(.caption2.monospacedDigit()).foregroundStyle(HGTheme.accent).frame(height: 40)
                }
                icon("photo", label: "图片") { picking = true }
                icon(showEmoji ? "keyboard" : "face.smiling", label: showEmoji ? "键盘" : "表情") {
                    if showEmoji { input.focus() } else { showEmoji = true; input.blur() }
                }
            }
            .padding(.leading, 12).padding(.trailing, 4)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(HGTheme.tileOffFill))
            Button(action: send) {
                Text("发表").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 15).frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(HGTheme.accent.opacity(canSend ? 1 : 0.35)))
                    .frame(height: 40)
            }
            .disabled(!canSend)
            .accessibilityIdentifier("hg.comments.send")
        }
        .buttonStyle(.plain)
    }

    private func icon(_ name: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 20)).foregroundStyle(HGTheme.textPrimary)
                .frame(width: 36, height: 40).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private func send() {
        guard canSend else { return }
        dismiss()
        onSend()
    }
}

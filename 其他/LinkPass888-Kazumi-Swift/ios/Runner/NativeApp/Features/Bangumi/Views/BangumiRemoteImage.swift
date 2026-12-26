import SwiftUI

struct BangumiRemoteImage: View {
    let url: String
    var contentMode: ContentMode = .fill
    var networkLoadEnabled = true
    var reloadToken = 0
    var maxPixelSize: Int? = nil

    @State private var image: UIImage?
    @State private var pixelSize: Int
    @State private var attempt = 0

    init(
        url: String,
        contentMode: ContentMode = .fill,
        networkLoadEnabled: Bool = true,
        reloadToken: Int = 0,
        maxPixelSize: Int? = nil,
        targetSize: CGSize? = nil
    ) {
        self.url = url
        self.contentMode = contentMode
        self.networkLoadEnabled = networkLoadEnabled
        self.reloadToken = reloadToken
        self.maxPixelSize = maxPixelSize
        let defaultSize = KazumiImageLoader.pixelSize(for: targetSize ?? CGSize(width: 200, height: 300))
        let size = maxPixelSize.map { min(defaultSize, max(64, $0)) } ?? defaultSize
        _pixelSize = State(initialValue: size)
        let initial = KazumiImageLoader.shared.cachedImage(for: url, pixelSize: size)
            ?? KazumiImageLoader.shared.cachedImage(for: url, pixelSize: 120)
        _image = State(initialValue: initial)
    }

    private var key: String { KazumiImageLoader.cacheKey(for: url) }

    var body: some View {
        ZStack {
            placeholderBackground

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholderSymbol
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onGeometryChange(for: Int.self) { proxy in
            let measured = KazumiImageLoader.pixelSize(for: proxy.size)
            if let cap = maxPixelSize {
                return min(measured, max(64, cap))
            }
            return measured
        } action: { newValue in
            guard newValue != pixelSize else { return }
            let needsUpgrade: Bool
            if let current = image {
                let currentLongest = Int(max(current.size.width * current.scale, current.size.height * current.scale))
                needsUpgrade = newValue > currentLongest + 100
            } else {
                needsUpgrade = true
            }
            pixelSize = newValue
            if needsUpgrade { attempt += 1 }
        }
        .onChange(of: key) { _, newKey in
            guard !newKey.isEmpty else {
                image = nil
                return
            }
            if let cached = KazumiImageLoader.shared.cachedImage(for: url, pixelSize: pixelSize)
                ?? KazumiImageLoader.shared.cachedImage(for: url, pixelSize: 120) {
                image = cached
            } else {
                image = nil
            }
        }
        .task(id: "\(key)#\(attempt)#\(reloadToken)") {
            await loadIfNeeded()
        }
    }

    private var placeholderBackground: some View {
        Rectangle()
            .fill(.quinary)
    }

    private var placeholderSymbol: some View {
        Image(systemName: "movieclapper")
            .font(.title3)
            .foregroundStyle(.tertiary)
    }

    private func loadIfNeeded() async {
        guard !key.isEmpty else { return }
        if let cached = KazumiImageLoader.shared.cachedImage(for: url, pixelSize: pixelSize) {
            image = cached
            return
        }
        if !networkLoadEnabled {
            if await KazumiImageLoader.shared.loadFromDisk(url, pixelSize: pixelSize),
               let cached = KazumiImageLoader.shared.cachedImage(for: url, pixelSize: pixelSize) {
                withAnimation(.easeOut(duration: 0.15)) {
                    image = cached
                }
            }
            return
        }
        _ = await KazumiImageLoader.shared.load(url, pixelSize: pixelSize)
        if let cached = KazumiImageLoader.shared.cachedImage(for: url, pixelSize: pixelSize) {
            withAnimation(.easeOut(duration: 0.15)) {
                image = cached
            }
        }
    }
}

struct KazumiAvatar: View {
    let url: String
    var size: CGFloat = 40
    var focus: CGFloat = 0.18

    @State private var image: UIImage?

    init(url: String, size: CGFloat = 40, focus: CGFloat = 0.18) {
        self.url = url
        self.size = size
        self.focus = focus
        let pixels = KazumiImageLoader.pixelSize(for: CGSize(width: size, height: size))
        _image = State(initialValue: KazumiImageLoader.shared.cachedImage(for: url, pixelSize: pixels))
    }

    private var key: String { KazumiImageLoader.cacheKey(for: url) }

    var body: some View {
        ZStack {
            Circle().fill(.quinary)

            if let image, image.size.width > 0, image.size.height > 0 {
                let scale = max(size / image.size.width, size / image.size.height)
                let width = image.size.width * scale
                let height = image.size.height * scale
                Image(uiImage: image)
                    .resizable()
                    .frame(width: width, height: height)
                    .offset(y: (height - size) * (0.5 - focus))
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.42))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: key) {
            await loadIfNeeded()
        }
    }

    private func loadIfNeeded() async {
        guard !key.isEmpty, image == nil else { return }
        let pixels = KazumiImageLoader.pixelSize(for: CGSize(width: size, height: size))
        _ = await KazumiImageLoader.shared.load(url, pixelSize: pixels)
        guard !Task.isCancelled else { return }
        if let cached = KazumiImageLoader.shared.cachedImage(for: url, pixelSize: pixels) {
            withAnimation(.easeOut(duration: 0.15)) {
                image = cached
            }
        }
    }
}


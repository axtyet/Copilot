import CoolapkKit
import SwiftUI

public struct RemoteImageView: View {
    public let url: String
    public var maxPixelSize: CGFloat?
    public var contentMode: ContentMode = .fill
    public var honorHDR: Bool = false
    public var preserveHTTP: Bool = false
    public var onImageLoaded: ((CGSize) -> Void)? = nil
    public var onImageFailed: (() -> Void)? = nil

    @State private var loaded: LoadedImageResult?
    @State private var loadedKey: String = ""
    @State private var didFail = false

    public init(
        url: String,
        maxPixelSize: CGFloat? = nil,
        contentMode: ContentMode = .fill,
        honorHDR: Bool = false,
        preserveHTTP: Bool = false,
        onImageLoaded: ((CGSize) -> Void)? = nil,
        onImageFailed: (() -> Void)? = nil
    ) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if preserveHTTP {
            self.url = trimmed.hasPrefix("//") ? "https:" + trimmed : trimmed
        } else {
            self.url = coolapkNormalizedURL(trimmed)
        }
        self.maxPixelSize = maxPixelSize
        self.contentMode = contentMode
        self.honorHDR = honorHDR
        self.preserveHTTP = preserveHTTP
        self.onImageLoaded = onImageLoaded
        self.onImageFailed = onImageFailed
    }

    private func resolveActiveLoaded(taskKey: String, shouldHDR: Bool) -> LoadedImageResult? {
        if loadedKey == taskKey, let loaded {
            return loaded
        }
        if let exact = ImagePipeline.cachedImageSync(urlString: url, maxPixelSize: maxPixelSize, preferHDR: shouldHDR, preserveHTTP: preserveHTTP) {
            return exact
        }
        if let anyCached = ImagePipeline.cachedAnyImageSync(urlString: url, preserveHTTP: preserveHTTP) {
            return anyCached
        }
        return loaded
    }

    public var body: some View {
        let shouldHDR = honorHDR && !UserDefaults.standard.bool(forKey: "settings.disableHDR")
        let taskKey = "\(url)|\(Int(maxPixelSize ?? 0))|\(shouldHDR)"
        let activeLoaded = resolveActiveLoaded(taskKey: taskKey, shouldHDR: shouldHDR)

        Group {
            if let activeLoaded {
                let base = Image(uiImage: activeLoaded.image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                if shouldHDR && activeLoaded.hasHDRGainMap {
                    base.allowedDynamicRange(.high)
                } else {
                    base.allowedDynamicRange(.standard)
                }
            } else if didFail {
                Color(.secondarySystemFill)
                    .overlay {
                        Image(systemName: "photo")
                            .foregroundStyle(.tertiary)
                    }
            } else {
                Color(.secondarySystemFill)
            }
        }
        .task(id: taskKey) {
            guard !url.isEmpty else {
                loadedKey = taskKey
                if loaded == nil {
                    didFail = true
                }
                return
            }
            if loadedKey == taskKey, loaded != nil {
                return
            }
            if let sync = ImagePipeline.cachedImageSync(urlString: url, maxPixelSize: maxPixelSize, preferHDR: shouldHDR, preserveHTTP: preserveHTTP) {
                loadedKey = taskKey
                loaded = sync
                didFail = false
                onImageLoaded?(sync.image.size)
                return
            }
            if let anyCached = ImagePipeline.cachedAnyImageSync(urlString: url, preserveHTTP: preserveHTTP), loaded == nil {
                loaded = anyCached
                onImageLoaded?(anyCached.image.size)
            }
            didFail = false
            let fetched = await ImagePipeline.shared.loadImage(urlString: url, maxPixelSize: maxPixelSize, preferHDR: shouldHDR, preserveHTTP: preserveHTTP)
            guard !Task.isCancelled else { return }
            if let fetched {
                var tx = Transaction(animation: nil)
                tx.disablesAnimations = true
                withTransaction(tx) {
                    loadedKey = taskKey
                    loaded = fetched
                }
                onImageLoaded?(fetched.image.size)
            } else if loaded == nil {
                loadedKey = taskKey
                didFail = true
                onImageFailed?()
            }
        }
    }
}

public struct AvatarView: View {
    public let url: String
    public var size: CGFloat = 36
    public var fallbackSystemImage: String? = nil
    public var fallbackTint: Color = .accentColor

    public init(
        url: String,
        size: CGFloat = 36,
        fallbackSystemImage: String? = nil,
        fallbackTint: Color = .accentColor
    ) {
        self.url = coolapkNormalizedURL(url.trimmingCharacters(in: .whitespacesAndNewlines))
        self.size = size
        self.fallbackSystemImage = fallbackSystemImage
        self.fallbackTint = fallbackTint
    }

    public var body: some View {
        Group {
            if url.isEmpty {
                Circle()
                    .fill(fallbackTint.opacity(0.16))
                    .overlay {
                        Image(systemName: fallbackSystemImage ?? "person.fill")
                            .font(.system(size: max(10, size * 0.46), weight: .semibold))
                            .foregroundStyle(fallbackTint)
                    }
            } else {
                // Use a unified 240px decode target across all avatar sizes (28pt..64pt) so navigating
                // from feed rows, comments, or chat bubbles into UserDetailView always hits NSCache synchronously.
                RemoteImageView(url: url, maxPixelSize: 240)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay {
            Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
    }
}

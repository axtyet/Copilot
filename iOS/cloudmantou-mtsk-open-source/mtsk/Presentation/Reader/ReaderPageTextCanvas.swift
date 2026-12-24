//
//  ReaderPageTextCanvas.swift
//  mtsk
//
//  Created by Codex on 2026/5/4.
//

import SwiftUI

#if canImport(UIKit)
import UIKit

struct ReaderPageTextCanvas: UIViewRepresentable {
    let text: String
    let attributedText: ReaderAttributedText?
    let textFingerprint: String
    let pageRange: ReaderPageRange
    let fontName: String
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let alignment: NSTextAlignment
    let typography: ReaderTypographySettings
    let textColor: Color
    let readerBackgroundColor: Color
    var prefetchConfigurations: [ReaderPageTextRenderConfiguration] = []

    func makeUIView(context: Context) -> ReaderPageTextRenderView {
        let view = ReaderPageTextRenderView()
        view.isOpaque = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: ReaderPageTextRenderView, context: Context) {
        uiView.configure(
            ReaderPageTextRenderConfiguration(
                text: text,
                attributedText: attributedText,
                textFingerprint: textFingerprint,
                pageRange: pageRange,
                fontName: fontName,
                fontSize: fontSize,
                lineSpacing: lineSpacing,
                alignment: alignment,
                typography: typography,
                textColor: UIColor(textColor),
                backgroundColor: UIColor(readerBackgroundColor)
            ),
            prefetchConfigurations: prefetchConfigurations
        )
    }
}

final class ReaderPageTextRenderView: UIView {
    private var configuration = ReaderPageTextRenderConfiguration.empty
    private var prefetchConfigurations: [ReaderPageTextRenderConfiguration] = []
    private var requestedRenderSignature = ""
    private var displayedRenderSignature = ""
    private var renderGeneration = 0
    private var shouldPrefetchOnNextRender = false

    func configure(_ configuration: ReaderPageTextRenderConfiguration) {
        configure(configuration, prefetchConfigurations: [])
    }

    func configure(
        _ configuration: ReaderPageTextRenderConfiguration,
        prefetchConfigurations: [ReaderPageTextRenderConfiguration]
    ) {
        let nextSignature = configuration.signature
        let prefetchChanged = prefetchConfigurations.map(\.signature) != self.prefetchConfigurations.map(\.signature)
        let configurationChanged = nextSignature != self.configuration.signature
        guard configurationChanged || prefetchChanged else { return }
        self.configuration = configuration
        self.prefetchConfigurations = prefetchConfigurations
        shouldPrefetchOnNextRender = true
        renderIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        renderIfNeeded()
    }

    private func renderIfNeeded() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        guard !configuration.text.isEmpty else {
            layer.contents = nil
            requestedRenderSignature = ""
            displayedRenderSignature = ""
            return
        }

        let scale = window?.screen.scale ?? traitCollection.displayScale
        layer.contentsScale = scale
        layer.contentsGravity = .resizeAspect
        let renderSize = bounds.size
        let cacheSignature = configuration.cacheSignature(size: renderSize, scale: scale)
        if shouldPrefetchOnNextRender {
            shouldPrefetchOnNextRender = false
            ReaderPageBitmapCache.shared.prefetch(
                configurations: prefetchConfigurations,
                size: renderSize,
                scale: scale
            )
        }

        if let cachedImage = ReaderPageBitmapCache.shared.image(for: cacheSignature) {
            layer.contents = cachedImage
            requestedRenderSignature = cacheSignature
            displayedRenderSignature = cacheSignature
            return
        }

        if displayedRenderSignature == cacheSignature, layer.contents != nil {
            requestedRenderSignature = cacheSignature
            return
        }

        guard requestedRenderSignature != cacheSignature else { return }
        requestedRenderSignature = cacheSignature
        renderGeneration += 1
        let generation = renderGeneration

        let configuration = configuration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let image = ReaderPageTextBitmapRenderer.render(
                configuration: configuration,
                size: renderSize,
                scale: scale
            ) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard self.renderGeneration == generation,
                          self.requestedRenderSignature == cacheSignature else {
                        return
                    }
                    self.requestedRenderSignature = ""
                }
                return
            }
            ReaderPageBitmapCache.shared.store(image, for: cacheSignature)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.renderGeneration == generation,
                      self.requestedRenderSignature == cacheSignature else {
                    return
                }
                self.layer.contents = image
                self.displayedRenderSignature = cacheSignature
            }
        }
    }
}

struct ReaderPageTextRenderConfiguration: @unchecked Sendable {
    let text: String
    let attributedText: ReaderAttributedText?
    let textFingerprint: String
    let pageRange: ReaderPageRange
    let fontName: String
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let alignment: NSTextAlignment
    let typography: ReaderTypographySettings
    let textColor: UIColor
    let backgroundColor: UIColor
    private let cachedSignature: String

    static let empty = ReaderPageTextRenderConfiguration(
        text: "",
        attributedText: nil,
        textFingerprint: "",
        pageRange: .empty,
        fontName: "",
        fontSize: 20,
        lineSpacing: 10,
        alignment: .left,
        typography: .standardReader,
        textColor: .label,
        backgroundColor: .clear
    )

    init(
        text: String,
        attributedText: ReaderAttributedText?,
        textFingerprint: String,
        pageRange: ReaderPageRange,
        fontName: String,
        fontSize: CGFloat,
        lineSpacing: CGFloat,
        alignment: NSTextAlignment,
        typography: ReaderTypographySettings,
        textColor: UIColor,
        backgroundColor: UIColor
    ) {
        self.text = text
        self.attributedText = attributedText
        self.textFingerprint = textFingerprint
        self.pageRange = pageRange
        self.fontName = fontName
        self.fontSize = fontSize
        self.lineSpacing = lineSpacing
        self.alignment = alignment
        self.typography = typography
        self.textColor = textColor
        self.backgroundColor = backgroundColor
        cachedSignature = [
            "dtcoretext-render-v1",
            textFingerprint,
            attributedText?.fingerprint ?? "plain",
            String(pageRange.location),
            String(pageRange.length),
            fontName,
            Self.signatureComponent(fontSize, multiplier: 10),
            Self.signatureComponent(lineSpacing, multiplier: 10),
            String(alignment.rawValue),
            typography.cacheSignature,
            textColor.cgColor.readerSignature,
            backgroundColor.cgColor.readerSignature
        ].joined(separator: "|")
    }

    var signature: String {
        cachedSignature
    }

    func cacheSignature(size: CGSize, scale: CGFloat) -> String {
        [
            signature,
            Self.signatureComponent(size.width * scale),
            Self.signatureComponent(size.height * scale),
            Self.signatureComponent(scale, multiplier: 100)
        ].joined(separator: "|")
    }

    var readerHasRenderableMetrics: Bool {
        fontSize.isFinite && fontSize > 0 && lineSpacing.isFinite && lineSpacing >= 0
    }

    private static func signatureComponent(
        _ value: CGFloat,
        multiplier: CGFloat = 1
    ) -> String {
        guard value.isFinite, multiplier.isFinite else { return "invalid" }
        let scaled = value * multiplier
        guard scaled.isFinite else { return "invalid" }
        return String(Int(scaled.rounded()))
    }
}

private extension CGColor {
    var readerSignature: String {
        let values = components ?? []
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        for value in values {
            let scaled = UInt64(max(0, min(65_535, Int((Double(value) * 65_535).rounded()))))
            hash ^= scaled
            hash &*= prime
        }
        return String(hash, radix: 16)
    }
}
#else
struct ReaderPageTextCanvas: View {
    let text: String
    let attributedText: ReaderAttributedText?
    let textFingerprint: String
    let pageRange: ReaderPageRange
    let fontName: String
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let alignment: NSTextAlignment
    let typography: ReaderTypographySettings
    let textColor: Color
    let readerBackgroundColor: Color
    var prefetchConfigurations: [ReaderPageTextRenderConfiguration] = []

    var body: some View {
        renderedText
            .font(.system(size: fontSize))
            .lineSpacing(lineSpacing)
            .foregroundStyle(textColor)
    }

    private var renderedText: Text {
        guard let attributedText, attributedText.string == text else {
            return Text(pageRange.text(in: text as NSString))
        }
        return Text(AttributedString(attributedText.attributedSubstring(for: pageRange)))
    }
}
#endif

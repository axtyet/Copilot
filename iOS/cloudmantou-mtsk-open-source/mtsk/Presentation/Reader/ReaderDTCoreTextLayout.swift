//
//  ReaderDTCoreTextLayout.swift
//  mtsk
//
//  Created by Codex on 2026/5/12.
//

import Foundation

#if canImport(UIKit) && canImport(DTCoreText)
import CoreGraphics
import DTCoreText
import UIKit

enum ReaderDTCoreTextLayout {
    static func visibleRange(
        in attributedText: NSAttributedString,
        rect: CGRect,
        range: NSRange
    ) -> NSRange {
        guard attributedText.length > 0,
              rect.width > 1,
              rect.height > 1 else {
            return NSRange(location: range.location, length: 0)
        }
        guard let layouter = DTCoreTextLayouter(attributedString: attributedText) else {
            return NSRange(location: range.location, length: 0)
        }
        layouter.shouldCacheLayoutFrames = false
        guard let frame = layouter.layoutFrame(with: rect, range: range) else {
            return NSRange(location: range.location, length: 0)
        }
        return frame.visibleStringRange()
    }

    static func draw(
        _ attributedText: NSAttributedString,
        in rect: CGRect,
        context: CGContext
    ) {
        guard attributedText.length > 0,
              rect.width > 1,
              rect.height > 1 else {
            return
        }
        guard let layouter = DTCoreTextLayouter(attributedString: attributedText) else { return }
        layouter.shouldCacheLayoutFrames = false
        guard let frame = layouter.layoutFrame(
            with: rect,
            range: NSRange(location: 0, length: attributedText.length)
        ) else {
            return
        }
        frame.draw(in: context, options: DTCoreTextLayoutFrameDrawingOptions.default)
    }
}
#endif

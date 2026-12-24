import UIKit

/// 从 UIKit 阅读引擎回传给 SwiftUI 阅读器的完整选区动作上下文。
public struct ReaderSelectionActionContext: Equatable {
    public let selection: ReaderRoleSelection
    public let chapterTitle: String
    public let chapterURL: String
    public let action: ReaderSelectionMenuAction
    /// 「划线」时引擎预先生成的标注 id，保证菜单切换到样式条时与落库条目一致。
    public let pendingAnnotationID: String?

    public init(
        selection: ReaderRoleSelection,
        chapterTitle: String,
        chapterURL: String,
        action: ReaderSelectionMenuAction,
        pendingAnnotationID: String? = nil
    ) {
        self.selection = selection
        self.chapterTitle = chapterTitle
        self.chapterURL = chapterURL
        self.action = action
        self.pendingAnnotationID = pendingAnnotationID
    }
}

public extension MTSKCoreTextUtil {
    /// 裁剪段落首尾空白及换行符，使右水滴手柄紧贴最后一个可见标点而非停在空行尾。
    func trimmedSelectionRange(_ range: NSRange, in text: String) -> NSRange {
        let nsText = text as NSString
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= nsText.length else { return range }
        let trimSet = CharacterSet.whitespacesAndNewlines
        var start = range.location
        var end = NSMaxRange(range)
        while start < end, let scalar = UnicodeScalar(nsText.character(at: start)), trimSet.contains(scalar) {
            start += 1
        }
        while end > start, let scalar = UnicodeScalar(nsText.character(at: end - 1)), trimSet.contains(scalar) {
            end -= 1
        }
        return end > start ? NSRange(location: start, length: end - start) : range
    }

    /// 把 range 夹在文本范围内，并保证至少 1 个字符（空文本返回零长范围）。
    /// 长按按词吸附的选区计算也走这里，避免各处自行夹取。
    func clampedSelectionRange(_ range: NSRange, in text: NSString) -> NSRange {
        let length = text.length
        guard length > 0 else { return NSRange(location: 0, length: 0) }
        let location = min(max(range.location, 0), length - 1)
        let upper = max(location + 1, min(NSMaxRange(range), length))
        return NSRange(location: location, length: upper - location)
    }
}

/// 分页与滚动容器共用的选区交互浮层控制器：统一管理左右水滴拖柄、1.5x 放大镜与深色胶囊菜单。
@MainActor
final class ReaderSelectionOverlayController {
    enum CursorSide {
        case left
        case right
    }

    private weak var hostView: UIView?
    let leftCursor = MTSKCursorView()
    let rightCursor = MTSKCursorView()
    let menuBar = ReaderSelectionMenuBar()
    var supportedItems: Set<ReaderSelectionMenuItem> = Set(ReaderSelectionMenuItem.allCases)
    private var magnifierView: MTSKMagnifierView?

    var onAction: ((ReaderSelectionMenuAction) -> Void)? {
        didSet { menuBar.onAction = onAction }
    }

    init(hostView: UIView) {
        self.hostView = hostView
        leftCursor.isLeft = true
        leftCursor.isHidden = true
        rightCursor.isLeft = false
        rightCursor.isHidden = true
        hostView.addSubview(leftCursor)
        hostView.addSubview(rightCursor)
    }

    var isShowingCursors: Bool {
        !leftCursor.isHidden || !rightCursor.isHidden
    }

    var isShowingMenu: Bool {
        menuBar.superview != nil && !menuBar.isHidden
    }

    func isMenuTouch(_ touch: UITouch) -> Bool {
        guard let touchView = touch.view, !menuBar.isHidden else { return false }
        return touchView.isDescendant(of: menuBar)
    }

    func hitTestCursorHandle(at point: CGPoint, radiusPadding: CGFloat = 24) -> CursorSide? {
        if !leftCursor.isHidden, leftCursor.frame.insetBy(dx: -radiusPadding, dy: -radiusPadding).contains(point) {
            return .left
        }
        if !rightCursor.isHidden, rightCursor.frame.insetBy(dx: -radiusPadding, dy: -radiusPadding).contains(point) {
            return .right
        }
        return nil
    }

    func updateCursors(firstRect: CGRect?, lastRect: CGRect?, tint: UIColor = BookHighlightColor.terracotta.strokeUIColor) {
        guard let hostView, let firstRect, let lastRect else {
            leftCursor.isHidden = true
            rightCursor.isHidden = true
            return
        }
        leftCursor.tint = tint
        rightCursor.tint = tint
        hostView.bringSubviewToFront(leftCursor)
        hostView.bringSubviewToFront(rightCursor)

        leftCursor.frame = CGRect(x: firstRect.minX - 2, y: firstRect.minY, width: 4, height: firstRect.height)
        leftCursor.isHidden = false

        rightCursor.frame = CGRect(x: lastRect.maxX - 2, y: lastRect.minY, width: 4, height: lastRect.height)
        rightCursor.isHidden = false
    }

    func showMagnifier(at point: CGPoint, backgroundColor: UIColor) {
        guard let hostView else { return }
        if magnifierView == nil {
            let mag = MTSKMagnifierView()
            hostView.addSubview(mag)
            self.magnifierView = mag
        }
        hostView.bringSubviewToFront(magnifierView!)
        magnifierView?.pageBackgroundColor = backgroundColor
        magnifierView?.touchPoint = point
        magnifierView?.isHidden = false
    }

    func hideMagnifier() {
        magnifierView?.isHidden = true
        magnifierView?.removeFromSuperview()
        magnifierView = nil
    }

    func presentMenu(mode: ReaderSelectionMenuBar.Mode, rects: [CGRect]) {
        guard let hostView, let boundingRect = MTSKCoreTextUtil.shared.boundingRect(for: rects) else {
            hideMenu()
            return
        }
        menuBar.onAction = onAction
        menuBar.present(
            mode: mode,
            around: boundingRect,
            in: hostView,
            safeAreaInsets: hostView.safeAreaInsets,
            supportedItems: supportedItems
        )
        hostView.bringSubviewToFront(menuBar)
    }

    func hideMenu() {
        menuBar.dismiss()
    }

    func clearAll() {
        hideMenu()
        hideMagnifier()
        leftCursor.isHidden = true
        rightCursor.isHidden = true
    }
}

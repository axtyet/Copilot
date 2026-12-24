import UIKit
import WebKit

/// Keeps the WebKit viewport at the publication's dimensions while UIKit fits and zooms the page.
final class LocalEPUBFixedPageSurface: UIView, UIScrollViewDelegate {
    let webView: WKWebView
    var loadingBackground: UIColor {
        get { loadingCover.backgroundColor ?? .systemBackground }
        set { loadingCover.backgroundColor = newValue }
    }

    private let scrollView = UIScrollView()
    private let loadingCover = UIView()
    private var canvas: CGSize?
    private var lastViewport: CGSize = .zero
    private var needsFit = true

    init(webView: WKWebView, loadingBackground: UIColor) {
        self.webView = webView
        super.init(frame: .zero)
        clipsToBounds = true

        scrollView.delegate = self
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.bounces = false
        addSubview(scrollView)

        webView.scrollView.isScrollEnabled = false
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        scrollView.addSubview(webView)
        loadingCover.backgroundColor = loadingBackground
        addSubview(loadingCover)
        beginPageLoad()
    }

    required init?(coder: NSCoder) { nil }

    func beginPageLoad() {
        loadingCover.isHidden = false
        scrollView.isUserInteractionEnabled = false
        scrollView.accessibilityElementsHidden = true
    }

    func showPage(canvas: CGSize?, resetZoom: Bool) {
        needsFit = needsFit || resetZoom || self.canvas != canvas
        self.canvas = canvas
        setNeedsLayout()
        layoutIfNeeded()
        loadingCover.isHidden = true
        scrollView.isUserInteractionEnabled = true
        scrollView.accessibilityElementsHidden = false
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds
        loadingCover.frame = bounds
        let viewport = bounds.size
        guard viewport.width > 0, viewport.height > 0,
              needsFit || viewport != lastViewport else { return }
        needsFit = false
        lastViewport = viewport
        let page = canvas ?? viewport
        let fit = min(viewport.width / page.width, viewport.height / page.height)

        // Reset the previous transform before changing the document's logical viewport.
        scrollView.minimumZoomScale = min(1, scrollView.minimumZoomScale)
        scrollView.maximumZoomScale = max(1, scrollView.maximumZoomScale)
        scrollView.setZoomScale(1, animated: false)
        scrollView.contentInset = .zero
        webView.frame = CGRect(origin: .zero, size: page)
        scrollView.contentSize = page
        scrollView.maximumZoomScale = fit * 4
        scrollView.minimumZoomScale = fit
        scrollView.setZoomScale(fit, animated: false)
        centerPage()
        scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        webView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerPage()
    }

    private func centerPage() {
        let x = max(0, (scrollView.bounds.width - scrollView.contentSize.width) / 2)
        let y = max(0, (scrollView.bounds.height - scrollView.contentSize.height) / 2)
        scrollView.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }
}

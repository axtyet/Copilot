//
//  AppTitleSafeRange.swift
//  mtsk
//
//  书名等标题文字的「安全范围」自适应修饰符。
//

import SwiftUI
import UIKit

/// 书名等标题的「安全范围」：首选行数内先换行、再等比缩到下限字号；下限字号仍放不下时，
/// 按下限字号的实测行数放开行数上限，完整显示不截断。宽度变化（转屏、分屏）时重算。
/// 固定高度的卡片传 `maxLines` 封顶行数增长，避免标题把其他内容挤出画面。
struct AppTitleSafeRange: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let text: String
    /// 设计基准字号（标准档）；测量前按系统动态字号缩放（`dynamicTypeCap` 封顶），与显示字体一致。
    let designSize: CGFloat
    let weight: UIFont.Weight
    /// 测量字体用衬线设计，与显示字体保持一致（如纸墨详情书名）。
    var serif = false
    /// 显示字体的字距（如灯下书名 kerning(2)），测量时保持一致。
    var kern: CGFloat = 0
    /// 固定字号、不随动态字号缩放的标题传 false（如纸墨详情书名）。
    var scalesWithDynamicType = true
    var dynamicTypeCap: DynamicTypeSize = AppScaledFont.contentCap
    let preferredLines: Int
    /// 字号下限（相对设计字号的比例）：首选行数内最多缩到这里。
    let scaleFloor: CGFloat
    /// 行数增长封顶；不传则不封顶（内容撑高的界面完整显示）。
    var maxLines: Int?

    @State private var availableWidth: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .lineLimit(neededLines(for: availableWidth))
            .minimumScaleFactor(scaleFloor)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { availableWidth = proxy.size.width }
                        .onChangeCompat(of: proxy.size.width) { availableWidth = $0 }
                }
            }
    }

    private var measureFont: UIFont {
        let size = scalesWithDynamicType
            ? AppScaledFont.scaledSize(designSize, dynamicTypeSize: dynamicTypeSize, cap: dynamicTypeCap)
            : designSize
        let system = UIFont.systemFont(ofSize: size, weight: weight)
        if serif, let descriptor = system.fontDescriptor.withDesign(.serif) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return system
    }

    /// 下限字号在当前宽度下需要的行数；不超过首选行数时取首选行数，保持各处常规布局。
    private func neededLines(for width: CGFloat) -> Int {
        guard width > 0 else { return preferredLines }
        let floorFont = measureFont.withSize(measureFont.pointSize * scaleFloor)
        var attributes: [NSAttributedString.Key: Any] = [.font: floorFont]
        if kern != 0 { attributes[.kern] = kern }
        let height = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes,
            context: nil
        ).height
        let lines = max(preferredLines, Int(ceil(height / floorFont.lineHeight)))
        return maxLines.map { min(lines, $0) } ?? lines
    }
}

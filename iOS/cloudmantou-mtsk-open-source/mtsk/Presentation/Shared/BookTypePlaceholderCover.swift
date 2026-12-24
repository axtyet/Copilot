//
//  BookTypePlaceholderCover.swift
//  mtsk
//
//  1:1 原生香色闺阁 (StandarReader) 无封面默认占位图：
//  逆向自 BookListCellBase resetBookCover:book:
//  - 底色：温润浅灰蓝 #E6EBF1 (RGB: 230, 235, 241)
//  - 中心：书名首字；浅灰蓝底上使用系统主文字色以保证对比度，字号按高度等比缩放
//  - 圆角：标准 4pt
//

import SwiftUI

enum BookPlaceholderKind: Equatable {
    case text
    case comic
    case video
    case audio

    init(sourceType: String?) {
        let raw = (sourceType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if raw == "video" || raw == "movie" {
            self = .video
            return
        }
        switch ReaderDestinationKind(sourceType: sourceType) {
        case .comic: self = .comic
        case .video: self = .video
        case .audio: self = .audio
        case .text: self = .text
        }
    }

    var iconName: String? {
        switch self {
        case .text: return nil
        case .comic: return "photo"
        case .video: return "play.fill"
        case .audio: return "headphones"
        }
    }
}

struct BookTypePlaceholderCover: View {
    @Environment(\.colorScheme) private var colorScheme

    let title: String?
    let kind: BookPlaceholderKind
    let width: CGFloat
    let height: CGFloat
    var cornerRadius: CGFloat = 4

    init(
        title: String? = nil,
        kind: BookPlaceholderKind = .text,
        width: CGFloat,
        height: CGFloat,
        cornerRadius: CGFloat = 4
    ) {
        self.title = title
        self.kind = kind
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
    }

    /// 香色闺阁原生 1:1 bookCoverBgColor: RGB(230, 235, 241) / #E6EBF1
    private var coverBackground: Color {
        if colorScheme == .dark {
            return Color(red: 44 / 255.0, green: 48 / 255.0, blue: 54 / 255.0)
        } else {
            return Color(red: 230 / 255.0, green: 235 / 255.0, blue: 241 / 255.0)
        }
    }

    /// 取书名首字：跳过开头的 `[社团]`、`【完结】`、`(汉化)` 这类标注和标点，
    /// 否则漫画站一整排标题都会显示成 "["。全是标注时退回第一个字符。
    static func initial(of title: String) -> String {
        var rest = Substring(title.trimmingCharacters(in: .whitespacesAndNewlines))
        let pairs: [(Character, Character)] = [("[", "]"), ("【", "】"), ("(", ")"), ("（", "）"), ("《", "》"), ("「", "」")]
        while let first = rest.first, let pair = pairs.first(where: { $0.0 == first }),
              let close = rest.firstIndex(of: pair.1) {
            let after = rest[rest.index(after: close)...]
            guard after.contains(where: { $0.isLetter || $0.isNumber }) else { break }
            rest = after.drop(while: { $0.isWhitespace })
        }
        if let letter = rest.first(where: { $0.isLetter || $0.isNumber }) {
            return String(letter)
        }
        return String(title.prefix(1))
    }

    /// 书名首字，无书名时根据类型缺省
    private var firstCharacter: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return Self.initial(of: title)
        }
        switch kind {
        case .comic: return "漫"
        case .audio: return "听"
        case .video: return "影"
        case .text: return "书"
        }
    }

    /// 1:1 香色闺阁字号比例：标准 84pt 高度对应 30pt
    private var fontSize: CGFloat {
        max(16, height * (30.0 / 84.0))
    }

    var body: some View {
        ZStack {
            // 底色容器
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(coverBackground)

            // 左侧书脊微立体光影（增强纸质质感）
            HStack(spacing: 0) {
                LinearGradient(
                    colors: [
                        Color.black.opacity(colorScheme == .dark ? 0.25 : 0.08),
                        Color.clear
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: max(3, width * 0.08))

                Spacer(minLength: 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))

            // 浅灰蓝底上白字对比不足，改用随明暗模式适配的主文字色。
            Text(firstCharacter)
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(Color.primary)
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.12), radius: 1, x: 0, y: 1)

            // 漫画 / 听书 / 视频在右下角轻巧角标（不影响首字主体）
            if let icon = kind.iconName {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Image(systemName: icon)
                            .font(.system(size: max(8, width * 0.16)))
                            .foregroundStyle(Color.primary.opacity(0.85))
                            .padding(AppSpacing.xSmall)
                    }
                }
            }
        }
        .frame(width: width, height: height)
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color.black.opacity(0.04), lineWidth: 0.5)
        )
        .accessibilityHidden(true)
    }
}

/// 新版「纸墨」无封面占位：按书名稳定取一种墨色做成书封——上浅下深的布面渐变、
/// 左侧书脊与高光、内框线、衬线首字。尺寸与经典占位完全相同。
struct InkPlaceholderCover: View {
    let title: String?
    let kind: BookPlaceholderKind
    let width: CGFloat
    let height: CGFloat
    var cornerRadius: CGFloat = 6

    private var initial: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return BookTypePlaceholderCover.initial(of: title)
        }
        switch kind {
        case .comic: return "漫"
        case .audio: return "听"
        case .video: return "影"
        case .text: return "书"
        }
    }

    @ViewBuilder
    var body: some View {
        if AppBookCoverAppearanceKind.active.inkPlaceholderDrawsCloth {
            DengxiaClothCover(title: title, author: nil, width: width, height: height, cornerRadius: cornerRadius)
        } else {
            standardBody
        }
    }

    @ViewBuilder
    private var standardBody: some View {
        let hue = InkPaper.coverHue(for: title)
        let spine = max(4, width * 0.09)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            LinearGradient(colors: [hue.top, hue.bottom], startPoint: .top, endPoint: .bottom)

            // 书脊：一条更深的竖带，右缘一道高光，像精装书的折线。
            HStack(spacing: 0) {
                LinearGradient(colors: [Color.black.opacity(0.22), Color.black.opacity(0.08)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: spine)
                Rectangle()
                    .fill(Color.white.opacity(0.22))
                    .frame(width: 0.75)
                Spacer(minLength: 0)
            }

            // 内框线：封面烫印的边框。
            RoundedRectangle(cornerRadius: max(1, cornerRadius - 3), style: .continuous)
                .stroke(Color.white.opacity(0.22), lineWidth: 0.75)
                .padding(.leading, spine + max(3, width * 0.06))
                .padding([.top, .bottom, .trailing], max(3, width * 0.06))

            Text(initial)
                .font(.system(size: max(16, height * 0.36), weight: .semibold, design: .serif))
                .foregroundStyle(Color.white.opacity(0.95))
                .shadow(color: .black.opacity(0.22), radius: 1.5, x: 0, y: 1)
                .padding(.leading, spine)

            if let icon = kind.iconName {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Image(systemName: icon)
                            .font(.system(size: max(7, width * 0.13), weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(max(3, width * 0.05))
                            .background(Circle().fill(Color.black.opacity(0.22)))
                            .padding(max(3, width * 0.06))
                    }
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}

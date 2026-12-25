import CoolapkKit
import Foundation
import SwiftUI
import UIKit

@MainActor
public enum EmojiBundleStore {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 240
        return cache
    }()

    private static let inlineCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 240
        return cache
    }()

    private final class TextBox: NSObject {
        let text: Text
        init(_ text: Text) { self.text = text }
    }

    private static let richTextCache: NSCache<NSString, TextBox> = {
        let cache = NSCache<NSString, TextBox>()
        cache.countLimit = 400
        return cache
    }()

    public static func purgeCache() {
        cache.removeAllObjects()
        inlineCache.removeAllObjects()
        richTextCache.removeAllObjects()
    }

    public static let officialCoolapkNames: [String] = filterExistingNames([
        "[哈哈哈]", "[惊讶]", "[呲牙]", "[流泪]", "[可爱]", "[微笑]", "[呵呵]", "[撇嘴]", "[色]", "[傲慢]",
        "[疑问]", "[无语]", "[坏笑]", "[鄙视]", "[发怒]", "[爆怒]", "[托腮]", "[吐舌]", "[汗]", "[抠鼻]",
        "[亲亲]", "[喷血]", "[笑眼]", "[睡]", "[捂嘴笑]", "[再见]", "[可怜]", "[笑哭]", "[强]", "[弱]",
        "[抱拳]", "[ok]", "[嘿哈]", "[捂脸]", "[机智]", "[耶]", "[我最美]", "[酷]", "[黑线]", "[喷]",
        "[阴险]", "[难过]", "[委屈]", "[吃瓜]", "[喝酒]", "[噗]", "[微微一笑]", "[欢呼]", "[白眼]", "[耐克嘴]",
        "[t耐克嘴]", "[害羞]", "[无奈]", "[皱眉]", "[qqdoge]", "[发呆]", "[舒服]", "[懒得理]", "[不开心]", "[挑眉坏笑]",
        "[害怕]", "[哼唧]", "[挨打]", "[假笑]", "[偷看]", "[喝茶]", "[哦吼吼]", "[掩面笑]", "[表面哭泣]", "[表面开心]",
        "[滑稽]", "[流汗滑稽]", "[受虐滑稽]", "[cos滑稽]", "[斗鸡眼滑稽]", "[墨镜滑稽]", "[小嘴滑稽]",
        "[针不戳]", "[列文虎克]", "[真正的音乐]", "[感知不强]", "[给我整一个]", "[yyds]",
        "[doge]", "[doge笑哭]", "[doge呵斥]", "[doge原谅ta]", "[喵喵]", "[二哈]", "[二哈盯]",
        "[爱心]", "[心碎]", "[玫瑰]", "[凋谢]", "[菜刀]", "[牛啤]", "[py交易]", "[绿药丸]", "[红药丸]",
        "[酷安]", "[酷安钓鱼]", "[绿帽]", "[酷安绿帽]", "[火把]",
        "[夏阁艾迪剑]", "[下次一定]", "[酷安土豆]", "[头条通知书]"
    ])

    public static let officialNiuniuNames: [String] = filterExistingNames([
        "[牛牛阿巴]", "[牛牛财奴]", "[牛牛呲牙笑]", "[牛牛大喊]", "[牛牛戴耳机]", "[牛牛点赞]",
        "[牛牛恶心]", "[牛牛尴尬]", "[牛牛鬼脸]", "[牛牛害怕]", "[牛牛害羞]", "[牛牛挥手]",
        "[牛牛娇羞]", "[牛牛惊讶]", "[牛牛冷汗]", "[牛牛墨镜]", "[牛牛疲惫]", "[牛牛求饶]",
        "[牛牛认真脸]", "[牛牛伤心]", "[牛牛生病]", "[牛牛生气]", "[牛牛思考]", "[牛牛微笑]",
        "[牛牛委屈]", "[牛牛问号脸]", "[牛牛喜欢]", "[牛牛星星眼]", "[牛牛疑惑]", "[牛牛眨眼]",
        "[牛牛真香]", "[牛牛爆赞]"
    ])

    public static let officialCoinNames: [String] = filterExistingNames([
        "[酷币]", "[酷币1分]", "[酷币2分]", "[酷币5分]", "[酷币1毛]", "[酷币2毛]", "[酷币5毛]",
        "[酷币1块]", "[酷币2块]", "[酷币5块]", "[酷币10块]", "[酷币20块]", "[酷币50块]", "[酷币100块]",
        "[酷币1$]", "[酷币2$]", "[酷币5$]", "[酷币1€]", "[酷币2€]", "[酷币5€]",
        "[灰色酷币]", "[绿色酷币]", "[白纹酷币]",
        "[新酷币]", "[新币1分]", "[新酷币2分]", "[新酷币5分]", "[新酷币1毛]", "[新酷币2毛]", "[新酷币5毛]",
        "[新酷币1块]", "[新酷币2块]", "[新酷币5块]", "[新酷币10块]", "[新酷币20块]", "[新酷币50块]", "[新酷币100块]",
        "[新酷币1$]", "[新酷币2$]", "[新酷币5$]", "[新酷币1€]", "[新酷币2€]", "[新酷币5€]"
    ])

    public static let extendedCoolapkNames: [String] = filterExistingNames([
        "[Blob滑稽]", "[Google滑稽]", "[SegoeUI滑稽]", "[dw哭]", "[NO]", "[笑哭再见]", "[牛牛]", "[酷币空]",
        "[doge互粉]", "[doge口罩]", "[doge吃惊]", "[doge吃瓜]", "[doge告辞]", "[doge并不简单]",
        "[doge期待]", "[doge汗]", "[doge疑问]", "[doge装酷]", "[doge酷]", "[doge问号]", "[doge飞吻]",
        "[喵喵互粉]", "[喵喵再见]", "[喵喵原谅ta]", "[喵喵口罩]", "[喵喵吃惊]", "[喵喵吃瓜]",
        "[喵喵告辞]", "[喵喵呵斥]", "[喵喵并不简单]", "[喵喵期待]", "[喵喵汗]", "[喵喵疑问]",
        "[喵喵笑哭]", "[喵喵装酷]", "[喵喵鄙视]", "[喵喵酷]", "[喵喵问号]", "[喵喵飞吻]"
    ])

    public static let tiebaEmojiNames: [String] = filterExistingNames([
        "(传统滑稽)", "(滑稽)", "(流汗滑稽)", "(受虐滑稽)", "(cos滑稽)", "(斗鸡眼滑稽)", "(墨镜滑稽)", "(小嘴滑稽)",
        "(稽滑)", "(滑稽炸)", "(柯基暗中观察)", "(暗中观察)", "(黑头瞪眼)", "(黑头高兴)",
        "(haha)", "(OK)", "(sofa)", "(what)", "(三道杠)", "(不高兴)", "(乖)", "(你懂的)", "(便便)",
        "(冷)", "(勉强)", "(吃瓜)", "(吐)", "(吐舌)", "(呀咩爹)", "(呵呵)", "(呼~)", "(咦)",
        "(哈哈)", "(哼)", "(啊)", "(喝酒)", "(喷)", "(嘿嘿嘿)", "(噗)", "(困成狗)", "(大拇指)",
        "(太开心)", "(太阳)", "(委屈)", "(小乖)", "(小红脸)", "(开心)", "(弱)", "(彩虹)", "(微微一笑)",
        "(心碎)", "(怒)", "(惊哭)", "(惊讶)", "(懒得理)", "(托腮)", "(挖鼻)", "(捂嘴笑)", "(摊手)",
        "(星星月亮)", "(欢呼)", "(汗)", "(泪)", "(灯泡)", "(爱心)", "(犀利)", "(狂汗)", "(玫瑰)",
        "(疑问)", "(真棒)", "(睡觉)", "(礼物)", "(突然兴奋)", "(笑尿)", "(笑眼)", "(紧张)", "(红领巾)",
        "(纸巾)", "(胜利)", "(花心)", "(茶杯)", "(药丸)", "(蛋糕)", "(蜡烛)", "(鄙视)", "(酷)",
        "(酸爽)", "(钱)", "(钱币)", "(阴险)", "(音乐)", "(香蕉)", "(黑线)"
    ])

    public static let weiboEmojiNames: [String] = filterExistingNames([
        "[w→_→]", "[wpy交易]", "[wv5]", "[ww亲亲]", "[w爱你]", "[w奥特曼]", "[w拜拜]", "[w悲伤]", "[w鄙视]", "[w闭嘴]",
        "[w并不简单]", "[w操练]", "[w馋嘴]", "[w吃瓜]", "[w吃惊]", "[w打哈欠]", "[w打脸]", "[w蛋糕]", "[w调皮]", "[w定]",
        "[w哆啦a梦吃惊]", "[w哆啦a梦色]", "[w哆啦a梦笑]", "[w肥皂]", "[w感冒]", "[w干杯]", "[w给力]", "[w鼓掌]", "[w广而告之]", "[w跪了]",
        "[w哈哈]", "[w害羞]", "[w呵呵]", "[w黑线]", "[w嘿嘿嘿]", "[w哼]", "[w互粉]", "[w花心]", "[w急眼]", "[w囧]",
        "[w可爱]", "[w可怜]", "[w哭]", "[w酷]", "[w酷币]", "[w困]", "[w懒得理你]", "[w累]", "[w旅行]", "[w萌]",
        "[w男孩儿]", "[w怒~]", "[w怒骂]", "[w女孩儿]", "[w啤酒鸡腿]", "[w钱]", "[w傻眼]", "[w神马]", "[w神兽]", "[w生病]",
        "[w失望]", "[w帅]", "[w睡觉]", "[w思考]", "[w太开心]", "[w摊手]", "[w舔]", "[w偷笑]", "[w吐]", "[w兔子]",
        "[w挖鼻屎]", "[w委屈]", "[w我美吗]", "[w捂脸哭]", "[w嘻嘻]", "[w喜]", "[w小样儿]", "[w笑哭]", "[w新浪]", "[w熊猫]",
        "[w嘘]", "[w压岁钱]", "[w疑问]", "[w阴险]", "[w右哼哼]", "[w晕]", "[w再见]", "[w织毛衣]", "[w猪头]", "[w抓狂]",
        "[w左哼哼]", "[w左哼哼哭]"
    ])

    public static let qqEmojiNames: [String] = filterExistingNames([
        "[爱你]", "[爱情]", "[闭嘴]", "[便便]", "[擦汗]", "[差劲]", "[大兵]", "[大哭]", "[蛋糕]", "[刀]",
        "[得意]", "[调皮]", "[发抖]", "[饭]", "[飞吻]", "[奋斗]", "[尴尬]", "[勾引]", "[鼓掌]", "[哈哈]",
        "[哈欠]", "[憨笑]", "[嘿嘿]", "[饥饿]", "[奸笑]", "[惊恐]", "[惊喜]", "[咖啡]", "[骷髅]", "[快哭了]",
        "[困]", "[篮球]", "[泪奔]", "[冷汗]", "[礼物]", "[流汗]", "[卖萌]", "[怄火]", "[啤酒]", "[瓢虫]",
        "[乒乓]", "[敲打]", "[糗大了]", "[拳头]", "[骚扰]", "[闪电]", "[胜利]", "[示爱]", "[衰]", "[太阳]",
        "[舔]", "[跳跳]", "[吐]", "[握手]", "[西瓜]", "[吓]", "[小纠结]", "[斜眼笑]", "[嘘]", "[拥抱]",
        "[幽灵]", "[右哼哼]", "[月亮]", "[晕]", "[炸弹]", "[折磨]", "[咒骂]", "[猪头]", "[抓狂]", "[转圈]",
        "[足球]", "[左哼哼]"
    ])

    public static let officialAllNames: [String] = officialCoolapkNames + officialNiuniuNames + officialCoinNames

    public static let allNames: [String] = officialAllNames
        + extendedCoolapkNames
        + tiebaEmojiNames
        + weiboEmojiNames
        + qqEmojiNames

    private static let officialTokenSet: Set<String> = Set(officialAllNames)
    private static let supportedTokenSet: Set<String> = Set(allNames)

    private static let tokenAliases: [String: String] = [
        "[点赞]": "[牛牛点赞]",
        "[爆赞]": "[牛牛爆赞]",
        "[真香]": "[牛牛真香]",
        "[阿巴]": "[牛牛阿巴]",
        "[真不错]": "[针不戳]"
    ]

    public static func isOfficialEmojiToken(_ name: String) -> Bool {
        officialTokenSet.contains(name)
    }

    public static func isSupportedEmojiToken(_ name: String) -> Bool {
        supportedTokenSet.contains(name)
    }

    private static func filterExistingNames(_ names: [String]) -> [String] {
        names.filter { name in
            let file = name.hasSuffix(".png") ? String(name.dropLast(4)) : name
            return Bundle.main.url(forResource: file, withExtension: "png", subdirectory: "Emoji") != nil
                || Bundle.main.url(forResource: file, withExtension: "png") != nil
        }
    }

    public static func image(named name: String) -> UIImage? {
        let resolvedName = tokenAliases[name] ?? name
        if let cached = cache.object(forKey: resolvedName as NSString) { return cached }
        let file = resolvedName.hasSuffix(".png") ? String(resolvedName.dropLast(4)) : resolvedName
        guard let url = Bundle.main.url(forResource: file, withExtension: "png", subdirectory: "Emoji")
            ?? Bundle.main.url(forResource: file, withExtension: "png"),
            let image = UIImage(contentsOfFile: url.path) else {
            return nil
        }
        cache.setObject(image, forKey: resolvedName as NSString)
        return image
    }

    public static func inlineImage(named name: String, pointSize: CGFloat = 20) -> UIImage? {
        let key = "\(name)|\(Int(pointSize * 10))" as NSString
        if let cached = inlineCache.object(forKey: key) { return cached }
        guard let source = image(named: name) else { return nil }
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: pointSize, height: pointSize))
        let rendered = renderer.image { _ in
            source.draw(in: CGRect(x: 0, y: 0, width: pointSize, height: pointSize))
        }
        let aligned = rendered
            .withRenderingMode(.alwaysOriginal)
            .withBaselineOffset(fromBottom: 4)
        inlineCache.setObject(aligned, forKey: key)
        return aligned
    }

    public static func richEmojiText(
        _ raw: String,
        emojiPointSize: CGFloat = 20,
        showEmoji: Bool = true,
        enableLinks: Bool = true
    ) -> Text {
        let cacheKey = "\(Int(emojiPointSize * 10))|\(showEmoji)|\(enableLinks)|\(raw)" as NSString
        if let cached = richTextCache.object(forKey: cacheKey) {
            return cached.text
        }
        let tokens = FeedHTMLParser.tokenize(raw)
        guard !tokens.isEmpty else { return Text("") }

        var combined = Text("")
        for token in tokens {
            switch token {
            case .newline:
                combined = Text("\(combined)\n")
            case let .emoji(name):
                if showEmoji, let emoji = inlineImage(named: name, pointSize: emojiPointSize) {
                    let imgText = Text(Image(uiImage: emoji))
                    combined = Text("\(combined)\(imgText)")
                } else {
                    combined = Text("\(combined)\(name)")
                }
            case let .text(content, bold, italic, strike, link):
                var piece: Text
                if enableLinks, let link, let resolved = resolveLinkURL(link) {
                    var attr = AttributedString(content)
                    attr.link = resolved
                    piece = Text(attr)
                } else {
                    piece = Text(content)
                }
                if bold { piece = piece.bold() }
                if italic { piece = piece.italic() }
                if strike { piece = piece.strikethrough() }
                combined = Text("\(combined)\(piece)")
            }
        }
        richTextCache.setObject(TextBox(combined), forKey: cacheKey)
        return combined
    }

    private static func resolveLinkURL(_ raw: String) -> URL? {
        if let url = URL(string: raw), url.scheme != nil {
            return url
        }
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "?&=#+"))
        if let encoded = raw.addingPercentEncoding(withAllowedCharacters: allowed),
           let custom = URL(string: "coolapk-internal://route?target=\(encoded)") {
            return custom
        }
        return nil
    }
}

@MainActor
public enum RichTextRenderer {
    private static let cache: NSCache<NSString, NSAttributedString> = {
        let cache = NSCache<NSString, NSAttributedString>()
        cache.countLimit = 400
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    public static func purgeCache() {
        cache.removeAllObjects()
    }

    public static func attributedString(
        html: String,
        fontSize: CGFloat,
        textColor: UIColor = .label,
        linkColor: UIColor = .tintColor,
        showEmoji: Bool = true
    ) -> NSAttributedString {
        let key = "\(Int(fontSize * 10))|\(showEmoji ? 1 : 0)|\(textColor.hash)|\(html.utf16.count)|\(html.hashValue)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let tokens = FeedHTMLParser.tokenize(html)
        let baseFont = UIFont.systemFont(ofSize: fontSize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.paragraphSpacing = 6

        let result = NSMutableAttributedString()

        for token in tokens {
            switch token {
            case .newline:
                result.append(NSAttributedString(string: "\n", attributes: [
                    .font: baseFont,
                    .foregroundColor: textColor,
                    .paragraphStyle: paragraph
                ]))

            case let .emoji(name):
                if showEmoji, let emojiImage = EmojiBundleStore.image(named: name) {
                    let attachment = NSTextAttachment()
                    attachment.image = emojiImage
                    let size = round(fontSize * 1.25)
                    let yOffset = round((baseFont.capHeight - size) / 2)
                    attachment.bounds = CGRect(x: 0, y: yOffset, width: size, height: size)
                    let attr = NSMutableAttributedString(attachment: attachment)
                    attr.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: attr.length))
                    result.append(attr)
                } else {
                    result.append(NSAttributedString(string: name, attributes: [
                        .font: baseFont,
                        .foregroundColor: textColor,
                        .paragraphStyle: paragraph
                    ]))
                }

            case let .text(text, bold, italic, strike, link):
                var traits: UIFontDescriptor.SymbolicTraits = []
                if bold { traits.insert(.traitBold) }
                if italic { traits.insert(.traitItalic) }
                let resolvedFont: UIFont
                if !traits.isEmpty, let descriptor = baseFont.fontDescriptor.withSymbolicTraits(traits) {
                    resolvedFont = UIFont(descriptor: descriptor, size: fontSize)
                } else {
                    resolvedFont = baseFont
                }

                var attrs: [NSAttributedString.Key: Any] = [
                    .font: resolvedFont,
                    .foregroundColor: textColor,
                    .paragraphStyle: paragraph
                ]
                if strike {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                if let link, let resolvedURL = resolveLinkURL(link) {
                    attrs[.link] = resolvedURL
                    attrs[.foregroundColor] = linkColor
                }
                result.append(NSAttributedString(string: text, attributes: attrs))
            }
        }

        cache.setObject(result, forKey: key, cost: html.utf16.count * 2 + 256)
        return result
    }

    private static func resolveLinkURL(_ raw: String) -> URL? {
        if let url = URL(string: raw), url.scheme != nil {
            return url
        }
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "?&=#+"))
        if let encoded = raw.addingPercentEncoding(withAllowedCharacters: allowed),
           let custom = URL(string: "coolapk-internal://route?target=\(encoded)") {
            return custom
        }
        return nil
    }
}

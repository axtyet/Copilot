import Foundation

/// 一次天气查询的结果。角标和天气卡都只读它，界面不碰接口的原始数据。
struct WeatherSnapshot: Equatable {
    /// 逐小时那一行里的一格：现在、之后的整点，或者日出日落。
    struct Slot: Equatable, Identifiable {
        enum Kind: Equatable {
            case now
            case hour
            case sunrise
            case sunset
        }

        let kind: Kind
        let date: Date
        /// 气温（整数）。日出日落那一格没有。
        let temperature: Int?
        let condition: WeatherCondition
        /// 这一格上面的时间文字：「现在」「15时」「17:55」。
        let label: String
        /// 下面那行字（「日落」）。整点的格子下面显示气温，没有这一项。
        let caption: String?

        var id: String { "\(label)-\(Int(date.timeIntervalSince1970))" }
    }

    let fetchedAt: Date
    /// 当前气温（整数）与天气。
    let temperature: Int
    let condition: WeatherCondition
    /// 当天最高、最低气温。
    let high: Int
    let low: Int
    /// 当前所在小时的降水概率（%）；接口没给就是 nil。
    let rainChance: Int?
    /// 逐小时那一行：现在在最前，后面按时间排，日出日落夹在整点之间。
    let slots: [Slot]
}

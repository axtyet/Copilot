import Foundation

/// 天气现象：Open-Meteo 给的 WMO 天气代码，对应的中文描述和 SF Symbols 图标。
/// 图标界面里用多色渲染（白云、黄太阳），样子接近系统天气。
struct WeatherCondition: Equatable {
    let text: String
    let symbol: String

    init(text: String, symbol: String) {
        self.text = text
        self.symbol = symbol
    }

    /// `isDay` 只影响晴、多云、阵雨这几种：白天用太阳，夜里用月亮。
    init(code: Int, isDay: Bool) {
        switch code {
        case 0:
            self.init(text: "晴", symbol: isDay ? "sun.max.fill" : "moon.stars.fill")
        case 1:
            self.init(text: "晴间多云", symbol: isDay ? "cloud.sun.fill" : "cloud.moon.fill")
        case 2:
            self.init(text: "多云", symbol: isDay ? "cloud.sun.fill" : "cloud.moon.fill")
        case 3:
            self.init(text: "阴", symbol: "cloud.fill")
        case 45:
            self.init(text: "雾", symbol: "cloud.fog.fill")
        case 48:
            self.init(text: "冻雾", symbol: "cloud.fog.fill")
        case 51:
            self.init(text: "小毛毛雨", symbol: "cloud.drizzle.fill")
        case 53:
            self.init(text: "毛毛雨", symbol: "cloud.drizzle.fill")
        case 55:
            self.init(text: "大毛毛雨", symbol: "cloud.drizzle.fill")
        case 56:
            self.init(text: "冻毛毛雨", symbol: "cloud.sleet.fill")
        case 57:
            self.init(text: "强冻毛毛雨", symbol: "cloud.sleet.fill")
        case 61:
            self.init(text: "小雨", symbol: "cloud.drizzle.fill")
        case 63:
            self.init(text: "中雨", symbol: "cloud.rain.fill")
        case 65:
            self.init(text: "大雨", symbol: "cloud.heavyrain.fill")
        case 66:
            self.init(text: "冻雨", symbol: "cloud.sleet.fill")
        case 67:
            self.init(text: "强冻雨", symbol: "cloud.sleet.fill")
        case 71:
            self.init(text: "小雪", symbol: "cloud.snow.fill")
        case 73:
            self.init(text: "中雪", symbol: "cloud.snow.fill")
        case 75:
            self.init(text: "大雪", symbol: "cloud.snow.fill")
        case 77:
            self.init(text: "米雪", symbol: "cloud.snow.fill")
        case 80:
            self.init(text: "小阵雨", symbol: isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill")
        case 81:
            self.init(text: "阵雨", symbol: isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill")
        case 82:
            self.init(text: "强阵雨", symbol: "cloud.heavyrain.fill")
        case 85:
            self.init(text: "小阵雪", symbol: "cloud.snow.fill")
        case 86:
            self.init(text: "大阵雪", symbol: "cloud.snow.fill")
        case 95:
            self.init(text: "雷暴", symbol: "cloud.bolt.rain.fill")
        case 96:
            self.init(text: "雷暴伴小冰雹", symbol: "cloud.bolt.rain.fill")
        case 99:
            self.init(text: "雷暴伴大冰雹", symbol: "cloud.bolt.rain.fill")
        default:
            self.init(text: "未知", symbol: "cloud.fill")
        }
    }
}

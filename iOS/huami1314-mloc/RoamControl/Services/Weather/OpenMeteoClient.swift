import Foundation

/// Open-Meteo 预报接口返回的内容，只取天气卡用得到的字段。
///
/// 数组里的值可能是 null（预报尽头常有），所以都按可选解；数字一律按 Double 解，
/// 免得接口哪天把 `3` 写成 `3.0` 就整份解不开。
struct OpenMeteoResponse: Decodable {
    struct Current: Decodable {
        let time: String
        let temperature: Double
        let weatherCode: Double
        let isDay: Double

        enum CodingKeys: String, CodingKey {
            case time
            case temperature = "temperature_2m"
            case weatherCode = "weather_code"
            case isDay = "is_day"
        }
    }

    struct Hourly: Decodable {
        let time: [String]
        let temperature: [Double?]
        let weatherCode: [Double?]
        let precipitationProbability: [Double?]
        let isDay: [Double?]

        enum CodingKeys: String, CodingKey {
            case time
            case temperature = "temperature_2m"
            case weatherCode = "weather_code"
            case precipitationProbability = "precipitation_probability"
            case isDay = "is_day"
        }
    }

    struct Daily: Decodable {
        let temperatureMax: [Double?]
        let temperatureMin: [Double?]
        let sunrise: [String?]
        let sunset: [String?]

        enum CodingKeys: String, CodingKey {
            case temperatureMax = "temperature_2m_max"
            case temperatureMin = "temperature_2m_min"
            case sunrise
            case sunset
        }
    }

    /// 查询地点相对 UTC 的偏移（秒）。接口返回的时间都是当地时间、不带时区，要靠它还原。
    let utcOffsetSeconds: Int
    let current: Current
    let hourly: Hourly
    let daily: Daily

    enum CodingKeys: String, CodingKey {
        case utcOffsetSeconds = "utc_offset_seconds"
        case current
        case hourly
        case daily
    }
}

/// 天气查询：Open-Meteo（<https://open-meteo.com>）的公开预报接口。
///
/// 不要密钥；免费版只限非商用（个人、开源、没有广告和订阅都算），数据按 CC BY 4.0 提供，
/// 所以天气卡底部要署名。不走中转 Worker：每台手机各用各的 IP，不会撞到限额。
enum OpenMeteoClient {
    enum Failure: Error {
        case badRequest
        case badResponse
    }

    /// 天气卡一行最多显示几格（现在 + 后面几格）。
    static let slotCount = 5

    /// 坐标取整到小数点后两位（约 1 公里）再发出去：天气用不着更精确，也少漏一点真实位置。
    static func roundedForRequest(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    static func url(latitude: Double, longitude: Double) -> URL? {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.2f", roundedForRequest(latitude))),
            URLQueryItem(name: "longitude", value: String(format: "%.2f", roundedForRequest(longitude))),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "hourly", value: "temperature_2m,weather_code,precipitation_probability,is_day"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,sunrise,sunset"),
            // auto：按查询地点所在的时区给时间，「现在」「15时」才是当地的钟点
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "2"),
        ]
        return components?.url
    }

    static func fetch(latitude: Double, longitude: Double, now: Date = .now) async throws -> WeatherSnapshot {
        guard let endpoint = url(latitude: latitude, longitude: longitude) else { throw Failure.badRequest }
        let request = URLRequest(url: endpoint, timeoutInterval: 12)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.badResponse }

        let decoded = try JSONDecoder().decode(OpenMeteoResponse.self, from: data)
        guard let result = snapshot(from: decoded, fetchedAt: now) else { throw Failure.badResponse }
        return result
    }

    /// 把接口的数据整理成天气卡要的样子。拆出来是纯函数：给定响应与时间，结果是确定的。
    static func snapshot(from response: OpenMeteoResponse, fetchedAt: Date) -> WeatherSnapshot? {
        let zone = TimeZone(secondsFromGMT: response.utcOffsetSeconds) ?? .current
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = zone
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone

        guard
            let now = parser.date(from: response.current.time),
            let high = element(response.daily.temperatureMax, 0),
            let low = element(response.daily.temperatureMin, 0)
        else { return nil }

        let current = WeatherCondition(
            code: Int(response.current.weatherCode),
            isDay: response.current.isDay != 0
        )
        let nowSlot = WeatherSnapshot.Slot(
            kind: .now,
            date: now,
            temperature: Int(response.current.temperature.rounded()),
            condition: current,
            label: "现在",
            caption: nil
        )

        // 当前所在的整点：最后一个不晚于「现在」的整点。降水概率按它取，和系统天气的「降雨概率」同一个口径
        let hourDates: [Date?] = response.hourly.time.map { parser.date(from: $0) }
        let currentHour = hourDates.lastIndex { date in
            guard let date else { return false }
            return date <= now
        }
        let rainChance = currentHour
            .flatMap { element(response.hourly.precipitationProbability, $0) }
            .map { Int($0.rounded()) }

        var later: [WeatherSnapshot.Slot] = []

        // 之后的整点，取接下来 8 个：够挑出前几格，也够把日落夹进去
        if let currentHour {
            for index in hourDates.indices.dropFirst(currentHour + 1).prefix(8) {
                guard
                    let date = hourDates[index],
                    let temperature = element(response.hourly.temperature, index)
                else { continue }
                // 缺天气代码时用 -1 落到「未知」，别默认成 0（晴）冒充
                let condition = WeatherCondition(
                    code: Int(element(response.hourly.weatherCode, index) ?? -1),
                    isDay: (element(response.hourly.isDay, index) ?? 1) != 0
                )
                later.append(WeatherSnapshot.Slot(
                    kind: .hour,
                    date: date,
                    temperature: Int(temperature.rounded()),
                    condition: condition,
                    label: "\(calendar.component(.hour, from: date))时",
                    caption: nil
                ))
            }
        }

        // 日出日落：今天、明天里还没到的，按时间夹在整点之间
        func appendSunEvents(_ texts: [String?], kind: WeatherSnapshot.Slot.Kind) {
            for text in texts {
                guard let text, let date = parser.date(from: text), date > now else { continue }
                let isSunset = kind == .sunset
                let parts = calendar.dateComponents([.hour, .minute], from: date)
                later.append(WeatherSnapshot.Slot(
                    kind: kind,
                    date: date,
                    temperature: nil,
                    condition: WeatherCondition(
                        text: isSunset ? "日落" : "日出",
                        symbol: isSunset ? "sunset.fill" : "sunrise.fill"
                    ),
                    label: String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0),
                    caption: isSunset ? "日落" : "日出"
                ))
            }
        }
        appendSunEvents(response.daily.sunrise, kind: .sunrise)
        appendSunEvents(response.daily.sunset, kind: .sunset)

        let ordered = later.sorted { $0.date < $1.date }
        return WeatherSnapshot(
            fetchedAt: fetchedAt,
            temperature: Int(response.current.temperature.rounded()),
            condition: current,
            high: Int(high.rounded()),
            low: Int(low.rounded()),
            rainChance: rainChance,
            slots: [nowSlot] + ordered.prefix(slotCount - 1)
        )
    }

    /// 取数组里第 `index` 个；越界或是 null 都当没有。
    private static func element<T>(_ array: [T?], _ index: Int) -> T? {
        array.indices.contains(index) ? array[index] : nil
    }
}

#if os(iOS)
import SwiftUI
import TweakCore

extension Color {
    init(hex: String) {
        let n = UInt32(hex.dropFirst(), radix: 16) ?? 0xffffff
        self.init(red: Double(n >> 16) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
    }

    var hex: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        func channel(_ component: CGFloat) -> Int { Int((min(1, max(0, component)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", channel(r), channel(g), channel(b))
    }
}

private struct Snowfall: View {
    let state: HostSnapshot
    let paused: Bool

    var body: some View {
        let count = Int(state.number(.flakes))
        let color = Color(hex: state.settings[.snowColor] ?? "#FFFFFF")
        TimelineView(.animation(minimumInterval: 1 / 30, paused: paused)) { clock in
            Canvas { context, size in
                let t = paused ? 0 : clock.date.timeIntervalSinceReferenceDate * state.number(.speed, default: 1)
                for i in 0..<count {
                    let seed = Double(i)
                    let diameter = 1.4 + Double(i % 5) * 0.75
                    let distance = t * (12 + diameter * 11) + seed * 131.3
                    let y = distance.truncatingRemainder(dividingBy: size.height + 8) - 4
                    let x = (seed * 97.43).truncatingRemainder(dividingBy: size.width + 1) + 9 * sin(seed + t)
                    let rect = CGRect(x: x, y: y, width: diameter, height: diameter)
                    context.fill(Path(ellipseIn: rect), with: .color(color.opacity(0.48 + diameter / 10)))
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

// Decoding a PNG for every tile on every SwiftUI body evaluation (drag,
// slider, bounce state) made the Home preview janky. Key by icon id plus a
// cheap head/tail fingerprint of the immutable theme bytes so a different
// imported theme with the same bundle ID never reuses a stale image.
enum PreviewImageCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    static func image(id: String, data: Data) -> UIImage? {
        let head = data.prefix(16).map { String(format: "%02x", $0) }.joined()
        let tail = data.suffix(16).map { String(format: "%02x", $0) }.joined()
        let key = "\(id):\(data.count):\(head):\(tail)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = UIImage(data: data) else { return nil }
        let pixels = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        cache.setObject(image, forKey: key, cost: max(pixels, data.count))
        return image
    }
}

private let appNames = [
    "MobileSMS": "Messages", "mobilesafari": "Safari", "camera": "Camera", "mobilemail": "Mail",
    "mobileslideshow": "Photos", "mobilecal": "Calendar", "Preferences": "Settings", "mobilephone": "Phone",
    "mobiletimer": "Clock", "mobilenotes": "Notes", "MobileAddressBook": "Contacts", "AppStore": "App Store",
    "facetime": "FaceTime", "calculator": "Calculator", "weather": "Weather", "reminders": "Reminders"
]

struct AppTile: View {
    let id: String
    let data: Data
    let state: HostSnapshot
    let size: CGFloat
    var dock = false
    @State private var lifted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let key = String(id.split(separator: ".").last ?? "")
        let title = appNames[key] ?? key
        let side = size * (state.options.scale ?? 1)
        VStack(spacing: 3) {
            if let image = PreviewImageCache.image(id: id, data: data) {
                Image(uiImage: image).resizable().frame(width: side, height: side)
                    .overlay {
                        if key == "mobilecal", state.icons.name == "Cyanide Classic" {
                            Text(Date.now, format: .dateTime.day()).font(.system(size: side * 0.54, weight: .bold))
                                .foregroundStyle(.black).offset(y: side * 0.12)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: side * (state.options.radius ?? 13.5) / 60, style: .continuous))
                    .saturation(state.settings[.grayscale] == "true" ? 0 : 1)
                    .shadow(color: .black.opacity(0.21), radius: 2, y: 2)
                    .offset(y: lifted ? -state.number(.lift, default: 16) : 0)
            }
            if !dock && !state.options.hideLabels {
                Text(title).font(.system(size: size > 45 ? 12 : 10, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.6).shadow(color: .black, radius: 2, y: 1)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore).accessibilityLabel(title)
        .onTapGesture { bounce() }
        .onChange(of: state.settings[.bounce]) { _ in bounce() }
    }

    private func bounce() {
        guard !reduceMotion, !lifted, state.settings[.bounce] == "true" else { return }
        withAnimation(.easeOut(duration: 0.16)) { lifted = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.42)) { lifted = false }
        }
    }
}

struct HomePreview: View {
    private static let lightWallpaper = wallpaper("solarium_light")
    private static let darkWallpaper = wallpaper("solarium_dark")

    private static func wallpaper(_ resource: String) -> UIImage? {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: resource, withExtension: "jpg") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    let state: HostSnapshot
    var previewName: String? = nil
    var expanded = false
    let resize: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0
    @GestureState private var translation: CGFloat = 0

    private var columns: Int { Int(state.number(.columns, default: 4)) }
    private var compact: Bool { state.settings[.compact] == "true" }
    private var dark: Bool { state.settings[.dark].map { $0 == "true" } ?? (scheme == .dark) }
    private var tint: Color { Color(hex: state.settings[.accent] ?? "#FFFFFF") }

    private var grid: [String] {
        let ordered = ["MobileSMS", "AppStore", "mobileslideshow", "camera", "weather", "mobiletimer",
                       "Maps", "Preferences", "Music", "mobilenotes", "facetime", "reminders"].map { "com.apple." + $0 }
        let keys = Set(state.icons.images.keys).subtracting(dock)
        return ordered.filter(keys.contains) + keys.subtracting(ordered).sorted()
    }

    private var dock: [String] {
        guard state.icons.images.count > 8 else { return [] }
        return ["mobilephone", "mobilemail", "mobilesafari", "Music"]
            .map { "com.apple." + $0 }.filter { state.icons.images[$0] != nil }
    }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.height < 230
            let rows = expanded ? max(1, min(5, Int((proxy.size.height - 150) / 96))) : (wide ? 1 : 2)
            let capacity = rows * columns
            let ids = grid
            let pages = max(1, (ids.count + capacity - 1) / capacity)
            let selected = min(page, pages - 1)
            let scale = state.options.scale ?? 1
            // Compress the upper end only when space is tight, keeping each slider step visible.
            let cell = max(1, (proxy.size.width - 42) / CGFloat(columns))
            let natural = min(expanded ? 57.0 : 39.0, cell * 0.78)
            let maximum = min(expanded ? 71.0 : 46.0, cell * 0.94)
            let side = scale <= 1 ? natural : (natural + (maximum - natural) * (scale - 1) * 2) / scale
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    if expanded {
                        Text(state.icons.name).font(.headline).lineLimit(1)
                        Spacer()
                    } else {
                        Text(previewName.map { "Preview · " + $0 } ?? "Home preview")
                            .font(.subheadline.bold()).lineLimit(1)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.black.opacity(0.48), in: Capsule())
                            .accessibilityIdentifier("previewTitle")
                        Spacer()
                    }
                    Button(action: resize) {
                        Image(systemName: expanded ? "xmark" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 12, weight: .bold)).frame(width: 34, height: 34)
                            .background(.black.opacity(0.48), in: Circle())
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel(expanded ? "Close preview" : "Expand preview")
                        .accessibilityIdentifier(expanded ? "closePreview" : "resizePreview").padding(.leading, 6)
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.leading, 14).padding(.trailing, 6)
                GeometryReader { area in
                    let w = max(1, area.size.width)
                    let drag = reduceMotion ? 0 : max(-1, min(1, translation / w))
                    let turn = state.number(.rotation) * (state.settings[.reverse] == "true" ? -1 : 1)
                    ForEach(max(0, selected - 1)...min(pages - 1, selected + 1), id: \.self) { index in
                        let position = CGFloat(index - selected) + drag
                        let slice = Array(ids.dropFirst(index * capacity).prefix(capacity))
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns),
                                  spacing: compact ? 3 : (expanded ? 22 : 10)) {
                            ForEach(Array(slice.enumerated()), id: \.element) { i, id in
                                if let data = state.icons.images[id] {
                                    AppTile(id: id, data: data, state: state, size: side)
                                        .rotationEffect(.degrees(state.number(.tilt) * (i.isMultiple(of: 2) ? 1 : -1)))
                                        .offset(y: state.number(.gravity) * (0.3 + 0.7 * abs(sin(Double(i) * 2))))
                                }
                            }
                        }
                        .padding(.horizontal, expanded ? 18 : 12)
                        .frame(width: w, height: area.size.height, alignment: expanded ? .top : .center)
                        .offset(y: -state.number(.gravity) * 0.48)
                        .animation(reduceMotion ? nil : .spring(response: 0.55, dampingFraction: 0.46), value: state.number(.gravity))
                        .rotation3DEffect(.degrees(reduceMotion ? 0 : -position * turn), axis: (0, 1, 0), perspective: 0.6)
                        .opacity(max(0, 1 - abs(position)))
                        .offset(x: position * w)
                        .accessibilityHidden(index != selected)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 12).updating($translation) { value, delta, _ in
                    delta = value.translation.width
                }.onEnded { value in
                    let distance = value.predictedEndTranslation.width
                    guard abs(distance) > 38 else { return }
                    page = min(pages - 1, max(0, selected + (distance < 0 ? 1 : -1)))
                })
                .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: page)
                .animation(reduceMotion || translation != 0 ? nil : .easeOut(duration: 0.4), value: translation)
                .onChange(of: pages) { _ in page = 0 }
                .onChange(of: state.settings[.rotation]) { [old = state.settings[.rotation]] new in
                    if old == nil && new != nil && pages > 1 { page = selected == 0 ? 1 : 0 }
                }
                if pages > 1 {
                    Button { page = (selected + 1) % pages } label: {
                        HStack(spacing: 5) {
                            let start = min(max(0, selected - 3), max(0, pages - 7))
                            ForEach(start..<min(start + 7, pages), id: \.self) { n in
                                Circle().fill(selected == n ? tint : .white.opacity(0.44)).frame(width: 6, height: 6)
                            }
                        }.padding(.horizontal, 16).frame(height: 25).contentShape(Rectangle())
                    }.accessibilityLabel("Page \(selected + 1) of \(pages)").accessibilityIdentifier(expanded ? "expandedNextPage" : "nextPage")
                }
                if !dock.isEmpty && !wide {
                    HStack(spacing: 0) {
                        ForEach(dock, id: \.self) { id in
                            if let data = state.icons.images[id] {
                                AppTile(id: id, data: data, state: state, size: side, dock: true)
                            }
                        }
                    }.frame(height: expanded ? 88 : 57)
                        .background(tint.opacity(state.settings[.accent] == nil ? 0.23 : 0.6),
                                    in: RoundedRectangle(cornerRadius: expanded ? 34 : 21, style: .continuous))
                        .padding(.horizontal, 10).padding(.bottom, 10)
                }
            }
        }
        .foregroundStyle(.white)
        .background {
            ZStack {
                LinearGradient(colors: [.indigo, .teal], startPoint: .topTrailing, endPoint: .bottomLeading)
                if let image = dark ? Self.darkWallpaper : Self.lightWallpaper {
                    Image(uiImage: image).resizable().scaledToFill()
                }
                Color.black.opacity(dark ? 0.06 : 0.26)
            }
            // A portrait wallpaper extends beyond the clipped card. Keep the toolbar tappable.
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .overlay { if state.settings[.flakes] != nil { Snowfall(state: state, paused: reduceMotion) } }
        .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : 22, style: .continuous))

    }
}
#endif

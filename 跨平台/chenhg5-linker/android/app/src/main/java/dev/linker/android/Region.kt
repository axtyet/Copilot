package dev.linker.android

import java.util.Locale

// Where a node is, so people see "🇯🇵 Japan" instead of "vless-jp-03".
// A port of web/src/region.ts (keep the two in step): the country measured
// through the node (GET /v1/regions) wins; otherwise a guess from the name.

/** The app's language among those it has: "en", "zh", "zh-TW" or "ru". */
fun linkerLang(locale: Locale = Locale.getDefault()): String = when {
    locale.language == "ru" -> "ru"
    locale.language != "zh" -> "en"
    locale.script == "Hant" || locale.country in setOf("TW", "HK", "MO") -> "zh-TW"
    else -> "zh"
}

private class RegionDef(val code: String, val zh: String, val tw: String, val en: String, val ru: String, keys: String) {
    val keys = Regex(keys, RegexOption.IGNORE_CASE)

    fun name(lang: String) = when (lang) { "zh" -> zh; "zh-TW" -> tw; "ru" -> ru; else -> en }
}

private val regions = listOf(
    RegionDef("HK", "香港", "香港", "Hong Kong", "Гонконг", """🇭🇰|\bhk\b|\bhkg\b|hong ?kong|香港|港"""),
    RegionDef("TW", "台湾", "台灣", "Taiwan", "Тайвань", """🇹🇼|\btw\b|\btpe\b|taiwan|hinet|台湾|台灣|台北"""),
    RegionDef("JP", "日本", "日本", "Japan", "Япония", """🇯🇵|\bjp\b|\bnrt\b|\bhnd\b|\bkix\b|japan|tokyo|osaka|日本|东京|東京|大阪"""),
    RegionDef("SG", "新加坡", "新加坡", "Singapore", "Сингапур", """🇸🇬|\bsg\b|singapore|新加坡|狮城"""),
    RegionDef("KR", "韩国", "韓國", "Korea", "Южная Корея", """🇰🇷|\bkr\b|korea|seoul|韩国|首尔"""),
    RegionDef("US", "美国", "美國", "United States", "США", """🇺🇸|\bus\b|\busa\b|united states|america|los angeles|\bla\b|\blax\b|\bsjc\b|\bsea\b|\bnyc\b|san jose|seattle|new york|dallas|chicago|美国|洛杉矶|硅谷|西雅图|圣何塞"""),
    RegionDef("GB", "英国", "英國", "United Kingdom", "Великобритания", """🇬🇧|\buk\b|united kingdom|britain|london|英国|伦敦"""),
    RegionDef("DE", "德国", "德國", "Germany", "Германия", """🇩🇪|\bde\b|germany|frankfurt|berlin|德国|法兰克福"""),
    RegionDef("FR", "法国", "法國", "France", "Франция", """🇫🇷|\bfr\b|france|paris|法国|巴黎"""),
    RegionDef("NL", "荷兰", "荷蘭", "Netherlands", "Нидерланды", """🇳🇱|\bnl\b|netherlands|amsterdam|荷兰"""),
    RegionDef("CA", "加拿大", "加拿大", "Canada", "Канада", """🇨🇦|\bca\b|canada|toronto|vancouver|加拿大"""),
    RegionDef("AU", "澳大利亚", "澳洲", "Australia", "Австралия", """🇦🇺|\bau\b|australia|sydney|澳大利亚|澳洲|悉尼"""),
    RegionDef("IN", "印度", "印度", "India", "Индия", """🇮🇳|\bin\b|india|mumbai|印度"""),
    RegionDef("TR", "土耳其", "土耳其", "Turkey", "Турция", """🇹🇷|\btr\b|turkey|istanbul|土耳其"""),
    RegionDef("RU", "俄罗斯", "俄羅斯", "Russia", "Россия", """🇷🇺|\bru\b|russia|moscow|俄罗斯"""),
)

private val flagEmoji = Regex("""[\x{1F1E6}-\x{1F1FF}]{2}""")

/** The flag emoji of an ISO country code. */
fun flagOf(code: String): String =
    code.uppercase().map { String(Character.toChars(0x1F1E6 + (it - 'A'))) }.joinToString("")

fun countryName(code: String, lang: String): String {
    regions.firstOrNull { it.code == code.uppercase() }?.let { return it.name(lang) }
    val display = when (lang) { "zh" -> Locale.SIMPLIFIED_CHINESE; "zh-TW" -> Locale.TRADITIONAL_CHINESE; "ru" -> Locale.forLanguageTag("ru"); else -> Locale.ENGLISH }
    return Locale("", code.uppercase()).getDisplayCountry(display).ifEmpty { code }
}

/** Where a node is: code ("" when unknown), flag, place name, its name without a flag. */
data class Place(val code: String, val flag: String, val place: String, val label: String, val measured: Boolean)

fun placeOf(name: String, lang: String, country: String? = null, city: String? = null): Place {
    val label = name.replace(flagEmoji, "").replace(Regex("""\s+"""), " ").trim().ifEmpty { name }
    if (country != null && Regex("^[A-Za-z]{2}$").matches(country)) {
        val c = countryName(country, lang)
        val town = city?.takeIf { it.isNotEmpty() && it != c }
        return Place(country.uppercase(), flagOf(country), if (town != null) "$c · $town" else c, label, measured = true)
    }
    val key = name.replace(Regex("[-_|·]"), " ")
    val r = regions.firstOrNull { it.keys.containsMatchIn(key) }
        ?: return Place("", "🌐", when (lang) { "zh" -> "其他地区"; "zh-TW" -> "其他地區"; "ru" -> "Другие страны"; else -> "Elsewhere" }, label, measured = false)
    return Place(r.code, flagOf(r.code), r.name(lang), label, measured = false)
}

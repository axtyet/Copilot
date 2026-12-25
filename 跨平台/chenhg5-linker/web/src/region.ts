import { dateLocale, type Lang } from "./i18n";

// Guess where a node is from its name, so people see "🇯🇵 日本" instead of
// "vless-jp-03". Providers name nodes in many ways: flags, ISO codes,
// English or Chinese place names.

interface Region {
  code: string;
  flag: string;
  zh: string;
  tw: string; // Traditional, as Taiwan writes it
  en: string;
  ru: string;
  fa: string;
  keys: RegExp;
}

const regions: Region[] = [
  { code: "HK", flag: "🇭🇰", zh: "香港", tw: "香港", en: "Hong Kong", ru: "Гонконг", fa: "هنگ‌کنگ", keys: /🇭🇰|\bhk\b|\bhkg\b|hong ?kong|香港|港/i },
  { code: "TW", flag: "🇹🇼", zh: "台湾", tw: "台灣", en: "Taiwan", ru: "Тайвань", fa: "تایوان", keys: /🇹🇼|\btw\b|\btpe\b|taiwan|hinet|台湾|台灣|台北/i },
  { code: "JP", flag: "🇯🇵", zh: "日本", tw: "日本", en: "Japan", ru: "Япония", fa: "ژاپن", keys: /🇯🇵|\bjp\b|\bnrt\b|\bhnd\b|\bkix\b|japan|tokyo|osaka|日本|东京|東京|大阪/i },
  { code: "SG", flag: "🇸🇬", zh: "新加坡", tw: "新加坡", en: "Singapore", ru: "Сингапур", fa: "سنگاپور", keys: /🇸🇬|\bsg\b|singapore|新加坡|狮城/i },
  { code: "KR", flag: "🇰🇷", zh: "韩国", tw: "韓國", en: "Korea", ru: "Южная Корея", fa: "کرهٔ جنوبی", keys: /🇰🇷|\bkr\b|korea|seoul|韩国|首尔/i },
  { code: "US", flag: "🇺🇸", zh: "美国", tw: "美國", en: "United States", ru: "США", fa: "آمریکا", keys: /🇺🇸|\bus\b|\busa\b|united states|america|los angeles|\bla\b|\blax\b|\bsjc\b|\bsea\b|\bnyc\b|san jose|seattle|new york|dallas|chicago|美国|洛杉矶|硅谷|西雅图|圣何塞/i },
  { code: "GB", flag: "🇬🇧", zh: "英国", tw: "英國", en: "United Kingdom", ru: "Великобритания", fa: "بریتانیا", keys: /🇬🇧|\buk\b|united kingdom|britain|london|英国|伦敦/i },
  { code: "DE", flag: "🇩🇪", zh: "德国", tw: "德國", en: "Germany", ru: "Германия", fa: "آلمان", keys: /🇩🇪|\bde\b|germany|frankfurt|berlin|德国|法兰克福/i },
  { code: "FR", flag: "🇫🇷", zh: "法国", tw: "法國", en: "France", ru: "Франция", fa: "فرانسه", keys: /🇫🇷|\bfr\b|france|paris|法国|巴黎/i },
  { code: "NL", flag: "🇳🇱", zh: "荷兰", tw: "荷蘭", en: "Netherlands", ru: "Нидерланды", fa: "هلند", keys: /🇳🇱|\bnl\b|netherlands|amsterdam|荷兰/i },
  { code: "CA", flag: "🇨🇦", zh: "加拿大", tw: "加拿大", en: "Canada", ru: "Канада", fa: "کانادا", keys: /🇨🇦|\bca\b|canada|toronto|vancouver|加拿大/i },
  { code: "AU", flag: "🇦🇺", zh: "澳大利亚", tw: "澳洲", en: "Australia", ru: "Австралия", fa: "استرالیا", keys: /🇦🇺|\bau\b|australia|sydney|澳大利亚|澳洲|悉尼/i },
  { code: "IN", flag: "🇮🇳", zh: "印度", tw: "印度", en: "India", ru: "Индия", fa: "هند", keys: /🇮🇳|\bin\b|india|mumbai|印度/i },
  { code: "TR", flag: "🇹🇷", zh: "土耳其", tw: "土耳其", en: "Turkey", ru: "Турция", fa: "ترکیه", keys: /🇹🇷|\btr\b|turkey|istanbul|土耳其/i },
  { code: "RU", flag: "🇷🇺", zh: "俄罗斯", tw: "俄羅斯", en: "Russia", ru: "Россия", fa: "روسیه", keys: /🇷🇺|\bru\b|russia|moscow|俄罗斯/i },
];

export interface Place {
  code: string; // ISO country code, "" when unknown; draw it with <Flag>
  flag: string; // emoji, for plain text only
  place: string; // "日本" / "Japan"
  label: string; // the node name without flag emoji
  measured: boolean; // from the node's real exit IP, not guessed from its name
}

const flagEmoji = /[\u{1F1E6}-\u{1F1FF}]{2}/gu;

function flagOf(code: string) {
  return [...code.toUpperCase()].map((c) => String.fromCodePoint(0x1f1e6 + c.charCodeAt(0) - 65)).join("");
}

const regionName = (r: Region, lang: Lang) => ({ en: r.en, zh: r.zh, "zh-TW": r.tw, ru: r.ru, fa: r.fa })[lang];

export function countryName(code: string, lang: Lang) {
  const known = regions.find((r) => r.code === code.toUpperCase());
  if (known) return regionName(known, lang);
  try {
    return new Intl.DisplayNames([dateLocale(lang)], { type: "region", style: lang === "ru" || lang === "fa" ? "short" : "long" }).of(code.toUpperCase()) ?? code;
  } catch {
    return code;
  }
}

const cityZh: Record<string, string> = {
  "Los Angeles": "洛杉矶", "San Jose": "圣何塞", "Fremont": "弗里蒙特", "Santa Clara": "圣克拉拉", "Seattle": "西雅图",
  "San Francisco": "旧金山", "Dallas": "达拉斯", "Chicago": "芝加哥", "New York City": "纽约", "New York": "纽约",
  "Ashburn": "阿什本", "Miami": "迈阿密", "Phoenix": "凤凰城", "Tokyo": "东京", "Osaka": "大阪", "Singapore": "新加坡",
  "Hong Kong": "香港", "Taipei": "台北", "Taichung": "台中", "Seoul": "首尔", "Frankfurt am Main": "法兰克福",
  "Frankfurt": "法兰克福", "London": "伦敦", "Amsterdam": "阿姆斯特丹", "Paris": "巴黎", "Sydney": "悉尼",
  "Toronto": "多伦多", "Vancouver": "温哥华", "Mumbai": "孟买", "Istanbul": "伊斯坦布尔", "Moscow": "莫斯科",
};

// Taiwan's names for the same cities.
const cityTW: Record<string, string> = {
  "Los Angeles": "洛杉磯", "San Jose": "聖荷西", "Fremont": "佛利蒙", "Santa Clara": "聖塔克拉拉", "Seattle": "西雅圖",
  "San Francisco": "舊金山", "Dallas": "達拉斯", "Chicago": "芝加哥", "New York City": "紐約", "New York": "紐約",
  "Ashburn": "阿什本", "Miami": "邁阿密", "Phoenix": "鳳凰城", "Tokyo": "東京", "Osaka": "大阪", "Singapore": "新加坡",
  "Hong Kong": "香港", "Taipei": "台北", "Taichung": "台中", "Seoul": "首爾", "Frankfurt am Main": "法蘭克福",
  "Frankfurt": "法蘭克福", "London": "倫敦", "Amsterdam": "阿姆斯特丹", "Paris": "巴黎", "Sydney": "雪梨",
  "Toronto": "多倫多", "Vancouver": "溫哥華", "Mumbai": "孟買", "Istanbul": "伊斯坦堡", "Moscow": "莫斯科",
};

const cityRu: Record<string, string> = {
  "Los Angeles": "Лос-Анджелес", "San Jose": "Сан-Хосе", "Fremont": "Фримонт", "Santa Clara": "Санта-Клара", "Seattle": "Сиэтл",
  "San Francisco": "Сан-Франциско", "Dallas": "Даллас", "Chicago": "Чикаго", "New York City": "Нью-Йорк", "New York": "Нью-Йорк",
  "Ashburn": "Ашберн", "Miami": "Майами", "Phoenix": "Финикс", "Tokyo": "Токио", "Osaka": "Осака", "Singapore": "Сингапур",
  "Hong Kong": "Гонконг", "Taipei": "Тайбэй", "Taichung": "Тайчжун", "Seoul": "Сеул", "Frankfurt am Main": "Франкфурт-на-Майне",
  "Frankfurt": "Франкфурт", "London": "Лондон", "Amsterdam": "Амстердам", "Paris": "Париж", "Sydney": "Сидней",
  "Toronto": "Торонто", "Vancouver": "Ванкувер", "Mumbai": "Мумбаи", "Istanbul": "Стамбул", "Moscow": "Москва",
  "Helsinki": "Хельсинки", "Stockholm": "Стокгольм", "Warsaw": "Варшава", "Vienna": "Вена", "Berlin": "Берлин",
  "Saint Petersburg": "Санкт-Петербург", "St Petersburg": "Санкт-Петербург", "Almaty": "Алматы", "Riga": "Рига", "Tallinn": "Таллин",
};
const cityFa: Record<string, string> = {
  "Los Angeles": "لس آنجلس", "San Jose": "سن خوزه", "Fremont": "فریمونت", "Santa Clara": "سانتا کلارا", "Seattle": "سیاتل", "San Francisco": "سان فرانسیسکو",
  "Dallas": "دالاس", "Chicago": "شیکاگو", "New York City": "نیویورک", "New York": "نیویورک", "Ashburn": "اشبرن", "Miami": "میامی",
  "Phoenix": "فینیکس", "Tokyo": "توکیو", "Osaka": "اوساکا", "Singapore": "سنگاپور", "Hong Kong": "هنگ‌کنگ", "Taipei": "تایپه",
  "Taichung": "تایچونگ", "Seoul": "سئول", "Frankfurt am Main": "فرانکفورت", "Frankfurt": "فرانکفورت", "London": "لندن", "Amsterdam": "آمستردام",
  "Paris": "پاریس", "Sydney": "سیدنی", "Toronto": "تورنتو", "Vancouver": "ونکوور", "Mumbai": "بمبئی", "Istanbul": "استانبول",
  "Moscow": "مسکو", "Helsinki": "هلسینکی", "Stockholm": "استکهلم", "Warsaw": "ورشو", "Vienna": "وین", "Berlin": "برلین",
  "Dubai": "دبی", "Yerevan": "ایروان",
};

const cities: Partial<Record<Lang, Record<string, string>>> = { zh: cityZh, "zh-TW": cityTW, ru: cityRu, fa: cityFa };
const elsewhere: Record<Lang, string> = { en: "Elsewhere", zh: "其他地区", "zh-TW": "其他地區", ru: "Другие страны", fa: "جاهای دیگر" };

// placeOf prefers the country (and city) measured through the node, from
// Linker's exit check, and falls back to guessing from the node's name.
export function placeOf(name: string, lang: Lang, country?: string, city?: string): Place {
  const label = name.replace(flagEmoji, "").replace(/\s+/g, " ").trim() || name;
  if (country && /^[A-Za-z]{2}$/.test(country)) {
    const c = countryName(country, lang);
    const town = city ? (cities[lang]?.[city] ?? city) : "";
    return { code: country.toUpperCase(), flag: flagOf(country), place: town && town !== c ? `${c} · ${town}` : c, label, measured: true };
  }
  const r = regions.find((x) => x.keys.test(name.replace(/[-_|·]/g, " ")));
  // A name never gives a city: only the measured exit does.
  if (!r) return { code: "", flag: "🌐", place: elsewhere[lang], label, measured: false };
  return { code: r.code, flag: r.flag, place: regionName(r, lang), label, measured: false };
}

export type Quality = "great" | "ok" | "slow" | "down" | "unknown";

export function qualityOf(ms?: number, error?: string): Quality {
  if (error) return "down";
  if (ms === undefined) return "unknown";
  if (ms < 200) return "great";
  if (ms < 500) return "ok";
  return "slow";
}

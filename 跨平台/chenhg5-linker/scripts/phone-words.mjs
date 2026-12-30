// Words the phone apps say differently from the desktop: in fewer letters,
// where the desktop's do not fit a narrow phone, or because the phone means
// something else (a phone has no IPv6 switch: public IPv6 is refused there
// when the network has none). Both copy scripts use them
// (ios/scripts and android/scripts/strings-from-i18n.mjs) in place of the
// text in web/src/i18n.tsx; every other word is the desktop's.
export const PHONE_WORDS = {
  en: {
    "reason.conn.ipv6_off": "This network has no IPv6",
  },
  zh: {
    "reason.conn.ipv6_off": "当前网络不支持 IPv6",
  },
  zhTW: {
    "reason.conn.ipv6_off": "目前網路不支援 IPv6",
  },
  ru: {
    "reason.conn.ipv6_off": "В этой сети нет IPv6",
    "home.auto": "Авто (быстрый)",
    "home.pasteLink": "Вставить",
    "home.mode.smartBody": "По правилам: местные сайты напрямую, зарубежные через сервер.",
    "home.mode.allBody": "Все сайты идут через выбранный сервер; правила не действуют.",
    "home.mode.pauseBody": "Всё идёт напрямую, не через сервер. Linker остаётся включённым.",
    "loc.subtitle": "Откуда ваш трафик выходит в интернет.",
    "set.theme.system": "Система",
    "set.accent.mist": "Туман",
    "set.accent.mono": "Ч/б",
    "home.paused": "Напрямую",
    "home.pausedBodyMode": "Все сайты открываются напрямую, не через сервер.",
    "apps.fastest": "Быстрейший",
    "req.closed": "Закрыто",
    "req.failed": "Сбой",
    "asst.providerOpenAI": "Совм. с OpenAI",
    "sites.cat.ai": "ИИ",
    "sites.cat.streaming": "Медиа",
    "sites.cat.apple": "Apple",
    "sites.cat.ads": "Реклама",
    "sites.cat.cn": "Китай",
    "sites.cat.ru": "Россия",
    "sites.cat.ir": "Иран",
  },
};

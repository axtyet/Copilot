// Search in Settings: which rows a query keeps. Every word of the query must
// be in what the row says (its title, hint and section) or in the other
// words people use for it, in any of the app's languages.

// words are those other names, by row.
export const words = {
  account: "sign out log out logout password 退出登录 登出 密码 密碼 выйти выход пароль войти خروج ورود گذرواژه رمز",
  backup: "restore export import webdav icloud 恢复 恢復 还原 還原 导出 匯出 导入 匯入 同步 восстановить восстановление экспорт импорт резервная копия бэкап بازیابی پشتیبان خروجی ورودی همگام‌سازی",
  guide: "onboarding tutorial welcome help 引导 引導 教程 教學 新手 帮助 說明 обучение руководство помощь начало знакомство راهنما آموزش کمک شروع",
  install: "install everyone all users accounts shared computer program files administrator 安装 所有人 所有用户 共享 安裝 所有使用者 установить все пользователи общий نصب همه کاربران",
  update: "version upgrade release changelog 版本 升级 升級 更新 версия обновление обновить выпуск نسخه به‌روزرسانی انتشار ارتقا",
  lang: "language english chinese 语言 語言 中文 英文 繁体 繁體 简体 簡體 russian язык русский английский persian farsi زبان فارسی انگلیسی روسی",
  theme: "dark light night mode appearance 深色 浅色 淺色 夜间 夜間 暗黑 外观 外觀 主题 主題 тёмная светлая ночной режим оформление внешний вид тема تیره روشن شب ظاهر پوسته",
  accent: "color colour theme 颜色 顏色 配色 强调色 強調色 цвет رنگ",
  login: "start at login startup boot autostart launch auto start 开机 開機 自启 自啟 自动启动 自動啟動 启动 啟動 автозапуск автозагрузка вход в систему запуск اجرای خودکار شروع ورود راه‌اندازی",
  silent: "hidden minimized background startup boot 静默 靜默 后台 背景 最小化 开机 開機 скрытый свёрнутый фоновый фон запуск پنهان پس‌زمینه بی‌صدا",
  light: "memory ram webview 内存 記憶體 省内存 轻量 輕量 память озу حافظه رم",
  dock: "dock icon 程序坞 图标 圖示 значок иконка نماد آیکون داک",
  menuSpeed: "menu bar tray status bar network speed 菜单栏 選單列 托盘 系統匣 网速 網速 строка меню трей скорость сети نوار منو سینی سرعت شبکه",
  menuSpeedTraffic: "menu bar tray status bar network speed proxied proxy only direct 菜单栏 選單列 托盘 系統匣 网速 網速 代理 直连 直連 строка меню трей скорость прокси напрямую نوار منو سینی سرعت پروکسی مستقیم",
  menuSpeedLines: "menu bar status bar network speed two lines narrow width 菜单栏 選單列 网速 網速 两行 兩行 宽度 寬度 строка меню скорость сети две строки نوار منو سرعت شبکه دو خط",
  links: "url scheme clash linker:// deep link 链接 連結 一键导入 一鍵匯入 ссылка ссылки схема پیوند لینک",
  tun: "tun vpn virtual network card adapter enhanced mode helper global all apps games 增强 增強 虚拟网卡 虛擬網卡 网卡 網卡 全局 接管 游戏 遊戲 впн виртуальный адаптер сетевая карта глобальный все приложения игры расширенный وی‌پی‌ان فیلترشکن کارت شبکه مجازی همه برنامه‌ها بازی تقویت‌شده",
  tailscale: "tailscale zerotier vpn mesh bypass 组网 組網 绕过 繞過 впн сеть обход وی‌پی‌ان شبکه دور زدن",
  lan: "lan share gateway phone tv devices 局域网 區域網路 共享 网关 閘道 手机 手機 电视 電視 热点 локальная сеть раздача шлюз телефон телевизор устройства شبکه محلی اشتراک‌گذاری دروازه گوشی تلفن تلویزیون دستگاه",
  networks: "wifi wi-fi ssid network home office router 无线 無線 路由器 公司 家里 家裡 自动切换 自動切換 сеть вайфай роутер дом работа وای‌فای شبکه خانه محل کار مودم روتر",
  notes: "notify alert push message 提醒 推送 通知 消息 уведомления оповещения сообщения اعلان هشدار پیام",
  ports: "port mixed listen socks http 端口 连接埠 連接埠 監聽 监听 7890 порт порты پورت",
  test: "latency ping speed url delay 延迟 延遲 测速 測速 测试 測試 задержка пинг скорость тест проверка تأخیر پینگ سرعت آزمایش تست",
  hotkeys: "hotkey shortcut keyboard keys 快捷键 快速鍵 热键 熱鍵 键盘 鍵盤 горячие клавиши сочетание клавиатура کلید میان‌بر صفحه‌کلید",
  dns: "dns resolver doh nameserver resolve domain leak 域名 網域 解析 泄漏 洩漏 домен домены разрешение утечка резолвер دامنه نشت",
  hosts: "hosts host override 解析 自定义 自訂 переопределение свои میزبان",
  fakeip: "fakeip fake-ip fake ip filter dns nas 真实 真實 ip настоящий реальный ip آی‌پی واقعی جعلی",
  ipv6: "v6 ip6 ipv6",
  stack: "tun stack gvisor system mixed 协议栈 協定棧 堆叠 стек پشته",
  mtu: "tun mtu packet size 分片 包大小 размер пакета بسته اندازه",
  strict: "tun strict route leak 严格路由 嚴格路由 泄漏 洩漏 строгая маршрутизация утечка مسیر سخت‌گیرانه نشت",
  kill: "tun kill switch leak block firewall 断网保护 斷網保護 泄漏 洩漏 блокировка утечка аварийная قطع اضطراری نشت",
  listeners: "listener inbound port users extra 入站 端口 連接埠 входящий порт порты пользователи شنونده پورت ورودی کاربر",
};

export const fold = (s: string) => s.toLowerCase().normalize("NFKC").replace(/ё/g, "е").replace(/ي/g, "ی").replace(/ك/g, "ک").replace(/\u200c/g, " ");

// Latin, Cyrillic and Arabic-script words match from their start ("tun", not
// "opportunity"); Chinese anywhere.
function has(text: string, word: string): boolean {
  if (!/^[a-zа-я0-9\u0600-\u06ff]/.test(word)) return text.includes(word);
  for (let i = text.indexOf(word); i >= 0; i = text.indexOf(word, i + 1)) if (i === 0 || !/[a-zа-я0-9\u0600-\u06ff]/.test(text[i - 1])) return true;
  return false;
}

export function finds(query: string, ...texts: (string | undefined)[]): boolean {
  const text = fold(texts.filter(Boolean).join(" \n "));
  return fold(query)
    .split(/\s+/)
    .filter(Boolean)
    .every((w) => has(text, w));
}

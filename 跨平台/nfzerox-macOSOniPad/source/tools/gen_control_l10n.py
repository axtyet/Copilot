#!/usr/bin/env python3
"""Generate aligned 41-language macOS .lproj localization files for:
  - Flashlight      (host app + Control Center widget)
  - Rotation Lock   (host app + Control Center widget)
  - Keyboard        (app)

Usage:
  gen_control_l10n.py <target: flashlight|rotation|keyboard> <resources_dir> [<resources_dir2> ...]
"""
import os
import pathlib
import sys

# Exact 41 macOS system locales matching ControlCenter.app/Contents/Resources/*.lproj
LOCALES = [
    "ar", "ca", "cs", "da", "de", "el", "en", "en_AU", "en_GB",
    "es", "es_419", "es_US", "fi", "fr", "fr_CA", "he", "hi", "hr",
    "hu", "id", "it", "ja", "ko", "ms", "nl", "no", "pl", "pt_BR",
    "pt_PT", "ro", "ru", "sk", "sl", "sv", "th", "tr", "uk", "vi",
    "zh_CN", "zh_HK", "zh_TW",
]

# Translation table: key -> {locale: string}. Missing locale falls back to base lang or "en".
STRINGS = {
    # --- App / Control Display Names ---
    "Flashlight": {
        "ar": "المصباح اليدوي", "ca": "Llanterna", "cs": "Svítilna", "da": "Lommelygte",
        "de": "Taschenlampe", "el": "Φακός", "en": "Flashlight", "en_AU": "Torch",
        "en_GB": "Torch", "es": "Linterna", "es_419": "Linterna", "es_US": "Linterna",
        "fi": "Taskulamppu", "fr": "Lampe torche", "fr_CA": "Lampe de poche",
        "he": "פנס", "hi": "फ़्लैशलाइट", "hr": "Svjetiljka", "hu": "Zseblámpa",
        "id": "Senter", "it": "Torcia", "ja": "フラッシュライト", "ko": "손전등",
        "ms": "Lampu Suluh", "nl": "Zaklamp", "no": "Lommelykt", "pl": "Latarka",
        "pt_BR": "Lanterna", "pt_PT": "Lanterna", "ro": "Lanternă", "ru": "Фонарик",
        "sk": "Svietidlo", "sl": "Svetilka", "sv": "Ficklampa", "th": "ไฟฉาย",
        "tr": "El Feneri", "uk": "Ліхтарик", "vi": "Đèn pin",
        "zh_CN": "手电筒", "zh_HK": "電筒", "zh_TW": "手電筒",
    },
    "Rotation Lock": {
        "ar": "قفل الاتجاه", "ca": "Bloqueig de la rotació", "cs": "Zámek orientace",
        "da": "Rotationslås", "de": "Ausrichtungssperre", "el": "Κλείδωμα προσανατολισμού",
        "en": "Rotation Lock", "en_AU": "Rotation Lock", "en_GB": "Rotation Lock",
        "es": "Bloqueo de orientación", "es_419": "Bloqueo de orientación", "es_US": "Bloqueo de orientación",
        "fi": "Suunnan lukitus", "fr": "Verrouillage de l’orientation", "fr_CA": "Verrouillage de l’orientation",
        "he": "נעילת סיבוב", "hi": "रोटेशन लॉक", "hr": "Zaključavanje rotacije",
        "hu": "Tájolászár", "id": "Kunci Orientasi", "it": "Blocco rotazione",
        "ja": "画面の向きをロック", "ko": "화면 방향 잠금", "ms": "Kunci Orientasi",
        "nl": "Rotatievergrendeling", "no": "Retningslås", "pl": "Blokada orientacji",
        "pt_BR": "Bloqueio de Orientação", "pt_PT": "Bloqueio da orientação",
        "ro": "Blocare orientare", "ru": "Блокировка ориентации", "sk": "Zámok orientácie",
        "sl": "Zaklep zasuka", "sv": "Rotationslås", "th": "ล็อกแนวตั้ง",
        "tr": "Yön Kilidi", "uk": "Замок орієнтації", "vi": "Khóa hướng",
        "zh_CN": "旋转锁定", "zh_HK": "直向鎖定", "zh_TW": "旋轉鎖定",
    },

    # --- Common On / Off / Toggle States ---
    "On": {
        "ar": "تشغيل", "ca": "Activat", "cs": "Zapnuto", "da": "Til", "de": "Ein",
        "el": "Ναι", "en": "On", "en_AU": "On", "en_GB": "On", "es": "Sí",
        "es_419": "Sí", "es_US": "Sí", "fi": "Päällä", "fr": "Oui", "fr_CA": "Oui",
        "he": "פעיל", "hi": "चालू", "hr": "Uključeno", "hu": "Be", "id": "Nyala",
        "it": "Sì", "ja": "オン", "ko": "켬", "ms": "Aktif", "nl": "Aan",
        "no": "På", "pl": "Wł.", "pt_BR": "Ativado", "pt_PT": "Ativo",
        "ro": "Da", "ru": "Вкл.", "sk": "Zap.", "sl": "Vklopljeno", "sv": "På",
        "th": "เปิด", "tr": "Açık", "uk": "Увімк.", "vi": "Bật",
        "zh_CN": "打开", "zh_HK": "開啟", "zh_TW": "開啟",
    },
    "Off": {
        "ar": "إيقاف", "ca": "Desactivat", "cs": "Vypnuto", "da": "Fra", "de": "Aus",
        "el": "Όχι", "en": "Off", "en_AU": "Off", "en_GB": "Off", "es": "No",
        "es_419": "No", "es_US": "No", "fi": "Pois", "fr": "Non", "fr_CA": "Non",
        "he": "כבוי", "hi": "बंद", "hr": "Isključeno", "hu": "Ki", "id": "Mati",
        "it": "No", "ja": "オフ", "ko": "끔", "ms": "Tak Aktif", "nl": "Uit",
        "no": "Av", "pl": "Wył.", "pt_BR": "Desativado", "pt_PT": "Desativado",
        "ro": "Nu", "ru": "Выкл.", "sk": "Vyp.", "sl": "Izklopljeno", "sv": "Av",
        "th": "ปิด", "tr": "Kapalı", "uk": "Вимк.", "vi": "Tắt",
        "zh_CN": "关闭", "zh_HK": "關閉", "zh_TW": "關閉",
    },
    "Locked": {
        "ar": "مقفل", "ca": "Bloquejat", "cs": "Zamčeno", "da": "Låst", "de": "Gesperrt",
        "el": "Κλειδωμένο", "en": "Locked", "es": "Bloqueado", "fi": "Lukittu",
        "fr": "Verrouillé", "he": "נעול", "hi": "लॉक किया गया", "hr": "Zaključano",
        "hu": "Zárolva", "id": "Terkunci", "it": "Bloccato", "ja": "ロック済み",
        "ko": "잠김", "ms": "Dikunci", "nl": "Vergrendeld", "no": "Låst",
        "pl": "Zablokowano", "pt_BR": "Bloqueado", "pt_PT": "Bloqueado",
        "ro": "Blocat", "ru": "Заблокировано", "sk": "Zamknuté", "sl": "Zaklenjeno",
        "sv": "Låst", "th": "ล็อกอยู่", "tr": "Kilitli", "uk": "Замкнено",
        "vi": "Đã khóa", "zh_CN": "已锁定", "zh_HK": "已鎖定", "zh_TW": "已鎖定",
    },

    # --- Flashlight & Rotation Lock Descriptions ---
    "Toggle the rear LED flashlight.": {
        "ar": "تشغيل المصباح اليدوي الخلفي أو إيقافه.",
        "ca": "Activa o desactiva la llanterna posterior.",
        "cs": "Zapne nebo vypne zadní svítilnu.",
        "da": "Slå den bageste lommelygte til eller fra.",
        "de": "Die rückseitige Taschenlampe ein- oder ausschalten.",
        "el": "Ενεργοποίηση ή απενεργοποίηση του πίσω φακού.",
        "en": "Toggle the rear LED flashlight.",
        "en_AU": "Toggle the rear LED torch.", "en_GB": "Toggle the rear LED torch.",
        "es": "Activa o desactiva la linterna trasera.",
        "fi": "Kytke takataskulamppu päälle tai pois.",
        "fr": "Activer ou désactiver la lampe torche arrière.",
        "fr_CA": "Activer ou désactiver la lampe de poche arrière.",
        "he": "הפעל או כבה את הפנס האחורי.",
        "hi": "पीछे की फ़्लैशलाइट चालू या बंद करें।",
        "hr": "Uključite ili isključite stražnju svjetiljku.",
        "hu": "A hátsó zseblámpa be- vagy kikapcsolása.",
        "id": "Nyalakan atau matikan senter belakang.",
        "it": "Attiva o disattiva la torcia posteriore.",
        "ja": "背面のフラッシュライトを切り替えます。",
        "ko": "후면 손전등을 켜거나 끕니다.",
        "ms": "Togol lampu suluh belakang.",
        "nl": "Schakel de zaklamp aan de achterzijde in of uit.",
        "no": "Slå av eller på lommelykten bak.",
        "pl": "Włącz lub wyłącz tylną latarkę.",
        "pt_BR": "Ative ou desative a lanterna traseira.",
        "pt_PT": "Ativar ou desativar a lanterna traseira.",
        "ro": "Comutați lanterna LED din spate.",
        "ru": "Включить или выключить задний фонарик.",
        "sk": "Zapne alebo vypne zadné svietidlo.",
        "sl": "Vklopite ali izklopite zadnjo svetilko.",
        "sv": "Slå på eller av den bakre ficklampan.",
        "th": "เปิดหรือปิดไฟฉายด้านหลัง",
        "tr": "Arka el fenerini açın veya kapatın.",
        "uk": "Увімкнути або вимкнути задній ліхтарик.",
        "vi": "Bật hoặc tắt đèn pin phía sau.",
        "zh_CN": "打开或关闭后置 LED 手电筒。",
        "zh_HK": "開啟或關閉後置 LED 電筒。",
        "zh_TW": "開啟或關閉後置 LED 手電筒。",
    },
    "Toggle automatic screen rotation lock.": {
        "ar": "قفل تدوير الشاشة التلقائي أو إلغاء قفله.",
        "ca": "Bloqueja o desbloqueja la rotació automàtica de la pantalla.",
        "cs": "Zamkne nebo odemkne automatické otáčení obrazovky.",
        "da": "Lås eller lås op for automatisk skærmrotation.",
        "de": "Automatische Bildschirmdrehung sperren oder entsperren.",
        "el": "Κλείδωμα ή ξεκλείδωμα αυτόματης περιστροφής οθόνης.",
        "en": "Toggle automatic screen rotation lock.",
        "es": "Bloquea o desbloquea la rotación automática de la pantalla.",
        "fi": "Lukitse tai avaa automaattinen näytön kääntö.",
        "fr": "Verrouiller ou déverrouiller la rotation automatique de l’écran.",
        "he": "נעל או בטל את נעילת סיבוב המסך האוטומטי.",
        "hi": "ऑटोमैटिक स्क्रीन रोटेशन लॉक टॉगल करें।",
        "hr": "Zaključajte ili otključajte automatsku rotaciju zaslona.",
        "hu": "Az automatikus képernyőforgatás zárolása vagy feloldása.",
        "id": "Kunci atau buka kunci rotasi layar otomatis.",
        "it": "Blocca o sblocca la rotazione automatica dello schermo.",
        "ja": "画面の自動回転ロックを切り替えます。",
        "ko": "자동 화면 회전 잠금을 켜거나 끕니다.",
        "ms": "Kunci atau buka kunci putaran skrin automatik.",
        "nl": "Vergrendel of ontgrendel automatische schermrotatie.",
        "no": "Lås eller lås opp automatisk skjermrotasjon.",
        "pl": "Zablokuj lub odblokuj automatyczne obracanie ekranu.",
        "pt_BR": "Bloqueie ou desbloqueie a rotação automática da tela.",
        "pt_PT": "Bloquear ou desbloquear a rotação automática do ecrã.",
        "ro": "Blocați sau deblocați rotirea automată a ecranului.",
        "ru": "Заблокировать или разблокировать автоповорот экрана.",
        "sk": "Zamkne alebo odomkne automatické otáčanie obrazovky.",
        "sl": "Zaklenite ali odklenite samodejno obračanje zaslona.",
        "sv": "Lås eller lås upp automatisk skärmrotation.",
        "th": "ล็อกหรือปลดล็อกการหมุนหน้าจออัตโนมัติ",
        "tr": "Otomatik ekran döndürme kilidini açın veya kapatın.",
        "uk": "Замкнути або відімкнути автоповорот екрана.",
        "vi": "Khóa hoặc mở khóa tự động xoay màn hình.",
        "zh_CN": "锁定或解锁屏幕自动旋转。",
        "zh_HK": "鎖定或解鎖螢幕自動旋轉。",
        "zh_TW": "鎖定或解鎖螢幕自動旋轉。",
    },

    "Automatic": {
        "ar": "تلقائي", "ca": "Automàtic", "cs": "Automaticky", "da": "Automatisk",
        "de": "Automatisch", "el": "Αυτόματα", "en": "Automatic", "es": "Automático",
        "fi": "Automaattinen", "fr": "Automatique", "he": "אוטומטי", "hi": "ऑटोमैटिक",
        "hr": "Automatski", "hu": "Automatikus", "id": "Otomatis", "it": "Automatico",
        "ja": "自動", "ko": "자동", "ms": "Automatik", "nl": "Automatisch",
        "no": "Automatisk", "pl": "Automatycznie", "pt_BR": "Automático", "pt_PT": "Automático",
        "ro": "Automat", "ru": "Автоматически", "sk": "Automaticky", "sl": "Samodejno",
        "sv": "Automatiskt", "th": "อัตโนมัติ", "tr": "Otomatik", "uk": "Автоматично",
        "vi": "Tự động", "zh_CN": "自动", "zh_HK": "自動", "zh_TW": "自動",
    },

    # --- Keyboard.app Display Name & Menu Strings (41 macOS locales) ---
    "Keyboard": {
        "ar": "لوحة المفاتيح", "ca": "Teclat", "cs": "Klávesnice", "da": "Tastatur",
        "de": "Tastatur", "el": "Πληκτρολόγιο", "en": "Keyboard", "en_AU": "Keyboard",
        "en_GB": "Keyboard", "es": "Teclado", "es_419": "Teclado", "es_US": "Teclado",
        "fi": "Näppäimistö", "fr": "Clavier", "fr_CA": "Clavier", "he": "מקלדת",
        "hi": "कीबोर्ड", "hr": "Tipkovnica", "hu": "Billentyűzet", "id": "Papan Ketik",
        "it": "Tastiera", "ja": "キーボード", "ko": "키보드", "ms": "Papan Kekunci",
        "nl": "Toetsenbord", "no": "Tastatur", "pl": "Klawiatura", "pt_BR": "Teclado",
        "pt_PT": "Teclado", "ro": "Tastatură", "ru": "Клавиатура", "sk": "Klávesnica",
        "sl": "Tipkovnica", "sv": "Tangentbord", "th": "แป้นพิมพ์", "tr": "Klavye",
        "uk": "Клавіатура", "vi": "Bàn phím", "zh_CN": "键盘", "zh_HK": "鍵盤", "zh_TW": "鍵盤",
    },
    "Touch Keyboard": {
        "ar": "لوحة مفاتيح باللمس", "ca": "Teclat tàctil", "cs": "Dotyková klávesnice",
        "da": "Berøringstastatur", "de": "Bildschirmtastatur", "el": "Πληκτρολόγιο αφής",
        "en": "Touch Keyboard", "es": "Teclado táctil", "fi": "Kosketusnäppäimistö",
        "fr": "Clavier tactile", "he": "מקלדת מגע", "hi": "टच कीबोर्ड", "hr": "Dodirna tipkovnica",
        "hu": "Érintőbillentyűzet", "id": "Papan Ketik Sentuh", "it": "Tastiera touch",
        "ja": "タッチキーボード", "ko": "터치 키보드", "ms": "Papan Kekunci Sentuh",
        "nl": "Aanraaktoetsenbord", "no": "Berøringstastatur", "pl": "Klawiatura dotykowa",
        "pt_BR": "Teclado Virtual", "pt_PT": "Teclado tátil", "ro": "Tastatură tactilă",
        "ru": "Сенсорная клавиатура", "sk": "Dotyková klávesnica", "sl": "Tipkovnica na dotik",
        "sv": "Pekskärmstangentbord", "th": "แป้นพิมพ์สัมผัส", "tr": "Dokunmatik Klavye",
        "uk": "Сенсорна клавіатура", "vi": "Bàn phím cảm ứng",
        "zh_CN": "触控键盘", "zh_HK": "觸控鍵盤", "zh_TW": "觸控鍵盤",
    },
    "Show Keyboard": {
        "ar": "إظهار لوحة المفاتيح", "ca": "Mostra el teclat", "cs": "Zobrazit klávesnici",
        "da": "Vis tastatur", "de": "Tastatur einblenden", "el": "Εμφάνιση πληκτρολογίου",
        "en": "Show Keyboard", "es": "Mostrar teclado", "fi": "Näytä näppäimistö",
        "fr": "Afficher le clavier", "he": "הצג מקלדת", "hi": "कीबोर्ड दिखाएँ",
        "hr": "Prikaži tipkovnicu", "hu": "Billentyűzet megjelenítése", "id": "Tampilkan Papan Ketik",
        "it": "Mostra tastiera", "ja": "キーボードを表示", "ko": "키보드 보기",
        "ms": "Tunjukkan Papan Kekunci", "nl": "Toon toetsenbord", "no": "Vis tastatur",
        "pl": "Pokaż klawiaturę", "pt_BR": "Mostrar Teclado", "pt_PT": "Mostrar teclado",
        "ro": "Afișează tastatura", "ru": "Показать клавиатуру", "sk": "Zobraziť klávesnicu",
        "sl": "Prikaži tipkovnico", "sv": "Visa tangentbord", "th": "แสดงแป้นพิมพ์",
        "tr": "Klavyeyi Göster", "uk": "Показати клавіатуру", "vi": "Hiển thị bàn phím",
        "zh_CN": "显示键盘", "zh_HK": "顯示鍵盤", "zh_TW": "顯示鍵盤",
    },
    "Hide Keyboard": {
        "ar": "إخفاء لوحة المفاتيح", "ca": "Oculta el teclat", "cs": "Skrýt klávesnici",
        "da": "Skjul tastatur", "de": "Tastatur ausblenden", "el": "Απόκρυψη πληκτρολογίου",
        "en": "Hide Keyboard", "es": "Ocultar teclado", "fi": "Kätke näppäimistö",
        "fr": "Masquer le clavier", "he": "הסתר מקלדת", "hi": "कीबोर्ड छिपाएँ",
        "hr": "Sakrij tipkovnicu", "hu": "Billentyűzet elrejtése", "id": "Sembunyikan Papan Ketik",
        "it": "Nascondi tastiera", "ja": "キーボードを非表示", "ko": "키보드 가리기",
        "ms": "Sembunyikan Papan Kekunci", "nl": "Verberg toetsenbord", "no": "Skjul tastatur",
        "pl": "Ukryj klawiaturę", "pt_BR": "Ocultar Teclado", "pt_PT": "Ocultar teclado",
        "ro": "Ascunde tastatura", "ru": "Скрыть клавиатуру", "sk": "Skryť klávesnicu",
        "sl": "Skrij tipkovnico", "sv": "Göm tangentbord", "th": "ซ่อนแป้นพิมพ์",
        "tr": "Klavyeyi Gizle", "uk": "Сховати клавіатуру", "vi": "Ẩn bàn phím",
        "zh_CN": "隐藏键盘", "zh_HK": "隱藏鍵盤", "zh_TW": "隱藏鍵盤",
    },
    "Emoji & Symbols": {
        "ar": "الإيموجي والرموز", "ca": "Emojis i símbols", "cs": "Emotikony a symboly",
        "da": "Emojier og symboler", "de": "Emoji & Symbole", "el": "Emoji και σύμβολα",
        "en": "Emoji & Symbols", "es": "Emojis y símbolos", "fi": "Emojit ja symbolit",
        "fr": "Emoji et symboles", "he": "אמוג׳י וסימנים", "hi": "ईमोजी और चिह्न",
        "hr": "Emojiji i simboli", "hu": "Emojik és szimbólumok", "id": "Emoji & Simbol",
        "it": "Emoji e simboli", "ja": "絵文字と記号", "ko": "이모티콘 및 기호",
        "ms": "Emoji & Simbol", "nl": "Emoji’s en symbolen", "no": "Emojier og symboler",
        "pl": "Emoji i symbole", "pt_BR": "Emoji e Símbolos", "pt_PT": "Emoji e símbolos",
        "ro": "Emoji și simboluri", "ru": "Эмодзи и символы", "sk": "Emoji a symboly",
        "sl": "Emojiji in simboli", "sv": "Emoji och symboler", "th": "อิโมจิและสัญลักษณ์",
        "tr": "Emoji ve Semboller", "uk": "Емодзі й символи", "vi": "Biểu tượng & Ký hiệu",
        "zh_CN": "表情与符号", "zh_HK": "表情符號與符號", "zh_TW": "表情符號與符號",
    },
    "Input Source": {
        "ar": "مصدر الإدخال", "ca": "Font d’entrada", "cs": "Vstupní zdroj", "da": "Indtastningskilde",
        "de": "Eingabequelle", "el": "Πηγή εισόδου", "en": "Input Source", "es": "Fuente de entrada",
        "fi": "Syöttölähde", "fr": "Méthode de saisie", "he": "מקור קלט", "hi": "इनपुट स्रोत",
        "hr": "Izvor unosa", "hu": "Beviteli forrás", "id": "Sumber Input", "it": "Sorgente di input",
        "ja": "入力ソース", "ko": "입력 소스", "ms": "Sumber Input", "nl": "Invoerbron",
        "no": "Inndatakilde", "pl": "Źródło wprowadzania", "pt_BR": "Fonte de Entrada",
        "pt_PT": "Fonte de entrada", "ro": "Sursă de intrare", "ru": "Источник ввода",
        "sk": "Vstupný zdroj", "sl": "Vhodni vir", "sv": "Inmatningskälla", "th": "แหล่งข้อมูลป้อนเข้า",
        "tr": "Giriş Kaynağı", "uk": "Джерело вводу", "vi": "Nguồn đầu vào",
        "zh_CN": "输入法", "zh_HK": "輸入方式", "zh_TW": "輸入法",
    },
    "Layout": {
        "ar": "التخطيط", "ca": "Disposició", "cs": "Rozložení", "da": "Layout", "de": "Layout",
        "el": "Διάταξη", "en": "Layout", "es": "Disposición", "fi": "Asettelu", "fr": "Disposition",
        "he": "פריסה", "hi": "लेआउट", "hr": "Raspored", "hu": "Elrendezés", "id": "Tata Letak",
        "it": "Layout", "ja": "レイアウト", "ko": "레이아웃", "ms": "Tataletak", "nl": "Indeling",
        "no": "Oppsett", "pl": "Układ", "pt_BR": "Layout", "pt_PT": "Disposição", "ro": "Aranjament",
        "ru": "Раскладка", "sk": "Rozloženie", "sl": "Postavitev", "sv": "Layout", "th": "รูปแบบ",
        "tr": "Yerleşim", "uk": "Розкладка", "vi": "Bố cục",
        "zh_CN": "布局", "zh_HK": "佈局", "zh_TW": "佈局",
    },
    "Full Keyboard": {
        "ar": "لوحة مفاتيح كاملة", "ca": "Teclat complet", "cs": "Plná klávesnice", "da": "Fuldt tastatur",
        "de": "Vollständige Tastatur", "el": "Πλήρες πληκτρολόγιο", "en": "Full Keyboard",
        "es": "Teclado completo", "fi": "Täysi näppäimistö", "fr": "Clavier complet",
        "he": "מקלדת מלאה", "hi": "पूर्ण कीबोर्ड", "hr": "Puna tipkovnica", "hu": "Teljes billentyűzet",
        "id": "Papan Ketik Penuh", "it": "Tastiera completa", "ja": "フルキーボード", "ko": "전체 키보드",
        "ms": "Papan Kekunci Penuh", "nl": "Volledig toetsenbord", "no": "Fullt tastatur",
        "pl": "Pełna klawiatura", "pt_BR": "Teclado Completo", "pt_PT": "Teclado completo",
        "ro": "Tastatură completă", "ru": "Полная клавиатура", "sk": "Plná klávesnica",
        "sl": "Polna tipkovnica", "sv": "Fullständigt tangentbord", "th": "แป้นพิมพ์แบบเต็ม",
        "tr": "Tam Klavye", "uk": "Повна клавіатура", "vi": "Bàn phím đầy đủ",
        "zh_CN": "完整键盘", "zh_HK": "完整鍵盤", "zh_TW": "完整鍵盤",
    },
    "5-Row": {
        "ar": "5 صفوف", "ca": "5 files", "cs": "5 řad", "da": "5 rækker", "de": "5 Reihen",
        "el": "5 σειρές", "en": "5-Row", "es": "5 filas", "fi": "5 riviä", "fr": "5 rangées",
        "he": "5 שורות", "hi": "5-पंक्ति", "hr": "5 redova", "hu": "5 soros", "id": "5 Baris",
        "it": "5 righe", "ja": "5行", "ko": "5행", "ms": "5 Baris", "nl": "5 rijen",
        "no": "5 rader", "pl": "5 rzędów", "pt_BR": "5 Linhas", "pt_PT": "5 linhas",
        "ro": "5 rânduri", "ru": "5 рядов", "sk": "5 riadkov", "sl": "5 vrstic", "sv": "5 rader",
        "th": "5 แถว", "tr": "5 Satır", "uk": "5 рядів", "vi": "5 hàng",
        "zh_CN": "五排键盘", "zh_HK": "五排鍵盤", "zh_TW": "五排鍵盤",
    },
    "Compact": {
        "ar": "مدمج", "ca": "Compacte", "cs": "Kompaktní", "da": "Kompakt", "de": "Kompakt",
        "el": "Συμπαγές", "en": "Compact", "es": "Compacto", "fi": "Kompakti", "fr": "Compact",
        "he": "קומפקטי", "hi": "कॉम्पैक्ट", "hr": "Kompaktno", "hu": "Kompakt", "id": "Ringkas",
        "it": "Compatta", "ja": "コンパクト", "ko": "컴팩트", "ms": "Padat", "nl": "Compact",
        "no": "Kompakt", "pl": "Kompaktowa", "pt_BR": "Compacto", "pt_PT": "Compacto",
        "ro": "Compact", "ru": "Компактная", "sk": "Kompaktná", "sl": "Kompaktna", "sv": "Kompakt",
        "th": "กะทัดรัด", "tr": "Kompakt", "uk": "Компактна", "vi": "Nhỏ gọn",
        "zh_CN": "紧凑布局", "zh_HK": "精簡佈局", "zh_TW": "精簡佈局",
    },
    "Centered": {
        "ar": "في المنتصف", "ca": "Centrat", "cs": "Na střed", "da": "Centreret", "de": "Zentriert",
        "el": "Στο κέντρο", "en": "Centered", "es": "Centrado", "fi": "Keskitetty", "fr": "Centré",
        "he": "ממורכז", "hi": "मध्य में", "hr": "Centrirano", "hu": "Középre igazítva", "id": "Tengah",
        "it": "Centrata", "ja": "中央揃え", "ko": "가운데 정렬", "ms": "Tengah", "nl": "Gecentreerd",
        "no": "Midtstilt", "pl": "Wyśrodkowana", "pt_BR": "Centralizado", "pt_PT": "Centrado",
        "ro": "Centrat", "ru": "По центру", "sk": "Na stred", "sl": "Sredinsko", "sv": "Centrerad",
        "th": "กึ่งกลาง", "tr": "Ortalanmış", "uk": "По центру", "vi": "Căn giữa",
        "zh_CN": "居中宽度", "zh_HK": "置中寬度", "zh_TW": "置中寬度",
    },
    "Full Width": {
        "ar": "عرض كامل", "ca": "Amplada completa", "cs": "Plná šířka", "da": "Fuld bredde",
        "de": "Volle Breite", "el": "Πλήρες πλάτος", "en": "Full Width", "es": "Ancho completo",
        "fi": "Täysi leveys", "fr": "Pleine largeur", "he": "רוחב מלא", "hi": "पूर्ण चौड़ाई",
        "hr": "Puna širina", "hu": "Teljes szélesség", "id": "Lebar Penuh", "it": "Larghezza intera",
        "ja": "全幅", "ko": "전체 너비", "ms": "Lebar Penuh", "nl": "Volledige breedte",
        "no": "Full bredde", "pl": "Pełna szerokość", "pt_BR": "Largura Total", "pt_PT": "Largura total",
        "ro": "Lățime completă", "ru": "Во всю ширину", "sk": "Plná šírka", "sl": "Polna širina",
        "sv": "Full bredd", "th": "เต็มความกว้าง", "tr": "Tam Genişlik", "uk": "На всю ширину",
        "vi": "Toàn chiều rộng", "zh_CN": "全宽显示", "zh_HK": "全寬顯示", "zh_TW": "全寬顯示",
    },
    "Floating Button": {
        "ar": "الزر العائم", "ca": "Botó flotant", "cs": "Plovoucí tlačítko", "da": "Flydende knap",
        "de": "Schwebende Taste", "el": "Αιωρούμενο κουμπί", "en": "Floating Button",
        "es": "Botón flotante", "fi": "Kelluva painike", "fr": "Bouton flottant", "he": "כפתור צף",
        "hi": "फ़्लोटिंग बटन", "hr": "Lebdeća tipka", "hu": "Lebegő gomb", "id": "Tombol Mengambang",
        "it": "Pulsante fluttuante", "ja": "フローティングボタン", "ko": "플로팅 버튼",
        "ms": "Butang Terapung", "nl": "Zwevende knop", "no": "Flytende knapp", "pl": "Przycisk pływający",
        "pt_BR": "Botão Flutuante", "pt_PT": "Botão flutuante", "ro": "Buton plutitor",
        "ru": "Плавающая кнопка", "sk": "Plávajúce tlačidlo", "sl": "Lebdeči gumb",
        "sv": "Flytande knapp", "th": "ปุ่มลอย", "tr": "Kayan Düğme", "uk": "Плаваюча кнопка",
        "vi": "Nút nổi", "zh_CN": "悬浮按钮", "zh_HK": "懸浮按鈕", "zh_TW": "懸浮按鈕",
    },
    "Always Show": {
        "ar": "إظهار دائمًا", "ca": "Mostra sempre", "cs": "Vždy zobrazit", "da": "Vis altid",
        "de": "Immer einblenden", "el": "Πάντα εμφάνιση", "en": "Always Show", "es": "Mostrar siempre",
        "fi": "Näytä aina", "fr": "Toujours afficher", "he": "הצג תמיד", "hi": "हमेशा दिखाएँ",
        "hr": "Uvijek prikaži", "hu": "Mindig látható", "id": "Selalu Tampilkan", "it": "Mostra sempre",
        "ja": "常に表示", "ko": "항상 보기", "ms": "Sentiasa Tunjukkan", "nl": "Toon altijd",
        "no": "Vis alltid", "pl": "Zawsze pokazuj", "pt_BR": "Sempre Mostrar", "pt_PT": "Mostrar sempre",
        "ro": "Afișează întotdeauna", "ru": "Всегда показывать", "sk": "Vždy zobraziť",
        "sl": "Vedno prikaži", "sv": "Visa alltid", "th": "แสดงเสมอ", "tr": "Her Zaman Göster",
        "uk": "Завжди показувати", "vi": "Luôn hiển thị",
        "zh_CN": "始终显示", "zh_HK": "始終顯示", "zh_TW": "永遠顯示",
    },
    "Hide": {
        "ar": "إخفاء", "ca": "Oculta", "cs": "Skrýt", "da": "Skjul", "de": "Ausblenden",
        "el": "Απόκρυψη", "en": "Hide", "es": "Ocultar", "fi": "Kätke", "fr": "Masquer",
        "he": "הסתר", "hi": "छिपाएँ", "hr": "Sakrij", "hu": "Elrejtés", "id": "Sembunyikan",
        "it": "Nascondi", "ja": "非表示", "ko": "가리기", "ms": "Sembunyikan", "nl": "Verberg",
        "no": "Skjul", "pl": "Ukryj", "pt_BR": "Ocultar", "pt_PT": "Ocultar", "ro": "Ascunde",
        "ru": "Скрыть", "sk": "Skryť", "sl": "Skrij", "sv": "Göm", "th": "ซ่อน", "tr": "Gizle",
        "uk": "Сховати", "vi": "Ẩn", "zh_CN": "隐藏", "zh_HK": "隱藏", "zh_TW": "隱藏",
    },
    "Auto-Show": {
        "ar": "إظهار تلقائي", "ca": "Mostra automàticament", "cs": "Automatické zobrazení",
        "da": "Vis automatisk", "de": "Automatisch einblenden", "el": "Αυτόματη εμφάνιση",
        "en": "Auto-Show", "es": "Mostrar automáticamente", "fi": "Näytä automaattisesti",
        "fr": "Affichage automatique", "he": "הצגה אוטומטית", "hi": "ऑटो-शो",
        "hr": "Automatski prikaz", "hu": "Automatikus megjelenítés", "id": "Tampil Otomatis",
        "it": "Mostra automaticamente", "ja": "自動表示", "ko": "자동 보기", "ms": "Tunjuk Automatik",
        "nl": "Automatisch tonen", "no": "Vis automatisk", "pl": "Pokazuj automatycznie",
        "pt_BR": "Mostrar Automaticamente", "pt_PT": "Mostrar automaticamente", "ro": "Afișare automată",
        "ru": "Автопоказ", "sk": "Automatické zobrazenie", "sl": "Samodejni prikaz",
        "sv": "Visa automatiskt", "th": "แสดงอัตโนมัติ", "tr": "Otomatik Göster",
        "uk": "Автопоказ", "vi": "Tự động hiển thị",
        "zh_CN": "自动弹出", "zh_HK": "自動彈出", "zh_TW": "自動顯示",
    },
    "On Touch": {
        "ar": "عند اللمس", "ca": "En tocar", "cs": "Při dotyku", "da": "Ved berøring",
        "de": "Bei Berührung", "el": "Με άγγιγμα", "en": "On Touch", "es": "Al tocar",
        "fi": "Koskettaessa", "fr": "Au toucher", "he": "במגע", "hi": "टच करने पर",
        "hr": "Na dodir", "hu": "Érintéskor", "id": "Saat Disentuh", "it": "Al tocco",
        "ja": "タッチ時のみ", "ko": "터치 시", "ms": "Apabila Disentuh", "nl": "Bij aanraking",
        "no": "Ved berøring", "pl": "Po dotknięciu", "pt_BR": "Ao Tocar", "pt_PT": "Ao tocar",
        "ro": "La atingere", "ru": "При касании", "sk": "Pri dotyku", "sl": "Ob dotiku",
        "sv": "Vid tryck", "th": "เมื่อสัมผัส", "tr": "Dokunulduğunda", "uk": "При дотику",
        "vi": "Khi chạm", "zh_CN": "仅触控时", "zh_HK": "僅觸控時", "zh_TW": "僅觸控時",
    },
    "On Touch & Click": {
        "ar": "عند اللمس والنقر", "ca": "En tocar i fer clic", "cs": "Při dotyku a kliknutí",
        "da": "Ved berøring og klik", "de": "Bei Berührung & Klick", "el": "Με άγγιγμα και κλικ",
        "en": "On Touch & Click", "es": "Al tocar y hacer clic", "fi": "Koskettaessa ja klikatessa",
        "fr": "Au toucher et au clic", "he": "במגע ובלחיצה", "hi": "टच और क्लिक करने पर",
        "hr": "Na dodir i klik", "hu": "Érintéskor és kattintáskor", "id": "Saat Disentuh & Diklik",
        "it": "Al tocco e al clic", "ja": "タッチとクリック時", "ko": "터치 및 클릭 시",
        "ms": "Apabila Disentuh & Diklik", "nl": "Bij aanraking en klik", "no": "Ved berøring og klikk",
        "pl": "Po dotknięciu i kliknięciu", "pt_BR": "Ao Tocar e Clicar", "pt_PT": "Ao tocar e clicar",
        "ro": "La atingere și clic", "ru": "При касании и клике", "sk": "Pri dotyku a kliknutí",
        "sl": "Ob dotiku in kliku", "sv": "Vid tryck och klick", "th": "เมื่อสัมผัสและคลิก",
        "tr": "Dokunma ve Tıklamada", "uk": "При дотику та кліку", "vi": "Khi chạm & nhấp",
        "zh_CN": "触控与点击时", "zh_HK": "觸控與點擊時", "zh_TW": "觸控與點按時",
    },
    "Dismiss on Return": {
        "ar": "إغلاق عند الضغط على Return", "ca": "Tanca en prémer Retorn", "cs": "Skrýt po klávese Return",
        "da": "Skjul ved Retur", "de": "Bei Zeilenschalter ausblenden", "el": "Απόκρυψη με Return",
        "en": "Dismiss on Return", "es": "Ocultar al pulsar Retorno", "fi": "Piilota rivinvaihdolla",
        "fr": "Fermer avec Retour", "he": "סגור בלחיצה על Return", "hi": "Return पर बंद करें",
        "hr": "Zatvori na Return", "hu": "Elrejtés Return gombra", "id": "Tutup saat Return",
        "it": "Chiudi con Invio", "ja": "Return で閉じる", "ko": "Return 키로 닫기",
        "ms": "Tutup apabila Return", "nl": "Sluit bij Return", "no": "Lukk ved Retur",
        "pl": "Ukryj po Return", "pt_BR": "Ocultar ao Pressionar Return", "pt_PT": "Ocultar ao premir Return",
        "ro": "Ascunde la Return", "ru": "Скрывать по Return", "sk": "Skryť po Return",
        "sl": "Skrij ob Return", "sv": "Göm vid Retur", "th": "ปิดเมื่อกด Return",
        "tr": "Return ile Kapat", "uk": "Ховати після Return", "vi": "Ẩn khi nhấn Return",
        "zh_CN": "按回车键收起", "zh_HK": "按 Return 鍵收起", "zh_TW": "按 Return 鍵收起",
    },
    "Smart": {
        "ar": "ذكي", "ca": "Intel·ligent", "cs": "Chytré", "da": "Smart", "de": "Intelligent",
        "el": "Έξυπνο", "en": "Smart", "es": "Inteligente", "fi": "Älykäs", "fr": "Intelligent",
        "he": "חכם", "hi": "स्मार्ट", "hr": "Pametno", "hu": "Intelligens", "id": "Cerdas",
        "it": "Smart", "ja": "スマート", "ko": "스마트", "ms": "Pintar", "nl": "Slim",
        "no": "Smart", "pl": "Inteligentne", "pt_BR": "Inteligente", "pt_PT": "Inteligente",
        "ro": "Inteligent", "ru": "Умный", "sk": "Inteligentné", "sl": "Pametno", "sv": "Smart",
        "th": "อัจฉริยะ", "tr": "Akıllı", "uk": "Розумний", "vi": "Thông minh",
        "zh_CN": "智能", "zh_HK": "智能", "zh_TW": "智慧",
    },
    "Always": {
        "ar": "دائمًا", "ca": "Sempre", "cs": "Vždy", "da": "Altid", "de": "Immer",
        "el": "Πάντα", "en": "Always", "es": "Siempre", "fi": "Aina", "fr": "Toujours",
        "he": "תמיד", "hi": "हमेशा", "hr": "Uvijek", "hu": "Mindig", "id": "Selalu",
        "it": "Sempre", "ja": "常に", "ko": "항상", "ms": "Sentiasa", "nl": "Altijd",
        "no": "Alltid", "pl": "Zawsze", "pt_BR": "Sempre", "pt_PT": "Sempre", "ro": "Întotdeauna",
        "ru": "Всегда", "sk": "Vždy", "sl": "Vedno", "sv": "Alltid", "th": "เสมอ",
        "tr": "Her Zaman", "uk": "Завжди", "vi": "Luôn luôn",
        "zh_CN": "始终", "zh_HK": "始終", "zh_TW": "永遠",
    },
    "Never": {
        "ar": "أبدًا", "ca": "Mai", "cs": "Nikdy", "da": "Aldrig", "de": "Nie",
        "el": "Ποτέ", "en": "Never", "es": "Nunca", "fi": "Ei koskaan", "fr": "Jamais",
        "he": "אף פעם", "hi": "कभी नहीं", "hr": "Nikad", "hu": "Soha", "id": "Tidak Pernah",
        "it": "Mai", "ja": "しない", "ko": "안 함", "ms": "Tidak Pernah", "nl": "Nooit",
        "no": "Aldri", "pl": "Nigdy", "pt_BR": "Nunca", "pt_PT": "Nunca", "ro": "Niciodată",
        "ru": "Никогда", "sk": "Nikdy", "sl": "Nikoli", "sv": "Aldrig", "th": "ไม่เลย",
        "tr": "Asla", "uk": "Ніколи", "vi": "Không bao giờ",
        "zh_CN": "从不", "zh_HK": "永不", "zh_TW": "永不",
    },
    "Quit Keyboard": {
        "ar": "إنهاء لوحة المفاتيح", "ca": "Surt del Teclat", "cs": "Ukončit Klávesnici",
        "da": "Slut Tastatur", "de": "Tastatur beenden", "el": "Τερματισμός Πληκτρολογίου",
        "en": "Quit Keyboard", "es": "Salir de Teclado", "fi": "Lopeta Näppäimistö",
        "fr": "Quitter Clavier", "he": "סיים את מקלדת", "hi": "कीबोर्ड बंद करें",
        "hr": "Zatvori Tipkovnicu", "hu": "Kilépés a Billentyűzetből", "id": "Keluar dari Papan Ketik",
        "it": "Esci da Tastiera", "ja": "キーボードを終了", "ko": "키보드 종료",
        "ms": "Keluar dari Papan Kekunci", "nl": "Stop Toetsenbord", "no": "Avslutt Tastatur",
        "pl": "Zakończ Klawiaturę", "pt_BR": "Encerrar Teclado", "pt_PT": "Sair do Teclado",
        "ro": "Termină Tastatură", "ru": "Завершить Клавиатуру", "sk": "Ukončiť Klávesnicu",
        "sl": "Zapri Tipkovnico", "sv": "Avsluta Tangentbord", "th": "ออกจากแป้นพิมพ์",
        "tr": "Klavye’den Çık", "uk": "Завершити Клавіатуру", "vi": "Thoát Bàn phím",
        "zh_CN": "退出键盘", "zh_HK": "結束鍵盤", "zh_TW": "結束鍵盤",
    },
}

TARGETS = {
    "flashlight": {
        "display_name_key": "Flashlight",
        "localizable_keys": ["Flashlight", "On", "Off", "Toggle the rear LED flashlight."],
    },
    "rotation": {
        "display_name_key": "Rotation Lock",
        "localizable_keys": ["Rotation Lock", "Locked", "On", "Off", "Toggle automatic screen rotation lock."],
    },
    "keyboard": {
        "display_name_key": "Keyboard",
        "localizable_keys": [
            "Keyboard", "Touch Keyboard", "Show Keyboard", "Hide Keyboard",
            "Emoji & Symbols", "Input Source", "Layout", "Full Keyboard",
            "5-Row", "Compact", "Centered", "Full Width", "Floating Button",
            "Automatic", "Always Show", "Hide", "Auto-Show", "On Touch",
            "On Touch & Click", "Off", "Dismiss on Return", "Smart",
            "Always", "Never", "Quit Keyboard",
        ],
    },
}


def lookup(key: str, locale: str) -> str:
    table = STRINGS[key]
    if locale in table:
        return table[locale]
    base = locale.split("_")[0]
    if base in table:
        return table[base]
    return table["en"]


def escape_strings(val: str) -> str:
    return val.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def write_strings_file(path: pathlib.Path, pairs: list[tuple[str, str]]) -> None:
    lines = [f'"{escape_strings(k)}" = "{escape_strings(v)}";' for k, v in pairs]
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> int:
    if len(sys.argv) < 3 or sys.argv[1] not in TARGETS:
        print(f"usage: {sys.argv[0]} <flashlight|rotation|keyboard> <resources_dir> [...]", file=sys.stderr)
        return 2
    target = TARGETS[sys.argv[1]]
    name_key = target["display_name_key"]
    loc_keys = target["localizable_keys"]

    for out_arg in sys.argv[2:]:
        res_dir = pathlib.Path(out_arg)
        for loc in LOCALES:
            lproj = res_dir / f"{loc}.lproj"
            lproj.mkdir(parents=True, exist_ok=True)
            disp = lookup(name_key, loc)
            write_strings_file(
                lproj / "InfoPlist.strings",
                [("CFBundleDisplayName", disp), ("CFBundleName", disp)],
            )
            write_strings_file(
                lproj / "Localizable.strings",
                [(k, lookup(k, loc)) for k in loc_keys],
            )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

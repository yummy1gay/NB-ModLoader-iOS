#import "NMLLocalization.h"
#import <math.h>
#import <stdarg.h>

NSNotificationName const NMLLanguageDidChangeNotification = @"nml.notification.languageDidChange";
NSNotificationName const NMLInterfaceScaleDidChangeNotification = @"nml.notification.interfaceScaleDidChange";

static NSString *const NMLLanguageKey = @"nml.settings.language";
static NSString *const NMLInterfaceScaleKey = @"nml.settings.interfaceScale";

static NSDictionary<NSString *, NSString *> *NMLRussianStrings(void) {
    static NSDictionary<NSString *, NSString *> *strings;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        strings = @{
            @"Column not found: %@": @"Столбец не найден: %@",
            @"LZMA CSV header is truncated.": @"Заголовок LZMA CSV обрезан.",
            @"LZMA CSV declares an invalid decoded size: %u bytes.": @"В LZMA CSV указан некорректный размер после распаковки: %u байт.",
            @"Could not allocate the LZMA CSV output buffer.": @"Не удалось выделить буфер для распаковки LZMA CSV.",
            @"LZMA CSV decode failed (result %d, status %d, produced %lu/%u bytes).": @"Ошибка декодирования LZMA CSV (код %d, статус %d, получено %lu/%u байт).",
            @"CSV is not valid UTF-8.": @"Файл CSV содержит некорректные данные UTF-8.",
            @"CSV headers are missing.": @"В файле CSV отсутствуют заголовки.",
            @"CSV column and type counts differ.": @"Количество столбцов и типов в CSV не совпадает.",
            @"A CSV cell cannot contain a JSON object.": @"Ячейка CSV не может содержать JSON-объект.",
            @"A CSV cell cannot contain a nested JSON array.": @"Ячейка CSV не может содержать вложенный JSON-массив.",
            @"Patch target '%@' must be a JSON object.": @"Цель патча «%@» должна быть JSON-объектом.",
            @"Invalid integer value '%@' for column '%@'.": @"Некорректное целое число «%@» для столбца «%@».",
            @"Invalid @index value for row '%@'.": @"Некорректное значение @index для строки «%@».",
            @"Done": @"Готово",
            @"Apply": @"Применить",
            @"Restore version %@": @"Вернуть версию %@",
            @"Previous version unavailable.": @"Предыдущая версия недоступна.",
            @"Search modifications": @"Поиск модов",
            @"Search": @"Поиск",
            @"Update": @"Обновить",
            @"Launch": @"Запуск",
            @"Launch without mods": @"Запуск без модов",
            @"Run without mods next time": @"Следующий запуск без модов",
            @"Close and reopen the game to run without mods once. Your selection is saved.": @"Закройте и откройте игру, чтобы запустить её без модов один раз. Выбор модов сохранён.",
            @"The downloaded archive belongs to a different modification.": @"Загруженный архив относится к другой модификации.",
            @"Invalid modification metadata or UUID.": @"Некорректные метаданные модификации или UUID.",
            @"This modification uses an unsupported specification.": @"Эта модификация использует неподдерживаемую спецификацию.",
            @"Could not hash %@.": @"Не удалось вычислить хеш %@.",
            @"Expected a JSON object.": @"Ожидался JSON-объект.",
            @"Original resource was not found for %@.": @"Исходный ресурс не найден для %@.",
            @"Could not identify cache source for %@.": @"Не удалось определить источник кэша для %@.",
            @"Refusing to remove a path outside the mod directory.": @"Невозможно удалить путь за пределами папки модов.",
            @"The modification directory no longer exists.": @"Папка модификации больше не существует.",
            @"Archive contains duplicate JAR manifests.": @"Архив содержит несколько JAR-манифестов.",
            @"JAR manifest has no valid Modification-Id.": @"В JAR-манифесте отсутствует корректный Modification-Id.",
            @"Archive has no JAR manifest.": @"В архиве отсутствует JAR-манифест.",
            @"Archive has no content.json at its root.": @"В корне архива отсутствует content.json.",
            @"The Library index URL must be a valid HTTPS address.": @"URL индекса библиотеки должен быть корректным HTTPS-адресом.",
            @"Remote library returned HTTP %ld.": @"Удалённая библиотека вернула ошибку HTTP %ld.",
            @"Remote library returned an empty response.": @"Удалённая библиотека вернула пустой ответ.",
            @"Remote library response is invalid.": @"Некорректный ответ удалённой библиотеки.",
            @"Modification has no valid download URL.": @"У модификации отсутствует корректный URL загрузки.",
            @"Modification download returned HTTP %ld.": @"Загрузка модификации завершилась ошибкой HTTP %ld.",
            @"Package signature is not valid PKCS#7 SignedData.": @"Подпись пакета не является корректным PKCS#7 SignedData.",
            @"PKCS#7 SignedData is malformed.": @"Повреждённые данные подписи PKCS#7 SignedData.",
            @"PKCS#7 signature has no certificates or signers.": @"В подписи PKCS#7 отсутствуют сертификаты или подписанты.",
            @"Modification signature is invalid, expired, or not rooted in the trusted NT certificate.": @"Подпись модификации недействительна, истекла или не подписана доверенным сертификатом NT.",
            @"Modification package is unsigned.": @"Пакет модификации не подписан.",
            @"Package has more than one signature.": @"Пакет содержит более одной подписи.",
            @"Package contains duplicate META-INF/MANIFEST.MF entries.": @"Пакет содержит дублирующиеся записи META-INF/MANIFEST.MF.",
            @"DSA package signatures are not supported.": @"Подписи пакета DSA не поддерживаются.",
            @"JAR manifest is malformed.": @"Повреждённый JAR-манифест.",
            @"Signed manifest digest does not match.": @"Хеш подписанного манифеста не совпадает.",
            @"Unsigned or modified file: %@": @"Неподписанный или изменённый файл: %@",
            @"Cannot open %@ for hashing": @"Не удалось открыть %@ для вычисления хеша",
            @"Archive is too small.": @"Архив слишком мал.",
            @"Archive read offset is out of range.": @"Смещение чтения архива выходит за допустимые границы.",
            @"Unexpected end of archive.": @"Неожиданный конец архива.",
            @"Could not read archive trailer.": @"Не удалось прочитать завершающую запись архива.",
            @"ZIP end-of-directory record is missing.": @"В ZIP-архиве отсутствует запись конца каталога.",
            @"Multi-disk and oversized ZIP64 archives are not supported.": @"Многотомные архивы и сверхбольшие архивы ZIP64 не поддерживаются.",
            @"Multi-disk archives are not supported.": @"Многотомные архивы не поддерживаются.",
            @"Archive contains too many entries.": @"Архив содержит слишком много файлов.",
            @"Archive directory exceeds supported bounds.": @"Каталог архива выходит за поддерживаемые границы.",
            @"ZIP directory is malformed.": @"Каталог ZIP-архива повреждён.",
            @"ZIP entry exceeds the directory boundary.": @"Запись ZIP выходит за границы каталога.",
            @"Archive entry names exceed the supported limit.": @"Имена файлов в архиве превышают допустимый лимит.",
            @"Could not read ZIP directory.": @"Не удалось прочитать каталог ZIP-архива.",
            @"Archive has an encrypted, unnamed, or unsupported entry.": @"Архив содержит зашифрованную, безымянную или неподдерживаемую запись.",
            @"Archive contains a duplicate path: %@": @"Архив содержит дублирующийся путь: %@",
            @"ZIP64 entry metadata is missing or malformed.": @"Метаданные записи ZIP64 отсутствуют или повреждены.",
            @"Archive data is outside its bounds or expands beyond 2 GB.": @"Данные архива выходят за его границы или превышают 2 ГБ после распаковки.",
            @"ZIP local header is malformed.": @"Локальный заголовок ZIP повреждён.",
            @"ZIP entry data is outside the archive boundary.": @"Данные записи ZIP выходят за границы архива.",
            @"Invalid ZIP entry encoding.": @"Некорректная кодировка записи ZIP.",
            @"Could not read %@": @"Не удалось прочитать %@",
            @"Missing archive entry: %@": @"В архиве отсутствует запись: %@",
            @"Archive entry is too large: %@": @"Запись архива слишком велика: %@",
            @"There is not enough free space to extract this archive.": @"Недостаточно свободного места для распаковки архива.",
            @"Could not create %@": @"Не удалось создать %@",
            @"Unsafe archive path: %@": @"Небезопасный путь в архиве: %@",
            @"Archive entry escapes the installation directory.": @"Запись архива выходит за пределы папки установки.",
            @"The pre-CSV Sentry boundary is unavailable in this client.": @"Точка перехвата перед загрузкой CSV недоступна в этом клиенте.",
            @"The pre-CSV Sentry boundary could not be installed.": @"Не удалось установить точку перехвата перед загрузкой CSV.",
            @"GameMain is not ready yet.": @"GameMain ещё не готов.",
            @"GameAssetManager is not ready yet.": @"GameAssetManager ещё не готов.",
            @"SoundManager is not ready yet.": @"SoundManager ещё не готов.",
            @"The game resource registry retained '%@' after unloading it.": @"Реестр ресурсов игры сохранил «%@» после выгрузки.",
            @"GameAssetManager cache metadata is invalid.": @"Метаданные кэша GameAssetManager некорректны.",
            @"GameAssetManager cache traversal did not terminate safely.": @"Обход кэша GameAssetManager не завершился безопасно.",
            @"The game restart must be requested from the main thread.": @"Перезапуск игры должен запрашиваться из главного потока.",
            @"The game restart has not finished preparing.": @"Подготовка к перезапуску игры ещё не завершена.",
            @"The diagnostic log is currently busy.": @"Журнал диагностики сейчас занят.",
            @"Could not clear diagnostic logs.": @"Не удалось очистить диагностические логи.",
            @"Preparing modification resources raised an exception.": @"При подготовке ресурсов модификаций возникло исключение.",
            @"The native game reload request raised an exception.": @"При запросе перезагрузки игры возникло исключение.",
            @"The game did not respond to the reload request in time. Try restarting the game manually.": @"Игра не ответила на запрос перезагрузки вовремя. Попробуйте перезапустить игру вручную.",
            @"A native game restart is already queued.": @"Перезапуск игры уже поставлен в очередь.",
            @"All": @"Все",
            @"Appearance": @"Оформление",
            @"Allow": @"Разрешить",
            @"Allow unsigned mods?": @"Разрешить неподписанные моды?",
            @"Allow unsigned ZIP files": @"Разрешить неподписанные ZIP-файлы",
            @"Cancel": @"Отмена",
            @"Clear": @"Очистить",
            @"Clear logs?": @"Очистить логи?",
            @"Could not clear logs": @"Не удалось очистить логи",
            @"Could not load the library.\n%@\nTap to retry.": @"Не удалось загрузить библиотеку.\n%@\nНажмите, чтобы повторить.",
            @"Could not open modification": @"Не удалось открыть модификацию",
            @"Could not prepare modification UI files.": @"Не удалось подготовить файлы интерфейса модов.",
            @"A modification UI file changed while applying mods. Try again.": @"Файл интерфейса изменился во время применения модов. Попробуйте ещё раз.",
            @"Close and reopen the app to try again.": @"Закройте и снова откройте приложение, чтобы повторить попытку.",
            @"Could not start the game": @"Не удалось запустить игру",
            @"Could not restart the game": @"Не удалось перезапустить игру",
            @"Could not uninstall modification": @"Не удалось удалить модификацию",
            @"Development": @"Для разработчиков",
            @"Disable": @"Выключить",
            @"Default": @"По умолчанию",
            @"Download failed": @"Ошибка загрузки",
            @"Downloading...": @"Загрузка...",
            @"Downloading... %@": @"Загрузка... %@",
            @"Cancelling...": @"Отмена...",
            @"Finishing installation...": @"Завершение установки...",
            @"Downloading... %.0f%%": @"Загрузка... %.0f%%",
            @"Extracting files... %.0f%%": @"Распаковка файлов... %.0f%%",
            @"Enable": @"Включить",
            @"Exit game": @"Выйти из игры",
            @"Enter a complete HTTPS address that points to the index JSON file.": @"Введите полный HTTPS-адрес файла index.json.",
            @"Enter the direct HTTPS address of index.json.": @"Введите прямой HTTPS-адрес файла index.json.",
            @"Features": @"Функции",
            @"Install": @"Установить",
            @"Installation failed": @"Ошибка установки",
            @"Installation complete": @"Установка завершена",
            @"Installed": @"Установленные",
            @"Installing": @"Установка",
            @"Language": @"Язык",
            @"Interface scale": @"Масштаб интерфейса",
            @"Library": @"Библиотека",
            @"Library index URL": @"URL индекса библиотеки",
            @"Local build": @"Локальная сборка",
            @"Loading library...": @"Загрузка библиотеки...",
            @"The native function verification failed. The Mod Loader may be running on an unsupported game version. Exit and reopen the game to apply your modifications.": @"Проверка нативных функций не пройдена. Возможно, модлоадер запущен на неподдерживаемой версии игры. Выйдите из игры и откройте её снова, чтобы применить моды.",
            @"Modification “%@” was installed successfully.": @"Мод «%@» успешно установлен.",
            @"Logs": @"Логи",
            @"Mod priority": @"Приоритет модов",
            @"Drag mods to set priority. The top mod wins when mods change the same value.": @"Перетаскивайте моды, чтобы задать приоритет. Верхний мод побеждает, если моды меняют одно значение.",
            @"No description provided.": @"Описание отсутствует.",
            @"No log entries yet.": @"Записей пока нет.",
            @"No modifications found.": @"Модификации не найдены.",
            @"OK": @"ОК",
            @"Opening modification": @"Открытие модификации",
            @"Other features": @"Другие функции",
            @"Reading metadata...": @"Чтение метаданных...",
            @"Record diagnostic logs": @"Записывать диагностические логи",
            @"Reinstall": @"Переустановить",
            @"Reset": @"Сбросить",
            @"Settings": @"Настройки",
            @"Sort by popularity": @"Сортировать по популярности",
            @"System": @"Системный",
            @"The shared modification is not accessible yet.": @"Общий файл модификации пока недоступен.",
            @"This modification targets an older game version and may not work correctly.": @"Эта модификация создана для старой версии игры и может работать некорректно.",
            @"Unknown author": @"Неизвестный автор",
            @"Unknown error": @"Неизвестная ошибка",
            @"Uninstall": @"Удалить",
            @"Uninstall modification?": @"Удалить модификацию?",
            @"Unsigned ZIP files can replace game resources and may contain malicious or broken content. Only install archives you created or trust.": @"Неподписанные ZIP-файлы могут заменять ресурсы игры и содержать вредоносные или повреждённые данные. Устанавливайте только созданные вами архивы или файлы из доверенных источников.",
            @"This removes the current diagnostic log. A new one will be created automatically.": @"Текущий диагностический лог будет удалён. Новый файл появится при следующей записи.",
            @"You have not installed any modifications.": @"Вы не установили ни одной модификации.",
            @"%@/wk": @"%@/нед",
            @"VERSION": @"ВЕРСИЯ",
            @"CLIENT": @"КЛИЕНТ",
            @"DOWNLOADS": @"СКАЧИВАНИЙ",
            @"SIZE": @"РАЗМЕР",
            @"Any": @"Любой",
            @"per week": @"в неделю",
            @"on disk": @"на диске",
            @"archive": @"архив",
            @"update": @"обнова",
            @"installed": @"установлена",
            @"latest": @"актуальная",
            @"compatible": @"совместим",
            @"outdated": @"устарел"
        };
    });
    return strings;
}

NSString *NMLSelectedLanguageCode(void) {
    NSString *stored = [NSUserDefaults.standardUserDefaults stringForKey:NMLLanguageKey];
    return [stored isKindOfClass:NSString.class] ? stored : @"";
}

NSString *NMLCurrentLanguageCode(void) {
    NSString *selected = NMLSelectedLanguageCode().lowercaseString;
    if (selected.length) return selected;
    NSString *identifier = NSLocale.preferredLanguages.firstObject ?: NSLocale.currentLocale.localeIdentifier;
    NSDictionary<NSString *, NSString *> *components = identifier.length
        ? [NSLocale componentsFromLocaleIdentifier:identifier] : @{};
    NSString *language = components[NSLocaleLanguageCode].lowercaseString;
    if (!language.length) return @"en";
    NSString *script = components[NSLocaleScriptCode].lowercaseString;
    NSString *country = components[NSLocaleCountryCode].uppercaseString;
    NSString *lowerIdentifier = identifier.lowercaseString;
    if ([language isEqualToString:@"zh"]) {
        if ([script isEqualToString:@"hant"] ||
            [country isEqualToString:@"TW"] ||
            [country isEqualToString:@"HK"] ||
            [country isEqualToString:@"MO"] ||
            [lowerIdentifier containsString:@"hant"]) {
            return @"zh-hant";
        }
        return @"zh";
    }
    if ([language isEqualToString:@"es"]) {
        if ([country isEqualToString:@"419"] ||
            [lowerIdentifier hasPrefix:@"es-419"] ||
            [lowerIdentifier hasPrefix:@"es_419"] ||
            [lowerIdentifier containsString:@"-419-"] ||
            [lowerIdentifier containsString:@"_419_"]) {
            return @"es-419";
        }
        return @"es";
    }
    return language;
}

void NMLSetSelectedLanguageCode(NSString *languageCode) {
    NSString *normalized = languageCode ? languageCode.lowercaseString : @"";
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([normalized isEqualToString:@"en"] || [normalized isEqualToString:@"ru"]) {
        [defaults setObject:normalized forKey:NMLLanguageKey];
    } else {
        [defaults removeObjectForKey:NMLLanguageKey];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:NMLLanguageDidChangeNotification object:nil];
}

NSString *NMLText(NSString *english) {
    if (!english) return @"";
    if ([NMLCurrentLanguageCode() isEqualToString:@"ru"]) return NMLRussianStrings()[english] ?: english;
    return english;
}

NSString *NMLFormat(NSString *englishFormat, ...) {
    if (!englishFormat) return @"";
    va_list arguments;
    va_start(arguments, englishFormat);
    NSString *result = [[NSString alloc] initWithFormat:NMLText(englishFormat) arguments:arguments];
    va_end(arguments);
    return result ?: @"";
}

CGFloat NMLInterfaceScale(void) {
    double stored = [NSUserDefaults.standardUserDefaults doubleForKey:NMLInterfaceScaleKey];
    return stored >= 0.8 && stored <= 1.2 ? stored : 1.0;
}

CGFloat NMLScaled(CGFloat value) {
    return value * NMLInterfaceScale();
}

void NMLSetInterfaceScale(CGFloat scale) {
    CGFloat normalized = MAX(0.8, MIN(1.2, round(scale * 10.0) / 10.0));
    [NSUserDefaults.standardUserDefaults setDouble:normalized forKey:NMLInterfaceScaleKey];
    [NSNotificationCenter.defaultCenter postNotificationName:NMLInterfaceScaleDidChangeNotification object:nil];
}

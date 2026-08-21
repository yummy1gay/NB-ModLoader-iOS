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
            @"Could not restart the game": @"Не удалось перезапустить игру",
            @"Could not uninstall modification": @"Не удалось удалить модификацию",
            @"Default · %@": @"По умолчанию · %@",
            @"Development": @"Для разработчиков",
            @"Disable": @"Выключить",
            @"Disabled by default": @"По умолчанию выключено",
            @"Download failed": @"Ошибка загрузки",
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
            @"Invalid Library URL": @"Некорректный адрес библиотеки",
            @"Language": @"Язык",
            @"Interface scale": @"Масштаб интерфейса",
            @"Library": @"Библиотека",
            @"Library index URL": @"URL индекса библиотеки",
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
            @"Save": @"Сохранить",
            @"Settings": @"Настройки",
            @"Sort by popularity": @"Сортировать по популярности",
            @"Sort mods in the library by download count.": @"Сортировать моды в библиотеке по количеству загрузок.",
            @"System": @"Системный",
            @"The address must point directly to an index JSON file over HTTPS. Relative archive and icon URLs are supported.": @"Адрес должен вести прямо на index.json по HTTPS. Относительные ссылки на архивы и иконки поддерживаются.",
            @"The shared modification is not accessible yet.": @"Общий файл модификации пока недоступен.",
            @"This modification targets an older game version and may not work correctly.": @"Эта модификация создана для старой версии игры и может работать некорректно.",
            @"Unknown author": @"Неизвестный автор",
            @"Unknown error": @"Неизвестная ошибка",
            @"Uninstall": @"Удалить",
            @"Uninstall modification?": @"Удалить модификацию?",
            @"Unsigned ZIP files can replace game resources and may contain malicious or broken content. Only install archives you created or trust.": @"Неподписанные ZIP-файлы могут заменять ресурсы игры и содержать вредоносные или повреждённые данные. Устанавливайте только созданные вами архивы или файлы из доверенных источников.",
            @"Use the system language": @"Использовать язык системы",
            @"Validating and copying files...": @"Проверка и копирование файлов...",
            @"This removes the current diagnostic log. A new one will be created automatically.": @"Текущий диагностический лог будет удалён. Новый файл появится при следующей записи.",
            @"When disabled, the mod loader does not create or append diagnostic log files.": @"Когда выключено, модлоадер не создаёт и не дополняет файлы диагностических логов.",
            @"When enabled, local files ending in .zip may be installed without a trusted JAR signature. Signed .NullsBrawlAssets files and Library downloads are always verified. Use this only for mods you trust.": @"При включении локальные ZIP-файлы можно устанавливать без доверенной JAR-подписи. Подписанные .NullsBrawlAssets и загрузки из библиотеки всегда проверяются. Используйте только для модов, которым доверяете.",
            @"You have not installed any modifications.": @"Вы не установили ни одной модификации.",
            @"%ld downloads/week": @"Загрузок за неделю: %ld"
        };
    });
    return strings;
}

NSString *NMLSelectedLanguageCode(void) {
    NSString *stored = [NSUserDefaults.standardUserDefaults stringForKey:NMLLanguageKey];
    return [stored isKindOfClass:NSString.class] ? stored : @"";
}

static NSString *NMLCachedLanguageCode = nil;

NSString *NMLCurrentLanguageCode(void) {
    NSString *cached = NMLCachedLanguageCode;
    if (cached) return cached;
    NSString *selected = NMLSelectedLanguageCode().lowercaseString;
    NSString *resolved;
    if (selected.length) {
        resolved = selected;
    } else {
        NSString *identifier = NSLocale.preferredLanguages.firstObject ?: NSLocale.currentLocale.localeIdentifier;
        NSString *language = [NSLocale componentsFromLocaleIdentifier:identifier][NSLocaleLanguageCode];
        resolved = language.lowercaseString.length ? language.lowercaseString : @"en";
    }
    NMLCachedLanguageCode = [resolved copy];
    return resolved;
}

void NMLSetSelectedLanguageCode(NSString *languageCode) {
    NSString *normalized = languageCode.lowercaseString;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([normalized isEqualToString:@"en"] || [normalized isEqualToString:@"ru"]) {
        [defaults setObject:normalized forKey:NMLLanguageKey];
    } else {
        [defaults removeObjectForKey:NMLLanguageKey];
    }
    NMLCachedLanguageCode = nil;
    [NSNotificationCenter.defaultCenter postNotificationName:NMLLanguageDidChangeNotification object:nil];
}

NSString *NMLText(NSString *english) {
    if ([NMLCurrentLanguageCode() isEqualToString:@"ru"]) return NMLRussianStrings()[english] ?: english;
    return english;
}

NSString *NMLFormat(NSString *englishFormat, ...) {
    va_list arguments;
    va_start(arguments, englishFormat);
    NSString *result = [[NSString alloc] initWithFormat:NMLText(englishFormat) arguments:arguments];
    va_end(arguments);
    return result;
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
import argparse
import codecs
import plistlib
import re
import shutil
import struct
import sys
import tempfile
import zipfile
from pathlib import Path

MOD_UTI = "gg.nulls.nullsbrawlassets"
ZIP_UTI = "public.zip-archive"
DATA_UTI = "public.data"
MOD_URL_SCHEME = "nullsbrawlmods"
MOD_MENU_URL_TYPE = "gg.nulls.modloader"
UNIX_SYSTEM = 3
REGULAR_FILE_MODE = 0o100644
EXECUTABLE_FILE_MODE = 0o100755
DIRECTORY_MODE = 0o040755
XML_ENCODING_ATTR = re.compile(r'^(\s*<\?xml\b[^>]*?\bencoding\s*=\s*["\'])[^"\']+(["\'])')
SHORTCUT_TRANSLATIONS = {
    "en": {"Manage mods": "Manage mods", "Run without mods": "Run without mods"},
    "ru": {"Manage mods": "Управление модами", "Run without mods": "Запуск без модов"},
}
INFO_PLIST_PATTERN = re.compile(r"^Payload/[^/]+\.app/Info\.plist$")

def find_default_ipa(directory: Path) -> Path:
    candidates = sorted(path
                        for path in directory.glob("*.ipa")
                        if not path.name.lower().endswith("-patched.ipa"))
    if len(candidates) != 1:
        names = ", ".join(path.name for path in candidates) or "none"
        raise ValueError(
            f"expected exactly one non-patched IPA in {directory}, found: {names}; "
            "pass the IPA path explicitly"
        )
    return candidates[0]

def merge_unique_strings(value: object, additions: list[str]) -> list[str]:
    result = list(value) if isinstance(value, list) else []
    for addition in additions:
        if addition not in result:
            result.append(addition)
    return result

def patch_launch_options(root: dict) -> None:
    url_types = root.get("CFBundleURLTypes")
    if not isinstance(url_types, list):
        url_types = []
        root["CFBundleURLTypes"] = url_types
    if not any(isinstance(item, dict) and isinstance(item.get("CFBundleURLSchemes"), list)
               and any(isinstance(scheme, str) and scheme.lower() == MOD_URL_SCHEME
                       for scheme in item["CFBundleURLSchemes"]) for item in url_types):
        url_types.append({
            "CFBundleURLName": MOD_MENU_URL_TYPE,
            "CFBundleTypeRole": "Viewer",
            "CFBundleURLSchemes": [MOD_URL_SCHEME],
        })

    shortcuts = root.get("UIApplicationShortcutItems")
    if not isinstance(shortcuts, list):
        shortcuts = []
        root["UIApplicationShortcutItems"] = shortcuts
    for suffix, title, icon in (
        ("manage", "Manage mods", "list.bullet"),
        ("safe-mode", "Run without mods", "shield"),
    ):
        item_type = f"{MOD_MENU_URL_TYPE}.{suffix}"
        if not any(isinstance(item, dict) and item.get("UIApplicationShortcutItemType") == item_type
                   for item in shortcuts):
            shortcuts.append({
                "UIApplicationShortcutItemType": item_type,
                "UIApplicationShortcutItemTitle": title,
                "UIApplicationShortcutItemIconSymbolName": icon,
            })

def patch_info_plist(data: bytes) -> bytes:
    plist_format = plistlib.FMT_BINARY if data.startswith(b"bplist00") else plistlib.FMT_XML
    root = plistlib.loads(data)
    if not isinstance(root, dict):
        raise ValueError("Info.plist root is not a dictionary")

    declarations = root.get("UTExportedTypeDeclarations")
    if not isinstance(declarations, list):
        declarations = []
        root["UTExportedTypeDeclarations"] = declarations

    declaration = next((item
                        for item in declarations
                        if isinstance(item, dict) and item.get("UTTypeIdentifier") == MOD_UTI),
                        None,)
    if declaration is None:
        declaration = {}
        declarations.append(declaration)
    declaration["UTTypeIdentifier"] = MOD_UTI
    declaration["UTTypeDescription"] = "Null's Brawl Modification"
    conforms_to = declaration.get("UTTypeConformsTo")
    conforms_to = [item for item in conforms_to if item != ZIP_UTI] if isinstance(conforms_to, list) else []
    declaration["UTTypeConformsTo"] = merge_unique_strings(conforms_to, [DATA_UTI])
    tags = declaration.get("UTTypeTagSpecification")
    if not isinstance(tags, dict):
        tags = {}
        declaration["UTTypeTagSpecification"] = tags
    tags["public.filename-extension"] = merge_unique_strings(
        tags.get("public.filename-extension"), ["NullsBrawlAssets"]
    )

    document_types = root.get("CFBundleDocumentTypes")
    if not isinstance(document_types, list):
        document_types = []
        root["CFBundleDocumentTypes"] = document_types
    document_type = next((item
                          for item in document_types
                          if isinstance(item, dict)
                          and isinstance(item.get("LSItemContentTypes"), list)
                          and MOD_UTI in item["LSItemContentTypes"]), None,)
    if document_type is None:
        document_type = {}
        document_types.append(document_type)
    document_type["CFBundleTypeName"] = "Null's Brawl Modification"
    document_type["CFBundleTypeRole"] = "Viewer"
    document_type["LSHandlerRank"] = "Alternate"
    document_type["LSItemContentTypes"] = [MOD_UTI]

    zip_document_type = next((item
                              for item in document_types
                              if isinstance(item, dict)
                              and isinstance(item.get("LSItemContentTypes"), list)
                              and ZIP_UTI in item["LSItemContentTypes"]), None,)
    if zip_document_type is None:
        document_types.append({
            "CFBundleTypeName": "ZIP Archive",
            "CFBundleTypeRole": "Viewer",
            "LSHandlerRank": "Alternate",
            "LSItemContentTypes": [ZIP_UTI],})

    root["LSSupportsOpeningDocumentsInPlace"] = False
    patch_launch_options(root)

    return plistlib.dumps(root, fmt=plist_format, sort_keys=False)

def localized_shortcuts(data: bytes, titles: dict[str, str]) -> bytes:
    if not data:
        return plistlib.dumps(titles, fmt=plistlib.FMT_BINARY)
    if data.startswith(b"bplist00"):
        values = plistlib.loads(data, fmt=plistlib.FMT_BINARY)
        if not isinstance(values, dict):
            raise ValueError("InfoPlist.strings root is not a dictionary")
        values.update(titles)
        return plistlib.dumps(values, fmt=plistlib.FMT_BINARY, sort_keys=False)

    bom = b""
    if data.startswith(codecs.BOM_UTF8):
        encoding = "utf-8-sig"
    elif data.startswith(codecs.BOM_UTF16_LE):
        encoding = "utf-16-le"
        bom = codecs.BOM_UTF16_LE
    elif data.startswith(codecs.BOM_UTF16_BE):
        encoding = "utf-16-be"
        bom = codecs.BOM_UTF16_BE
    else:
        encoding = "utf-8"

    raw_text = data[len(bom):] if bom else data
    text = raw_text.decode(encoding)
    if text.lstrip().startswith("<"):
        normalized_xml = XML_ENCODING_ATTR.sub(r"\1UTF-8\2", text, count=1).encode("utf-8")
        values = plistlib.loads(normalized_xml, fmt=plistlib.FMT_XML)
        if not isinstance(values, dict):
            raise ValueError("InfoPlist.strings root is not a dictionary")
        values.update(titles)
        return plistlib.dumps(values, fmt=plistlib.FMT_XML, sort_keys=False)

    for key, value in titles.items():
        entry = f'"{key}" = "{value}";'
        pattern = rf'(?m)^([ \t]*)"{re.escape(key)}"\s*=\s*"(?:\\.|[^"\\])*"\s*;'
        text, count = re.subn(pattern, lambda m: m[1] + entry, text)
        if not count:
            text += "\n" + entry + "\n"
    return bom + text.encode(encoding)

def strip_zip64_extra(extra: bytes) -> bytes:
    out = bytearray()
    pos = 0
    end = len(extra)
    while pos + 4 <= end:
        header_id, length = struct.unpack_from("<HH", extra, pos)
        if pos + 4 + length > end:
            out.extend(extra[pos:])
            break
        if header_id != 0x0001:
            out.extend(extra[pos : pos + 4 + length])
        pos += 4 + length
    else:
        if pos < end:
            out.extend(extra[pos:])
    return bytes(out)

def clone_zip_info(info: zipfile.ZipInfo, *, executable: bool = False) -> zipfile.ZipInfo:
    entry = zipfile.ZipInfo(filename=info.filename, date_time=info.date_time)
    entry.comment = info.comment
    entry.extra = strip_zip64_extra(info.extra)
    entry.flag_bits = info.flag_bits & ~0x08
    entry.create_system = UNIX_SYSTEM
    entry.create_version = max(info.create_version, 20)
    if info.is_dir():
        entry.compress_type = zipfile.ZIP_STORED
        unix_mode = (info.external_attr >> 16) if info.create_system == UNIX_SYSTEM else 0
        if not unix_mode:
            unix_mode = DIRECTORY_MODE
        elif not (unix_mode & 0o170000):
            unix_mode |= 0o040000
        entry.external_attr = ((unix_mode & 0xFFFF) << 16) | 0x10
        return entry

    entry.compress_type = info.compress_type
    unix_mode = (info.external_attr >> 16) if info.create_system == UNIX_SYSTEM else 0
    if not unix_mode:
        unix_mode = EXECUTABLE_FILE_MODE if executable else REGULAR_FILE_MODE
    else:
        if not (unix_mode & 0o170000):
            unix_mode |= 0o100000
        if executable and (unix_mode & 0o170000) == 0o100000:
            unix_mode |= 0o111
    entry.external_attr = (unix_mode & 0xFFFF) << 16
    return entry

def new_zip_info(filename: str, *, mode: int = REGULAR_FILE_MODE) -> zipfile.ZipInfo:
    entry = zipfile.ZipInfo(filename=filename)
    entry.compress_type = zipfile.ZIP_DEFLATED
    entry.create_system = UNIX_SYSTEM
    entry.create_version = 20
    entry.external_attr = (mode & 0xFFFF) << 16
    return entry

def patch_ipa(source: Path, destination: Path) -> str:
    plist_names: list[str] = []
    with zipfile.ZipFile(source, "r") as archive:
        for info in archive.infolist():
            if INFO_PLIST_PATTERN.fullmatch(info.filename):
                plist_names.append(info.filename)
        if len(plist_names) != 1:
            found = ", ".join(plist_names) or "none"
            raise ValueError(f"expected one main app Info.plist, found: {found}")
        plist_name = plist_names[0]
        raw_plist = archive.read(plist_name)

    patched_plist = patch_info_plist(raw_plist)
    parsed_plist = plistlib.loads(patched_plist)
    executable_name = parsed_plist.get("CFBundleExecutable") if isinstance(parsed_plist, dict) else None
    app = plist_name.rsplit("/", 1)[0]
    executable_entry = (
        f"{app}/{executable_name}"
        if isinstance(executable_name, str) and executable_name and "/" not in executable_name and "\\" not in executable_name
        else None
    )
    translations = {f"{app}/{lang}.lproj/InfoPlist.strings": titles
                    for lang, titles in SHORTCUT_TRANSLATIONS.items()}
    with tempfile.NamedTemporaryFile(dir=destination.parent, prefix=destination.name + ".", suffix=".tmp",
                                     delete=False) as temp_file:
        temporary = Path(temp_file.name)
    try:
        with zipfile.ZipFile(source, "r") as source_archive, zipfile.ZipFile(
            temporary, "w", allowZip64=True
        ) as destination_archive:
            destination_archive.comment = source_archive.comment
            for info in source_archive.infolist():
                if info.filename in translations:
                    titles = translations.pop(info.filename)
                    entry = clone_zip_info(info)
                    destination_archive.writestr(entry, localized_shortcuts(source_archive.read(info), titles))
                    continue
                if info.filename == plist_name:
                    entry = clone_zip_info(info)
                    destination_archive.writestr(entry, patched_plist)
                    continue
                if info.is_dir():
                    destination_archive.writestr(clone_zip_info(info), b"")
                    continue
                is_exec = info.filename == executable_entry or info.filename.lower().endswith(".dylib")
                entry = clone_zip_info(info, executable=is_exec)
                entry.file_size = info.file_size
                with source_archive.open(info, "r") as input_file:
                    with destination_archive.open(entry, "w", force_zip64=(info.file_size >= 0xFFFFFFFF)) as output_file:
                        shutil.copyfileobj(input_file, output_file, length=1024 * 1024)
            for name, titles in translations.items():
                destination_archive.writestr(new_zip_info(name), localized_shortcuts(b"", titles))
        temporary.replace(destination)
    except BaseException:
        temporary.unlink(missing_ok=True)
        raise
    return plist_name

def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Add mod imports, manager links, and Home Screen actions to an IPA"
    )
    parser.add_argument("ipa", nargs="?", type=Path, help="source IPA (auto-detected by default)")
    parser.add_argument("-o", "--output", type=Path, help="output IPA path")
    parser.add_argument("--force", action="store_true", help="replace an existing output IPA")
    return parser.parse_args()

def main() -> int:
    args = parse_args()
    source = (args.ipa or find_default_ipa(Path.cwd())).resolve()
    if not source.is_file():
        raise FileNotFoundError(source)
    destination = (args.output or source.with_name(f"{source.stem}-patched.ipa")).resolve()
    if source == destination:
        raise ValueError("output must be different from the source IPA")
    if destination.exists() and not args.force:
        raise FileExistsError(f"output already exists: {destination}; use --force to replace it")
    destination.parent.mkdir(parents=True, exist_ok=True)
    print(f"Patching: {source}")
    print(f"Output:   {destination}")
    plist_name = patch_ipa(source, destination)
    print(f"Updated:  {plist_name}")
    print("Done.")
    return 0

if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, ValueError, plistlib.InvalidFileException, zipfile.BadZipFile) as error:
        print(f"error: {error}", file=sys.stderr)
        raise SystemExit(1)

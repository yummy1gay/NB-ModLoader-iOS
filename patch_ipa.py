import argparse
import plistlib
import re
import shutil
import sys
import zipfile
from pathlib import Path

MOD_UTI = "gg.nulls.nullsbrawlassets"
ZIP_UTI = "public.zip-archive"
DATA_UTI = "public.data"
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

    root["LSSupportsOpeningDocumentsInPlace"] = True

    return plistlib.dumps(root, fmt=plist_format, sort_keys=False)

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
    temporary = destination.with_name(destination.name + ".tmp")
    if temporary.exists():
        temporary.unlink()
    try:
        with zipfile.ZipFile(source, "r") as source_archive, zipfile.ZipFile(
            temporary, "w", allowZip64=True
        ) as destination_archive:
            destination_archive.comment = source_archive.comment
            for info in source_archive.infolist():
                if info.filename == plist_name:
                    patched = patch_info_plist(source_archive.read(info))
                    destination_archive.writestr(info, patched)
                    continue
                if info.is_dir():
                    destination_archive.writestr(info, b"")
                    continue
                with source_archive.open(info, "r") as input_file:
                    with destination_archive.open(info, "w", force_zip64=True) as output_file:
                        shutil.copyfileobj(input_file, output_file, length=1024 * 1024)
        temporary.replace(destination)
    except BaseException:
        temporary.unlink(missing_ok=True)
        raise
    return plist_name

def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Add .NullsBrawlAssets and ZIP Open In support to an IPA"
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
    if destination.exists():
        if not args.force:
            raise FileExistsError(f"output already exists: {destination}; use --force to replace it")
        destination.unlink()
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
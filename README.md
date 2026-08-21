# NullsModLoader for iOS

An injectable `arm64` library that brings the Android Null's Brawl mod loader and its [Artwork](https://github.com/nulls-mods-community/artwork) pipeline to iOS.

<p align="center">
  <img src="https://github.com/user-attachments/assets/19f31109-0001-43df-9212-c10a8955b452" alt="NullsModLoader Preview" />
</p>

> [!NOTE]
> The project may still be unstable. It has been tested on iOS 17.6.1, 26.2, 26.5, and 26.6 with no known issues.

## Getting Started

1. Download `NullsModLoader.dylib` from [Releases](../../releases), or [build it from source](#building-from-source).
2. Load the library using either of these methods:
   - Inject it directly into the Null's Brawl IPA with **Sideloadly**, **Impactor**, or another tool that supports dylib injection.
   - Add it as a tweak in **LiveContainer** or another app that supports loading dylibs.
3. Launch the game and open **Settings > Manage mods**.

## Using the Mod Manager

The navigation bar provides the following controls:

| Icon | Name | Description |
| :---: | :--- | :--- |
| <img src="https://github.com/user-attachments/assets/bd34ff09-f601-440e-98ca-4e29dee61b03" width="18" valign="middle" alt="Settings" /> | **Settings** | Configure the mod catalog URL, unsigned ZIP support, UI scale, and debug logging. |
| <img src="https://github.com/user-attachments/assets/30ef5c07-b3d5-4c8a-8284-c22a2d9bdae8" width="18" valign="middle" alt="Import" /> | **Import** | Select and install `.NullsBrawlAssets` or `.zip` mods from the Files app. |
| <img src="https://github.com/user-attachments/assets/c108ea0f-53b3-47b5-8043-ce1c4489d18a" width="18" valign="middle" alt="Priority" /> | **Priority** | Drag and reorder mods to resolve asset conflicts between active mods. |
| <img src="https://github.com/user-attachments/assets/08841e66-0004-4c36-8555-7fec03643328" width="18" valign="middle" alt="Categories" /> | **Categories** | Filter mods by category in the *Library* tab. |
| <img src="https://github.com/user-attachments/assets/78716cc2-2884-40f0-852b-43b9fa7de249" width="18" valign="middle" alt="Logs" /> | **Logs** | View diagnostic logs. This button appears when file logging is enabled. |
| <img src="https://github.com/user-attachments/assets/ae563822-c7f7-41db-9b94-950d70f66d4a" width="18" valign="middle" alt="Apply" /> | **Apply** | Save changes, rebuild patched resources, and soft-reload the game. |

> [!WARNING]
> Some modifications (e.g., those replacing lightmaps) only take effect after fully restarting the game by swiping the app away in the App Switcher.

## Importing Mods from Other Apps

You can always import `.NullsBrawlAssets` and `.zip` files from the mod manager. To also open either file type directly from the iOS share sheet or another app, patch the IPA before signing it:

```sh
python3 patch_ipa.py nb.ipa
```

<details>
<summary><strong>Manual Info.plist configuration</strong></summary>

```xml
<key>LSSupportsOpeningDocumentsInPlace</key>
<true/>

<key>CFBundleDocumentTypes</key>
<array>
    <dict>
        <key>CFBundleTypeName</key>
        <string>Null's Brawl Modification</string>
        <key>CFBundleTypeRole</key>
        <string>Viewer</string>
        <key>LSHandlerRank</key>
        <string>Alternate</string>
        <key>LSItemContentTypes</key>
        <array>
            <string>gg.nulls.nullsbrawlassets</string>
        </array>
    </dict>
    <dict>
        <key>CFBundleTypeName</key>
        <string>ZIP Archive</string>
        <key>CFBundleTypeRole</key>
        <string>Viewer</string>
        <key>LSHandlerRank</key>
        <string>Alternate</string>
        <key>LSItemContentTypes</key>
        <array>
            <string>public.zip-archive</string>
        </array>
    </dict>
</array>

<key>UTExportedTypeDeclarations</key>
<array>
    <dict>
        <key>UTTypeIdentifier</key>
        <string>gg.nulls.nullsbrawlassets</string>
        <key>UTTypeDescription</key>
        <string>Null's Brawl Modification</string>
        <key>UTTypeConformsTo</key>
        <array>
            <string>public.data</string>
        </array>
        <key>UTTypeTagSpecification</key>
        <dict>
            <key>public.filename-extension</key>
            <array>
                <string>NullsBrawlAssets</string>
            </array>
        </dict>
    </dict>
</array>
```

</details>

## Building from Source

Building requires macOS, Xcode, and the iOS SDK. The build script compiles and ad-hoc signs the library:

```sh
./build.sh
```

The resulting file is written to `build/NullsModLoader.dylib`. A Theos `Makefile` is also included for Theos-based builds.

## License

This project is licensed under the [MIT License](LICENSE).

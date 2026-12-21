# AGENTS.md

## Release Format

When publishing a GitHub release (e.g. `v1.1.2`):

1. **Bump version** (in a `chore: bump version to <X.Y.Z>` commit) in both:
   - `Sources/kk/Resources/Info.plist` (`CFBundleShortVersionString` and `CFBundleVersion`, e.g. `1.1.2` / `1102`)
   - `kk.xcodeproj/project.pbxproj` (`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` for both Debug and Release)
2. **Build, package, and generate the Sparkle appcast:**
   ```sh
   xcodebuild -project kk.xcodeproj -scheme kk -configuration Release \
     -derivedDataPath DerivedData -arch arm64 CODE_SIGN_IDENTITY=- build

   bash Scripts/package-release.sh \
     DerivedData/Build/Products/Release/kk.app \
     DerivedData/releases/v<X.Y.Z>

   bash Scripts/generate-appcast.sh \
     DerivedData/releases/v<X.Y.Z>/kk.app \
     DerivedData/releases/v<X.Y.Z> \
     DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin
   ```
   (Use `.build/artifacts/sparkle/Sparkle/bin` if resolved via SwiftPM instead of Xcode `DerivedData`.)
3. **Tag and push:** lightweight tag `v<X.Y.Z>` pushed alongside `main` (`git tag v<X.Y.Z> && git push origin main v<X.Y.Z>`).
4. **Release title & assets:**
   - Title: `v<X.Y.Z>`
   - Upload all 4 assets:
     - `kk-v<X.Y.Z>-macos-arm64.app.zip`
     - `kk-v<X.Y.Z>-macos-arm64.dmg`
     - `SHA256SUMS.txt`
     - `appcast.xml`
5. **Release notes style (follow previous releases):**
   - Start with concise bullet points summarizing the changes (`- Added ...`, `- Fixed ...`).
   - Add any relevant blockquote notice if applicable (e.g., model license/prototype notices).
   - Always end with the exact footer and ad-hoc signing snippet below:

````markdown
Includes the arm64 app ZIP, DMG, checksums, and Sparkle appcast with a signed update archive.

This app is ad-hoc signed and not notarized.

After moving kk.app to Applications, if macOS blocks opening it, run this in Terminal:

```sh
xattr -rd com.apple.quarantine /Applications/kk.app
```
````

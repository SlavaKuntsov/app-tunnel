#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
sh Scripts/build_app.sh --arch arm64 --arch x86_64
app="$PWD/.build/AppTunnel.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
test "$version" = "$(plutil -extract version raw ChromeExtension/manifest.json)"
for binary in AppTunnel AppTunnelProbe ChromeBridge; do
    case "$(lipo -archs "$app/Contents/MacOS/$binary")" in
        "arm64 x86_64"|"x86_64 arm64") ;;
        *) echo "Expected universal binary: $binary" >&2; exit 1 ;;
    esac
done
stage=$(mktemp -d "$PWD/.build/image.XXXXXX")
ditto "$app" "$stage/AppTunnel.app"
ln -s /Applications "$stage/Applications"
mkdir -p .build/releases
cd .build/releases
name="AppTunnel-$version-universal"
hdiutil create -ov -volname AppTunnel -srcfolder "$stage" -format UDZO "$name.dmg"
hdiutil verify "$name.dmg"
root=$(mktemp -d "$PWD/pkg.XXXXXX")
ditto "$app" "$root/AppTunnel.app"
pkgbuild --analyze --root "$root" components.plist
plutil -replace 0.BundleIsRelocatable -bool NO components.plist
pkgbuild --root "$root" --component-plist components.plist --install-location /Applications --identifier local.apptunnel.menu --version "$version" "$name.pkg"
shasum -a 256 "$name.dmg" "$name.pkg" > SHA256SUMS.txt

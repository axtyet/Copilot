#!/usr/bin/env bash
# Packages an IPA into dist/: tool/package_ios.sh [development|ad-hoc|app-store|unsigned]
set -euo pipefail
cd "$(dirname "$0")/.."

method=${1:-development}
case $method in
  development | ad-hoc | app-store | unsigned) ;;
  *) echo "unknown export method: $method" >&2; exit 64 ;;
esac
if [ "$method" != unsigned ] && ! grep -qE '^APP_TEAM *= *[A-Z0-9]+' ios/Config/Local.xcconfig 2>/dev/null; then
  echo 'ios/Config/Local.xcconfig must set APP_BUNDLE_ID and APP_TEAM' >&2
  exit 1
fi

tool/build_ios_core.sh iphoneos
define=--dart-define=APP_ENV=${APP_ENV:-pre}
version=$(sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml)
mkdir -p dist
# The names a Dart stack trace needs, kept out of the app: flutter symbolize -d <file> -i <trace>
symbols=build/ios/symbols
rm -rf "$symbols"

if [ "$method" = unsigned ]; then
  out=dist/SwiftFlClash-$version-ios-arm64-unsigned.ipa
  # The checkout's own Local.xcconfig stays out of a build for others.
  FLUTTER_XCODE_APP_BUNDLE_ID=$(sed -n 's/^APP_BUNDLE_ID *= *//p' ios/Config/App.xcconfig)
  export FLUTTER_XCODE_APP_BUNDLE_ID FLUTTER_XCODE_APP_TEAM=
  flutter build ios --release --no-codesign "$define" "--split-debug-info=$symbols"

  stage=build/ios/unsigned
  rm -rf "$stage" "$out"
  mkdir -p "$stage/Payload"
  cp -R build/ios/iphoneos/Runner.app "$stage/Payload/"
  # Prebuilt frameworks arrive with their maker's signature.
  find "$stage" -name _CodeSignature -prune -exec rm -rf {} +
  find "$stage" -name embedded.mobileprovision -delete
  while IFS= read -r file; do
    if file -b "$file" | grep -q Mach-O; then
      codesign --remove-signature "$file"
      if otool -l "$file" | grep -q LC_CODE_SIGNATURE; then
        echo "still signed: $file" >&2
        exit 1
      fi
    fi
  done < <(find "$stage" -type f)
  (cd "$stage" && zip -qry "$OLDPWD/$out" Payload)
else
  out=dist/SwiftFlClash-$version-ios-arm64.ipa
  rm -rf build/ios/ipa
  flutter build ipa --release --export-method "$method" "$define" "--split-debug-info=$symbols"
  cp build/ios/ipa/*.ipa "$out"
fi
cp "$symbols/app.ios-arm64.symbols" "${out%.ipa}.symbols"
echo "$out"

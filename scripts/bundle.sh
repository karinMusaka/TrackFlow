#!/bin/bash
# Builds TrackFlow.app (release) into ./build/.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product TrackFlow
swift build -c release --product trackflow-mcp
APP=build/TrackFlow.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/TrackFlow" "$APP/Contents/MacOS/TrackFlow"
# MCP server for Claude / Codex / Grok, launched by those clients (stdio).
cp "$(swift build -c release --show-bin-path)/trackflow-mcp" "$APP/Contents/MacOS/trackflow-mcp"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>TrackFlow</string>
  <key>CFBundleDisplayName</key><string>TrackFlow</string>
  <key>CFBundleIdentifier</key><string>local.trackflow.app</string>
  <key>CFBundleExecutable</key><string>TrackFlow</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>100</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDevelopmentRegion</key><string>ja</string>
  <key>CFBundleLocalizations</key><array><string>ja</string><string>en</string></array>
  <key>NSCalendarsFullAccessUsageDescription</key><string>作業予定をカレンダーに登録し、予定が入っている日をスケジュールから外すために使います。</string>
  <key>NSRemovableVolumesUsageDescription</key><string>完成したプロジェクトや TrackFlow のデータを外付けディスクへ退避するために使います。</string>
  <key>NSAppleEventsUsageDescription</key><string>不要なプラグインをゴミ箱へ移すとき、Finder に移動を頼むために使います（/Library のプラグインは管理者パスワードが必要なため）。</string>
  <key>NSCalendarsUsageDescription</key><string>作業予定をカレンダーに登録し、予定が入っている日をスケジュールから外すために使います。</string>
</dict></plist>
PLIST
# Both localizations exist so macOS offers the per-app language (System Settings > General > Language & Region > Applications),
# and the permission prompts follow the language. UI strings themselves live in the code (L("日本語", "English")).
mkdir -p "$APP/Contents/Resources/ja.lproj" "$APP/Contents/Resources/en.lproj"
# App icon (design B, "pace ring"; source Resources/AppIcon/icon.svg, small sizes from icon-small.svg).
cp Resources/AppIcon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Resources/ja.lproj/InfoPlist.strings" <<'STRINGS'
"NSCalendarsFullAccessUsageDescription" = "作業予定をカレンダーに登録し、予定が入っている日をスケジュールから外すために使います。";
"NSCalendarsUsageDescription" = "作業予定をカレンダーに登録し、予定が入っている日をスケジュールから外すために使います。";
"NSRemovableVolumesUsageDescription" = "完成したプロジェクトや TrackFlow のデータを外付けディスクへ退避するために使います。";
"NSAppleEventsUsageDescription" = "不要なプラグインをゴミ箱へ移すとき、Finder に移動を頼むために使います（/Library のプラグインは管理者パスワードが必要なため）。";
STRINGS
cat > "$APP/Contents/Resources/en.lproj/InfoPlist.strings" <<'STRINGS'
"NSCalendarsFullAccessUsageDescription" = "TrackFlow adds your work sessions to your calendar and keeps busy days out of the schedule.";
"NSCalendarsUsageDescription" = "TrackFlow adds your work sessions to your calendar and keeps busy days out of the schedule.";
"NSRemovableVolumesUsageDescription" = "TrackFlow archives finished projects and its own data to an external disk.";
"NSAppleEventsUsageDescription" = "When you move unused plug-ins to the Trash, TrackFlow asks the Finder to do it (plug-ins in /Library need an administrator password).";
STRINGS
# Sign with the local self-signed "TrackFlow Local Signing" certificate (by hash) so macOS keeps the calendar
# permission across updates. Never use the keychain's Apple Development certificate: it is revoked, and Gatekeeper
# moves apps signed with it to the Trash as malware. Falls back to ad-hoc (permission re-prompts after updates).
IDENTITY=$(security find-identity -p codesigning 2>/dev/null | awk '/"TrackFlow Local Signing"/ {print $2; exit}')
if [ -n "$IDENTITY" ]; then
  # The helper is signed first; signing the app afterwards seals it (otherwise the app's signature breaks).
  codesign --force --sign "$IDENTITY" "$APP/Contents/MacOS/trackflow-mcp" >/dev/null
  codesign --force --sign "$IDENTITY" "$APP" >/dev/null
  codesign --verify --deep --strict "$APP"
  if spctl -a -vv "$APP" 2>&1 | grep -qi revoked; then echo "ERROR: signature reported as revoked" >&2; exit 1; fi
else
  echo "WARNING: TrackFlow Local Signing not found; signing ad-hoc (calendar permission will re-prompt)" >&2
  codesign --force --sign - "$APP/Contents/MacOS/trackflow-mcp" >/dev/null
  codesign --force --sign - "$APP" >/dev/null
fi
echo "Built $APP"

#!/bin/zsh
# Makes the download for others: dist/release/Tandem.dmg, and Tandem.zip for automatic updates.
# It has no Claude Code inside, and it's built in a neutral folder so nothing about this Mac ends up in it.
#
# To publish: raise both versions in Info.plist, commit, run this, then
#   gh release create v<version> dist/release/Tandem.dmg dist/release/Tandem.zip
#
# Installed copies accept an update only if it's signed with the same certificate, so keep a backup of it.
set -e
cd "${0:h}"
id="${SIGN_ID:-Tandem Local Signing}"
security find-identity -p codesigning | grep -qF "\"$id\"" || { echo "The certificate \"$id\" isn't in your keychain."; exit 1; }
feed="${FEED:-https://api.github.com/repos/spoonancer/tandem/releases/latest}"
out="$PWD/${OUT:-dist/release}"
work="${WORK:-/private/tmp/tandem-release}"
mkdir -p "$work" "$out"
rsync -a --delete --exclude .build --exclude dist --exclude .git ./ "$work/"
cd "$work"
rm -rf dist
CLAUDE_CODE=none SIGN_ID="$id" UPDATES="$feed" ./build.sh
app=dist/Tandem.app
if strings -a $app/Contents/MacOS/Tandem | grep -qF "$HOME"; then echo "The build mentions your home folder, so it wasn't packaged."; exit 1; fi
rm -f "$out"/Tandem.{zip,dmg}
ditto -c -k --keepParent $app "$out/Tandem.zip"
rm -rf dist/disk && mkdir dist/disk
ditto $app dist/disk/Tandem.app
ln -s /Applications dist/disk/Applications
hdiutil create -quiet -volname Tandem -srcfolder dist/disk -fs APFS -format ULFO "$out/Tandem.dmg"
codesign --sign "$id" "$out/Tandem.dmg"
echo "Made $out/Tandem.dmg and Tandem.zip"

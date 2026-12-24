#!/bin/zsh
# Builds dist/Tandem.app. CONFIG=debug builds faster. It signs with "Tandem Local Signing" from your keychain if that exists, or with SIGN_ID.
set -e
config="${CONFIG:-release}"
cd "${0:h}"
swift build -c $config --product Tandem
bin="$(swift build -c $config --show-bin-path)/Tandem"
app=dist/Tandem.app
mkdir -p $app/Contents/MacOS $app/Contents/Resources
cp "$bin" $app/Contents/MacOS/Tandem
rm -rf $app/Contents/Resources/*.bundle(N)
for b in "${bin:h}"/*.bundle(N); do cp -R "$b" $app/Contents/Resources/; done
cp Artwork/{parachute,chevron}.png $app/Contents/Resources/
cp Info.plist $app/Contents/Info.plist
# Claude Code goes in exactly as Anthropic signed it. CLAUDE_CODE can name a different claude.app.
claude="${CLAUDE_CODE:-$(ls -dt "$HOME/Library/Application Support/Claude/claude-code"/*/*/claude.app 2>/dev/null | head -1)}"
rm -rf $app/Contents/Helpers
if [[ -d "$claude" ]]; then
  codesign --verify --strict -R='anchor apple generic and certificate leaf[subject.OU] = "Q6L2SF6YDW"' "$claude"
  mkdir -p $app/Contents/Helpers
  cp -Rc "$claude" $app/Contents/Helpers/claude.app
else
  echo "No Claude Code found to include. Tandem will use ~/.local/bin/claude if you have it."
fi
"$bin" --snapshots dist/snapshots
set=dist/Tandem.iconset
mkdir -p $set
for s in 16 32 128 256 512; do
  sips -z $s $s Artwork/tile.png --out $set/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) Artwork/tile.png --out $set/icon_${s}x${s}@2x.png >/dev/null
done
rm -f $app/Contents/Resources/*.icns
iconutil -c icns $set -o $app/Contents/Resources/Parachute.icns
# Permissions follow the signature. A certificate keeps them between builds; without one, every build starts over.
if [[ -z "$SIGN_ID" ]] && security find-identity -p codesigning | grep -q '"Tandem Local Signing"'; then SIGN_ID="Tandem Local Signing"; fi
codesign --force --sign "${SIGN_ID:--}" $app
codesign --verify --deep --strict $app
# macOS remembers an app's old icon until it's told to look again.
touch $app
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f $app
echo "Built $app"

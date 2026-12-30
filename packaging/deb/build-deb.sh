#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:?Usage: build-deb.sh <version> <staged_tarball_dir> <out_dir>}"
STAGE_SRC="${2:?Missing staged_tarball_dir}"
OUT_DIR="${3:?Missing out_dir}"
APP_ID="io.github.sh1j13.BiliBeats"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

PKG_ROOT="$WORK_DIR/bilibeats_${VERSION}_amd64"
mkdir -p \
  "$PKG_ROOT/DEBIAN" \
  "$PKG_ROOT/usr/bin" \
  "$PKG_ROOT/usr/lib/bilibeats" \
  "$PKG_ROOT/usr/share/applications" \
  "$PKG_ROOT/usr/share/icons/hicolor/scalable/apps" \
  "$PKG_ROOT/usr/share/icons/hicolor/64x64/apps" \
  "$PKG_ROOT/usr/share/icons/hicolor/128x128/apps" \
  "$PKG_ROOT/usr/share/icons/hicolor/256x256/apps" \
  "$PKG_ROOT/usr/share/icons/hicolor/512x512/apps" \
  "$PKG_ROOT/usr/share/metainfo" \
  "$PKG_ROOT/usr/share/doc/bilibeats"

cp -a "$STAGE_SRC/bilibeats" "$STAGE_SRC/lib" "$STAGE_SRC/data" "$PKG_ROOT/usr/lib/bilibeats/"

cat > "$PKG_ROOT/usr/bin/bilibeats" << 'EOF'
#!/usr/bin/env sh
exec /usr/lib/bilibeats/bilibeats "$@"
EOF
chmod 0755 "$PKG_ROOT/usr/bin/bilibeats"

install -m0644 "$STAGE_SRC/share/applications/${APP_ID}.desktop" \
  "$PKG_ROOT/usr/share/applications/${APP_ID}.desktop"
install -m0644 "$STAGE_SRC/share/icons/hicolor/scalable/apps/${APP_ID}.svg" \
  "$PKG_ROOT/usr/share/icons/hicolor/scalable/apps/${APP_ID}.svg"
for sz in 64 128 256 512; do
  install -m0644 "$STAGE_SRC/share/icons/hicolor/${sz}x${sz}/apps/${APP_ID}.png" \
    "$PKG_ROOT/usr/share/icons/hicolor/${sz}x${sz}/apps/${APP_ID}.png"
done
install -m0644 "$STAGE_SRC/share/metainfo/${APP_ID}.metainfo.xml" \
  "$PKG_ROOT/usr/share/metainfo/${APP_ID}.metainfo.xml"
install -m0644 "$STAGE_SRC/LICENSE" "$PKG_ROOT/usr/share/doc/bilibeats/copyright"
install -m0644 "$STAGE_SRC/README.md" "$PKG_ROOT/usr/share/doc/bilibeats/README.md"

INSTALLED_KB="$(du -sk "$PKG_ROOT/usr" | awk '{print $1}')"

cat > "$PKG_ROOT/DEBIAN/control" << EOF
Package: bilibeats
Version: ${VERSION}
Section: sound
Priority: optional
Architecture: amd64
Installed-Size: ${INSTALLED_KB}
Depends: libc6, libgtk-3-0t64 | libgtk-3-0, libglib2.0-0t64 | libglib2.0-0, libasound2t64 | libasound2
Recommends: libdbus-1-3, gnome-keyring | libsecret-1-0
Maintainer: sh1j13 <https://github.com/sh1j13>
Homepage: https://github.com/sh1j13/bilibeats
Description: Modern Bilibili music player with Liquid Glass UI
 BiliBeats is a cross-platform desktop Bilibili music player powered by a
 pure-Rust audio/protocol engine and a Flutter Floating Liquid Glass UI.
EOF

mkdir -p "$OUT_DIR"
dpkg-deb --build --root-owner-group "$PKG_ROOT" "$OUT_DIR/bilibeats_${VERSION}_amd64.deb"

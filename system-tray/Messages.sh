#! /usr/bin/env bash
# Extract translatable strings from QML and C++ sources.
# Called by KDE's translation scripts (or manually) as:
#   Messages.sh <podir> [<srcdir>]
# It produces $podir/plasma_applet_org.kde.windowsmodern.systemtray.pot

# The directory where the .pot file should be written. Defaults to "./".
podir="${1:-.}"
# The source directory to scan. Defaults to the script's own directory.
srcdir="${2:-$(dirname "$0")}"

# KConfigXT metadata (label/description/tooltip in contents/config/main.xml)
# is translatable as well. Turn it into plain i18n() calls so that a single
# xgettext pass can pick it up alongside the QML/JS/C++ sources.
kcfg_rc=""
kcfg="$srcdir/contents/config/main.xml"
if [ -f "$kcfg" ]; then
    kcfg_rc="$(mktemp "${TMPDIR:-/tmp}/kcfg_XXXXXX.cpp")"
    sed -nE 's#^[[:space:]]*<(label|description|tooltip)>(.*)</(label|description|tooltip)>.*#i18n("\2")#p' "$kcfg" \
        | sed -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&quot;/\\"/g' \
              -e "s/&apos;/'/g" -e 's/&amp;/\&/g' > "$kcfg_rc"
    trap '[ -n "$kcfg_rc" ] && rm -f "$kcfg_rc"' EXIT
fi

$XGETTEXT $(find "$srcdir" -name "*.js" -o -name "*.qml" -o -name "*.cpp" | grep -v '/tests/') $kcfg_rc \
    -k -ki18n:1 -ki18nc:1c,2 -ki18ncp:1c,2,3 -ki18np:1,2 \
    -kxi18n:1 -kxi18nc:1c,2 -kxi18ncp:1c,2,3 -kxi18np:1,2 \
    -o "$podir/plasma_applet_org.kde.windowsmodern.systemtray.pot"

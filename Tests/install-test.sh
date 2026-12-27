#!/bin/bash
# Tests install.sh without touching the real app: downloads, pkill and open are replaced,
# and the install location is a temporary folder.
# Pass --live to also check the signature of the current public release.
set -uo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fails=0
check() { # check <expected exit: 0|1> <name> <command...>
  local want=$1 name=$2 got=0; shift 2
  "$@" >"$T/log" 2>&1 || got=1
  if [ "$got" = "$want" ]; then echo "ok    $name"; else echo "FAIL  $name"; cat "$T/log"; fails=$((fails + 1)); fi
}

# Load the functions only: drop the last line, which runs main.
[ "$(tail -1 install.sh)" = "main" ] || { echo "install.sh must end with 'main'"; exit 1; }
sed '$d' install.sh > "$T/functions.sh"
source "$T/functions.sh"; set +e

hex() { printf '%s' "$1" | xxd -r -p; }
# RFC 8032 section 7.1, tests 1 to 3.
rfc() { hex "$2" > "$T/msg"; hex "$3" | base64 > "$T/rfc.sig"; verify_signature "$T/msg" "$T/rfc.sig" "$(hex "$1" | base64)"; }
check 0 "RFC 8032 test 1" rfc d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a "" e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b
check 0 "RFC 8032 test 2" rfc 3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c 72 92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00
check 0 "RFC 8032 test 3" rfc fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025 af82 6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a
# Same signature with S replaced by S + L, which must be rejected.
check 1 "malleable signature" rfc d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a "" e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901554c8c7872aa064e049dbb3013fbf29380d25bf5f0595bbe24655141438e7a101b

# A release signed exactly the way the release workflow signs it.
R="$T/release"; mkdir -p "$R" "$T/bin" "$T/Applications" "$T/app/MacSweeper.app/Contents/MacOS"
printf 'import Foundation\nimport CryptoKit\nlet k = Curve25519.Signing.PrivateKey()\nprint(k.rawRepresentation.base64EncodedString(), k.publicKey.rawRepresentation.base64EncodedString())\n' > "$T/key.swift"
read -r PRIV PUB < <(swift "$T/key.swift")
cp /usr/bin/true "$T/app/MacSweeper.app/Contents/MacOS/MacSweeper"
echo '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>MacSweeper</string><key>CFBundleIdentifier</key><string>com.local.macsweeper.installtest</string></dict></plist>' > "$T/app/MacSweeper.app/Contents/Info.plist"
codesign --force --deep --sign - "$T/app/MacSweeper.app" 2>/dev/null
ditto -c -k --keepParent "$T/app/MacSweeper.app" "$R/MacSweeper.zip"
UPDATE_SIGNING_KEY="$PRIV" swift scripts/sign-update.swift "$R/MacSweeper.zip" > "$R/MacSweeper.zip.sig"
sums() { (cd "$R" && shasum -a 256 MacSweeper.zip > MacSweeper.zip.sha256); }; sums

check 0 "CryptoKit signature" verify_signature "$R/MacSweeper.zip" "$R/MacSweeper.zip.sig" "$PUB"
check 1 "wrong public key" verify_signature "$R/MacSweeper.zip" "$R/MacSweeper.zip.sig" "$PUBKEY_B64"
echo "not a signature" > "$T/junk.sig"; : > "$T/empty.sig"
check 1 "junk signature" verify_signature "$R/MacSweeper.zip" "$T/junk.sig" "$PUB"
check 1 "empty signature" verify_signature "$R/MacSweeper.zip" "$T/empty.sig" "$PUB"

# Full runs, piped into bash the way the README says.
cat > "$T/bin/curl" <<C
#!/bin/bash
cp "$R/\$(basename "\$2")" "\$4"
C
printf '#!/bin/bash\nexit 0\n' | tee "$T/bin/pkill" "$T/bin/open" > /dev/null
printf '#!/bin/bash\necho "swift must not be needed" >&2\nexit 1\n' > "$T/bin/swift"
chmod +x "$T/bin/"*
sed -e "s|^APP=.*|APP=\"$T/Applications/MacSweeper.app\"|" -e "s|^PUBKEY_B64=.*|PUBKEY_B64=\"$PUB\"|" install.sh > "$T/install.sh"
if grep -q '"/Applications' "$T/install.sh"; then echo "FAIL  could not redirect the install folder"; exit 1; fi
install() { PATH="$T/bin:$PATH" /bin/bash < "$T/install.sh"; }
APPDIR="$T/Applications/MacSweeper.app"
check 0 "fresh install" install
check 0 "app is in place" test -x "$APPDIR/Contents/MacOS/MacSweeper"
echo old > "$APPDIR/old-copy"
check 0 "install over an old copy" install
check 1 "old copy is gone" test -e "$APPDIR/old-copy"
echo keep > "$APPDIR/current"
mv "$R/MacSweeper.zip.sig" "$T/good.sig"
check 1 "missing signature stops the install" install
cp "$T/good.sig" "$R/MacSweeper.zip.sig"; printf 'x' >> "$R/MacSweeper.zip"; sums
check 1 "tampered zip with a matching checksum stops the install" install
check 0 "failed installs leave the current app alone" test -e "$APPDIR/current"

if [ "${1:-}" = "--live" ]; then
  /usr/bin/curl -fsSL "$BASE_URL/MacSweeper.zip" -o "$T/live.zip" && /usr/bin/curl -fsSL "$BASE_URL/MacSweeper.zip.sig" -o "$T/live.sig"
  check 0 "current public release" verify_signature "$T/live.zip" "$T/live.sig" "$PUBKEY_B64"
fi
[ "$fails" = 0 ] && echo "All installer tests passed." || { echo "$fails installer test(s) failed."; exit 1; }

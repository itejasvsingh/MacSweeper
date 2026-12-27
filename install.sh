#!/bin/bash
set -euo pipefail

REPO="itejasvsingh/MacSweeper"
BASE_URL="https://github.com/${REPO}/releases/latest/download"
APP="/Applications/MacSweeper.app"
PUBKEY_B64="hxrTxcTmfJK6faYC8extbxsQump148JHODadFVIDONg="

# Checks an Ed25519 signature: verify_signature <file> <base64 signature file> <base64 public key>
# Uses only tools that ship with every Mac. `swift` needs Apple's developer tools, and the
# system openssl can't do Ed25519, so the curve maths runs in macOS's own JavaScript engine.
verify_signature() {
  local work result sig pub hash
  work=$(mktemp -d) || return 1
  base64 -D < "$2" > "$work/sig" 2>/dev/null || { rm -rf "$work"; return 1; }
  printf '%s' "$3" | base64 -D > "$work/pub" 2>/dev/null || { rm -rf "$work"; return 1; }
  sig=$(od -An -v -tx1 < "$work/sig" | tr -d ' \n')
  pub=$(od -An -v -tx1 < "$work/pub" | tr -d ' \n')
  hash=$({ head -c 32 "$work/sig"; cat "$work/pub" "$1"; } | shasum -a 512 | awk '{print $1}')
  cat > "$work/verify.js" <<'JS'
// Ed25519 verification (RFC 8032). hash is SHA-512(R || public key || message).
function run(argv) {
  const [sig, pub, hash] = argv;
  if (!/^[0-9a-f]{128}$/.test(sig) || !/^[0-9a-f]{64}$/.test(pub) || !/^[0-9a-f]{128}$/.test(hash)) return "BAD";
  const P = 2n ** 255n - 19n;
  const L = 2n ** 252n + 27742317777372353535851937790883648493n;
  const mod = (a) => ((a % P) + P) % P;
  const pow = (b, e) => { let r = 1n; b = mod(b); while (e > 0n) { if (e & 1n) r = r * b % P; b = b * b % P; e >>= 1n; } return r; };
  const inv = (a) => pow(a, P - 2n);
  const littleEndian = (hex) => BigInt("0x" + hex.match(/../g).reverse().join(""));
  const D = mod(-121665n * inv(121666n));
  // Points are [X, Y, Z, T] with x = X/Z, y = Y/Z, xy = T/Z.
  const add = (p, q) => {
    const a = mod((p[1] - p[0]) * (q[1] - q[0])), b = mod((p[1] + p[0]) * (q[1] + q[0]));
    const c = mod(2n * p[3] * q[3] * D), d = mod(2n * p[2] * q[2]);
    const e = b - a, f = d - c, g = d + c, h = b + a;
    return [mod(e * f), mod(g * h), mod(f * g), mod(e * h)];
  };
  const multiply = (n, p) => { let r = [0n, 1n, 1n, 0n]; while (n > 0n) { if (n & 1n) r = add(r, p); p = add(p, p); n >>= 1n; } return r; };
  const decode = (hex) => {
    const n = littleEndian(hex), sign = n >> 255n, y = n & (2n ** 255n - 1n);
    if (y >= P) return null;
    const x2 = mod((y * y - 1n) * inv(D * y * y + 1n));
    let x = pow(x2, (P + 3n) / 8n);
    if (mod(x * x - x2) !== 0n) x = mod(x * pow(2n, (P - 1n) / 4n));
    if (mod(x * x - x2) !== 0n || (x === 0n && sign === 1n)) return null;
    if ((x & 1n) !== sign) x = P - x;
    return [x, y, 1n, mod(x * y)];
  };
  const same = (p, q) => mod(p[0] * q[2] - q[0] * p[2]) === 0n && mod(p[1] * q[2] - q[1] * p[2]) === 0n;
  const base = decode("58" + "66".repeat(31));
  const A = decode(pub), R = decode(sig.slice(0, 64)), s = littleEndian(sig.slice(64));
  if (!A || !R || s >= L) return "BAD";
  const k = littleEndian(hash) % L;
  return same(multiply(s, base), add(R, multiply(k, A))) ? "OK" : "BAD";
}
JS
  result=$(osascript -l JavaScript "$work/verify.js" "$sig" "$pub" "$hash" 2>/dev/null) || result=""
  rm -rf "$work"
  [ "$result" = "OK" ]
}

# Everything runs from main, called on the last line, so a half-downloaded script does nothing.
main() {
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

echo "Downloading latest MacSweeper..."
curl -fsSL "$BASE_URL/MacSweeper.zip" -o "$TMP_DIR/MacSweeper.zip"
curl -fsSL "$BASE_URL/MacSweeper.zip.sha256" -o "$TMP_DIR/MacSweeper.zip.sha256" || {
  echo "Error: checksum file not found for this release. Aborting." >&2
  exit 1
}

echo "Verifying download..."
EXPECTED=$(awk '{print $1}' "$TMP_DIR/MacSweeper.zip.sha256")
ACTUAL=$(shasum -a 256 "$TMP_DIR/MacSweeper.zip" | awk '{print $1}')
if [ -z "$EXPECTED" ] || [ "$EXPECTED" != "$ACTUAL" ]; then
  echo "Error: checksum mismatch. The download may be corrupted or tampered with. Aborting." >&2
  exit 1
fi

curl -fsSL "$BASE_URL/MacSweeper.zip.sig" -o "$TMP_DIR/MacSweeper.zip.sig" || {
  echo "Error: signature file not found for this release. Aborting." >&2
  exit 1
}
verify_signature "$TMP_DIR/MacSweeper.zip" "$TMP_DIR/MacSweeper.zip.sig" "$PUBKEY_B64" || {
  echo "Error: Ed25519 signature verification failed. Aborting." >&2
  exit 1
}

echo "Extracting MacSweeper.app..."
ditto -xk "$TMP_DIR/MacSweeper.zip" "$TMP_DIR/extract"
NEW_APP="$TMP_DIR/extract/MacSweeper.app"
[ -d "$NEW_APP" ] || { echo "Error: MacSweeper.app not found in download." >&2; exit 1; }

# Ad-hoc signed builds (--sign -) pass --verify --deep (not --strict, which requires a Developer ID cert).
codesign --verify --deep "$NEW_APP" || {
  echo "Error: code signature verification failed. Aborting." >&2
  exit 1
}

echo "Installing to /Applications..."
pkill -x MacSweeper 2>/dev/null || true

# Keep the old copy until the new one is in place, so a failed move can't leave you with nothing.
BACKUP="$TMP_DIR/MacSweeper-previous.app"
if [ -e "$APP" ]; then
  mv "$APP" "$BACKUP"
fi
if ! mv "$NEW_APP" "$APP"; then
  echo "Error: could not install to /Applications. Restoring previous version." >&2
  [ -e "$BACKUP" ] && mv "$BACKUP" "$APP"
  exit 1
fi

echo "Done! Launching MacSweeper..."
open "$APP"
}

main

#!/bin/bash
set -euo pipefail

REPO="itejasvsingh/MacSweeper"
BASE_URL="https://github.com/${REPO}/releases/latest/download"
APP="/Applications/MacSweeper.app"
PUBKEY_B64="hxrTxcTmfJK6faYC8extbxsQump148JHODadFVIDONg="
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

if curl -fsSL "$BASE_URL/MacSweeper.zip.sig" -o "$TMP_DIR/MacSweeper.zip.sig" 2>/dev/null; then
  if command -v swift >/dev/null 2>&1; then
    swift -e '
      import Foundation, CryptoKit
      let args = CommandLine.arguments
      let zip = try Data(contentsOf: URL(fileURLWithPath: args[1]))
      let sigB64 = try String(contentsOfFile: args[2], encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
      guard let sig = Data(base64Encoded: sigB64),
            let raw = Data(base64Encoded: args[3]),
            let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
            pub.isValidSignature(sig, for: zip) else { exit(1) }
    ' "$TMP_DIR/MacSweeper.zip" "$TMP_DIR/MacSweeper.zip.sig" "$PUBKEY_B64" || {
      echo "Error: Ed25519 signature verification failed. Aborting." >&2
      exit 1
    }
  fi
fi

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

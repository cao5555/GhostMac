#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
BUILD_TOOLS="${SDK}/build-tools/37.0.0"
PLATFORM_JAR="${SDK}/platforms/android-37.0/android.jar"
STUDIO_JBR="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
KOTLINC="/Applications/Android Studio.app/Contents/plugins/Kotlin/kotlinc/bin/kotlinc"
KOTLIN_STDLIB="/Applications/Android Studio.app/Contents/plugins/Kotlin/kotlinc/lib/kotlin-stdlib.jar"

export JAVA_HOME="$STUDIO_JBR"
export PATH="$JAVA_HOME/bin:$BUILD_TOOLS:$PATH"

OUT_DIR="$SCRIPT_DIR/build-cli"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/classes" "$OUT_DIR/dex" "$ROOT_DIR/tmp"

echo "[1/5] Compiling resources and linking manifest via aapt2..."
RES_ZIP=""
if [ -d "$SCRIPT_DIR/app/src/main/res" ]; then
  "$BUILD_TOOLS/aapt2" compile --dir "$SCRIPT_DIR/app/src/main/res" -o "$OUT_DIR/res.zip"
  RES_ZIP="$OUT_DIR/res.zip"
fi
"$BUILD_TOOLS/aapt2" link \
  --manifest "$SCRIPT_DIR/app/src/main/AndroidManifest.xml" \
  -I "$PLATFORM_JAR" \
  ${RES_ZIP:+"$RES_ZIP"} \
  -o "$OUT_DIR/base.apk"

echo "[2/5] Compiling Kotlin sources via kotlinc..."
"$KOTLINC" \
  -jvm-target 11 \
  -cp "$PLATFORM_JAR:$KOTLIN_STDLIB" \
  -d "$OUT_DIR/classes" \
  "$SCRIPT_DIR/app/src/main/java/dev/mactouch/kiosk/"*.kt

echo "[3/5] Converting bytecode to DEX via d8..."
"$BUILD_TOOLS/d8" \
  --min-api 30 \
  --lib "$PLATFORM_JAR" \
  --output "$OUT_DIR/dex" \
  "$KOTLIN_STDLIB" \
  "$OUT_DIR/classes/dev/mactouch/kiosk/"*.class

echo "[4/5] Packaging and zipaligning APK..."
cp "$OUT_DIR/base.apk" "$OUT_DIR/unaligned.apk"
(cd "$OUT_DIR/dex" && zip -q -u "$OUT_DIR/unaligned.apk" classes*.dex)
"$BUILD_TOOLS/zipalign" -f 4 "$OUT_DIR/unaligned.apk" "$OUT_DIR/aligned.apk"

KEYSTORE="$ROOT_DIR/tmp/mactouch-debug.keystore"
if [ ! -f "$KEYSTORE" ]; then
  "$JAVA_HOME/bin/keytool" -genkeypair -v \
    -keystore "$KEYSTORE" \
    -storepass android -keypass android \
    -alias mactouch -keyalg RSA -keysize 2048 -validity 10000 \
    -dname "CN=MacTouch,OU=Dev,O=MacTouch,L=Local,S=Local,C=US" >/dev/null 2>&1
fi

echo "[5/5] Signing APK via apksigner..."
FINAL_APK="$OUT_DIR/MacTouchKiosk-debug.apk"
"$BUILD_TOOLS/apksigner" sign \
  --ks "$KEYSTORE" \
  --ks-pass pass:android \
  --key-pass pass:android \
  --out "$FINAL_APK" \
  "$OUT_DIR/aligned.apk"

"$BUILD_TOOLS/apksigner" verify "$FINAL_APK"
ls -lh "$FINAL_APK"
echo "APK_READY=$FINAL_APK"

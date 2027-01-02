#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
set -a; . "$here/.env"; [ -z "${HARMONY_SIGNING_ENV:-}" ] || . "$HARMONY_SIGNING_ENV"; set +a
: "${HARMONY_TOOLS:?set HARMONY_TOOLS to the command-line-tools folder (Huawei Command Line Tools for Linux, 26.0.1 or later)}"
: "${HARMONY_SIGN_TOOLS:?set HARMONY_SIGN_TOOLS to a folder with hap-sign-tool.jar and app_packing_tool.jar}"
: "${HARMONY_RELEASE_CERT:?}" "${HARMONY_RELEASE_PROFILE:?}" "${HARMONY_KEYSTORE:?}"
java_home="$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")"
out="${HARMONY_RELEASE_DIR:-/var/tmp/vipi-harmony-release}"
mkdir -p "$out/src" "$out/dist" "$out/home"
box=(--unshare-net)
[ -e "$out/home/ready" ] || box=(--ro-bind /etc/resolv.conf /etc/resolv.conf --ro-bind /etc/ssl /etc/ssl --ro-bind /etc/nsswitch.conf /etc/nsswitch.conf)
for d in /etc/java*; do [ ! -d "$d" ] || box+=(--ro-bind "$d" "$d"); done
rsync -a --delete --exclude build --exclude .hvigor --exclude oh_modules --exclude /native/target --exclude /test "$here/harmony/" "$out/src/harmony/"
mkdir -p "$out/src/harmony/entry/oh_modules"
ln -sfn ../src/main/cpp/types/libvipi "$out/src/harmony/entry/oh_modules/libvipi.so"
bwrap --unshare-user --unshare-pid --unshare-ipc --unshare-uts "${box[@]}" --die-with-parent --clearenv \
  --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 --ro-bind /etc/alternatives /etc/alternatives \
  --proc /proc --dev /dev --tmpfs /tmp --bind "$out/home" /home \
  --ro-bind "$HARMONY_TOOLS" /tools --bind "$out/src" /work \
  --ro-bind "$here/Resources" /data/vipi --ro-bind "$here/build/suggest" /data/suggest --ro-bind "$here/build/speech" /data/speech \
  --ro-bind "$java_home" /jdk --chdir /work/harmony \
  --setenv HOME /home --setenv CI true --setenv JAVA_HOME /jdk --setenv PATH /tools/bin:/tools/tool/node/bin:/jdk/bin:/usr/bin --setenv LANG C.UTF-8 \
  --setenv VIPI_RESOURCES /data/vipi --setenv VIPI_SUGGEST_MODELS /data/suggest --setenv VIPI_SPEECH_MODELS /data/speech \
  hvigorw --mode project -p product=default -p buildMode=release assembleApp --no-daemon
touch "$out/home/ready"
sign() {
  java -jar "$HARMONY_SIGN_TOOLS/hap-sign-tool.jar" sign-app -mode localSign -signAlg SHA256withECDSA \
    -keyAlias "$HARMONY_KEY_ALIAS" -keyPwd "$HARMONY_KEYSTORE_PASSWORD" -keystoreFile "$HARMONY_KEYSTORE" -keystorePwd "$HARMONY_KEYSTORE_PASSWORD" \
    -appCertFile "$HARMONY_RELEASE_CERT" -profileFile "$HARMONY_RELEASE_PROFILE" -inFile "$1" -outFile "$2" -signCode 1 | grep -iE 'success|fail|error'
}
version=$(sed -nE 's/.*"versionName": "([^"]+)".*/\1/p' "$here/harmony/AppScope/app.json5")
app="$out/dist/vipi-$version-release.app"
hap="$out/dist/entry-default.hap"
rm -f "$app" "$hap"
sign "$out/src/harmony/entry/build/default/outputs/default/entry-default-unsigned.hap" "$hap"
java -jar "$HARMONY_SIGN_TOOLS/app_packing_tool.jar" --mode app --hap-path "$hap" \
  --pack-info-path "$out/src/harmony/entry/build/default/outputs/default/pack.info" --out-path "$out/dist/unsigned.app" --force true
sign "$out/dist/unsigned.app" "$app"
for f in "$hap" "$app"; do
  java -jar "$HARMONY_SIGN_TOOLS/hap-sign-tool.jar" verify-app -inFile "$f" -outCertChain "$out/dist/chain.cer" -outProfile "$out/dist/profile.p7b" | grep -iE 'success|fail|error'
done
rm -f "$out/dist/unsigned.app" "$out/dist/chain.cer" "$out/dist/profile.p7b"
ls -la "$app"

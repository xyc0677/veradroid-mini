#!/bin/sh
# Build com.veradroid.mini (MiniStub.apk) in /tmp/ministub-build using vdaosp:7.1.
# Never modifies $AOSP_WORK/src (mounted read-only as /aosp:ro).
set -e

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
OUT_APK="$SCRIPT_DIR/MiniStub.apk"
AOSP_DIR="${AOSP_DIR:-$AOSP_WORK}"
DOCKER_IMAGE="${DOCKER_IMAGE:-vdaosp:7.1}"
NAS_HELPER="${NAS_HELPER:-$HOME/src/nas}"

build_local_nas() {
    WORK=/tmp/ministub-build
    rm -rf "$WORK"
    mkdir -p "$WORK/src"
    cp "$SCRIPT_DIR/AndroidManifest.xml" "$WORK/"
    cp -a "$SCRIPT_DIR/src/." "$WORK/src/"
    [ -d "$SCRIPT_DIR/assets" ] && cp -a "$SCRIPT_DIR/assets" "$WORK/"   # appreco.conf（推荐设置，R34）
    [ -d "$SCRIPT_DIR/res" ] && cp -a "$SCRIPT_DIR/res" "$WORK/"         # 无障碍服务配置（翻页键滚列表，#196）
    chmod -R a+rwX "$WORK"

    docker run --rm -u 0 \
        -v "$AOSP_DIR:/aosp:ro" \
        -v "$WORK:/work" \
        "$DOCKER_IMAGE" \
        sh -ec '
            AAPT=/aosp/out/host/linux-x86/bin/aapt
            DX=/aosp/out/host/linux-x86/bin/dx
            ZIPALIGN=/aosp/out/host/linux-x86/bin/zipalign
            SIGNAPK=/aosp/out/host/linux-x86/framework/signapk.jar
            LIB64=/aosp/out/host/linux-x86/lib64
            FW_JAR=/aosp/out/target/common/obj/JAVA_LIBRARIES/framework_intermediates/classes.jar
            FW_RES=/aosp/out/target/product/kindle/system/framework/framework-res.apk
            CERT=/aosp/src/build/target/product/security/platform.x509.pem
            KEY=/aosp/src/build/target/product/security/platform.pk8

            cd /work
            mkdir -p classes
            javac -source 1.7 -target 1.7 -encoding UTF-8 \
                -classpath "$FW_JAR" \
                -d classes \
                $(find src -name "*.java" | sort)

            "$DX" --dex --output=classes.dex classes

            ASSETS=; [ -d assets ] && ASSETS="-A assets"
            RES=; [ -d res ] && RES="-S res"
            "$AAPT" package -f -M AndroidManifest.xml $ASSETS $RES -I "$FW_RES" -F unsigned.apk
            "$AAPT" add -f unsigned.apk classes.dex >/dev/null

            "$ZIPALIGN" -f 4 unsigned.apk aligned.apk

            java -Djava.library.path="$LIB64" -jar "$SIGNAPK" -a 4 "$CERT" "$KEY" aligned.apk MiniStub.apk

            echo "=== aapt dump badging ==="
            "$AAPT" dump badging MiniStub.apk | head -n 10
            echo "=== zipalign -c 4 ==="
            "$ZIPALIGN" -c -v 4 MiniStub.apk | tail -n 5
            echo "=== APK Sig Block 42 ==="
            grep -aob "APK Sig Block 42" MiniStub.apk
        '

    cp -f "$WORK/MiniStub.apk" "$OUT_APK"
    rm -rf "$WORK"
}

if [ -d "$AOSP_DIR/out" ] && command -v docker >/dev/null 2>&1; then
    build_local_nas
elif [ -x "$NAS_HELPER" ]; then
    echo "Delegating MiniStub build to build host..."
    "$NAS_HELPER" "rm -rf /tmp/ministub-src && mkdir -p /tmp/ministub-src"
    COPYFILE_DISABLE=1 tar -C "$SCRIPT_DIR" -cf - AndroidManifest.xml src assets res build.sh | "$NAS_HELPER" "tar -C /tmp/ministub-src -xf -"
    "$NAS_HELPER" "sh /tmp/ministub-src/build.sh"
    "$NAS_HELPER" "cat /tmp/ministub-src/MiniStub.apk" > "$OUT_APK"
    "$NAS_HELPER" "rm -rf /tmp/ministub-src"
else
    echo "ERROR: Neither local $AOSP_DIR + docker nor NAS_HELPER ($NAS_HELPER) available." >&2
    exit 1
fi

SIZE=$(wc -c < "$OUT_APK" | tr -d ' ')
echo "Built $OUT_APK ($SIZE bytes)"
if [ "$SIZE" -ge 102400 ]; then
    echo "ERROR: MiniStub.apk ($SIZE bytes) exceeds 100 KB limit!" >&2
    exit 1
fi

#!/bin/sh
# 在 build host 上编 vdmedia：sh build.sh（本目录要可写）。用 AOSP 自带的 clang，对着系统镜像里的库链接。
set -e
W=$(cd "$(dirname "$0")" && pwd); A=${AOSP_DIR:-$AOSP_WORK}
rm -f "$W"/*.o "$W/vdmedia"
exec docker run --rm -u 0 --cpus=2 -v "$A:/aosp:ro" -v "$W:/work" vdaosp:7.1 bash -ec '
S=/aosp/src; L=/aosp/out/target/product/kindle/system/lib; N=$S/prebuilts/ndk/current/platforms/android-24/arch-arm/usr/lib
CL=$(ls -d $S/prebuilts/clang/host/linux-x86/clang-*/bin | tail -1); GT=$S/prebuilts/gcc/linux-x86/arm/arm-linux-androideabi-4.9
FW=$S/frameworks
cxx() {
$CL/clang++ -target arm-linux-androideabi -march=armv7-a -mfloat-abi=softfp -mfpu=neon -mthumb -B$GT/arm-linux-androideabi/bin -Os -fPIE -std=gnu++14 -fno-exceptions -fno-rtti -D__ANDROID__ -D_USING_LIBCXX -DANDROID -nostdlibinc -Wno-everything \
  $(f=$(find $S/build $S/system/core -name AndroidConfig.h | grep linux-arm/ | head -1); [ -n "$f" ] && echo -include $f) -I/aosp/out/target/product/kindle/obj/SHARED_LIBRARIES/libcamera_client_intermediates/aidl-generated/include \
  -I$S/external/libcxx/include -I$S/external/libcxxabi/include -isystem $S/bionic/libc/arch-arm/include -isystem $S/bionic/libc/include -isystem $S/bionic/libc/kernel/uapi -isystem $S/bionic/libc/kernel/common -isystem $S/bionic/libc/kernel/uapi/asm-arm -isystem $S/bionic/libm/include \
  -I$S/system/core/include -I$S/system/media/audio/include -I$S/system/media/audio_effects/include -I$S/system/media/radio/include -I$S/frameworks/native/opengl/include -I$S/external/tinyxml2 -I$S/libnativehelper/include -I$S/external/sonivox/arm-wt-22k/include -I$S/frameworks/av/drm/libdrmframework/include -I$S/external/jpeg -I$S/external/libyuv/files/include -I$S/hardware/libhardware/include -I$S/hardware/libhardware_legacy/include -I$FW/native/include -I$FW/native/include/media/openmax -I$FW/av/include -I$FW/av/include/camera -I$FW/av/camera/include -I$FW/av/camera/include/camera -I$S/system/media/camera/include -I$S/system/media/audio_utils/include \
  -I$FW/av/media/libmediaplayerservice -I$FW/av/media/libmedia -I$FW/av/media/libstagefright/include -I$FW/av/media/libstagefright/rtsp -I$FW/av/media/libstagefright/wifi-display -I$FW/av/services/mediaextractor -I$FW/av/services/mediacodec -I$FW/av/media/libstagefright -I$FW/av/media/libstagefright/include -I$FW/av/media/libstagefright/omx -I$FW/av/services/mediaresourcemanager -I$FW/av/services/camera/libcameraservice -I$S/system/media/camera/src \
  -I$S/external/icu/icu4c/source/common -I$S/external/icu/icu4c/source/i18n -I$S/frameworks/base/include -I$S/external/icu/icu4c/source/../../../libicuandroid_utils -I/work \
  -I$S/external/icu/android_utils/include \
  $EXTRA -c $1 -o $2
}
cxx /work/vdmedia.cpp /work/vdmedia.o; cxx $FW/av/services/mediacodec/MediaCodecService.cpp /work/codec.o; cxx $S/external/icu/android_utils/IcuUtils.cpp /work/icu.o
$CL/clang++ -target arm-linux-androideabi -march=armv7-a -B$GT/arm-linux-androideabi/bin -fPIE -pie -nostdlib -Wl,-dynamic-linker,/system/bin/linker -Wl,--gc-sections -Wl,-z,relro -Wl,-z,now -Wl,--allow-shlib-undefined -Wl,--unresolved-symbols=ignore-in-shared-libs \
  $N/crtbegin_dynamic.o /work/vdmedia.o /work/icu.o /work/codec.o -L$L -lmediaplayerservice -lmediaextractorservice -lresourcemanagerservice -lcameraservice -lcamera_client -lmedia -lstagefright -lstagefright_omx -lbinder -lutils -lcutils -llog -licuuc -lc++ -lc -lm -ldl $GT/lib/gcc/arm-linux-androideabi/4.9*/armv7-a/libgcc.a $N/crtend_android.o -o /work/vdmedia
$GT/arm-linux-androideabi/bin/strip --strip-all /work/vdmedia; ls -l /work/vdmedia; chmod 755 /work/vdmedia
'

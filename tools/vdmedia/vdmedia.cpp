// SPDX-License-Identifier: Apache-2.0
// 把 Android 的播放（media.player）、解析（media.extractor）、相机应答（media.camera）三个服务放进一个进程。
// 分开跑要三个进程，而且 mediaextractor 自带的 seccomp 沙箱在老内核（3.0 / 4.1）和 KS3（6.6）上一干活就被杀；
// 少了它，mediaserver 每次播放都先等 5 秒再空指针崩溃。没有相机服务时，应用一问“有几个相机”就永远卡住。
#define LOG_TAG "vdmedia"
#include <signal.h>
#include <string.h>
#include <unistd.h>
#include <binder/IPCThreadState.h>
#include <binder/IServiceManager.h>
#include <binder/ProcessState.h>
#include <cutils/properties.h>
#include <utils/Log.h>
#include "IcuUtils.h"
#include "MediaPlayerService.h"
#include "ResourceManagerService.h"
#include "MediaExtractorService.h"
#include "CameraService.h"
#include "MediaCodecService.h"
using namespace android;
int main(int, char**) {
    signal(SIGPIPE, SIG_IGN);
    sp<ProcessState> proc(ProcessState::self());
    sp<IServiceManager> sm(defaultServiceManager());
    InitializeIcuOrDie();
    MediaExtractorService::instantiate();      // 先有解析，再有播放：应用拿到 media.player 时解析一定在
    MediaCodecService::instantiate();
    ResourceManagerService::instantiate();
    MediaPlayerService::instantiate();
    CameraService::instantiate();
    ALOGI("ready");
    ProcessState::self()->startThreadPool();
    IPCThreadState::self()->joinThreadPool();
    return 0;
}

// A GPU image source for the native compositor (NativeCompositor.kt): an
// AImageReader whose window a producer (Flutter's engine, ARCore's
// passthrough draw) renders into, and whose newest image is bound to a GL
// external texture only once the producer's GPU work on it is done (its
// acquire fence has signalled), so the compositor never waits on the
// producer's GPU. The image's buffer is imported once as an EGLImage and
// kept for the reader's life (the reader recycles a fixed pool of buffers).
// An image the compositor has drawn is released with a native fence of the
// compositor's own GPU work, so the producer never overwrites a buffer still
// being sampled.

#include <jni.h>
#include <poll.h>
#include <unistd.h>

#include <unordered_map>

#include "latest_ready_frame.h"

#include <android/hardware_buffer.h>
#include <android/log.h>
#include <android/native_window_jni.h>
#include <media/NdkImage.h>
#include <media/NdkImageReader.h>

#define EGL_EGLEXT_PROTOTYPES
#define GL_GLEXT_PROTOTYPES
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>

#define LOG_TAG "OrionHwSource"
#define LOGW(...) __android_log_print(ANDROID_LOG_WARN, LOG_TAG, __VA_ARGS__)

namespace {

PFNEGLGETNATIVECLIENTBUFFERANDROIDPROC pGetNativeClientBuffer = nullptr;
PFNEGLCREATEIMAGEKHRPROC pCreateImage = nullptr;
PFNEGLDESTROYIMAGEKHRPROC pDestroyImage = nullptr;
PFNEGLCREATESYNCKHRPROC pCreateSync = nullptr;
PFNEGLDESTROYSYNCKHRPROC pDestroySync = nullptr;
PFNEGLDUPNATIVEFENCEFDANDROIDPROC pDupFence = nullptr;
PFNGLEGLIMAGETARGETTEXTURE2DOESPROC pImageTarget = nullptr;

bool LoadProcs() {
  if (pGetNativeClientBuffer && pCreateImage && pDestroyImage && pImageTarget) return true;
  pGetNativeClientBuffer = reinterpret_cast<PFNEGLGETNATIVECLIENTBUFFERANDROIDPROC>(eglGetProcAddress("eglGetNativeClientBufferANDROID"));
  pCreateImage = reinterpret_cast<PFNEGLCREATEIMAGEKHRPROC>(eglGetProcAddress("eglCreateImageKHR"));
  pDestroyImage = reinterpret_cast<PFNEGLDESTROYIMAGEKHRPROC>(eglGetProcAddress("eglDestroyImageKHR"));
  pCreateSync = reinterpret_cast<PFNEGLCREATESYNCKHRPROC>(eglGetProcAddress("eglCreateSyncKHR"));
  pDestroySync = reinterpret_cast<PFNEGLDESTROYSYNCKHRPROC>(eglGetProcAddress("eglDestroySyncKHR"));
  pDupFence = reinterpret_cast<PFNEGLDUPNATIVEFENCEFDANDROIDPROC>(eglGetProcAddress("eglDupNativeFenceFDANDROID"));
  pImageTarget = reinterpret_cast<PFNGLEGLIMAGETARGETTEXTURE2DOESPROC>(eglGetProcAddress("glEGLImageTargetTexture2DOES"));
  return pGetNativeClientBuffer && pCreateImage && pDestroyImage && pImageTarget;
}

struct FrameSlot {
  AImage* image = nullptr;
  int fence = -1;
};

struct Source {
  AImageReader* reader = nullptr;
  AImage* shown = nullptr;
  FrameSlot pending;
  std::unordered_map<AHardwareBuffer*, EGLImageKHR> images;
  int64_t shownTs = 0;
  // Counters for the stats row.
  int64_t latched = 0;    // images bound
  int64_t replaced = 0;   // a pending image replaced by a newer one before its fence signalled
  int64_t waited = 0;     // latch calls that found the pending image's GPU work not done yet
};

void ReleaseImage(AImage* image, bool fenced) {
  if (!image) return;
  int fd = -1;
  if (fenced && pCreateSync && pDupFence && pDestroySync) {
    EGLDisplay d = eglGetCurrentDisplay();
    EGLSyncKHR s = pCreateSync(d, EGL_SYNC_NATIVE_FENCE_ANDROID, nullptr);
    if (s != EGL_NO_SYNC_KHR) {
      glFlush();
      fd = pDupFence(d, s);
      pDestroySync(d, s);
    }
  }
  // If the optional EGL native fence could not be exported, wait for the
  // consumer before returning a buffer still referenced by GPU commands.
  if (fenced && fd < 0) glFinish();
  AImage_deleteAsync(image, fd);
}

void DropFrame(FrameSlot& slot) {
  // The producer may still own this image's GPU work. Transfer its own
  // acquire fence as the release fence, rather than returning it early.
  if (slot.image) AImage_deleteAsync(slot.image, slot.fence);
  else if (slot.fence >= 0) close(slot.fence);
  slot = {};
}

bool Signalled(int fd) {
  if (fd < 0) return true;
  pollfd p{fd, POLLIN, 0};
  int r = poll(&p, 1, 0);
  return r > 0 && (p.revents & POLLIN);
}

}  // namespace

extern "C" {

JNIEXPORT jlong JNICALL Java_dev_orion_vision_HwImageSource_nCreate(JNIEnv*, jclass, jint w, jint h, jint maxImages) {
  AImageReader* reader = nullptr;
  const uint64_t usage = AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE | AHARDWAREBUFFER_USAGE_GPU_COLOR_OUTPUT;
  media_status_t st = AImageReader_newWithUsage(w, h, AIMAGE_FORMAT_RGBA_8888, usage, maxImages, &reader);
  if (st != AMEDIA_OK || !reader) {
    LOGW("AImageReader_newWithUsage %dx%d failed: %d", w, h, st);
    return 0;
  }
  auto* s = new Source();
  s->reader = reader;
  return reinterpret_cast<jlong>(s);
}

JNIEXPORT jobject JNICALL Java_dev_orion_vision_HwImageSource_nSurface(JNIEnv* env, jclass, jlong handle) {
  auto* s = reinterpret_cast<Source*>(handle);
  if (!s) return nullptr;
  ANativeWindow* window = nullptr;
  if (AImageReader_getWindow(s->reader, &window) != AMEDIA_OK || !window) return nullptr;
  return ANativeWindow_toSurface(env, window);
}

// Takes the newest image (older queued ones are dropped), and binds it to
// [tex] once its producer fence has signalled. Returns 1 when a new image
// was bound this call, 0 otherwise. out[0] = the bound image's timestamp
// (ns, the producer's presentation time), out[1] latched, out[2] replaced,
// out[3] waited.
JNIEXPORT jint JNICALL Java_dev_orion_vision_HwImageSource_nLatch(JNIEnv* env, jclass, jlong handle, jint tex, jlongArray out) {
  auto* s = reinterpret_cast<Source*>(handle);
  if (!s || !LoadProcs()) return -1;
  auto acquire = [&]() -> FrameSlot {
    AImage* img = nullptr;
    int fd = -1;
    // Keep explicit next-image acquire: platform acquireLatestImageAsync
    // has exhibited acquire-fd ownership issues on Android.
    media_status_t st = AImageReader_acquireNextImageAsync(s->reader, &img, &fd);
    if (st != AMEDIA_OK || !img) return {};
    FrameSlot frame;
    frame.image = img;
    frame.fence = fd;
    return frame;
  };
  auto discard = [&](FrameSlot& slot) {
    DropFrame(slot);
    s->replaced++;
  };
  FrameSlot ready = SelectNewestReady(s->pending, acquire, Signalled, discard);
  if (s->pending.image) s->waited++;
  jint bound = 0;
  if (ready.image) {
    if (ready.fence >= 0) close(ready.fence); // already signalled
    ready.fence = -1;
    AHardwareBuffer* ahb = nullptr;
    if (AImage_getHardwareBuffer(ready.image, &ahb) == AMEDIA_OK && ahb) {
      EGLImageKHR image = EGL_NO_IMAGE_KHR;
      auto it = s->images.find(ahb);
      if (it != s->images.end()) {
        image = it->second;
      } else {
        EGLClientBuffer cb = pGetNativeClientBuffer(ahb);
        const EGLint attrs[] = {EGL_IMAGE_PRESERVED_KHR, EGL_TRUE, EGL_NONE};
        image = pCreateImage(eglGetCurrentDisplay(), EGL_NO_CONTEXT, EGL_NATIVE_BUFFER_ANDROID, cb, attrs);
        if (image == EGL_NO_IMAGE_KHR) {
          LOGW("eglCreateImageKHR failed: 0x%x", eglGetError());
        } else {
          s->images[ahb] = image;
        }
      }
      if (image != EGL_NO_IMAGE_KHR) {
        glBindTexture(GL_TEXTURE_EXTERNAL_OES, tex);
        pImageTarget(GL_TEXTURE_EXTERNAL_OES, static_cast<GLeglImageOES>(image));
        int64_t ts = 0;
        AImage_getTimestamp(ready.image, &ts);
        // The image shown until now may still be sampled by work in flight.
        ReleaseImage(s->shown, true);
        s->shown = ready.image;
        ready.image = nullptr; // transferred to shown
        s->shownTs = ts;
        s->latched++;
        bound = 1;
      }
    }
    DropFrame(ready); // import failure: return the signalled image
  }
  if (out && env->GetArrayLength(out) >= 4) {
    jlong v[4] = {s->shownTs, s->latched, s->replaced, s->waited};
    env->SetLongArrayRegion(out, 0, 4, v);
  }
  return bound;
}

// On the GL thread with the context current.
JNIEXPORT void JNICALL Java_dev_orion_vision_HwImageSource_nRelease(JNIEnv*, jclass, jlong handle) {
  auto* s = reinterpret_cast<Source*>(handle);
  if (!s) return;
  DropFrame(s->pending);
  if (s->shown) ReleaseImage(s->shown, true);
  if (pDestroyImage) {
    for (auto& kv : s->images) pDestroyImage(eglGetCurrentDisplay(), kv.second);
  }
  s->images.clear();
  AImageReader_delete(s->reader);
  delete s;
}

}  // extern "C"

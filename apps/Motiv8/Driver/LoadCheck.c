// LoadCheck.c: host-side smoke test for the built driver binary.
// dlopens Contents/MacOS/Motiv8Mic, resolves Motiv8Mic_Create, and drives the
// interface the way coreaudiod would: UID lookup, properties, StartIO on both
// devices, shared zero timestamps and a Bridge -> Mic loopback.
// Usage: LoadCheck <path to Motiv8Mic binary>

#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

typedef void *(*CreateFn)(CFAllocatorRef, CFUUIDRef);

static UInt32 gNotifications = 0;
static OSStatus FakePropertiesChanged(AudioServerPlugInHostRef host, AudioObjectID obj, UInt32 n,
                                      const AudioObjectPropertyAddress *addrs) {
    (void)host; (void)obj; (void)addrs;
    gNotifications += n;
    return 0;
}

static int fail(const char *msg) {
    fprintf(stderr, "LoadCheck FAIL: %s\n", msg);
    return 1;
}

static AudioObjectID translate(AudioServerPlugInDriverRef d, CFStringRef uid) {
    AudioObjectPropertyAddress a = {kAudioPlugInPropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal,
                                    kAudioObjectPropertyElementMain};
    AudioObjectID out = kAudioObjectUnknown;
    UInt32 size = sizeof(out);
    if ((*d)->GetPropertyData(d, kAudioObjectPlugInObject, 0, &a, sizeof(uid), &uid, size, &size, &out) != 0)
        return kAudioObjectUnknown;
    return out;
}

static UInt32 getU32(AudioServerPlugInDriverRef d, AudioObjectID obj, AudioObjectPropertySelector sel) {
    AudioObjectPropertyAddress a = {sel, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 v = 0xFFFFFFFFu, size = sizeof(v);
    if ((*d)->GetPropertyData(d, obj, 0, &a, 0, NULL, size, &size, &v) != 0) return 0xFFFFFFFFu;
    return v;
}

int main(int argc, char **argv) {
    if (argc < 2) return fail("usage: LoadCheck <binary>");
    void *h = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!h) return fail(dlerror());
    CreateFn create = (CreateFn)dlsym(h, "Motiv8Mic_Create");
    if (!create) return fail("Motiv8Mic_Create did not resolve");
    printf("LoadCheck: Motiv8Mic_Create resolved\n");

    AudioServerPlugInDriverRef d = (AudioServerPlugInDriverRef)create(NULL, kAudioServerPlugInTypeUUID);
    if (!d) return fail("factory returned NULL");
    void *iface = NULL;
    if ((*d)->QueryInterface(d, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), &iface) != 0 || !iface)
        return fail("QueryInterface");
    (*d)->Release(d);
    static AudioServerPlugInHostInterface host;
    memset(&host, 0, sizeof(host));
    host.PropertiesChanged = FakePropertiesChanged;
    if ((*d)->Initialize(d, &host) != 0) return fail("Initialize");

    AudioObjectID bridge = translate(d, CFSTR("io.github.sachinbhatnagar.motiv8.bridge"));
    AudioObjectID mic = translate(d, CFSTR("io.github.sachinbhatnagar.motiv8.mic"));
    if (bridge == kAudioObjectUnknown || mic == kAudioObjectUnknown) return fail("TranslateUIDToDevice");
    if (translate(d, CFSTR("nope")) != kAudioObjectUnknown) return fail("unknown UID resolved");
    if (getU32(d, bridge, kAudioDevicePropertyIsHidden) != 1) return fail("bridge not hidden");
    if (getU32(d, mic, kAudioDevicePropertyIsHidden) != 0) return fail("mic hidden");
    if (getU32(d, mic, kAudioDevicePropertyDeviceCanBeDefaultDevice) != 1) return fail("mic not default-capable");
    if (getU32(d, bridge, kAudioDevicePropertyDeviceCanBeDefaultDevice) != 0) return fail("bridge default-capable");

    // Stream lookup by scope.
    AudioObjectPropertyAddress sa = {kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput,
                                     kAudioObjectPropertyElementMain};
    AudioObjectID micStream = 0, bridgeStream = 0;
    UInt32 size = sizeof(AudioObjectID);
    (*d)->GetPropertyData(d, mic, 0, &sa, 0, NULL, size, &size, &micStream);
    sa.mScope = kAudioObjectPropertyScopeOutput;
    size = sizeof(AudioObjectID);
    (*d)->GetPropertyData(d, bridge, 0, &sa, 0, NULL, size, &size, &bridgeStream);
    if (!micStream || !bridgeStream) return fail("stream lookup");
    if (getU32(d, micStream, kAudioStreamPropertyTerminalType) != kAudioStreamTerminalTypeMicrophone)
        return fail("mic terminal type");
    if (getU32(d, micStream, kAudioStreamPropertyDirection) != 1) return fail("mic direction");

    if ((*d)->StartIO(d, bridge, 1) != 0 || (*d)->StartIO(d, mic, 2) != 0) return fail("StartIO");
    Float64 st1, st2;
    UInt64 ht1, ht2, seed;
    int same = 0;
    for (int tries = 0; tries < 3 && !same; tries++) { /* retry if a period boundary fell between calls */
        (*d)->GetZeroTimeStamp(d, bridge, 1, &st1, &ht1, &seed);
        (*d)->GetZeroTimeStamp(d, mic, 2, &st2, &ht2, &seed);
        same = (st1 == st2 && ht1 == ht2);
    }
    if (!same) return fail("zero timestamps diverge between devices");

    AudioServerPlugInIOCycleInfo cyc;
    memset(&cyc, 0, sizeof(cyc));
    float buf[512], out[512];
    for (int i = 0; i < 512; i++) buf[i] = (float)(i + 1) / 1024.0f;
    cyc.mOutputTime.mSampleTime = 96000.0;
    if ((*d)->DoIOOperation(d, bridge, bridgeStream, 1, kAudioServerPlugInIOOperationWriteMix, 512, &cyc, buf, NULL))
        return fail("WriteMix");
    cyc.mInputTime.mSampleTime = 96000.0;
    if ((*d)->DoIOOperation(d, mic, micStream, 2, kAudioServerPlugInIOOperationReadInput, 512, &cyc, out, NULL))
        return fail("ReadInput");
    if (memcmp(buf, out, sizeof(buf)) != 0) return fail("loopback mismatch");

    (*d)->StopIO(d, bridge, 1);
    (*d)->DoIOOperation(d, mic, micStream, 2, kAudioServerPlugInIOOperationReadInput, 512, &cyc, out, NULL);
    for (int i = 0; i < 512; i++)
        if (out[i] != 0.0f) return fail("mic not silent after bridge StopIO");
    (*d)->StopIO(d, mic, 2);
    if (gNotifications != 4) return fail("expected 4 IsRunning notifications");

    printf("LoadCheck: UID lookup, properties, shared clock and loopback OK\n");
    return 0;
}

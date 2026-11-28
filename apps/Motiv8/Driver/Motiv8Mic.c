// Motiv8Mic.c: AudioServerPlugIn publishing two devices on one shared clock.
//
//   Motiv8 Bridge  hidden, output only. The Motiv8 app renders denoised audio
//                  into it, found by UID.
//   Motiv8 Mic     visible, input only. Apps such as Zoom or OBS record from it.
//
// Whatever is written to the Bridge at sample time T is read back from the Mic
// at sample time T. Both devices report zero timestamps from the same host
// time anchor, so their sample timelines are identical, and they share one
// ring buffer (see Ring.h).
//
// The structure follows the layout of Apple's public NullAudio sample driver:
// a static object model, one entry point per interface slot, and property
// dispatch per object. The IO path takes no locks and allocates nothing.

#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <string.h>

#include "Ring.h"

// MARK: - Constants

#define kFactoryUUID "0B8F94EA-3A38-42A6-9945-43CA1CCC8641"

#define kManufacturer CFSTR("Motiv8")
#define kModelUID CFSTR("io.github.sachinbhatnagar.motiv8.model")
#define kBridgeName CFSTR("Motiv8 Bridge")
#define kBridgeUID CFSTR("io.github.sachinbhatnagar.motiv8.bridge")
#define kMicName CFSTR("Motiv8 Mic")
#define kMicUID CFSTR("io.github.sachinbhatnagar.motiv8.mic")

#define kChannels 1u
#define kBytesPerFrame (sizeof(Float32) * kChannels)
#define kZeroTimeStampPeriod 16384u
#define kClockDomain 0x4D384D43u /* same value on both devices: one clock */

enum {
    kObjectID_PlugIn = kAudioObjectPlugInObject,
    kObjectID_Bridge = 2,
    kObjectID_BridgeStream = 3,
    kObjectID_Mic = 4,
    kObjectID_MicStream = 5,
};

// MARK: - State

static AudioServerPlugInHostRef gHost = NULL;
static _Atomic UInt32 gRefCount = 0;
static pthread_mutex_t gStateMutex = PTHREAD_MUTEX_INITIALIZER;

// Shared clock. gAnchorHostTime is set when the first of the two devices
// starts IO and kept until both have stopped.
static _Atomic UInt64 gAnchorHostTime = 0;
static _Atomic double gHostTicksPerFrame = 0.0;
static Float64 gHostTicksPerSecond = 0.0;

// Sample rate shared by both devices. Apps such as Audacity open inputs at
// 44.1 kHz, so both common rates are offered; a change on either device moves
// both through the HAL's configuration-change handshake.
static const Float64 kSampleRates[] = {44100.0, 48000.0};
#define kSampleRateCount ((UInt32)(sizeof(kSampleRates) / sizeof(kSampleRates[0])))
static _Atomic double gSampleRate = 48000.0;
static Float64 gPendingRate = 48000.0; // guarded by gStateMutex

static Float64 CurrentRate(void) { return atomic_load(&gSampleRate); }
static bool IsSupportedRate(Float64 rate) {
    for (UInt32 i = 0; i < kSampleRateCount; i++)
        if (kSampleRates[i] == rate) return true;
    return false;
}
static UInt32 gBridgeIORefs = 0; // guarded by gStateMutex
static UInt32 gMicIORefs = 0;    // guarded by gStateMutex
static _Atomic bool gBridgeRunning = false;
static _Atomic bool gMicRunning = false;

static bool gBridgeStreamActive = true; // guarded by gStateMutex
static bool gMicStreamActive = true;    // guarded by gStateMutex

static M8Ring gRing;

// MARK: - Helpers

static bool IsDevice(AudioObjectID id) { return id == kObjectID_Bridge || id == kObjectID_Mic; }
static bool IsStream(AudioObjectID id) { return id == kObjectID_BridgeStream || id == kObjectID_MicStream; }
static bool DeviceIsInput(AudioObjectID dev) { return dev == kObjectID_Mic; }
static AudioObjectID StreamOfDevice(AudioObjectID dev) {
    return dev == kObjectID_Mic ? kObjectID_MicStream : kObjectID_BridgeStream;
}
static AudioObjectID DeviceOfStream(AudioObjectID stream) {
    return stream == kObjectID_MicStream ? kObjectID_Mic : kObjectID_Bridge;
}

static AudioStreamBasicDescription StreamFormat(void) {
    AudioStreamBasicDescription f;
    memset(&f, 0, sizeof(f));
    f.mSampleRate = CurrentRate();
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagsNativeFloatPacked;
    f.mBytesPerPacket = (UInt32)kBytesPerFrame;
    f.mFramesPerPacket = 1;
    f.mBytesPerFrame = (UInt32)kBytesPerFrame;
    f.mChannelsPerFrame = kChannels;
    f.mBitsPerChannel = 32;
    return f;
}

static bool FormatIsSupported(const AudioStreamBasicDescription *f) {
    return IsSupportedRate(f->mSampleRate) && f->mFormatID == kAudioFormatLinearPCM &&
           f->mFormatFlags == kAudioFormatFlagsNativeFloatPacked && f->mChannelsPerFrame == kChannels &&
           f->mBitsPerChannel == 32 && f->mBytesPerFrame == kBytesPerFrame && f->mFramesPerPacket == 1;
}

static bool ScopeHasStream(AudioObjectID dev, AudioObjectPropertyScope scope) {
    if (scope == kAudioObjectPropertyScopeGlobal) return true;
    if (scope == kAudioObjectPropertyScopeInput) return DeviceIsInput(dev);
    if (scope == kAudioObjectPropertyScopeOutput) return !DeviceIsInput(dev);
    return false;
}

#define kChannelLayoutSize ((UInt32)(offsetof(AudioChannelLayout, mChannelDescriptions) + kChannels * sizeof(AudioChannelDescription)))

// MARK: - Forward declarations

static HRESULT M8_QueryInterface(void *inDriver, REFIID inUUID, LPVOID *outInterface);
static ULONG M8_AddRef(void *inDriver);
static ULONG M8_Release(void *inDriver);
static OSStatus M8_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost);
static OSStatus M8_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription,
                                const AudioServerPlugInClientInfo *inClientInfo, AudioObjectID *outDeviceObjectID);
static OSStatus M8_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID);
static OSStatus M8_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                   const AudioServerPlugInClientInfo *inClientInfo);
static OSStatus M8_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                      const AudioServerPlugInClientInfo *inClientInfo);
static OSStatus M8_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                    UInt64 inChangeAction, void *inChangeInfo);
static OSStatus M8_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                  UInt64 inChangeAction, void *inChangeInfo);
static Boolean M8_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                              const AudioObjectPropertyAddress *inAddress);
static OSStatus M8_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                      pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                      Boolean *outIsSettable);
static OSStatus M8_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                       pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                       UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 *outDataSize);
static OSStatus M8_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                   pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                   UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 inDataSize,
                                   UInt32 *outDataSize, void *outData);
static OSStatus M8_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                   pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                   UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 inDataSize,
                                   const void *inData);
static OSStatus M8_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus M8_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus M8_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                    UInt32 inClientID, Float64 *outSampleTime, UInt64 *outHostTime, UInt64 *outSeed);
static OSStatus M8_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                     UInt32 inClientID, UInt32 inOperationID, Boolean *outWillDo,
                                     Boolean *outWillDoInPlace);
static OSStatus M8_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                    UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                    const AudioServerPlugInIOCycleInfo *inIOCycleInfo);
static OSStatus M8_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                 AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID,
                                 UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo *inIOCycleInfo,
                                 void *ioMainBuffer, void *ioSecondaryBuffer);
static OSStatus M8_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                  UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                  const AudioServerPlugInIOCycleInfo *inIOCycleInfo);

// MARK: - Interface

static AudioServerPlugInDriverInterface gInterface = {
    NULL,
    M8_QueryInterface,
    M8_AddRef,
    M8_Release,
    M8_Initialize,
    M8_CreateDevice,
    M8_DestroyDevice,
    M8_AddDeviceClient,
    M8_RemoveDeviceClient,
    M8_PerformDeviceConfigurationChange,
    M8_AbortDeviceConfigurationChange,
    M8_HasProperty,
    M8_IsPropertySettable,
    M8_GetPropertyDataSize,
    M8_GetPropertyData,
    M8_SetPropertyData,
    M8_StartIO,
    M8_StopIO,
    M8_GetZeroTimeStamp,
    M8_WillDoIOOperation,
    M8_BeginIOOperation,
    M8_DoIOOperation,
    M8_EndIOOperation,
};
static AudioServerPlugInDriverInterface *gInterfacePtr = &gInterface;
static AudioServerPlugInDriverRef gDriverRef = &gInterfacePtr;

// MARK: - Factory

void *Motiv8Mic_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID);

__attribute__((visibility("default")))
void *Motiv8Mic_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID) {
    (void)inAllocator;
    if (inRequestedTypeUUID != NULL && CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) {
        return gDriverRef;
    }
    return NULL;
}

// MARK: - IUnknown

static HRESULT M8_QueryInterface(void *inDriver, REFIID inUUID, LPVOID *outInterface) {
    if (inDriver != gDriverRef || outInterface == NULL) return kAudioHardwareBadObjectError;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    if (requested == NULL) return kAudioHardwareIllegalOperationError;
    HRESULT result;
    if (CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID)) {
        atomic_fetch_add(&gRefCount, 1u);
        *outInterface = gDriverRef;
        result = S_OK;
    } else {
        *outInterface = NULL;
        result = E_NOINTERFACE;
    }
    CFRelease(requested);
    return result;
}

static ULONG M8_AddRef(void *inDriver) {
    if (inDriver != gDriverRef) return 0;
    return atomic_fetch_add(&gRefCount, 1u) + 1u;
}

static ULONG M8_Release(void *inDriver) {
    if (inDriver != gDriverRef) return 0;
    UInt32 cur = atomic_load(&gRefCount);
    while (cur > 0 && !atomic_compare_exchange_weak(&gRefCount, &cur, cur - 1u)) {
    }
    return cur > 0 ? cur - 1u : 0;
}

// MARK: - Basic operations

static OSStatus M8_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    gHost = inHost;
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    Float64 ticksPerSecond = 1.0e9 * (Float64)tb.denom / (Float64)tb.numer;
    gHostTicksPerSecond = ticksPerSecond;
    atomic_store(&gHostTicksPerFrame, ticksPerSecond / CurrentRate());
    m8ring_init(&gRing);
    atomic_store(&gAnchorHostTime, mach_absolute_time());
    return kAudioHardwareNoError;
}

static OSStatus M8_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription,
                                const AudioServerPlugInClientInfo *inClientInfo, AudioObjectID *outDeviceObjectID) {
    (void)inDriver; (void)inDescription; (void)inClientInfo; (void)outDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus M8_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID) {
    (void)inDriver; (void)inDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus M8_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                   const AudioServerPlugInClientInfo *inClientInfo) {
    (void)inClientInfo;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (!IsDevice(inDeviceObjectID)) return kAudioHardwareBadObjectError;
    return kAudioHardwareNoError;
}

static OSStatus M8_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                      const AudioServerPlugInClientInfo *inClientInfo) {
    (void)inClientInfo;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (!IsDevice(inDeviceObjectID)) return kAudioHardwareBadObjectError;
    return kAudioHardwareNoError;
}

static OSStatus M8_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                    UInt64 inChangeAction, void *inChangeInfo) {
    (void)inChangeAction; (void)inChangeInfo;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (!IsDevice(inDeviceObjectID)) return kAudioHardwareBadObjectError;
    // The HAL has stopped IO on this device. Apply the pending rate once; the
    // second device's call finds it already applied.
    pthread_mutex_lock(&gStateMutex);
    if (gPendingRate != CurrentRate()) {
        atomic_store(&gSampleRate, gPendingRate);
        atomic_store(&gHostTicksPerFrame, gHostTicksPerSecond / gPendingRate);
        m8ring_reset(&gRing);
        atomic_store(&gAnchorHostTime, mach_absolute_time());
    }
    pthread_mutex_unlock(&gStateMutex);
    return kAudioHardwareNoError;
}

/// Asks the HAL to move both devices to `rate`. Returns an error for rates we don't offer.
static OSStatus RequestRate(Float64 rate) {
    if (!IsSupportedRate(rate)) return kAudioDeviceUnsupportedFormatError;
    if (rate == CurrentRate()) return kAudioHardwareNoError;
    pthread_mutex_lock(&gStateMutex);
    gPendingRate = rate;
    pthread_mutex_unlock(&gStateMutex);
    if (gHost == NULL) return kAudioHardwareUnspecifiedError;
    gHost->RequestDeviceConfigurationChange(gHost, kObjectID_Bridge, 0, NULL);
    gHost->RequestDeviceConfigurationChange(gHost, kObjectID_Mic, 0, NULL);
    return kAudioHardwareNoError;
}

static OSStatus M8_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                  UInt64 inChangeAction, void *inChangeInfo) {
    (void)inChangeAction; (void)inChangeInfo;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (!IsDevice(inDeviceObjectID)) return kAudioHardwareBadObjectError;
    return kAudioHardwareNoError;
}

// MARK: - Plug-in properties

static Boolean PlugIn_HasProperty(const AudioObjectPropertyAddress *a) {
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass:
    case kAudioObjectPropertyClass:
    case kAudioObjectPropertyOwner:
    case kAudioObjectPropertyManufacturer:
    case kAudioObjectPropertyOwnedObjects:
    case kAudioPlugInPropertyDeviceList:
    case kAudioPlugInPropertyTranslateUIDToDevice:
    case kAudioPlugInPropertyResourceBundle:
        return true;
    default:
        return false;
    }
}

static OSStatus PlugIn_GetPropertyDataSize(const AudioObjectPropertyAddress *a, UInt32 *outSize) {
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass:
    case kAudioObjectPropertyClass:
        *outSize = sizeof(AudioClassID);
        return kAudioHardwareNoError;
    case kAudioObjectPropertyOwner:
    case kAudioPlugInPropertyTranslateUIDToDevice:
        *outSize = sizeof(AudioObjectID);
        return kAudioHardwareNoError;
    case kAudioObjectPropertyManufacturer:
    case kAudioPlugInPropertyResourceBundle:
        *outSize = sizeof(CFStringRef);
        return kAudioHardwareNoError;
    case kAudioObjectPropertyOwnedObjects:
    case kAudioPlugInPropertyDeviceList:
        *outSize = 2 * sizeof(AudioObjectID);
        return kAudioHardwareNoError;
    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus PlugIn_GetPropertyData(const AudioObjectPropertyAddress *a, UInt32 qSize, const void *qData,
                                       UInt32 inSize, UInt32 *outSize, void *out) {
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass:
        if (inSize < sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
        *(AudioClassID *)out = kAudioObjectClassID;
        *outSize = sizeof(AudioClassID);
        return kAudioHardwareNoError;
    case kAudioObjectPropertyClass:
        if (inSize < sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
        *(AudioClassID *)out = kAudioPlugInClassID;
        *outSize = sizeof(AudioClassID);
        return kAudioHardwareNoError;
    case kAudioObjectPropertyOwner:
        if (inSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
        *(AudioObjectID *)out = kAudioObjectUnknown;
        *outSize = sizeof(AudioObjectID);
        return kAudioHardwareNoError;
    case kAudioObjectPropertyManufacturer:
        if (inSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
        *(CFStringRef *)out = kManufacturer;
        *outSize = sizeof(CFStringRef);
        return kAudioHardwareNoError;
    case kAudioPlugInPropertyResourceBundle:
        if (inSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
        *(CFStringRef *)out = CFSTR("");
        *outSize = sizeof(CFStringRef);
        return kAudioHardwareNoError;
    case kAudioObjectPropertyOwnedObjects:
    case kAudioPlugInPropertyDeviceList: {
        AudioObjectID ids[2] = {kObjectID_Bridge, kObjectID_Mic};
        UInt32 n = inSize / (UInt32)sizeof(AudioObjectID);
        if (n > 2) n = 2;
        memcpy(out, ids, n * sizeof(AudioObjectID));
        *outSize = n * (UInt32)sizeof(AudioObjectID);
        return kAudioHardwareNoError;
    }
    case kAudioPlugInPropertyTranslateUIDToDevice: {
        if (inSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
        if (qSize != sizeof(CFStringRef) || qData == NULL) return kAudioHardwareBadPropertySizeError;
        CFStringRef uid = *(const CFStringRef *)qData;
        AudioObjectID found = kAudioObjectUnknown;
        if (uid != NULL) {
            if (CFStringCompare(uid, kBridgeUID, 0) == kCFCompareEqualTo) found = kObjectID_Bridge;
            else if (CFStringCompare(uid, kMicUID, 0) == kCFCompareEqualTo) found = kObjectID_Mic;
        }
        *(AudioObjectID *)out = found;
        *outSize = sizeof(AudioObjectID);
        return kAudioHardwareNoError;
    }
    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

// MARK: - Device properties

static Boolean Device_HasProperty(AudioObjectID dev, const AudioObjectPropertyAddress *a) {
    (void)dev;
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass:
    case kAudioObjectPropertyClass:
    case kAudioObjectPropertyOwner:
    case kAudioObjectPropertyName:
    case kAudioObjectPropertyManufacturer:
    case kAudioObjectPropertyOwnedObjects:
    case kAudioObjectPropertyControlList:
    case kAudioDevicePropertyDeviceUID:
    case kAudioDevicePropertyModelUID:
    case kAudioDevicePropertyTransportType:
    case kAudioDevicePropertyRelatedDevices:
    case kAudioDevicePropertyClockDomain:
    case kAudioDevicePropertyDeviceIsAlive:
    case kAudioDevicePropertyDeviceIsRunning:
    case kAudioDevicePropertyDeviceCanBeDefaultDevice:
    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
    case kAudioDevicePropertyLatency:
    case kAudioDevicePropertyStreams:
    case kAudioDevicePropertySafetyOffset:
    case kAudioDevicePropertyNominalSampleRate:
    case kAudioDevicePropertyAvailableNominalSampleRates:
    case kAudioDevicePropertyIsHidden:
    case kAudioDevicePropertyPreferredChannelsForStereo:
    case kAudioDevicePropertyPreferredChannelLayout:
    case kAudioDevicePropertyZeroTimeStampPeriod:
        return true;
    default:
        return false;
    }
}

static OSStatus Device_GetPropertyDataSize(AudioObjectID dev, const AudioObjectPropertyAddress *a, UInt32 *outSize) {
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass:
    case kAudioObjectPropertyClass:
        *outSize = sizeof(AudioClassID);
        return kAudioHardwareNoError;
    case kAudioObjectPropertyOwner:
        *outSize = sizeof(AudioObjectID);
        return kAudioHardwareNoError;
    case kAudioObjectPropertyName:
    case kAudioObjectPropertyManufacturer:
    case kAudioDevicePropertyDeviceUID:
    case kAudioDevicePropertyModelUID:
        *outSize = sizeof(CFStringRef);
        return kAudioHardwareNoError;
    case kAudioObjectPropertyOwnedObjects:
    case kAudioDevicePropertyStreams:
        *outSize = ScopeHasStream(dev, a->mScope) ? (UInt32)sizeof(AudioObjectID) : 0;
        return kAudioHardwareNoError;
    case kAudioObjectPropertyControlList:
        *outSize = 0;
        return kAudioHardwareNoError;
    case kAudioDevicePropertyRelatedDevices:
        *outSize = sizeof(AudioObjectID);
        return kAudioHardwareNoError;
    case kAudioDevicePropertyTransportType:
    case kAudioDevicePropertyClockDomain:
    case kAudioDevicePropertyDeviceIsAlive:
    case kAudioDevicePropertyDeviceIsRunning:
    case kAudioDevicePropertyDeviceCanBeDefaultDevice:
    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
    case kAudioDevicePropertyLatency:
    case kAudioDevicePropertySafetyOffset:
    case kAudioDevicePropertyIsHidden:
    case kAudioDevicePropertyZeroTimeStampPeriod:
        *outSize = sizeof(UInt32);
        return kAudioHardwareNoError;
    case kAudioDevicePropertyNominalSampleRate:
        *outSize = sizeof(Float64);
        return kAudioHardwareNoError;
    case kAudioDevicePropertyAvailableNominalSampleRates:
        *outSize = kSampleRateCount * (UInt32)sizeof(AudioValueRange);
        return kAudioHardwareNoError;
    case kAudioDevicePropertyPreferredChannelsForStereo:
        *outSize = 2 * sizeof(UInt32);
        return kAudioHardwareNoError;
    case kAudioDevicePropertyPreferredChannelLayout:
        *outSize = kChannelLayoutSize;
        return kAudioHardwareNoError;
    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

#define PUT_U32(v)                                                         \
    do {                                                                   \
        if (inSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError; \
        *(UInt32 *)out = (UInt32)(v);                                      \
        *outSize = sizeof(UInt32);                                         \
        return kAudioHardwareNoError;                                      \
    } while (0)

#define PUT_CFSTR(v)                                                            \
    do {                                                                        \
        if (inSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError; \
        *(CFStringRef *)out = (v);                                              \
        *outSize = sizeof(CFStringRef);                                         \
        return kAudioHardwareNoError;                                           \
    } while (0)

static OSStatus Device_GetPropertyData(AudioObjectID dev, const AudioObjectPropertyAddress *a, UInt32 inSize,
                                       UInt32 *outSize, void *out) {
    bool input = DeviceIsInput(dev);
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass:
        PUT_U32(kAudioObjectClassID);
    case kAudioObjectPropertyClass:
        PUT_U32(kAudioDeviceClassID);
    case kAudioObjectPropertyOwner:
        PUT_U32(kObjectID_PlugIn);
    case kAudioObjectPropertyName:
        PUT_CFSTR(input ? kMicName : kBridgeName);
    case kAudioObjectPropertyManufacturer:
        PUT_CFSTR(kManufacturer);
    case kAudioDevicePropertyDeviceUID:
        PUT_CFSTR(input ? kMicUID : kBridgeUID);
    case kAudioDevicePropertyModelUID:
        PUT_CFSTR(kModelUID);
    case kAudioObjectPropertyOwnedObjects:
    case kAudioDevicePropertyStreams:
        if (ScopeHasStream(dev, a->mScope) && inSize >= sizeof(AudioObjectID)) {
            *(AudioObjectID *)out = StreamOfDevice(dev);
            *outSize = sizeof(AudioObjectID);
        } else {
            *outSize = 0;
        }
        return kAudioHardwareNoError;
    case kAudioObjectPropertyControlList:
        *outSize = 0;
        return kAudioHardwareNoError;
    case kAudioDevicePropertyRelatedDevices:
        if (inSize >= sizeof(AudioObjectID)) {
            *(AudioObjectID *)out = dev;
            *outSize = sizeof(AudioObjectID);
        } else {
            *outSize = 0;
        }
        return kAudioHardwareNoError;
    case kAudioDevicePropertyTransportType:
        PUT_U32(kAudioDeviceTransportTypeVirtual);
    case kAudioDevicePropertyClockDomain:
        PUT_U32(kClockDomain);
    case kAudioDevicePropertyDeviceIsAlive:
        PUT_U32(1);
    case kAudioDevicePropertyDeviceIsRunning:
        PUT_U32(atomic_load(input ? &gMicRunning : &gBridgeRunning) ? 1 : 0);
    case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        PUT_U32(input ? 1 : 0);
    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        PUT_U32(0);
    case kAudioDevicePropertyLatency:
    case kAudioDevicePropertySafetyOffset:
        PUT_U32(0);
    case kAudioDevicePropertyIsHidden:
        PUT_U32(input ? 0 : 1);
    case kAudioDevicePropertyZeroTimeStampPeriod:
        PUT_U32(kZeroTimeStampPeriod);
    case kAudioDevicePropertyNominalSampleRate:
        if (inSize < sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
        *(Float64 *)out = CurrentRate();
        *outSize = sizeof(Float64);
        return kAudioHardwareNoError;
    case kAudioDevicePropertyAvailableNominalSampleRates:
    {
        UInt32 n = inSize / (UInt32)sizeof(AudioValueRange);
        if (n > kSampleRateCount) n = kSampleRateCount;
        for (UInt32 i = 0; i < n; i++) {
            AudioValueRange r = {kSampleRates[i], kSampleRates[i]};
            ((AudioValueRange *)out)[i] = r;
        }
        *outSize = n * (UInt32)sizeof(AudioValueRange);
        return kAudioHardwareNoError;
    }
    case kAudioDevicePropertyPreferredChannelsForStereo:
        if (inSize < 2 * sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
        ((UInt32 *)out)[0] = 1;
        ((UInt32 *)out)[1] = 1;
        *outSize = 2 * sizeof(UInt32);
        return kAudioHardwareNoError;
    case kAudioDevicePropertyPreferredChannelLayout: {
        if (inSize < kChannelLayoutSize) return kAudioHardwareBadPropertySizeError;
        AudioChannelLayout *layout = (AudioChannelLayout *)out;
        memset(layout, 0, kChannelLayoutSize);
        layout->mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions;
        layout->mChannelBitmap = 0;
        layout->mNumberChannelDescriptions = kChannels;
        layout->mChannelDescriptions[0].mChannelLabel = kAudioChannelLabel_Mono;
        *outSize = kChannelLayoutSize;
        return kAudioHardwareNoError;
    }
    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

// MARK: - Stream properties

static Boolean Stream_HasProperty(const AudioObjectPropertyAddress *a) {
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass:
    case kAudioObjectPropertyClass:
    case kAudioObjectPropertyOwner:
    case kAudioObjectPropertyOwnedObjects:
    case kAudioObjectPropertyName:
    case kAudioStreamPropertyIsActive:
    case kAudioStreamPropertyDirection:
    case kAudioStreamPropertyTerminalType:
    case kAudioStreamPropertyStartingChannel:
    case kAudioStreamPropertyLatency:
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat:
    case kAudioStreamPropertyAvailableVirtualFormats:
    case kAudioStreamPropertyAvailablePhysicalFormats:
        return true;
    default:
        return false;
    }
}

static OSStatus Stream_GetPropertyDataSize(const AudioObjectPropertyAddress *a, UInt32 *outSize) {
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass:
    case kAudioObjectPropertyClass:
        *outSize = sizeof(AudioClassID);
        return kAudioHardwareNoError;
    case kAudioObjectPropertyOwner:
        *outSize = sizeof(AudioObjectID);
        return kAudioHardwareNoError;
    case kAudioObjectPropertyOwnedObjects:
        *outSize = 0;
        return kAudioHardwareNoError;
    case kAudioObjectPropertyName:
        *outSize = sizeof(CFStringRef);
        return kAudioHardwareNoError;
    case kAudioStreamPropertyIsActive:
    case kAudioStreamPropertyDirection:
    case kAudioStreamPropertyTerminalType:
    case kAudioStreamPropertyStartingChannel:
    case kAudioStreamPropertyLatency:
        *outSize = sizeof(UInt32);
        return kAudioHardwareNoError;
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat:
        *outSize = sizeof(AudioStreamBasicDescription);
        return kAudioHardwareNoError;
    case kAudioStreamPropertyAvailableVirtualFormats:
    case kAudioStreamPropertyAvailablePhysicalFormats:
        *outSize = kSampleRateCount * (UInt32)sizeof(AudioStreamRangedDescription);
        return kAudioHardwareNoError;
    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus Stream_GetPropertyData(AudioObjectID stream, const AudioObjectPropertyAddress *a, UInt32 inSize,
                                       UInt32 *outSize, void *out) {
    bool input = stream == kObjectID_MicStream;
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass:
        PUT_U32(kAudioObjectClassID);
    case kAudioObjectPropertyClass:
        PUT_U32(kAudioStreamClassID);
    case kAudioObjectPropertyOwner:
        PUT_U32(DeviceOfStream(stream));
    case kAudioObjectPropertyOwnedObjects:
        *outSize = 0;
        return kAudioHardwareNoError;
    case kAudioObjectPropertyName:
        PUT_CFSTR(input ? CFSTR("Motiv8 Mic Input") : CFSTR("Motiv8 Bridge Output"));
    case kAudioStreamPropertyIsActive: {
        pthread_mutex_lock(&gStateMutex);
        bool active = input ? gMicStreamActive : gBridgeStreamActive;
        pthread_mutex_unlock(&gStateMutex);
        PUT_U32(active ? 1 : 0);
    }
    case kAudioStreamPropertyDirection:
        PUT_U32(input ? 1 : 0);
    case kAudioStreamPropertyTerminalType:
        PUT_U32(input ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeLine);
    case kAudioStreamPropertyStartingChannel:
        PUT_U32(1);
    case kAudioStreamPropertyLatency:
        PUT_U32(0);
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat:
        if (inSize < sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
        *(AudioStreamBasicDescription *)out = StreamFormat();
        *outSize = sizeof(AudioStreamBasicDescription);
        return kAudioHardwareNoError;
    case kAudioStreamPropertyAvailableVirtualFormats:
    case kAudioStreamPropertyAvailablePhysicalFormats:
    {
        UInt32 n = inSize / (UInt32)sizeof(AudioStreamRangedDescription);
        if (n > kSampleRateCount) n = kSampleRateCount;
        for (UInt32 i = 0; i < n; i++) {
            AudioStreamRangedDescription d;
            memset(&d, 0, sizeof(d));
            d.mFormat = StreamFormat();
            d.mFormat.mSampleRate = kSampleRates[i];
            d.mSampleRateRange.mMinimum = kSampleRates[i];
            d.mSampleRateRange.mMaximum = kSampleRates[i];
            ((AudioStreamRangedDescription *)out)[i] = d;
        }
        *outSize = n * (UInt32)sizeof(AudioStreamRangedDescription);
        return kAudioHardwareNoError;
    }
    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

// MARK: - Property dispatch

static Boolean M8_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                              const AudioObjectPropertyAddress *inAddress) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef || inAddress == NULL) return false;
    if (inObjectID == kObjectID_PlugIn) return PlugIn_HasProperty(inAddress);
    if (IsDevice(inObjectID)) return Device_HasProperty(inObjectID, inAddress);
    if (IsStream(inObjectID)) return Stream_HasProperty(inAddress);
    return false;
}

static OSStatus M8_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                      pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                      Boolean *outIsSettable) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inAddress == NULL || outIsSettable == NULL) return kAudioHardwareIllegalOperationError;
    if (inObjectID == kObjectID_PlugIn) {
        if (!PlugIn_HasProperty(inAddress)) return kAudioHardwareUnknownPropertyError;
        *outIsSettable = false;
        return kAudioHardwareNoError;
    }
    if (IsDevice(inObjectID)) {
        if (!Device_HasProperty(inObjectID, inAddress)) return kAudioHardwareUnknownPropertyError;
        *outIsSettable = inAddress->mSelector == kAudioDevicePropertyNominalSampleRate;
        return kAudioHardwareNoError;
    }
    if (IsStream(inObjectID)) {
        if (!Stream_HasProperty(inAddress)) return kAudioHardwareUnknownPropertyError;
        switch (inAddress->mSelector) {
        case kAudioStreamPropertyIsActive:
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat:
            *outIsSettable = true;
            break;
        default:
            *outIsSettable = false;
            break;
        }
        return kAudioHardwareNoError;
    }
    return kAudioHardwareBadObjectError;
}

static OSStatus M8_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                       pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                       UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 *outDataSize) {
    (void)inClientProcessID; (void)inQualifierDataSize; (void)inQualifierData;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inAddress == NULL || outDataSize == NULL) return kAudioHardwareIllegalOperationError;
    if (inObjectID == kObjectID_PlugIn) return PlugIn_GetPropertyDataSize(inAddress, outDataSize);
    if (IsDevice(inObjectID)) return Device_GetPropertyDataSize(inObjectID, inAddress, outDataSize);
    if (IsStream(inObjectID)) return Stream_GetPropertyDataSize(inAddress, outDataSize);
    return kAudioHardwareBadObjectError;
}

static OSStatus M8_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                   pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                   UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 inDataSize,
                                   UInt32 *outDataSize, void *outData) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inAddress == NULL || outDataSize == NULL || outData == NULL) return kAudioHardwareIllegalOperationError;
    if (inObjectID == kObjectID_PlugIn)
        return PlugIn_GetPropertyData(inAddress, inQualifierDataSize, inQualifierData, inDataSize, outDataSize,
                                      outData);
    if (IsDevice(inObjectID)) return Device_GetPropertyData(inObjectID, inAddress, inDataSize, outDataSize, outData);
    if (IsStream(inObjectID)) return Stream_GetPropertyData(inObjectID, inAddress, inDataSize, outDataSize, outData);
    return kAudioHardwareBadObjectError;
}

static OSStatus M8_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                   pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                   UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 inDataSize,
                                   const void *inData) {
    (void)inClientProcessID; (void)inQualifierDataSize; (void)inQualifierData;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inAddress == NULL || inData == NULL) return kAudioHardwareIllegalOperationError;

    if (inObjectID == kObjectID_PlugIn) {
        return PlugIn_HasProperty(inAddress) ? kAudioHardwareUnsupportedOperationError
                                             : kAudioHardwareUnknownPropertyError;
    }
    if (IsDevice(inObjectID)) {
        if (!Device_HasProperty(inObjectID, inAddress)) return kAudioHardwareUnknownPropertyError;
        if (inAddress->mSelector == kAudioDevicePropertyNominalSampleRate) {
            if (inDataSize != sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
            return RequestRate(*(const Float64 *)inData);
        }
        return kAudioHardwareUnsupportedOperationError;
    }
    if (IsStream(inObjectID)) {
        if (!Stream_HasProperty(inAddress)) return kAudioHardwareUnknownPropertyError;
        switch (inAddress->mSelector) {
        case kAudioStreamPropertyIsActive: {
            if (inDataSize != sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
            bool active = *(const UInt32 *)inData != 0;
            bool changed;
            pthread_mutex_lock(&gStateMutex);
            bool *slot = inObjectID == kObjectID_MicStream ? &gMicStreamActive : &gBridgeStreamActive;
            changed = *slot != active;
            *slot = active;
            pthread_mutex_unlock(&gStateMutex);
            if (changed && gHost != NULL) {
                AudioObjectPropertyAddress addr = {kAudioStreamPropertyIsActive, kAudioObjectPropertyScopeGlobal,
                                                   kAudioObjectPropertyElementMain};
                gHost->PropertiesChanged(gHost, inObjectID, 1, &addr);
            }
            return kAudioHardwareNoError;
        }
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat:
            if (inDataSize != sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
        {
            const AudioStreamBasicDescription *f = (const AudioStreamBasicDescription *)inData;
            if (!FormatIsSupported(f)) return kAudioDeviceUnsupportedFormatError;
            return RequestRate(f->mSampleRate);
        }
        default:
            return kAudioHardwareUnsupportedOperationError;
        }
    }
    return kAudioHardwareBadObjectError;
}

// MARK: - IO

static OSStatus M8_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (!IsDevice(inDeviceObjectID)) return kAudioHardwareBadObjectError;
    bool notify = false;
    pthread_mutex_lock(&gStateMutex);
    UInt32 *refs = DeviceIsInput(inDeviceObjectID) ? &gMicIORefs : &gBridgeIORefs;
    if (*refs == UINT32_MAX) {
        pthread_mutex_unlock(&gStateMutex);
        return kAudioHardwareIllegalOperationError;
    }
    if (gBridgeIORefs == 0 && gMicIORefs == 0) {
        // First device to start on either side sets the shared anchor.
        m8ring_reset(&gRing);
        atomic_store(&gAnchorHostTime, mach_absolute_time());
    }
    if (*refs == 0) {
        atomic_store(DeviceIsInput(inDeviceObjectID) ? &gMicRunning : &gBridgeRunning, true);
        notify = true;
    }
    *refs += 1;
    pthread_mutex_unlock(&gStateMutex);
    if (notify && gHost != NULL) {
        AudioObjectPropertyAddress addr = {kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal,
                                           kAudioObjectPropertyElementMain};
        gHost->PropertiesChanged(gHost, inDeviceObjectID, 1, &addr);
    }
    return kAudioHardwareNoError;
}

static OSStatus M8_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (!IsDevice(inDeviceObjectID)) return kAudioHardwareBadObjectError;
    bool notify = false;
    pthread_mutex_lock(&gStateMutex);
    bool input = DeviceIsInput(inDeviceObjectID);
    UInt32 *refs = input ? &gMicIORefs : &gBridgeIORefs;
    if (*refs == 0) {
        pthread_mutex_unlock(&gStateMutex);
        return kAudioHardwareIllegalOperationError;
    }
    *refs -= 1;
    if (*refs == 0) {
        atomic_store(input ? &gMicRunning : &gBridgeRunning, false);
        // Writer gone: the mic must hear silence, not the last ring contents.
        if (!input) m8ring_reset(&gRing);
        notify = true;
    }
    pthread_mutex_unlock(&gStateMutex);
    if (notify && gHost != NULL) {
        AudioObjectPropertyAddress addr = {kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal,
                                           kAudioObjectPropertyElementMain};
        gHost->PropertiesChanged(gHost, inDeviceObjectID, 1, &addr);
    }
    return kAudioHardwareNoError;
}

// Both devices compute their timestamps from the same anchor with no
// per-device state, so for any host time they report the same sample time.
static OSStatus M8_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                    UInt32 inClientID, Float64 *outSampleTime, UInt64 *outHostTime, UInt64 *outSeed) {
    (void)inClientID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (!IsDevice(inDeviceObjectID)) return kAudioHardwareBadObjectError;
    UInt64 anchor = atomic_load_explicit(&gAnchorHostTime, memory_order_acquire);
    UInt64 now = mach_absolute_time();
    Float64 ticksPerPeriod = atomic_load(&gHostTicksPerFrame) * (Float64)kZeroTimeStampPeriod;
    UInt64 periods = 0;
    if (now > anchor && ticksPerPeriod > 0.0) periods = (UInt64)((Float64)(now - anchor) / ticksPerPeriod);
    *outSampleTime = (Float64)periods * (Float64)kZeroTimeStampPeriod;
    *outHostTime = anchor + (UInt64)((Float64)periods * ticksPerPeriod);
    *outSeed = 1;
    return kAudioHardwareNoError;
}

static OSStatus M8_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                     UInt32 inClientID, UInt32 inOperationID, Boolean *outWillDo,
                                     Boolean *outWillDoInPlace) {
    (void)inClientID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (!IsDevice(inDeviceObjectID)) return kAudioHardwareBadObjectError;
    bool willDo = false;
    if (inOperationID == kAudioServerPlugInIOOperationReadInput) willDo = DeviceIsInput(inDeviceObjectID);
    else if (inOperationID == kAudioServerPlugInIOOperationWriteMix) willDo = !DeviceIsInput(inDeviceObjectID);
    if (outWillDo) *outWillDo = willDo;
    if (outWillDoInPlace) *outWillDoInPlace = true;
    return kAudioHardwareNoError;
}

static OSStatus M8_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                    UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                    const AudioServerPlugInIOCycleInfo *inIOCycleInfo) {
    (void)inClientID; (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (!IsDevice(inDeviceObjectID)) return kAudioHardwareBadObjectError;
    return kAudioHardwareNoError;
}

static OSStatus M8_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                 AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID,
                                 UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo *inIOCycleInfo,
                                 void *ioMainBuffer, void *ioSecondaryBuffer) {
    (void)inClientID; (void)ioSecondaryBuffer;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (!IsDevice(inDeviceObjectID) || !IsStream(inStreamObjectID)) return kAudioHardwareBadObjectError;
    if (ioMainBuffer == NULL || inIOCycleInfo == NULL) return kAudioHardwareNoError;

    if (inOperationID == kAudioServerPlugInIOOperationReadInput && inStreamObjectID == kObjectID_MicStream) {
        int64_t t = (int64_t)inIOCycleInfo->mInputTime.mSampleTime;
        m8ring_read(&gRing, t, (float *)ioMainBuffer, inIOBufferFrameSize);
    } else if (inOperationID == kAudioServerPlugInIOOperationWriteMix &&
               inStreamObjectID == kObjectID_BridgeStream) {
        int64_t t = (int64_t)inIOCycleInfo->mOutputTime.mSampleTime;
        m8ring_write(&gRing, t, (const float *)ioMainBuffer, inIOBufferFrameSize);
    }
    return kAudioHardwareNoError;
}

static OSStatus M8_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                  UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                  const AudioServerPlugInIOCycleInfo *inIOCycleInfo) {
    (void)inClientID; (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (!IsDevice(inDeviceObjectID)) return kAudioHardwareBadObjectError;
    return kAudioHardwareNoError;
}

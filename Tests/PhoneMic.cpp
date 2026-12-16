// Run the built plugin through its HAL interface in a disposable process.
// No system driver installation, recording device or default change.
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <array>
#include <cassert>
#include <cstdio>
#include <algorithm>
#include <dlfcn.h>
#include <unistd.h>

int main(int argc, char** argv) {
    assert(argc == 2);
    auto* handle = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!handle) { fprintf(stderr, "%s\n", dlerror()); return 1; }
    auto factory = reinterpret_cast<void*(*)(CFAllocatorRef,CFUUIDRef)>(
        dlsym(handle, "AirControlMicFactory"));
    assert(factory && !factory(nullptr, nullptr));
    auto driver = static_cast<AudioServerPlugInDriverRef>(factory(nullptr, kAudioServerPlugInTypeUUID));
    assert(driver && *driver);
    auto& hal = **driver;
    AudioServerPlugInHostInterface host{};
    assert(hal.Initialize(driver, &host) == noErr);
    auto get = [&](AudioObjectID object, AudioObjectPropertySelector selector,
                   auto& value, AudioObjectPropertyScope scope = kAudioObjectPropertyScopeGlobal) {
        AudioObjectPropertyAddress addr{selector, scope, 0};
        UInt32 size = 0;
        assert(hal.GetPropertyData(driver, object, getpid(), &addr, 0, nullptr, sizeof(value), &size, &value) == noErr);
        assert(size == sizeof(value));
    };
    AudioObjectID device = 0, stream = 0;
    get(kAudioObjectPlugInObject, kAudioPlugInPropertyDeviceList, device);
    get(device, kAudioDevicePropertyStreams, stream, kAudioObjectPropertyScopeInput);
    UInt32 eligible = 0;
    get(device, kAudioDevicePropertyDeviceCanBeDefaultDevice, eligible, kAudioObjectPropertyScopeInput);
    assert(eligible == 1);
    AudioStreamBasicDescription format{};
    get(stream, kAudioStreamPropertyPhysicalFormat, format);
    assert(format.mChannelsPerFrame == 1 && format.mBytesPerFrame == 2 && format.mSampleRate == 24000);
    AudioServerPlugInCustomPropertyInfo info{};
    get(device, kAudioObjectPropertyCustomPropertyInfoList, info);
    assert(info.mSelector == 'acv1');
    assert(info.mPropertyDataType == kAudioServerPlugInCustomPropertyDataTypeCFPropertyList);
    AudioObjectPropertyAddress address{'acv1', kAudioObjectPropertyScopeGlobal, 0};
    Boolean writable = false;
    assert(hal.IsPropertySettable(driver, device, getpid(), &address, &writable) == noErr && writable);
    auto push = [&](size_t n) {
        std::array<int16_t, 240> samples{};
        for (size_t i = 0; i < samples.size(); ++i) samples[i] = int(i) - 120;
        auto data = CFDataCreate(nullptr, reinterpret_cast<const UInt8*>(samples.data()), n);
        assert(hal.SetPropertyData(driver, device, getpid(), &address, 0, nullptr, sizeof(data), &data) == noErr);
        CFRelease(data);
    };
    auto read = [&] {
        std::array<int16_t, 128> output;
        output.fill(42);
        AudioServerPlugInIOCycleInfo cycle{};
        assert(hal.DoIOOperation(driver, device, stream, 1, kAudioServerPlugInIOOperationReadInput,
            UInt32(output.size()), &cycle, output.data(), nullptr) == noErr);
        return output;
    };
    std::array<int16_t, 128> silence{};
    assert(read() == silence);
    push(2);
    assert(read() == silence);
    push(480);
    const auto first = read(), last = read();
    for (int i = 0; i < 128; i++) {
        assert(first[i] == i - 120);
        assert(last[i] == (i < 112 ? i + 8 : 0));
    }
    push(480);
    push(0);
    assert(read() == silence);
    push(480);
    usleep(105000);
    assert(read() == silence);
    puts("PASS · driver factory, default mic eligibility, PCM transfer, silence, flush and stale packet loss");
}

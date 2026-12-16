// The HAL device has only one input. Its only source is a 10 ms PCM packet
// delivered over Core Audio's property API. No sockets, files or hardware IO.
#include <aspl/Driver.hpp>
#include <atomic>
#include <array>
#include <chrono>
#include <mutex>
#include <algorithm>

namespace {
using Clock = std::chrono::steady_clock;
using Sample = int16_t;
constexpr size_t Frames = 240; // Mono PCM16 at 24 kHz, matching VoicePCM.
constexpr AudioObjectPropertySelector Feed = 'acv1';

class Input final : public aspl::IORequestHandler, public aspl::ControlRequestHandler {
    // One serialized producer (property writes), one real-time HAL reader.
    // Never wait on a producer or allocate inside the audio callback.
    struct Packet {
        std::array<Sample, Frames> data{};
        Clock::time_point arrival{};
    };
    std::array<Packet, 8> queue{};
    std::atomic<uint64_t> head{0}, tail{0}, flushTo{0};
    std::mutex writers;
    size_t offset = 0; // reader only
public:
    CFPropertyListRef status() const {
        // Never expose recorded audio via GetPropertyData.
        return CFRetain(kCFBooleanTrue);
    }
    void enqueue(CFPropertyListRef value) {
        if (!value || CFGetTypeID(value) != CFDataGetTypeID()) return;
        auto bytes = static_cast<CFDataRef>(value);
        std::lock_guard<std::mutex> guard(writers);
        const auto w = head.load(std::memory_order_relaxed);
        if (!CFDataGetLength(bytes)) {
            flushTo.store(w, std::memory_order_release);
            return;
        }
        if (CFDataGetLength(bytes) != Frames * sizeof(Sample) ||
            w - tail.load(std::memory_order_acquire) >= queue.size()) return;
        auto& packet = queue[w % queue.size()];
        std::memcpy(packet.data.data(), CFDataGetBytePtr(bytes), sizeof(packet.data));
        packet.arrival = Clock::now();
        head.store(w + 1, std::memory_order_release);
    }
    void OnStopIO() override {
        flushTo.store(head.load(std::memory_order_acquire), std::memory_order_release);
    }
    void OnReadClientInput(const std::shared_ptr<aspl::Client>&,
        const std::shared_ptr<aspl::Stream>&, Float64, Float64,
        void* bytes, UInt32 byteCount) override {
        auto* out = static_cast<Sample*>(bytes);
        std::memset(bytes, 0, byteCount);
        auto left = byteCount / sizeof(Sample);
        auto r = tail.load(std::memory_order_relaxed);
        const auto discard = flushTo.load(std::memory_order_acquire);
        if (r < discard) { r = discard; offset = 0; }
        const auto w = head.load(std::memory_order_acquire);
        const auto now = Clock::now();
        while (left && r < w) {
            const auto& packet = queue[r % queue.size()];
            if (now - packet.arrival > std::chrono::milliseconds(85)) {
                ++r;
                offset = 0;
                continue;
            }
            const auto count = std::min(left, Frames - offset);
            std::copy_n(packet.data.data() + offset, count, out);
            out += count;
            offset += count;
            left -= count;
            if (offset == Frames) { ++r; offset = 0; }
        }
        tail.store(r, std::memory_order_release);
    }
};

std::shared_ptr<aspl::Driver> makeDriver() {
    auto context = std::make_shared<aspl::Context>(
        std::make_shared<aspl::Tracer>(aspl::Tracer::Mode::Noop));
    aspl::DeviceParameters parameters;
    parameters.Name = "AirControl Skydive Mic";
    parameters.Manufacturer = "AirControl";
    parameters.DeviceUID = "app.aircontrol.skydive.input.v1";
    parameters.ModelUID = "app.aircontrol.skydive.input";
    parameters.SampleRate = 24000;
    parameters.ChannelCount = 1;
    parameters.ZeroTimeStampPeriod = 240;
    parameters.CanBeDefaultForSystemSounds = false;
    auto device = std::make_shared<aspl::Device>(context, parameters);
    auto mic = std::make_shared<Input>();
    device->RegisterCustomProperty(Feed, *mic, &Input::status, &Input::enqueue);
    device->SetControlHandler(mic);
    device->SetIOHandler(mic);
    device->AddStreamAsync(aspl::Direction::Input);
    auto plugin = std::make_shared<aspl::Plugin>(context);
    plugin->AddDevice(device);
    return std::make_shared<aspl::Driver>(context, plugin);
}
} // namespace

extern "C" __attribute__((visibility("default"))) void* AirControlMicFactory(CFAllocatorRef, CFUUIDRef type) {
    if (!type || !CFEqual(type, kAudioServerPlugInTypeUUID)) return nullptr;
    static const auto driver = makeDriver();
    return driver->GetReference();
}

#include "DictationAudio.h"
#include "whisper.h"
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <deque>
#include <iostream>
#include <mutex>
#include <thread>

using Clock = std::chrono::steady_clock;
static std::mutex outputMutex;
static std::string quoted(const std::string& text) {
    std::string result = "\"";
    for (unsigned char c : text) {
        if (c == '"' || c == '\\') { result += '\\'; result += c; }
        else if (c < 32) {
            const char *hex = "0123456789abcdef";
            result += "\\u00"; result += hex[c >> 4]; result += hex[c & 15];
        } else result += c;
    }
    return result + '"';
}
static void emit(const std::string& json) {
    std::lock_guard<std::mutex> lock(outputMutex);
    std::cout << json << std::endl;
}
static void fail(const std::string& message) { emit("{\"type\":\"error\",\"message\":" + quoted(message) + "}"); }
static bool readExact(char *data, size_t count) {
    std::cin.read(data, count);
    return size_t(std::cin.gcount()) == count;
}

int main(int argc, char **argv) {
    if (argc != 2) { fail("Expected a Whisper Base model path."); return 2; }
    auto contextParams = whisper_context_default_params();
    contextParams.use_gpu = false;
    auto *context = whisper_init_from_file_with_params(argv[1], contextParams);
    if (!context) { fail("Could not load the local Whisper Base model."); return 2; }
    struct Job { std::vector<float> audio; Clock::time_point queued; };
    std::mutex mutex;
    std::condition_variable condition;
    std::deque<Job> jobs;
    size_t queuedSamples = 0;
    bool done = false, failed = false, warned = false;
    DictationAudio audio;
    audio.onPhrase = [&](std::vector<float> samples) {
        std::unique_lock<std::mutex> lock(mutex);
        if (!warned && queuedSamples >= 16 * DictationAudio::rate) {
            warned = true;
            emit("{\"type\":\"overload\",\"message\":\"Whisper is falling behind. The microphone stopped while captured speech finishes.\"}");
        }
        condition.wait(lock, [&] { return queuedSamples < 24 * DictationAudio::rate || failed; });
        if (failed) return;
        queuedSamples += samples.size();
        jobs.push_back({std::move(samples), Clock::now()});
        condition.notify_all();
    };
    std::thread inference([&] {
        for (;;) {
            Job job;
            {
                std::unique_lock<std::mutex> lock(mutex);
                condition.wait(lock, [&] { return done || failed || !jobs.empty(); });
                if (failed || (done && jobs.empty())) break;
                job = std::move(jobs.front()); jobs.pop_front();
                queuedSamples -= job.audio.size(); condition.notify_all();
            }
            const double audioMS = 1000.0 * job.audio.size() / DictationAudio::rate;
            // Very short replies still need enough input for Whisper's frontend.
            job.audio.resize(std::max(job.audio.size(), size_t(DictationAudio::rate)), 0);
            auto params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
            params.n_threads = 1; params.greedy.best_of = 1;
            params.language = "en"; params.translate = false;
            params.no_context = true; params.no_timestamps = true; params.single_segment = true;
            params.print_special = params.print_progress = params.print_realtime = params.print_timestamps = false;
            params.suppress_nst = true; params.temperature = 0; params.temperature_inc = 0;
            // The phrase is at most eight seconds. Avoid encoding thirty seconds
            // of padding every time; retain at least two seconds of spare context.
            if (!std::getenv("NOTETAKER_DICTATION_FULL_CONTEXT")) {
                int needed = int(job.audio.size() / 320) + 100;
                params.audio_ctx = std::min(whisper_n_audio_ctx(context), std::max(256, ((needed + 127) / 128) * 128));
            }
            const auto started = Clock::now();
            if (whisper_full(context, params, job.audio.data(), int(job.audio.size())) != 0) {
                { std::lock_guard<std::mutex> lock(mutex); failed = true; }
                fail("Whisper could not transcribe the microphone audio."); condition.notify_all(); break;
            }
            std::string text;
            for (int i = 0; i < whisper_full_n_segments(context); ++i) text += whisper_full_get_segment_text(context, i);
            auto milliseconds = [](auto duration) { return std::chrono::duration_cast<std::chrono::milliseconds>(duration).count(); };
            emit("{\"type\":\"result\",\"text\":" + quoted(text) + ",\"audio_ms\":" + std::to_string(audioMS) +
                 ",\"inference_ms\":" + std::to_string(milliseconds(Clock::now() - started)) +
                 ",\"delivery_ms\":" + std::to_string(milliseconds(Clock::now() - job.queued)) + "}");
        }
    });
    emit("{\"type\":\"ready\"}");
    for (;;) {
        uint32_t count = 0;
        if (!readExact(reinterpret_cast<char *>(&count), sizeof(count))) {
            if (!std::cin.eof()) fail("Incomplete dictation audio packet.");
            break;
        }
        if (count == 0) break;
        if (count > 4096) { fail("Invalid dictation audio packet size."); break; }
        std::vector<float> samples(count);
        if (!readExact(reinterpret_cast<char *>(samples.data()), count * sizeof(float))) { fail("Incomplete dictation audio packet."); break; }
        if (!std::all_of(samples.begin(), samples.end(), [](float value) { return std::isfinite(value) && std::abs(value) <= 16; })) {
            fail("Invalid microphone samples."); break;
        }
        audio.append(samples.data(), samples.size());
        { std::lock_guard<std::mutex> lock(mutex); if (failed) break; }
    }
    audio.finish();
    { std::lock_guard<std::mutex> lock(mutex); done = true; }
    condition.notify_all(); inference.join();
    whisper_free(context);
    emit("{\"type\":\"done\"}");
    return failed ? 1 : 0;
}

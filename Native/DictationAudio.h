#pragma once
#include <algorithm>
#include <cmath>
#include <functional>
#include <vector>

// All durations are bounded sample counts at 16 kHz. The same path accepts live
// microphone packets and file fixtures; packet boundaries do not split words.
class DictationAudio {
public:
    static constexpr int rate = 16000;
    static constexpr int frame = 320;
    static constexpr int maxPhrase = 8 * rate;
    std::function<void(std::vector<float>)> onPhrase;

    void append(const float *samples, size_t count) {
        for (size_t i = 0; i < count; ++i) {
            pending.push_back(samples[i]);
            if (pending.size() == frame) { consume(pending); pending.clear(); }
        }
    }
    void finish() {
        if (!pending.empty()) { consume(pending); pending.clear(); }
        flush();
    }
private:
    std::vector<float> pending, preRoll, phrase;
    int quiet = 0, voiced = 0;
    void consume(const std::vector<float>& samples) {
        double power = 0;
        for (float value : samples) power += value * value;
        const bool speech = std::sqrt(power / samples.size()) >= 0.004;
        if (phrase.empty() && !speech) {
            preRoll.insert(preRoll.end(), samples.begin(), samples.end());
            if (preRoll.size() > rate / 5) preRoll.erase(preRoll.begin(), preRoll.end() - rate / 5);
            return;
        }
        if (phrase.empty()) { phrase = std::move(preRoll); preRoll.clear(); }
        phrase.insert(phrase.end(), samples.begin(), samples.end());
        if (speech) { voiced += samples.size(); quiet = 0; }
        else quiet += samples.size();
        // Prefer a natural pause; after five seconds even a 160 ms gap is useful.
        if (quiet >= rate * 0.6 || (phrase.size() >= 5 * rate && quiet >= rate * 0.16) || phrase.size() >= maxPhrase) flush();
    }
    void flush() {
        if (voiced >= rate * 0.10) {
            // Keep 100 ms of trailing quiet, not the entire pause that triggered delivery.
            const size_t trim = std::min(phrase.size(), size_t(std::max(0, quiet - rate / 10)));
            phrase.resize(phrase.size() - trim);
            if (onPhrase) onPhrase(std::move(phrase));
        }
        phrase.clear(); preRoll.clear(); quiet = voiced = 0;
    }
};

#include "../Native/DictationAudio.h"
#include <cassert>
#include <iostream>

int main() {
    DictationAudio audio;
    std::vector<std::vector<float>> phrases;
    audio.onPhrase = [&](std::vector<float> samples) { phrases.push_back(std::move(samples)); };
    std::vector<float> silence(32000, 0);
    audio.append(silence.data(), silence.size()); audio.finish();
    assert(phrases.empty());
    // Packet splits are deliberately not aligned to 20 ms analysis frames.
    std::vector<float> speech(16000, 0.05);
    audio.append(speech.data(), 97); audio.append(speech.data() + 97, speech.size() - 97);
    audio.append(silence.data(), 9600);
    assert(phrases.size() == 1 && phrases[0].size() >= 16000 && phrases[0].size() <= 21000);
    // Stop must flush a short reply even with no following pause.
    audio.append(speech.data(), 1920); audio.finish();
    assert(phrases.size() == 2 && phrases[1].size() >= 1920);
    // Long speech is bounded, and no samples vanish at forced boundaries.
    phrases.clear(); std::vector<float> longSpeech(160000, 0.03);
    audio.append(longSpeech.data(), longSpeech.size()); audio.finish();
    size_t count = 0;
    for (const auto& phrase : phrases) { assert(phrase.size() <= DictationAudio::maxPhrase); count += phrase.size(); }
    assert(phrases.size() == 2 && count == longSpeech.size());
    std::cout << "PASS: dictation pause detection, silence, packet boundaries, short replies, Stop flush, bounded continuous speech\n";
}

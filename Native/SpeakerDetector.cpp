// Small local process around sherpa-onnx's C API. Input is a bounded 16 kHz
// mono WAV section; JSON contains local turns and session-local voice vectors.
#include "sherpa-onnx/c-api/c-api.h"
#include <algorithm>
#include <cmath>
#include <fstream>
#include <iostream>
#include <map>
#include <vector>

int main(int argc, char **argv) {
    if (argc != 6) {
        std::cerr << "Usage: speaker-detector segmentation.onnx embedding.onnx audio.wav speakers output.json\n";
        return 2;
    }
    const auto *wave = SherpaOnnxReadWave(argv[3]);
    if (!wave || wave->sample_rate != 16000 || wave->num_samples > 16000 * 125) {
        std::cerr << "Expected at most 125 seconds of 16 kHz mono WAV audio\n";
        if (wave) SherpaOnnxFreeWave(wave);
        return 3;
    }
    SherpaOnnxOfflineSpeakerDiarizationConfig config{};
    config.segmentation.pyannote.model = argv[1];
    config.segmentation.pyannote.window_shift_ratio = 0.2f;
    config.segmentation.num_threads = 1;
    config.segmentation.provider = "cpu";
    config.embedding.model = argv[2];
    config.embedding.num_threads = 1;
    config.embedding.provider = "cpu";
    try { config.clustering.num_clusters = std::stoi(argv[4]); }
    catch (...) { SherpaOnnxFreeWave(wave); return 2; }
    config.clustering.threshold = 0.5f;
    config.min_duration_on = 0.3f;
    config.min_duration_off = 0.3f;
    const auto *detector = SherpaOnnxCreateOfflineSpeakerDiarization(&config);
    if (!detector) { SherpaOnnxFreeWave(wave); return 4; }
    const auto *result = SherpaOnnxOfflineSpeakerDiarizationProcess(detector, wave->samples, wave->num_samples);
    if (!result) { SherpaOnnxDestroyOfflineSpeakerDiarization(detector); SherpaOnnxFreeWave(wave); return 5; }
    int count = SherpaOnnxOfflineSpeakerDiarizationResultGetNumSegments(result);
    const auto *turns = SherpaOnnxOfflineSpeakerDiarizationResultSortByStartTime(result);

    // Aggregate up to six seconds per detected voice for matching across sections.
    // These embeddings stay in this process/result, never saved as a voice identity database.
    std::map<int, std::vector<float>> samples;
    for (int i = 0; i < count; ++i) {
        auto &voice = samples[turns[i].speaker];
        int begin = std::clamp(int(turns[i].start * 16000), 0, wave->num_samples);
        int end = std::clamp(int(turns[i].end * 16000), begin, wave->num_samples);
        int take = std::min(end - begin, std::max(0, 96000 - int(voice.size())));
        voice.insert(voice.end(), wave->samples + begin, wave->samples + begin + take);
    }
    const auto *extractor = SherpaOnnxCreateSpeakerEmbeddingExtractor(&config.embedding);
    if (!extractor) {
        SherpaOnnxOfflineSpeakerDiarizationDestroySegment(turns);
        SherpaOnnxOfflineSpeakerDiarizationDestroyResult(result);
        SherpaOnnxDestroyOfflineSpeakerDiarization(detector);
        SherpaOnnxFreeWave(wave);
        return 6;
    }
    std::ofstream output(argv[5]);
    output << "{\"turns\":[";
    for (int i = 0; i < count; ++i) {
        if (i) output << ',';
        output << "{\"start\":" << turns[i].start << ",\"end\":" << turns[i].end << ",\"speaker\":" << turns[i].speaker << '}';
    }
    output << "],\"voices\":[";
    bool first = true;
    for (const auto &[speaker, audio] : samples) {
        const auto *stream = SherpaOnnxSpeakerEmbeddingExtractorCreateStream(extractor);
        SherpaOnnxOnlineStreamAcceptWaveform(stream, 16000, audio.data(), int(audio.size()));
        SherpaOnnxOnlineStreamInputFinished(stream);
        const float *embedding = nullptr;
        if (SherpaOnnxSpeakerEmbeddingExtractorIsReady(extractor, stream))
            embedding = SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(extractor, stream);
        if (!first) output << ',';
        first = false;
        output << "{\"speaker\":" << speaker << ",\"embedding\":[";
        if (embedding) {
            int dimension = SherpaOnnxSpeakerEmbeddingExtractorDim(extractor);
            for (int j = 0; j < dimension; ++j) {
                if (j) output << ',';
                output << (std::isfinite(embedding[j]) ? embedding[j] : 0);
            }
            SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(embedding);
        }
        output << "]}";
        SherpaOnnxDestroyOnlineStream(stream);
    }
    output << "]}";
    bool success = output.good();
    SherpaOnnxDestroySpeakerEmbeddingExtractor(extractor);
    SherpaOnnxOfflineSpeakerDiarizationDestroySegment(turns);
    SherpaOnnxOfflineSpeakerDiarizationDestroyResult(result);
    SherpaOnnxDestroyOfflineSpeakerDiarization(detector);
    SherpaOnnxFreeWave(wave);
    return success ? 0 : 7;
}

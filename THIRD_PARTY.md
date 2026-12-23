# Third-party notices

The [MIT license](LICENSE) covers original NoteTakerAI code and assets. Each upstream component retains its own license. Open the application bundle’s Contents/Resources folder for the following notices. The Mac app includes the listed models so it can transcribe without a network connection.

| Component | Use | License and bundled notice |
| --- | --- | --- |
| [Whisper](https://github.com/openai/whisper) from OpenAI, [base.en Q5_1](https://huggingface.co/ggerganov/whisper.cpp) | English transcription, quantized by the upstream provider | MIT · Whisper-LICENSE.txt |
| [whisper.cpp v1.9.5](https://github.com/ggml-org/whisper.cpp/tree/v1.9.5) | Transcription and dictation engine | MIT · whisper.cpp-LICENSE.txt |
| [sherpa-onnx v2.0.1](https://github.com/k2-fsa/sherpa-onnx/tree/v2.0.1) | Speaker analysis | Apache-2.0 · sherpa-LICENSE.txt |
| [ONNX Runtime](https://github.com/microsoft/onnxruntime) | Model inference | MIT · ONNX-RUNTIME-LICENSE.txt |
| [pyannote segmentation 3.0](https://huggingface.co/pyannote/segmentation-3.0) from CNRS | Speaker segmentation, upstream INT8 conversion | MIT · pyannote-LICENSE.txt |
| [WeSpeaker VoxCeleb ResNet34-LM](https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34-LM) by the WeSpeaker team | Speaker embeddings, [ONNX conversion distributed by sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-recongition-models), shipped without further changes | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) · WESPEAKER-MODEL-CARD.md and WESPEAKER-LICENSE.txt |
| [Qwen2.5-0.5B-Instruct Q4_K_M](https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF) | Optional grammar pass | Apache-2.0 · QWEN-LICENSE.txt |
| [llama.cpp b4514](https://github.com/ggml-org/llama.cpp/tree/b4514) | Grammar model inference | MIT · llama.cpp-LICENSE.txt |

Apple system frameworks and the Apple Intelligence model are supplied by the OS. No Apple Intelligence weights are bundled. See the pinned revisions and asset checksums in the [build scripts](scripts).

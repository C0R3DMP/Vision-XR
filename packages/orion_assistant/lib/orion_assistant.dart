/// The Orion Assistant: a language model's tool loop over the headset's
/// windows, with voice in and out. The model is the provider the wearer
/// chose: Claude, OpenAI, Gemini or any OpenAI-compatible service.
library;

export 'src/api/anthropic_client.dart';
export 'src/api/gemini_client.dart';
export 'src/api/llm_client.dart';
export 'src/api/openai_client.dart';
export 'src/api/openai_responses_client.dart';
export 'src/api/provider_catalog.dart';
export 'src/fast/fast_lines.dart';
export 'src/fast/intent_router.dart';
export 'src/fake/fake_pcm_sink.dart';
export 'src/fake/fake_speech.dart';
export 'src/fake/fake_window_manager.dart';
export 'src/loop/turn_timing.dart';
export 'src/loop/orion_assistant.dart';
export 'src/memory/memory_store.dart';
export 'src/memory/sqlite_memory_store.dart';
export 'src/ports/audio_port.dart';
export 'src/ports/speech_port.dart';
export 'src/ports/window_port.dart';
export 'src/prompt/system_prompt.dart';
export 'src/tools/extra_tools.dart';
export 'src/tools/tool_schemas.dart';
export 'src/ui/assistant_panel.dart';
export 'src/voice/android_speech.dart';
export 'src/voice/fish_asr.dart';
export 'src/voice/fish_account.dart';
export 'src/voice/fish_voice.dart';
export 'src/voice/wav.dart';

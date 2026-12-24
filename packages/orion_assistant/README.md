# orion_assistant

The voice assistant of Orion Vision OS. You say "Orion" or press the volume key, your speech becomes text, a language
model decides what to do with the open windows, and the reply is spoken.

The package knows nothing about the headset. The app gives it the windows, the speech to text and the speaker through
the ports in `lib/src/ports/`.

## Keys

Both keys are optional and live in the phone's Keystore, never in a file or a log.

- **Language model:** Claude, ChatGPT, Gemini, OpenRouter, Groq, DeepSeek, xAI, Mistral, or any server that speaks the
  OpenAI API over https. Without a key the panel shows "No API key yet" and the rest of the app keeps working.
- **Fish Audio:** speech to text and Orion's voice. Without it, or when a request fails, the phone's own speech
  recognition and voice are used.

## Layout

| Path | What |
| --- | --- |
| `lib/src/api/` | One streaming client per provider API (Anthropic Messages, OpenAI Responses and Chat Completions, Gemini) and the provider list |
| `lib/src/loop/orion_assistant.dart` | The tool loop, voice in and out, the phases the UI shows |
| `lib/src/fast/` | Simple commands ("open YouTube", "close everything") answered on the phone with no model call |
| `lib/src/tools/tool_schemas.dart` | The tools: open, close, focus, move and resize a window, tap, drag, scroll, type, look, remember, search |
| `lib/src/prompt/system_prompt.dart` | Orion's instructions and safety rules |
| `lib/src/voice/` | Fish Audio speech to text and voice, the Android fallbacks, WAV helpers |
| `lib/src/memory/` | Notes in sqlite |
| `lib/src/ui/assistant_panel.dart` | The glass panel |
| `lib/src/fake/` | A fake window manager and speech for the tests |

## Tests

`flutter test` runs everything against local stand-ins for each provider. The tests that call the real services
(`real_calls_test.dart`, `fish_smoke_test.dart`, `live_endpoints_test.dart`) are skipped unless their keys are set in
the environment.

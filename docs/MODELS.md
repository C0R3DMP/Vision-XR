# The models

Each model in Orion Vision OS has one small job. Some are ready-made, some I trained myself. All numbers on this page
are measured on data the models never saw in training.

| Job | Model | In the app today |
|---|---|---|
| Wake word "Orion" | my own model | yes |
| Hand points | Google MediaPipe Hand Landmarker | yes |
| Hand points, next version | my own model | no, in training |
| Pinch | a rule on the hand points; my own model in training | the rule |
| Speech to text and voice | Fish Audio, or the phone's own when there is no key | yes, the key is optional |
| Assistant | the language model you choose | yes, the key is optional |

## Wake word: "Orion"

There is no ready-made model that knows this word, so I trained one from zero.

**What it is**

- A small 1D ResNet in the microWakeWord style. The shipped model is two training runs working together, one 64
  channels wide and one 96 channels wide, averaged inside one ONNX file of 11.6 MB.
- It hears a window of 1.5 seconds of sound at 16 kHz, turned into 40 frequency bands.
- It runs on the phone with ONNX Runtime on one CPU thread and gives a score every 80 milliseconds. It fires when the
  median of the last three scores passes the threshold.

**The data**

The positive clips are generated speech. I used the Fish Audio API to say "Orion" in thousands of voices:

- 127,815 generated clips from 4,129 voices in 12 languages. Arabic 39.6 %, English 22.8 %, French 9.0 %, then
  Turkish, Persian, Spanish, Urdu, Hindi, German, Russian, Indonesian and Malay.
- Arabic in four dialect groups: Levantine, Gulf, Egyptian and Maghrebi.
- Three ways of saying it: the name alone, the name after a lead word ("Hey Orion"), and the name inside a sentence.
- Different styles: calling across the room, whispering, fast, sleepy.
- Every clip was listened to by Whisper. A clip where the word was not heard correctly was generated again.

The model also has to learn what is NOT the word:

- words that sound close to "Orion",
- ordinary words, and the same sentences with another name in place of "Orion",
- 82 hours of real public speech (Common Voice English and Arabic, MASC, LibriSpeech, SADA),
- 21 hours of noise and music (FSD50K, WHAM, ESC-50, MUSAN, DEMAND).

**The result**

The thresholds were set on 150.3 hours of speech the model never trained on. Then I checked them on 41.5 more hours
that were used for nothing else, and on 2,878 clips of the word from 114 voices that are not in the training data.

| Setting | False wakes per hour, checked | Wake words caught |
|---|---|---|
| **Strict (used on the phone)** | **0.22** | **83.1 %** |
| Normal | 0.70 | 88.1 % |
| Sensitive | 1.35 | 90.0 % |

On the strict setting that is about one false wake in four and a half hours of speech around you. English and Arabic
are close: 81.7 % and 84.5 % on the new voices.

How noise changes it (strict setting, the larger test set of 13,076 clips):

| | Caught |
|---|---|
| Quiet room (20 dB above the noise) | 93.4 % |
| Noisy (10 dB) | 87.0 % |
| Very noisy (5 dB) | 78.1 % |
| Noise as loud as the voice (0 dB) | 59.3 % |

My target was 85 % at 0.1 false wakes per hour. The model is close but not there yet.

**How it got here**

The graphs below are from the model before this one, a mix of four runs that caught 82.0 % at 0.1 false wakes per
hour on its own test set. The current model replaced it after more data and two wider runs.

![Wake words caught against false wakes per hour](images/wake_hits_vs_false_wakes.png)

The first model caught 52.8 % with 13.6 false wakes per hour. Two days later the four-run model caught 82.0 % with 0.1
false wakes per hour: 136 times fewer false wakes.

![Every training run at the same false wake rate, and the first model against the final one](images/wake_first_vs_final.png)

![Caught by language, by the way the word is said, and by noise level](images/wake_hits_by_slice.png)

![Training curves of the last run](images/wake_training_curves.png)

![Validation during training](images/wake_validation_curves.png)

## Hands

**In the app today:** Google's MediaPipe Hand Landmarker. It gives 21 points for each hand, and a rule on the distance
between the thumb tip and the index tip decides when you pinch.

**In training:** my own model for the 21 points, built for this one use: hands seen from a camera on your face, often
with the wrist outside the picture. It is a fine-tuned RTMPose-m model.

Measured against MediaPipe (the full model) on public test sets that neither model was trained on (H2O, InterHand,
AssemblyHands and EgoDex, 2,311 hands for each view):

| | MediaPipe full | My model |
|---|---|---|
| Points within 10 % of the hand size (PCK@0.1) | 0.650 | 0.825 |
| Thumb tip and index tip error, as a part of the hand size | 0.097 | 0.058 |
| Same, when the wrist is cut off by the edge of the picture | 0.156 | 0.080 |
| Points within 10 %, wrist cut off | 0.491 | 0.780 |

The fingertip error is 40 % smaller, and 49 % smaller when the wrist is cut off. The fingertips are what a pinch is
made of, so this is the number that matters most here.

![Fingertip error by view](images/hands_tip_error_by_view.png)

![Points within 10 % of the hand size, by view](images/hands_pck_by_view.png)

What is not good yet, and why it is not in the app:

- It is bigger and slower than MediaPipe today: 13.8 million parameters against 2.7 million. Making it lighter than
  Google's model is the goal, not the state today.
- On whole hands, a few points (the wrist and two index finger joints) are worse than MediaPipe.

![Training curves of the hand model](images/hands_training_curves.png)

**Pinch model, in training:** a very small model (43 thousand parameters) that looks at the hand points over time
instead of one frame.

![Pinches caught, by test set](images/pinch_recall_by_slice.png)

![False presses per minute with an open hand](images/pinch_false_presses_by_slice.png)

It catches more pinches than the rule and presses by mistake less often, but it does not reach my targets yet (98 %
of pinches caught, at most 0.1 false presses per minute).

## Voice assistant

Both keys are optional.

- With a [Fish Audio](https://fish.audio/?fpr=ipdev) key, Fish Audio turns your speech into text and Orion answers in
  its Fish Audio voice. Without it, the phone's own speech recognition and voice are used.
- The assistant thinks with a language model you pick: Claude, ChatGPT, Gemini, Groq, DeepSeek, Mistral, xAI,
  OpenRouter, or any server that speaks the OpenAI API. Without a key the headset, the windows and the hands all work,
  and the assistant waits until you add one in Settings.

## Where the models are

- The wake word model ships inside the app (`assets/wake/`) and is attached to the
  [releases](https://github.com/MultiX0/orion-vision-os/releases) with its codec file.
- My hand models will be published when their training is finished. This page will get the links.

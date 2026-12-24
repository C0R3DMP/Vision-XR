"""The training frontend on the laptop: pymicro-features (the C micro frontend microWakeWord uses) and the
quantisation the wake word was trained on, uint8 = clip(rint(feature * 10), 0, 255) (mww_feats_en.py, q8).

python frontend_ref.py <in.wav> <out.features.npy>   writes the reference features of a 16 kHz mono int16 WAV.
Imported by compare_dump.py."""
import sys
import wave

import numpy as np
from pymicro_features import MicroFrontend


def q8(f):
    return np.clip(np.rint(np.asarray(f, dtype=np.float64) * 10), 0, 255).astype(np.uint8)


def features_float(pcm: np.ndarray) -> np.ndarray:
    """(frames, 40) float features of int16 samples, fed in 10 ms chunks advancing by samples_read."""
    b = pcm.astype("<i2").tobytes()
    fe, out, i = MicroFrontend(), [], 0
    while i + 320 <= len(b):
        r = fe.process_samples(b[i:i + 320])
        i += r.samples_read * 2
        if r.features:
            out.append(r.features)
    return np.array(out, dtype=np.float64).reshape(-1, 40)


def features_u8(pcm: np.ndarray) -> np.ndarray:
    return q8(features_float(pcm))


def read_wav(path: str) -> np.ndarray:
    with wave.open(path) as w:
        assert w.getframerate() == 16000 and w.getnchannels() == 1 and w.getsampwidth() == 2, path
        return np.frombuffer(w.readframes(w.getnframes()), dtype="<i2")


if __name__ == "__main__":
    x = features_u8(read_wav(sys.argv[1]))
    np.save(sys.argv[2], x)
    print(sys.argv[2], x.shape, "max", int(x.max()), "mean", round(float(x.mean()), 2), "sum", int(x.astype(np.int64).sum()))

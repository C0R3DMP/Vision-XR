#pragma once

// Shared by the Android image source and its deterministic host regression.
// Frame is a trivial ownership slot with image and fence; transferring it
// clears the source explicitly. Drop must transfer any owned acquire fence.
template <typename Frame, typename Acquire, typename IsReady, typename Drop>
Frame SelectNewestReady(Frame& pending, Acquire acquire, IsReady isReady, Drop drop) {
    Frame ready{};
    auto discard = [&](Frame& slot) {
        if (slot.image) drop(slot);
        slot = Frame{};
    };
    auto promote = [&](Frame& slot) {
        discard(ready);
        ready = slot;
        slot = Frame{};
    };
    auto recoverPending = [&]() {
        if (pending.image && isReady(pending.fence)) promote(pending);
    };

    // Retain a previously queued image if its acquire fence is now ready,
    // even if the producer already queued a newer unfinished frame.
    recoverPending();

    // Reader maxImages is four in production. Bound work even if a producer
    // can enqueue faster than the consumer drops buffers.
    for (int i = 0; i < 4; ++i) {
        Frame incoming = acquire();
        if (!incoming.image) break;
        recoverPending(); // the fence can signal during queue drain
        discard(pending); // a newer arrival supersedes older unfinished work
        if (isReady(incoming.fence)) {
            promote(incoming);
        } else {
            pending = incoming;
            incoming = Frame{};
        }
    }
    recoverPending(); // prefer it if it became ready while draining
    return ready;
}

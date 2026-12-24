#include <cassert>
#include <cstdio>
#include <deque>
#include <map>
#include <set>
#include <utility>

#include "../../main/cpp/latest_ready_frame.h"

// A fake queue with ownership auditing: every frame carries exactly one
// acquire fence, which must be transferred once upon discard or closed once
// after observed readiness before it can be bound.
struct Slot {
    int image = 0;
    int fence = -1;
    Slot() = default;
    Slot(int i, int f) : image(i), fence(f) {}
};

struct Fixture {
    std::deque<Slot> arrivals;
    std::map<int, bool> ready;
    std::set<int> released;
    Slot pending{};
    int polls = 0, acquired = 0;
    void add(int id, bool signalled = false) {
        arrivals.emplace_back(id, id + 1000);
        ready[id + 1000] = signalled;
    }
    Slot acquire() {
        acquired++;
        if (arrivals.empty()) return {};
        Slot slot = arrivals.front(); arrivals.pop_front(); return slot;
    }
    bool signalled(int fence) {
        polls++;
        return fence < 0 || ready.at(fence);
    }
    void drop(Slot& slot) {
        assert(slot.image > 0 && slot.fence == slot.image + 1000);
        assert(released.insert(slot.fence).second);
        slot = {};
    }
    void bind(Slot& slot) {
        assert(slot.image > 0 && slot.fence == slot.image + 1000);
        assert(ready.at(slot.fence));
        assert(released.insert(slot.fence).second);
        slot = {};
    }
    Slot draw() {
        return SelectNewestReady(pending,
            [&]() { return acquire(); },
            [&](int fd) { return signalled(fd); },
            [&](Slot& s) { drop(s); });
    }
    Slot legacy() {
        // Behavior of R12 nLatch: dropping the previous pending on arrival,
        // then testing only newest pending, without waiting.
        for (;;) {
            Slot s = acquire();
            if (!s.image) break;
            if (pending.image) drop(pending);
            pending = s;
        }
        if (!pending.image || !signalled(pending.fence)) return {};
        Slot shown = pending;
        pending = {};
        return shown;
    }
};

int main() {
    {
        // Repro: 120 ticks at 30 Hz = four seconds of active scene motion.
        Fixture before, after;
        for (int i=1; i<=120; ++i) {
            if (i > 1) {
                before.ready[i - 1 + 1000] = true;
                after.ready[i - 1 + 1000] = true;
            }
            before.add(i);
            after.add(i);
            Slot old = before.legacy(), now = after.draw();
            assert(old.image == 0);
            assert(now.image == (i == 1 ? 0 : i - 1));
            if (now.image) after.bind(now);
            assert(after.pending.image == i);
        }
        before.ready[1120] = after.ready[1120] = true;
        Slot old = before.legacy(), now = after.draw();
        assert(old.image == 120 && now.image == 120);
        before.bind(old); after.bind(now);
        assert(after.released.size() == 120 && before.released.size() == 120);
    }
    {
        Fixture f;
        // Mixed queue: new ready frame wins, never draw a newer unfinished
        // one, and all discarded frames' original fences transfer once.
        f.add(1,true); f.add(2); f.add(3,true); f.add(4);
        Slot s=f.draw();
        assert(s.image==3 && f.pending.image==4);
        assert(f.released.count(1001)==1 && f.released.count(1002)==1);
        assert(f.released.count(1003)==0 && f.released.count(1004)==0);
        f.bind(s);
        s=f.draw(); assert(!s.image && f.pending.image==4);
        f.ready[1004]=true; s=f.draw(); assert(s.image==4 && !f.pending.image);
        f.bind(s); assert(f.released.size()==4);
    }
    {
        Fixture f;
        f.add(1); Slot s=f.draw(); assert(!s.image);
        f.add(2);
        // Old pending becomes ready during acquisition; preserve it.
        s=SelectNewestReady(f.pending,
           [&]() { f.ready[1001]=true; return f.acquire(); },
           [&](int fd){return f.signalled(fd);},
           [&](Slot& slot){f.drop(slot);});
        assert(s.image==1 && f.pending.image==2);
        f.bind(s); f.drop(f.pending);
        assert(f.released.size()==2);
    }
    {
        Fixture f;
        for(int i=1;i<=5;i++) f.add(i,true);
        Slot s=f.draw(); assert(s.image==4 && f.acquired==4 && f.arrivals.size()==1);
        assert(f.polls==4); f.bind(s);
        s=f.draw(); assert(s.image==5); f.bind(s);
        assert(f.released.size()==5);
    }
    std::puts("PASS: 4 cases including 120-tick legacy starvation reproduction, mixed fences, mid-drain signal, bounded drain and unique ownership");
}

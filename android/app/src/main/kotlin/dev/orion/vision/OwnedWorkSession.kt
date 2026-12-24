package dev.orion.vision

/** Android performance hint sessions are not thread-safe; never report
 * concurrently with close. The map's lock does not span native reporting. */
internal class OwnedWorkSession(private val session: WorkSession) {
    private var closed = false
    @Synchronized fun report(ns: Long): Boolean {
        if (closed || ns <= 0) return false
        session.reportActualWorkDuration(ns)
        return true
    }

    @Synchronized fun close() {
        if (closed) return
        closed = true
        session.close()
    }
}

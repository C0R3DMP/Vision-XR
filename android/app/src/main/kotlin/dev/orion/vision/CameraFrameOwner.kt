package dev.orion.vision

/** Camera binding ownership; invalidation is serialized with short publications,
 * never with image conversion, inference, or a blocking vendor call. Optional
 * parents let a hand result remain valid only while both its camera and graph
 * are active. Parents are immutable and publications always acquire a child
 * before its parents; neither parent calls its children. */
class CameraFrameOwner(
    private val camera: CameraFrameOwner? = null,
    private val graph: CameraFrameOwner? = null,
) {
    @Volatile private var active = true
    fun isActive(): Boolean = active && camera?.isActive() != false && graph?.isActive() != false

    @Synchronized fun invalidate() {
        active = false
    }

    @Synchronized fun publish(action: () -> Unit): Boolean {
        if (!active) return false
        fun throughGraph(): Boolean =
            if (graph == null) { action(); true } else graph.publish(action)
        val parent = camera ?: return throughGraph()
        var published = false
        parent.publish { published = throughGraph() }
        return published
    }
}

/** One CameraX binding at a time, including across an Activity pause/resume. */
class CameraBindingLease {
    @Volatile private var active: CameraFrameOwner? = null

    @Synchronized fun replace(): CameraFrameOwner {
        active?.invalidate()
        return CameraFrameOwner().also { active = it }
    }

    @Synchronized fun invalidate() {
        active?.invalidate()
        active = null
    }

    fun owns(owner: CameraFrameOwner): Boolean = active === owner && owner.isActive()
}

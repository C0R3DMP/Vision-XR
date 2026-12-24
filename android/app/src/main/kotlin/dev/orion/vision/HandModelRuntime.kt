package dev.orion.vision

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.content.Context
import java.nio.FloatBuffer

/**
 * ONNX Runtime sessions for the hand models, set up as the wake word's are
 * (one environment, sessions from the APK's assets) with what a 60 Hz app needs on top: few intra-op
 * threads that do not spin (a spinning ORT worker takes a core from the compositor and the camera), sequential
 * execution, and the QNN execution provider (the Hexagon NPU) asked for only where a model wants it, with the CPU
 * as the fallback. The CPU build of ONNX Runtime has no QNN provider; asking it fails and the CPU is used.
 */
class HandModelRuntime(private val context: Context) {
    class Model(val name: String, val session: OrtSession, val provider: String) {
        val inputName: String = session.inputNames.first()
        fun close() = try { session.close() } catch (_: Throwable) {}
    }

    private val env: OrtEnvironment by lazy { OrtEnvironment.getEnvironment() }

    /** True in the build that carries the QNN runtime (`-Porion.qnn=true`). */
    val qnnBuild: Boolean = BuildConfig.ORION_QNN

    /**
     * The asset's session: on the NPU first when [npu] (the whole graph on the HTP or nothing: no silent CPU
     * partition), else or on failure the CPU with [threads] threads. Null when the asset is missing or nothing
     * builds; [why] gets the reasons.
     */
    fun open(asset: String, threads: Int, npu: Boolean = false, why: StringBuilder = StringBuilder()): Model? {
        val bytes = try {
            context.assets.open("handmodels/$asset").use { it.readBytes() }
        } catch (e: Throwable) {
            why.append("$asset not in this build; ")
            return null
        }
        if (npu) {
            if (!qnnBuild) {
                why.append("NPU: this build has no QNN runtime (built without -Porion.qnn=true); ")
            } else {
                try {
                    prepareDsp()
                    val o = base(1).apply {
                        addConfigEntry("session.disable_cpu_ep_fallback", "1")
                        addQnn(
                            mapOf(
                                "backend_path" to "libQnnHtp.so",
                                "htp_performance_mode" to "high_performance",
                                "htp_graph_finalization_optimization_mode" to "3",
                                "enable_htp_fp16_precision" to "1",
                            ),
                        )
                    }
                    return Model(asset, env.createSession(bytes, o), "qnn-htp")
                } catch (e: Throwable) {
                    why.append("NPU refused: ${e.message?.take(160)}; ")
                }
            }
        }
        return try {
            Model(asset, env.createSession(bytes, base(threads)), "cpu")
        } catch (e: Throwable) {
            why.append("CPU session failed: ${e.message?.take(160)}; ")
            null
        }
    }

    private fun base(threads: Int) = OrtSession.SessionOptions().apply {
        setIntraOpNumThreads(threads.coerceIn(1, 4))
        setInterOpNumThreads(1)
        setExecutionMode(OrtSession.SessionOptions.ExecutionMode.SEQUENTIAL)
        setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
        addConfigEntry("session.intra_op.allow_spinning", "0")
        addConfigEntry("session.inter_op.allow_spinning", "0")
    }

    private var dspReady = false

    /** The HTP's skeleton library is loaded by the DSP from the paths in ADSP_LIBRARY_PATH: the app's own first. */
    private fun prepareDsp() {
        if (dspReady) return
        val dir = context.applicationInfo.nativeLibraryDir
        android.system.Os.setenv("ADSP_LIBRARY_PATH", "$dir;/vendor/dsp/cdsp;/vendor/lib/rfsa/adsp;/system/lib/rfsa/adsp;/dsp", true)
        dspReady = true
    }

    /** One run: [input] of [shape] into the model's input; the outputs by name as float arrays. */
    fun run(m: Model, input: FloatArray, shape: LongArray): Map<String, FloatArray> {
        OnnxTensor.createTensor(env, FloatBuffer.wrap(input), shape).use { t ->
            m.session.run(mapOf(m.inputName to t)).use { r ->
                val out = HashMap<String, FloatArray>()
                for ((name, v) in r) {
                    val ot = v as? OnnxTensor ?: continue
                    val fb = ot.floatBuffer
                    val a = FloatArray(fb.remaining())
                    fb.get(a)
                    out[name] = a
                }
                return out
            }
        }
    }

    companion object {
        private const val TAG = "OrionHandModels"
    }
}

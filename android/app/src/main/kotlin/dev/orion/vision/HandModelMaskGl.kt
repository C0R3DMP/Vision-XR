package dev.orion.vision

import android.opengl.GLES30
import android.os.SystemClock
import java.nio.ByteBuffer

/**
 * The model outline in the compositor's mask pass: with "New hand outline" on, the mask
 * pass runs a second program that takes each hand's alpha from the mask model's 128 x 128 output (uploaded here as
 * a texture, one half per hand) instead of the capsules and the skin colour, and writes the same channels (hand 0,
 * hand 1, luminance) into the same texture, so the edge-aware upsample and the fade of hand_mask_up.glsl are the
 * ones of the capsule mask.
 *
 * The program is its own: a compile failure on the phone's driver turns only this off (logged), never the capsule
 * mask's program. A hand without a fresh model mask (older than [MAX_AGE_MS], or none near it) is drawn by the
 * capsules in the same pass. The model's crop is from the hand frame; it is moved with the hand to the shown camera
 * frame by the palm centre the capsule mask carries there (HandOcclusion's points), so it follows head turns as the
 * capsules do.
 */
class HandModelMaskGl {
    private var program = 0 // 0 not built, -1 failed
    private var tex = 0
    private var uploadedSeq = -1L
    private val slotMask = arrayOfNulls<HandModelMaskFeed.Mask>(2)
    private val upSlot = arrayOfNulls<HandModelMaskFeed.Mask>(2)
    private val buf: ByteBuffer = ByteBuffer.allocateDirect(SIZE * SIZE * 2)
    var state = "off"
        private set(v) {
            field = v
            HandModelMaskFeed.glState = v
        }
    var used = 0L
        private set
    var uploads = 0L
        private set

    fun reset() {
        program = 0
        tex = 0
        uploadedSeq = -1L
    }

    /**
     * The program for this mask pass: the model's when the switch is on and a fresh mask is there, else [capsule]
     * (the compositor's own). [maskGlsl] is hand_mask.glsl (its handAlpha draws the hands the model has no mask for).
     */
    fun choose(capsule: Int, maskGlsl: String?): Int {
        if (!HandModelMaskFeed.enabled) {
            state = "off"
            return capsule
        }
        val f = HandModelMaskFeed.latest
        if (f == null || f.masks.isEmpty() || SystemClock.elapsedRealtimeNanos() - f.arrivalNs > MAX_AGE_MS * 1_000_000L) {
            state = "no fresh mask"
            return capsule
        }
        if (program == 0) {
            program = try {
                checkNotNull(maskGlsl) { "no hand_mask.glsl" }
                NativeCompositor.linkProgram(NativeCompositor.VERTEX, HEAD + maskGlsl + MAIN)
            } catch (e: Throwable) {
                state = "failed: ${e.message?.take(80)}"
                -1
            }
        }
        if (program < 0) return capsule
        state = "on"
        return program
    }

    /**
     * After the compositor set its mask uniforms on [prog] (the model's program): the model texture and, per drawn
     * hand slot, the crop's box moved to the shown frame, or the capsules for that slot. [uP] and [active] are
     * HandOcclusion's points (q = u x [aspect], v) and the number of hands drawn.
     */
    fun bind(prog: Int, aspect: Float, uP: FloatArray, active: Int) {
        fun loc(n: String) = GLES30.glGetUniformLocation(prog, n)
        val f = HandModelMaskFeed.latest
        if (tex == 0) {
            val ids = IntArray(1)
            GLES30.glGenTextures(1, ids, 0)
            tex = ids[0]
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, tex)
            GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 1)
            GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, GLES30.GL_R8, SIZE, SIZE * 2, 0, GLES30.GL_RED, GLES30.GL_UNSIGNED_BYTE, null)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
            uploadedSeq = -1L
        }
        // Each drawn hand slot takes the model mask whose palm centre (at its hand frame) is nearest its own.
        val on = FloatArray(2)
        val box = FloatArray(8)
        val masks = f?.masks ?: emptyList()
        val taken = BooleanArray(masks.size)
        slotMask[0] = null
        slotMask[1] = null
        for (h in 0 until minOf(active, 2)) {
            var cu = 0f
            var cv = 0f
            for (j in PALM) { cu += uP[h * 42 + j * 2] / aspect / 5; cv += uP[h * 42 + j * 2 + 1] / 5 }
            var best = -1
            var bestD = MATCH_UV
            for ((i, m) in masks.withIndex()) {
                if (taken[i]) continue
                val d = Math.hypot((m.cu - cu).toDouble(), (m.cv - cv).toDouble()).toFloat()
                if (d < bestD) { bestD = d; best = i }
            }
            if (best < 0) continue
            taken[best] = true
            val m = masks[best]
            slotMask[h] = m
            val du = cu - m.cu
            val dv = cv - m.cv
            box[h * 4] = m.box[0] + du; box[h * 4 + 1] = m.box[1] + dv
            box[h * 4 + 2] = m.box[2] + du; box[h * 4 + 3] = m.box[3] + dv
            on[h] = 1f
        }
        GLES30.glActiveTexture(GLES30.GL_TEXTURE3)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, tex)
        if (f != null && (f.seq != uploadedSeq || slotMask[0] !== upSlot[0] || slotMask[1] !== upSlot[1])) {
            upSlot[0] = slotMask[0]
            upSlot[1] = slotMask[1]
            buf.clear()
            for (h in 0 until 2) {
                val m = slotMask[h]
                if (m != null) buf.put(m.alpha) else buf.put(ByteArray(SIZE * SIZE))
            }
            buf.flip()
            GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 1)
            GLES30.glTexSubImage2D(GLES30.GL_TEXTURE_2D, 0, 0, 0, SIZE, SIZE * 2, GLES30.GL_RED, GLES30.GL_UNSIGNED_BYTE, buf)
            uploadedSeq = f.seq
            uploads++
            HandModelMaskFeed.glUploads = uploads
        }
        GLES30.glUniform1i(loc("uModelTex"), 3)
        GLES30.glUniform4fv(loc("uModelBox"), 2, box, 0)
        GLES30.glUniform2f(loc("uModelOn"), on[0], on[1])
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        used++
    }

    companion object {
        private const val TAG = "OrionCompositor"
        const val SIZE = 128
        const val MAX_AGE_MS = 250L
        const val MATCH_UV = 0.3f
        private val PALM = intArrayOf(0, 5, 9, 13, 17)

        // NativeCompositor's PASS_HEAD and PASS_MAIN with the model's alpha in place of handAlpha where it has one.
        private const val HEAD = """#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision highp float;
uniform samplerExternalOES uCam;
uniform int uFlipCam;
uniform vec2 uPassSize;
out vec4 o;
vec3 hmCam(vec2 uv) { return texture(uCam, uFlipCam == 1 ? vec2(uv.x, 1.0 - uv.y) : uv).rgb; }
"""

        private const val MAIN = """
uniform sampler2D uModelTex;
uniform vec4 uModelBox[2];
uniform vec2 uModelOn;
float modelAlpha(vec2 uv, int h) {
  if (uHandK[h].y <= 0.0) return 0.0;
  vec4 b = uModelBox[h];
  vec2 c = (uv - b.xy) / max(b.zw - b.xy, vec2(1e-6));
  if (c.x < 0.0 || c.y < 0.0 || c.x > 1.0 || c.y > 1.0) return 0.0;
  float half_t = 0.5 / 128.0;
  float cy = clamp(c.y, half_t, 1.0 - half_t);
  return texture(uModelTex, vec2(c.x, (cy + float(h)) * 0.5)).r;
}
void main() {
  vec2 uv = gl_FragCoord.xy / uPassSize;
  bool haveC = false;
  vec3 yc0 = vec3(0.0);
  float a0 = uModelOn.x > 0.5 ? modelAlpha(uv, 0) : handAlpha(uv, 0, haveC, yc0);
  float a1 = uModelOn.y > 0.5 ? modelAlpha(uv, 1) : handAlpha(uv, 1, haveC, yc0);
  vec2 d = 0.25 / uPassSize;
  vec3 W = vec3(0.299, 0.587, 0.114);
  float l = 0.25 * (dot(hmCam(uv + vec2(-d.x, -d.y)), W) + dot(hmCam(uv + vec2(d.x, -d.y)), W)
                  + dot(hmCam(uv + vec2(-d.x, d.y)), W) + dot(hmCam(uv + vec2(d.x, d.y)), W));
  o = vec4(a0, a1, l, 1.0);
}
"""
    }
}

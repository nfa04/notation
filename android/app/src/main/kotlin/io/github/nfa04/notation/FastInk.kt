package io.github.nfa04.notation

import android.app.Activity
import android.graphics.PixelFormat
import android.opengl.EGL14
import android.opengl.GLES20
import android.opengl.Matrix
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.MotionEvent
import android.view.SurfaceView
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.graphics.lowlatency.BufferInfo
import androidx.graphics.lowlatency.GLFrontBufferedRenderer
import androidx.graphics.opengl.egl.EGLManager
import androidx.input.motionprediction.MotionEventPredictor
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import kotlin.math.PI
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/**
 * The wet line of the plain round pen, drawn by a front-buffered native layer (lib/ink/fast_ink.dart is the Dart side; a test the user
 * can switch on in Stylus settings, off by default).
 *
 * How it sees the pen without taking it: [MainActivity.dispatchTouchEvent] hands every MotionEvent to [watch] and then ALWAYS goes on to
 * super, so Flutter gets every event exactly as before. The overlay itself is a SurfaceView that is not clickable or focusable, so it
 * never takes a touch of its own either. The line is drawn from those events, with the pen's width as the Dart side's plain pen has
 * it (pressureFactor in lib/models/canvas_models.dart, the curve and tilt of StylusSettings.response, the smoothing of the pressure).
 *
 * A line begins with a DOWN (which native sees before Flutter has told it anything), so the points of the stylus line are kept from
 * the DOWN on and drawn when Flutter's `begin` arrives with colour and width. After the pen is up, the line stays on the overlay
 * (committed to the multi buffered layer) until `end`, which Flutter sends after the frame that has the finished line.
 */
class FastInk(private val activity: Activity) {
    private class Style(val color: Int, val width: Float, val sensitivity: Float, val curve: Float, val tilt: Float)

    /** One picture of the line to draw: the points so far (x, y, pressure 0..1, lean 0..1), what is predicted, and how it looks. */
    private class Frame(val points: FloatArray, val count: Int, val predicted: FloatArray, val predictedCount: Int, val style: Style)

    private val ui = Handler(Looper.getMainLooper())
    private var surface: SurfaceView? = null
    private var renderer: GLFrontBufferedRenderer<Frame>? = null
    private var predictor: MotionEventPredictor? = null
    private var failed = false

    // the stylus line being watched (all on the main thread)
    private var tracking = false
    private var generation = 0
    private var beganGeneration = -1
    private var points = FloatArray(4 * 256)
    private var count = 0
    private var style: Style? = null
    private var penUp = false
    private var showing = false
    private val origin = IntArray(2)

    /** Whether this device can draw the layer (Android 10, OpenGL ES 2); also makes the overlay, so that the first line is not slowed by it. */
    fun available(): Boolean {
        if (failed) return false
        if (renderer != null) return true
        if (Build.VERSION.SDK_INT < 29) return false
        return try {
            val view = SurfaceView(activity).apply {
                // above the Flutter view, see-through, and not a target of touches
                setZOrderOnTop(true)
                holder.setFormat(PixelFormat.TRANSLUCENT)
                isClickable = false
                isFocusable = false
                isFocusableInTouchMode = false
                importantForAccessibility = android.view.View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }
            activity.addContentView(view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            surface = view
            predictor = MotionEventPredictor.newInstance(view)
            renderer = GLFrontBufferedRenderer(view, Drawer())
            true
        } catch (e: Throwable) {
            failed = true
            false
        }
    }

    /** Flutter starts a line: how it looks. True when this layer draws it. */
    fun begin(color: Int, width: Double, scale: Double, pixelRatio: Double, sensitivity: Double, curve: Double, tilt: Double): Boolean {
        if (!available() || !tracking) return false
        style = Style(color, (width * scale * pixelRatio).toFloat(), sensitivity.toFloat(), curve.toFloat(), tilt.toFloat())
        beganGeneration = generation
        showing = true
        draw(final = penUp)
        return true
    }

    /** Flutter has painted the line (or dropped it): after one more frame, so that Flutter's picture is on the screen, the overlay goes. */
    fun end() {
        val gen = generation
        ui.postDelayed({
            // (a line begun since is not this one's to clear)
            if (gen == generation && beganGeneration == generation) clearNow()
        }, 24)
    }

    private fun clearNow() {
        showing = false
        style = null
        beganGeneration = -1
        renderer?.clear()
    }

    /** Every touch event of the window, before Flutter. Reads only; never consumes (the caller goes on to super). */
    fun watch(ev: MotionEvent) {
        if (renderer == null || failed) return
        try {
            watchStylus(ev)
        } catch (e: Throwable) {
            failed = true
        }
    }

    private fun watchStylus(ev: MotionEvent) {
        val action = ev.actionMasked
        when (action) {
            MotionEvent.ACTION_DOWN -> {
                if (ev.getToolType(0) != MotionEvent.TOOL_TYPE_STYLUS) {
                    tracking = false
                    return
                }
                if (showing) clearNow() // (the line before is gone from the overlay: Flutter has had its time)
                generation++
                tracking = true
                penUp = false
                count = 0
                predictor?.record(ev)
                addPoint(ev, ev.x, ev.y)
            }
            MotionEvent.ACTION_MOVE -> {
                if (!tracking) return
                predictor?.record(ev)
                for (h in 0 until ev.historySize) addPoint(ev, ev.getHistoricalX(0, h), ev.getHistoricalY(0, h), ev.getHistoricalPressure(0, h))
                addPoint(ev, ev.x, ev.y)
                if (style != null) draw(final = false)
            }
            MotionEvent.ACTION_UP -> {
                if (!tracking) return
                predictor?.record(ev)
                addPoint(ev, ev.x, ev.y)
                tracking = false
                penUp = true
                if (style != null) draw(final = true)
            }
            MotionEvent.ACTION_CANCEL -> {
                if (!tracking) return
                tracking = false
                penUp = true
                if (showing) clearNow()
            }
            else -> {}
        }
    }

    private fun addPoint(ev: MotionEvent, x: Float, y: Float, pressure: Float = ev.pressure) {
        val view = surface ?: return
        view.getLocationInWindow(origin)
        if (count * 4 + 4 > points.size) points = points.copyOf(points.size * 2)
        val range = ev.device?.getMotionRange(MotionEvent.AXIS_PRESSURE, ev.source)
        val low = range?.min ?: 0f
        val span = (range?.max ?: 1f) - low
        val raw = if (span <= 0f) 0.5f else ((pressure - low) / span).coerceIn(0f, 1f)
        val lean = (ev.getAxisValue(MotionEvent.AXIS_TILT) / (PI / 2).toFloat()).coerceIn(0f, 1f)
        points[count * 4] = x - origin[0]
        points[count * 4 + 1] = y - origin[1]
        points[count * 4 + 2] = raw
        points[count * 4 + 3] = lean
        count++
    }

    private fun draw(final: Boolean) {
        val r = renderer ?: return
        val s = style ?: return
        if (count == 0) return
        var predicted = FloatArray(0)
        var predictedCount = 0
        if (!final) {
            val p = predictor?.predict()
            if (p != null) {
                predicted = FloatArray((p.historySize + 1) * 4)
                val last = count - 1
                for (h in 0 until p.historySize) {
                    predicted[predictedCount * 4] = p.getHistoricalX(0, h) - origin[0]
                    predicted[predictedCount * 4 + 1] = p.getHistoricalY(0, h) - origin[1]
                    predicted[predictedCount * 4 + 2] = points[last * 4 + 2]
                    predicted[predictedCount * 4 + 3] = points[last * 4 + 3]
                    predictedCount++
                }
                predicted[predictedCount * 4] = p.x - origin[0]
                predicted[predictedCount * 4 + 1] = p.y - origin[1]
                predicted[predictedCount * 4 + 2] = points[last * 4 + 2]
                predicted[predictedCount * 4 + 3] = points[last * 4 + 3]
                predictedCount++
                p.recycle()
            }
        }
        r.renderFrontBufferedLayer(Frame(points.copyOf(count * 4), count, predicted, predictedCount, s))
        if (final) r.commit() // (the finished line moves to the multi buffered layer, which keeps it on the screen until `end`)
    }

    /** The GL side. The front buffer keeps what was drawn, so every call clears it and draws the whole line again (with the guess at the end). */
    private class Drawer : GLFrontBufferedRenderer.Callback<Frame> {
        private var program = 0
        private var context: android.opengl.EGLContext? = null
        private var buffer: FloatBuffer? = null
        private val projection = FloatArray(16)
        private val ortho = FloatArray(16)

        override fun onDrawFrontBufferedLayer(eglManager: EGLManager, width: Int, height: Int, bufferInfo: BufferInfo, transform: FloatArray, param: Frame) {
            paint(width, height, transform, listOf(param), clear = true)
        }

        override fun onDrawMultiBufferedLayer(eglManager: EGLManager, width: Int, height: Int, bufferInfo: BufferInfo, transform: FloatArray, params: Collection<Frame>) {
            // (only the last picture of the line is the whole line; its guess is empty, it was committed final)
            paint(width, height, transform, params.toList().takeLast(1), clear = true)
        }

        private fun paint(width: Int, height: Int, transform: FloatArray, frames: List<Frame>, clear: Boolean) {
            if (program == 0 || context != EGL14.eglGetCurrentContext()) {
                context = EGL14.eglGetCurrentContext()
                program = link()
            }
            GLES20.glViewport(0, 0, width, height)
            if (clear) {
                GLES20.glClearColor(0f, 0f, 0f, 0f)
                GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
            }
            // (pixels as the view has them, as the library's samples do: the buffer's first row is the top of the screen)
            Matrix.orthoM(ortho, 0, 0f, width.toFloat(), 0f, height.toFloat(), -1f, 1f)
            Matrix.multiplyMM(projection, 0, ortho, 0, transform, 0)
            GLES20.glUseProgram(program)
            GLES20.glUniformMatrix4fv(GLES20.glGetUniformLocation(program, "uMvp"), 1, false, projection, 0)
            GLES20.glEnable(GLES20.GL_BLEND)
            GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
            for (f in frames) drawLine(f)
        }

        private fun drawLine(f: Frame) {
            val s = f.style
            val total = f.count + f.predictedCount
            if (total == 0) return
            // the half width at each point: the Dart side's plain pen (StylusSettings.response, the smoothing in _pressureOf, pressureFactor)
            val x = FloatArray(total)
            val y = FloatArray(total)
            val r = FloatArray(total)
            var smooth = 0f
            for (i in 0 until total) {
                val fromPoints = i < f.count
                val a = if (fromPoints) f.points else f.predicted
                val j = if (fromPoints) i else i - f.count
                x[i] = a[j * 4]
                y[i] = a[j * 4 + 1]
                val shaped = max(0f, min(1f, a[j * 4 + 2])).toDouble().pow(2.0.pow(s.curve.coerceIn(-1f, 1f) * 1.5)).toFloat()
                val p = min(1f, max(0f, shaped + s.tilt * a[j * 4 + 3]))
                smooth = if (i == 0) p else smooth * 0.6f + p * 0.4f
                val factor = 1f - s.sensitivity + s.sensitivity * (0.35f + 1.3f * smooth)
                r[i] = max(0.5f, s.width * factor / 2f)
            }
            val segments = max(1, total - 1)
            val floats = segments * 6 * 8
            var buf = buffer
            if (buf == null || buf.capacity() < floats) {
                buf = ByteBuffer.allocateDirect(floats * 4 * 2).order(ByteOrder.nativeOrder()).asFloatBuffer()
                buffer = buf
            }
            buf.clear()
            val corners = arrayOf(floatArrayOf(-1f, -1f), floatArrayOf(1f, -1f), floatArrayOf(1f, 1f), floatArrayOf(-1f, -1f), floatArrayOf(1f, 1f), floatArrayOf(-1f, 1f))
            for (i in 0 until segments) {
                val j = min(i + 1, total - 1)
                val grow = max(r[i], r[j]) + 2f
                val minX = min(x[i], x[j]) - grow
                val maxX = max(x[i], x[j]) + grow
                val minY = min(y[i], y[j]) - grow
                val maxY = max(y[i], y[j]) + grow
                for (c in corners) {
                    buf.put(if (c[0] < 0) minX else maxX).put(if (c[1] < 0) minY else maxY)
                    buf.put(x[i]).put(y[i]).put(x[j]).put(y[j]).put(r[i]).put(r[j])
                }
            }
            buf.position(0)
            val stride = 8 * 4
            val pos = GLES20.glGetAttribLocation(program, "aPos")
            val a = GLES20.glGetAttribLocation(program, "aA")
            val b = GLES20.glGetAttribLocation(program, "aB")
            val rad = GLES20.glGetAttribLocation(program, "aR")
            GLES20.glEnableVertexAttribArray(pos)
            GLES20.glEnableVertexAttribArray(a)
            GLES20.glEnableVertexAttribArray(b)
            GLES20.glEnableVertexAttribArray(rad)
            buf.position(0)
            GLES20.glVertexAttribPointer(pos, 2, GLES20.GL_FLOAT, false, stride, buf)
            buf.position(2)
            GLES20.glVertexAttribPointer(a, 2, GLES20.GL_FLOAT, false, stride, buf)
            buf.position(4)
            GLES20.glVertexAttribPointer(b, 2, GLES20.GL_FLOAT, false, stride, buf)
            buf.position(6)
            GLES20.glVertexAttribPointer(rad, 2, GLES20.GL_FLOAT, false, stride, buf)
            val argb = s.color
            val alpha = ((argb ushr 24) and 0xFF) / 255f
            GLES20.glUniform4f(
                GLES20.glGetUniformLocation(program, "uColor"),
                ((argb shr 16) and 0xFF) / 255f * alpha,
                ((argb shr 8) and 0xFF) / 255f * alpha,
                (argb and 0xFF) / 255f * alpha,
                alpha,
            )
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, segments * 6)
            GLES20.glDisableVertexAttribArray(pos)
            GLES20.glDisableVertexAttribArray(a)
            GLES20.glDisableVertexAttribArray(b)
            GLES20.glDisableVertexAttribArray(rad)
        }

        // each segment is a capsule (round ends, the radius changing along it) made by the fragment shader from a box around it, with an
        // edge one pixel soft
        private fun link(): Int {
            val vertex = compile(
                GLES20.GL_VERTEX_SHADER,
                """
                uniform mat4 uMvp;
                attribute vec2 aPos; attribute vec2 aA; attribute vec2 aB; attribute vec2 aR;
                varying vec2 vPos; varying vec2 vA; varying vec2 vB; varying vec2 vR;
                void main() { vPos = aPos; vA = aA; vB = aB; vR = aR; gl_Position = uMvp * vec4(aPos, 0.0, 1.0); }
                """.trimIndent(),
            )
            val fragment = compile(
                GLES20.GL_FRAGMENT_SHADER,
                """
                precision highp float;
                uniform vec4 uColor;
                varying vec2 vPos; varying vec2 vA; varying vec2 vB; varying vec2 vR;
                void main() {
                  vec2 d = vB - vA;
                  float dd = dot(d, d);
                  float t = dd < 0.0001 ? 0.0 : clamp(dot(vPos - vA, d) / dd, 0.0, 1.0);
                  float r = mix(vR.x, vR.y, t);
                  float cover = clamp(r + 0.5 - length(vPos - (vA + d * t)), 0.0, 1.0);
                  gl_FragColor = uColor * cover;
                }
                """.trimIndent(),
            )
            val p = GLES20.glCreateProgram()
            GLES20.glAttachShader(p, vertex)
            GLES20.glAttachShader(p, fragment)
            GLES20.glLinkProgram(p)
            return p
        }

        private fun compile(type: Int, source: String): Int {
            val shader = GLES20.glCreateShader(type)
            GLES20.glShaderSource(shader, source)
            GLES20.glCompileShader(shader)
            return shader
        }
    }
}

package dev.questwindows

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.util.Locale
import java.util.concurrent.Executors

/** One decode/display in flight and a single replaceable compressed frame. */
internal class FrameDecoder(private val id: Long, private val render: (Bitmap) -> Unit) : AutoCloseable {
    private val worker = Executors.newSingleThreadExecutor { Thread(it, "QW-PNG-$id") }
    private val main = Handler(Looper.getMainLooper())
    private var pending: Message.Frame? = null
    private var busy = false
    private var stopped = false
    private var generation = 0
    private var received = 0L
    private var bytes = 0L
    private var decoded = 0L
    private var nanos = 0L
    private var skipped = 0L

    @Synchronized fun offer(frame: Message.Frame) {
        if (stopped) return
        received++
        bytes += frame.png.size
        if (pending != null) skipped++
        pending = frame
        if (!busy) decodeNext()
    }

    // Called under the monitor. Scheduling waits for display, so UI callbacks cannot pile up.
    private fun decodeNext() {
        val frame = pending
        pending = null
        busy = frame != null
        if (frame == null) return
        val current = generation
        worker.execute {
            val start = System.nanoTime()
            // Drawn 1:1 into a panel texture of the same size; the compositor layer filters the downscale.
            val bitmap = BitmapFactory.decodeByteArray(frame.png, 0, frame.png.size)
            val elapsed = System.nanoTime() - start
            main.post {
                synchronized(this) {
                    if (stopped) return@post
                    decoded++
                    nanos += elapsed
                    if (bitmap == null || bitmap.width != frame.width || bitmap.height != frame.height) {
                        Log.w("QW", "Invalid PNG id=$id seq=${frame.sequence}")
                    } else if (current == generation) {
                        render(bitmap)
                    }
                    decodeNext()
                }
            }
        }
    }

    @Synchronized fun reset() {
        generation++
        pending = null
    }

    @Synchronized fun logStats() {
        val pngBytes = if (received == 0L) 0 else bytes / received
        val ms = if (decoded == 0L) 0.0 else nanos / 1e6 / decoded
        Log.i("QW", String.format(Locale.ROOT,
            "stats id=%d frames=%d avgPngBytes=%d avgDecodeMs=%.2f skipped=%d",
            id, received, pngBytes, ms, skipped))
        received = 0
        bytes = 0
        decoded = 0
        nanos = 0
        skipped = 0
    }

    @Synchronized override fun close() {
        stopped = true
        pending = null
        worker.shutdown()
    }
}

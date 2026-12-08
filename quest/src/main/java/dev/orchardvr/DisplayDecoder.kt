package dev.orchardvr

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.view.Surface
import java.nio.ByteBuffer
import java.util.Locale
import java.util.concurrent.Semaphore

/** Codec callbacks and all codec state live on one thread. The network reader can post at most
 * three undelivered messages, so an overloaded decoder applies backpressure to the socket. */
internal class DisplayDecoder(
    private val id: Long, private val surface: Surface, private val requestKeyframe: () -> Unit,
) : AutoCloseable {
    private val thread = HandlerThread("OrchardVR-decode-$id").apply { start() }
    private val handler = Handler(thread.looper)
    private val slots = Semaphore(3)
    @Volatile private var closed = false
    private var format: Message.Format? = null
    private var codec: MediaCodec? = null
    private val inputs = ArrayDeque<Int>()
    private val pending = ArrayDeque<Message.Frame>()
    private val submitted = mutableMapOf<Long, Long>()
    private var waitingIDR = true
    private var requested = false
    private var previousSeq: Long? = null

    private var received = 0
    private var bytes = 0L
    private var output = 0
    private var latencyNs = 0L
    private var maxNs = 0L
    private var idrs = 0
    private var requests = 0
    private var errors = 0

    fun accept(message: Message) {
        if (message !is Message.Frame && message !is Message.Format && message !is Message.Gone) return
        slots.acquire()
        if (closed || !handler.post {
                try {
                    if (!closed) when (message) {
                        is Message.Format -> if (message.id == id) {
                            val replacing = format != null
                            resetCodec()
                            format = message
                            configure(message)
                            if (replacing) request()
                        }
                        is Message.Frame -> if (message.id == id) onFrame(message)
                        is Message.Gone -> if (message.id == id) resetStream()
                        else -> Unit
                    }
                } catch (e: Exception) {
                    failed(e)
                } finally {
                    slots.release()
                }
            }) slots.release()
    }

    private fun configure(description: Message.Format) {
        val mime = MediaFormat.MIMETYPE_VIDEO_HEVC
        val preferred = "c2.qti.hevc.decoder.low_latency"
        val available = MediaCodecList(MediaCodecList.ALL_CODECS).codecInfos
        val selected = if (available.any { !it.isEncoder && it.name == preferred })
            MediaCodec.createByCodecName(preferred) else MediaCodec.createDecoderByType(mime)
        codec = selected
        check(selected.codecInfo.isHardwareAccelerated) { "HEVC decoder ${selected.name} is software" }
        val config = MediaFormat.createVideoFormat(mime, description.width, description.height).apply {
            setByteBuffer("csd-0", ByteBuffer.wrap(description.csd))
            setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
            setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
            setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_FULL)
            setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
            setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.HEVCProfileMain)
        }
        Log.i("OrchardVR", "decoder display=$id name=${selected.name} hardware=true format=$config")
        selected.setCallback(callback, handler)
        selected.configure(config, surface, null, 0)
        selected.start()
    }

    private fun onFrame(frame: Message.Frame) {
        received++
        bytes += frame.au.size
        if (frame.idr) idrs++
        val previous = previousSeq
        previousSeq = frame.seq
        if (previous != null && frame.seq != ((previous + 1) and 0xffffffffL)) waitingIDR = true
        if (waitingIDR && !frame.idr) { request(); return }
        if (pending.size >= 3) {
            pending.clear()
            waitingIDR = true
            if (!frame.idr) { request(); return }
        }
        if (codec == null) configure(format ?: return request())
        if (frame.idr) {
            waitingIDR = false
            requested = false
        }
        pending.addLast(frame)
        feed()
    }

    private fun feed() {
        val active = codec ?: return
        while (inputs.isNotEmpty() && pending.isNotEmpty()) {
            val index = inputs.removeFirst()
            val frame = pending.removeFirst()
            val buffer = checkNotNull(active.getInputBuffer(index))
            buffer.clear()
            buffer.put(frame.au)
            // Sequence is unique per in-flight sample, including repeat encodes of the same capture.
            submitted[frame.seq] = System.nanoTime()
            active.queueInputBuffer(index, 0, frame.au.size, frame.seq,
                if (frame.idr) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
        }
    }

    private val callback = object : MediaCodec.Callback() {
        override fun onInputBufferAvailable(mc: MediaCodec, index: Int) {
            if (codec !== mc || closed) return
            try { inputs.addLast(index); feed() } catch (e: Exception) { failed(e) }
        }

        override fun onOutputBufferAvailable(mc: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
            if (codec !== mc || closed) return
            val now = System.nanoTime()
            try {
                mc.releaseOutputBuffer(index, true)
                submitted.remove(info.presentationTimeUs)?.let { start ->
                    val ns = now - start
                    latencyNs += ns
                    maxNs = maxOf(maxNs, ns)
                }
                output++
            } catch (e: Exception) { failed(e) }
        }

        override fun onError(mc: MediaCodec, error: MediaCodec.CodecException) {
            if (codec === mc && !closed) failed(error)
        }

        override fun onOutputFormatChanged(mc: MediaCodec, format: MediaFormat) {
            if (codec === mc) Log.i("OrchardVR", "output_format display=$id format=$format")
        }
    }

    private fun request() {
        if (requested) return
        requested = true
        requests++
        requestKeyframe()
    }

    private fun failed(e: Exception) {
        errors++
        Log.e("OrchardVR", "decode_error display=$id", e)
        resetCodec()
        request()
    }

    private fun resetCodec() {
        val old = codec
        codec = null
        old?.release()
        inputs.clear()
        pending.clear()
        submitted.clear()
        previousSeq = null
        waitingIDR = true
        requested = false
    }

    private fun resetStream() {
        resetCodec()
        format = null
    }

    fun disconnected() { handler.post { if (!closed) resetStream() } }

    fun logStats() {
        handler.post {
            Log.i("OrchardVR", String.format(Locale.ROOT,
                "stats display=%d received=%d bytes=%d output=%d avg_decode_ms=%.2f max_decode_ms=%.2f idr=%d requests=%d errors=%d",
                id, received, bytes, output, latencyNs / 1e6 / maxOf(1, output), maxNs / 1e6, idrs, requests, errors))
            received = 0; bytes = 0; output = 0; latencyNs = 0; maxNs = 0; idrs = 0; requests = 0; errors = 0
        }
    }

    override fun close() {
        closed = true
        handler.post { resetStream(); thread.quitSafely() }
        thread.join()
    }
}

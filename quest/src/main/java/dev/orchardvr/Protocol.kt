package dev.orchardvr

import java.io.DataInputStream
import java.io.IOException
import java.nio.ByteBuffer
import org.json.JSONArray
import org.json.JSONObject

internal data class MacDisplay(
    val id: Long, val name: String, val x: Int, val y: Int, val width: Int, val height: Int,
    val scale: Double, val pixelWidth: Int, val pixelHeight: Int, val virtual: Boolean, val main: Boolean,
)

internal sealed interface Message {
    data class Hello(val version: Int) : Message
    data class Displays(val list: List<MacDisplay>) : Message
    data class Format(val id: Long, val width: Int, val height: Int, val csd: ByteArray) : Message
    data class Frame(val id: Long, val seq: Long, val captureMicros: Long, val idr: Boolean, val au: ByteArray) : Message
    data class Gone(val id: Long) : Message
}

internal data class Outgoing(val bytes: ByteArray, val log: String)

internal object Protocol {
    private fun DataInputStream.u32() = readInt().toLong() and 0xffffffffL
    private fun DataInputStream.bytes(size: Int) = ByteArray(size).also { readFully(it) }

    fun read(input: DataInputStream): Message = with(input) {
        val size = readInt()
        if (size !in 1..(128 * 1024 * 1024)) throw IOException("Invalid packet size $size")
        when (val type = readUnsignedByte()) {
            1 -> Message.Hello(JSONObject(bytes(size - 1).toString(Charsets.UTF_8)).getInt("version"))
            2 -> {
                val json = JSONArray(bytes(size - 1).toString(Charsets.UTF_8))
                Message.Displays(List(json.length()) { index ->
                    val d = json.getJSONObject(index)
                    MacDisplay(d.getLong("id"), d.getString("name"), d.getInt("x"), d.getInt("y"),
                        d.getInt("width"), d.getInt("height"), d.getDouble("scale"), d.getInt("pixelWidth"),
                        d.getInt("pixelHeight"), d.getBoolean("virtual"), d.getBoolean("main"))
                })
            }
            3 -> {
                if (size <= 9) throw IOException("Incomplete VIDEO_FORMAT")
                Message.Format(u32(), readUnsignedShort(), readUnsignedShort(), bytes(size - 9))
            }
            4 -> {
                if (size <= 18) throw IOException("Incomplete VIDEO_FRAME")
                Message.Frame(u32(), u32(), readLong(), readUnsignedByte() and 1 != 0, bytes(size - 18))
            }
            5 -> {
                if (size != 5) throw IOException("Invalid DISPLAY_GONE")
                Message.Gone(u32())
            }
            else -> throw IOException("Unknown message $type")
        }
    }

    private fun command(type: Int, id: Long, name: String): Outgoing {
        val bytes = ByteBuffer.allocate(9).putInt(5).put(type.toByte()).putInt(id.toInt()).array()
        return Outgoing(bytes, "$name display=$id")
    }

    fun subscribe(id: Long) = command(0x10, id, "SUBSCRIBE")
    fun keyframe(id: Long) = command(0x11, id, "REQUEST_KEYFRAME")
}

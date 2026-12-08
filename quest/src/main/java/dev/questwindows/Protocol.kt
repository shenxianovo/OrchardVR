package dev.questwindows

import org.json.JSONArray
import org.json.JSONObject
import java.io.DataInputStream
import java.io.IOException
import java.nio.ByteBuffer

internal data class MacWindow(
    val id: Long, val app: String, val title: String, val width: Int, val height: Int, val scale: Double,
) {
    val label get() = listOf(app, title).filter(String::isNotBlank).joinToString(" — ")
}

internal sealed interface Message {
    data class Hello(val version: Int) : Message
    data class Windows(val list: List<MacWindow>) : Message
    data class Frame(val id: Long, val sequence: Long, val width: Int, val height: Int, val png: ByteArray) : Message
    data class Closed(val id: Long) : Message
}

internal data class Outgoing(val bytes: ByteArray, val log: String)

internal object Protocol {
    private const val MAX_PACKET = 128 * 1024 * 1024
    const val DOWN = 0
    const val DRAG = 1
    const val UP = 2
    const val LEFT = 0
    const val RIGHT = 1

    private fun DataInputStream.u32() = readInt().toLong() and 0xffffffffL
    private fun DataInputStream.bytes(size: Int) = ByteArray(size).also { readFully(it) }

    fun read(input: DataInputStream): Message = with(input) {
        val size = readInt()
        if (size !in 1..MAX_PACKET) throw IOException("Invalid packet size: $size")
        when (val type = readUnsignedByte()) {
            1 -> Message.Hello(JSONObject(bytes(size - 1).toString(Charsets.UTF_8)).getInt("version"))
            2 -> {
                val json = JSONArray(bytes(size - 1).toString(Charsets.UTF_8))
                Message.Windows(List(json.length()) { index ->
                    val w = json.getJSONObject(index)
                    MacWindow(w.getLong("id"), w.getString("app"), w.getString("title"),
                        w.getInt("width"), w.getInt("height"), w.optDouble("scale", 1.0))
                })
            }
            3 -> {
                if (size <= 13) throw IOException("Incomplete FRAME")
                Message.Frame(u32(), u32(), readUnsignedShort(), readUnsignedShort(), bytes(size - 13))
            }
            4 -> {
                if (size != 5) throw IOException("Invalid CLOSED")
                Message.Closed(u32())
            }
            else -> throw IOException("Unknown message $type")
        }
    }

    private fun packet(type: Int, payloadSize: Int, log: String, write: ByteBuffer.() -> Unit): Outgoing {
        val buffer = ByteBuffer.allocate(5 + payloadSize) // Network byte order by default.
        buffer.putInt(1 + payloadSize).put(type.toByte())
        buffer.write()
        return Outgoing(buffer.array(), log)
    }

    fun subscribe(id: Long) = packet(0x10, 4, "SUBSCRIBE id=$id") { putInt(id.toInt()) }

    fun pointer(id: Long, action: Int, button: Int, x: Float, y: Float) =
        packet(0x11, 14, "POINTER id=$id action=$action button=$button x=$x y=$y") {
            putInt(id.toInt()).put(action.toByte()).put(button.toByte()).putFloat(x).putFloat(y)
        }

    fun scroll(id: Long, x: Float, y: Float, dx: Float, dy: Float) =
        packet(0x12, 20, "SCROLL id=$id x=$x y=$y dx=$dx dy=$dy") {
            putInt(id.toInt()).putFloat(x).putFloat(y).putFloat(dx).putFloat(dy)
        }
}

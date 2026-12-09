package dev.orchardvr

import android.util.Log
import java.io.DataInputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.LinkedBlockingQueue
import kotlin.concurrent.thread

internal class Connection(
    private val displayId: Long?,
    private val onMessage: (Message) -> Unit,
    private val onDisconnect: () -> Unit,
) : AutoCloseable {
    private val name = displayId?.toString() ?: "list"
    @Volatile private var closed = false
    @Volatile private var queue: LinkedBlockingQueue<Outgoing>? = null
    private var socket: Socket? = null
    private val reader = thread(start = false, name = "OrchardVR-read-$name") {
        while (!closed) {
            try {
                Socket().use { peer ->
                    synchronized(this) {
                        if (closed) return@thread
                        socket = peer
                    }
                    peer.tcpNoDelay = true
                    peer.connect(InetSocketAddress("127.0.0.1", 47380), 2000)
                    Log.i("OrchardVR", "connected $name")
                    readSession(peer)
                }
            } catch (e: Exception) {
                if (!closed) Log.i("OrchardVR", "disconnected $name: ${e.message ?: e.javaClass.simpleName}")
            } finally {
                synchronized(this) { socket = null }
            }
            if (!closed) {
                onDisconnect()
                try { Thread.sleep(2000) } catch (_: InterruptedException) { return@thread }
            }
        }
    }

    fun start() = reader.start()

    private fun readSession(peer: Socket) {
        val input = DataInputStream(peer.getInputStream().buffered())
        val hello = Protocol.read(input)
        if (hello != Message.Hello(2)) throw IOException("Expected HELLO version 2")
        val displays = Protocol.read(input) as? Message.Displays ?: throw IOException("Expected DISPLAYS")
        val outgoing = LinkedBlockingQueue<Outgoing>()
        displayId?.let { outgoing.add(Protocol.subscribe(it)) }
        val writer = thread(name = "OrchardVR-write-$name") {
            try {
                val output = peer.getOutputStream()
                while (true) {
                    val packet = outgoing.take()
                    output.write(packet.bytes)
                    Log.i("OrchardVR", packet.log)
                }
            } catch (_: InterruptedException) {
                // The reader ended this session.
            } catch (_: IOException) {
                peer.close() // Wake the reader so both halves reconnect together.
            }
        }
        queue = outgoing
        try {
            var message: Message = displays
            while (!closed) {
                if (message is Message.Displays) Log.i("OrchardVR", "DISPLAYS $name count=${message.list.size}")
                onMessage(message)
                // The Mac dropped the subscription. Reconnecting subscribes again, so video resumes
                // once the display or its capture is back; the panel closes if the display leaves the list.
                if (message is Message.Gone && message.id == displayId) throw IOException("display gone")
                message = Protocol.read(input)
            }
        } finally {
            queue = null
            writer.interrupt()
            peer.close()
            writer.join()
        }
    }

    fun send(message: Outgoing) { queue?.offer(message) }

    @Synchronized override fun close() {
        closed = true
        queue = null
        socket?.close()
        reader.interrupt()
    }
}

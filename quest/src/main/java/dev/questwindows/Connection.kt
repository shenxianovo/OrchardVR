package dev.questwindows

import android.util.Log
import java.io.DataInputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.LinkedBlockingQueue
import kotlin.concurrent.thread

internal class Connection(
    private val windowId: Long?,
    private val onMessage: (Message) -> Unit,
    private val onDisconnect: () -> Unit,
) : AutoCloseable {
    private val name = windowId?.toString() ?: "list"
    @Volatile private var closed = false
    @Volatile private var queue: LinkedBlockingQueue<Outgoing>? = null
    private var socket: Socket? = null
    private val reader = thread(start = false, name = "QW-read-$name") {
        while (!closed) {
            try {
                Socket().use { peer ->
                    synchronized(this) {
                        if (closed) return@thread
                        socket = peer
                    }
                    peer.tcpNoDelay = true
                    peer.connect(InetSocketAddress("127.0.0.1", 47380), 2000)
                    Log.i("QW", "connected $name")
                    readSession(peer)
                }
            } catch (e: Exception) {
                if (!closed) Log.i("QW", "disconnected $name: ${e.message ?: e.javaClass.simpleName}")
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
        if (hello != Message.Hello(1)) throw IOException("Expected HELLO version 1")
        val windows = Protocol.read(input) as? Message.Windows ?: throw IOException("Expected WINDOWS")
        val outgoing = LinkedBlockingQueue<Outgoing>()
        windowId?.let { outgoing.add(Protocol.subscribe(it)) }
        val writer = thread(name = "QW-write-$name") {
            try {
                val output = peer.getOutputStream()
                while (true) {
                    val packet = outgoing.take()
                    output.write(packet.bytes)
                    Log.i("QW", packet.log)
                }
            } catch (_: InterruptedException) {
                // The reader ended this session.
            } catch (_: IOException) {
                peer.close() // Wake the reader so both halves reconnect together.
            }
        }
        queue = outgoing
        try {
            var message: Message = windows
            while (!closed) {
                if (message is Message.Windows) Log.i("QW", "WINDOWS $name count=${message.list.size}")
                onMessage(message)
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

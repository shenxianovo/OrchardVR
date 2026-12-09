package dev.orchardvr

import android.content.Context
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.Surface
import android.view.View
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import com.meta.spatial.core.Entity
import com.meta.spatial.core.Pose
import com.meta.spatial.core.Quaternion
import com.meta.spatial.core.SpatialFeature
import com.meta.spatial.core.Vector3
import com.meta.spatial.isdk.IsdkCurvedPanel
import com.meta.spatial.runtime.LayerFilters
import com.meta.spatial.runtime.ReferenceSpace
import com.meta.spatial.toolkit.*
import com.meta.spatial.vr.VRFeature
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.roundToInt
import kotlin.math.sin

class WorkspaceActivity : AppSystemActivity() {
    private companion object {
        const val CONTROL_PANEL = 0x51570001
        const val METERS_PER_POINT = 0.0014f
        const val DISTANCE = 1.6f
        const val EYE_HEIGHT = 1.15f
    }

    private val sessions = linkedMapOf<Long, DisplayPanel>()
    private val hidden = mutableSetOf<Long>()
    private var displays = emptyList<MacDisplay>()
    private var nextPanelId = 0x51571000
    private var sceneReady = false
    private var stopping = true
    private var passthrough = false
    private var status = "正在连接 Mac…"
    private var list: Connection? = null
    private lateinit var layout: Layout
    private var rows: LinearLayout? = null
    private var listStatus: TextView? = null
    private val timer = Handler(Looper.getMainLooper())
    private val stats = object : Runnable {
        override fun run() {
            sessions.values.forEach { it.decoder?.logStats() }
            timer.postDelayed(this, 5000)
        }
    }
    // Grabbing moves panels without telling us, so poll their poses and remember changes.
    private val saver = object : Runnable {
        override fun run() {
            sessions.values.forEach { it.save() }
            timer.postDelayed(this, 2000)
        }
    }

    override fun registerFeatures(): List<SpatialFeature> = listOf(VRFeature(this))

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        layout = Layout(this)
    }

    override fun onStart() {
        super.onStart()
        if (!stopping) return
        stopping = false
        status = "正在连接 Mac…"
        list = Connection(null, { message ->
            if (message is Message.Displays) runOnUiThread {
                if (!stopping) {
                    displays = message.list.sortedBy { it.x }
                    hidden.retainAll(displays.map { it.id }.toSet())
                    status = "没有可用的 Mac 显示器"
                    arrange()
                }
            }
        }, { runOnUiThread {
            if (!stopping) {
                status = "连接不到 Mac 发送端"
                displays = emptyList()
                arrange()
            }
        } }).also { it.start() }
        timer.postDelayed(stats, 5000)
        timer.postDelayed(saver, 2000)
    }

    // In the background the Mac would keep encoding and the panels decoding for no one.
    override fun onStop() {
        release()
        super.onStop()
    }

    // A finishing activity may lose its scene before onStop, so save the panels while they still exist.
    override fun onPause() {
        if (isFinishing) release()
        super.onPause()
    }

    private fun release() {
        if (stopping) return
        stopping = true
        timer.removeCallbacks(stats)
        timer.removeCallbacks(saver)
        list?.close()
        list = null
        sessions.values.forEach { it.save(); it.close() }
        sessions.clear()
        displays = emptyList()
        updateControls()
    }

    override fun onSceneReady() {
        super.onSceneReady()
        scene.setReferenceSpace(ReferenceSpace.LOCAL_FLOOR)
        scene.enablePassthrough(passthrough)
        Entity.create(listOf(
            Panel(CONTROL_PANEL), Transform(Pose(Vector3(0f, EYE_HEIGHT - 0.45f, 0.75f))),
            Grabbable(true, GrabbableType.PIVOT_Y),
        ))
        sceneReady = true
        arrange()
    }

    override fun registerPanels(): List<PanelRegistration> = listOf(
        ViewPanelRegistration(CONTROL_PANEL, { _, context -> controlView(context) }, {
            UIPanelSettings(shape = QuadShapeOptions(0.8f, 0.5f), display = DpDisplayOptions(800f, 500f, 240),
                rendering = UIPanelRenderOptions(PanelRenderMode.Layer()))
        }),
    )

    private fun controlView(context: Context): View {
        val pad = (16 * context.resources.displayMetrics.density).roundToInt()
        val background = button(context, "") {}.apply {
            fun label() { text = if (passthrough) "背景：透视" else "背景：暗" }
            label()
            setOnClickListener {
                passthrough = !passthrough
                scene.enablePassthrough(passthrough)
                label()
            }
        }
        val reset = button(context, "重置布局") {
            layout.clear()
            sessions.values.forEach { it.close() }
            sessions.clear()
            arrange()
        }
        listStatus = TextView(context).apply { gravity = Gravity.CENTER; setTextColor(Color.LTGRAY) }
        rows = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        updateControls()
        return LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(0xF0202124.toInt())
            setPadding(pad, pad, pad, pad)
            addView(LinearLayout(context).apply {
                gravity = Gravity.CENTER_VERTICAL
                addView(TextView(context).apply { text = "Mac 显示器"; textSize = 22f; setTextColor(Color.WHITE) },
                    LinearLayout.LayoutParams(0, -2, 1f))
                addView(background)
                addView(reset)
            })
            addView(rows, LinearLayout.LayoutParams(-1, 0, 1f))
            addView(listStatus)
        }
    }

    private fun button(context: Context, label: String, action: () -> Unit) = Button(context).apply {
        text = label
        isAllCaps = false
        setOnClickListener { action() }
    }

    private fun updateControls() {
        val container = rows ?: return
        val context = container.context
        container.removeAllViews()
        for (d in displays) {
            val panel = sessions[d.id]
            val row = LinearLayout(context).apply { gravity = Gravity.CENTER_VERTICAL }
            row.addView(TextView(context).apply {
                text = "${d.name}\n${d.width}×${d.height} 点 · ${if (d.virtual) "虚拟屏" else "系统屏"}"
                setTextColor(Color.WHITE)
                textSize = 15f
            }, LinearLayout.LayoutParams(0, -2, 1f))
            if (panel != null) {
                row.addView(button(context, if (panel.curved) "曲面" else "平面") { panel.toggleCurved() })
                row.addView(button(context, "小") { panel.resize(1 / 1.1f) })
                row.addView(button(context, "大") { panel.resize(1.1f) })
                row.addView(button(context, "近") { panel.push(-0.15f) })
                row.addView(button(context, "远") { panel.push(0.15f) })
            }
            row.addView(button(context, if (d.id in hidden) "显示" else "隐藏") {
                if (!hidden.add(d.id)) hidden.remove(d.id)
                arrange()
            })
            container.addView(row)
        }
        listStatus?.text = status
        listStatus?.visibility = if (displays.isEmpty()) View.VISIBLE else View.GONE
    }

    private fun arrange() {
        if (!sceneReady) return
        val visible = displays.filter { it.id !in hidden }
        val desired = visible.associateBy { it.id }
        for ((id, panel) in sessions.toMap()) {
            val next = desired[id]
            if (next == null || !panel.matchesDimensions(next)) {
                sessions.remove(id)
                panel.save()
                panel.close()
            }
        }
        // Displays without a remembered placement go on an arc in macOS arrangement order.
        val gap = Math.toRadians(1.0)
        fun arc(d: MacDisplay) = (d.width * METERS_PER_POINT / DISTANCE).toDouble()
        var edge = -(visible.sumOf(::arc) + gap * (visible.size - 1)) / 2
        for (d in visible) {
            val angle = edge + arc(d) / 2
            edge += arc(d) + gap
            if (d.id in sessions) continue
            val placement = layout[d.name] ?: Placement(
                (sin(angle) * DISTANCE).toFloat(), EYE_HEIGHT, (cos(angle) * DISTANCE).toFloat(),
                0f, Math.toDegrees(angle).toFloat(), 0f, 1f, true,
            )
            sessions[d.id] = DisplayPanel(d, placement)
        }
        updateControls()
    }

    private inner class DisplayPanel(private val display: MacDisplay, private var placement: Placement) {
        private val panelId = nextPanelId++
        private var closed = false
        private var entity: Entity? = null
        private var connection: Connection? = null
        var decoder: DisplayDecoder? = null
            private set
        val curved get() = placement.curved

        init {
            val width = display.width * METERS_PER_POINT
            val height = display.height * METERS_PER_POINT
            registerPanel(VideoSurfacePanelRegistration(panelId,
                surfaceConsumer = { _, surface -> runOnUiThread { attach(surface) } },
                settingsCreator = {
                    MediaPanelSettings(
                        shape = if (placement.curved) CylinderShapeOptions(DISTANCE, width, height)
                            else QuadShapeOptions(width, height),
                        display = PixelDisplayOptions(display.pixelWidth, display.pixelHeight),
                        rendering = MediaPanelRenderOptions(layerFilters = LayerFilters.HIGHEST_QUALITY),
                    )
                }))
            val components = mutableListOf(
                Panel(panelId), transform(), Scale(Vector3(placement.scale)), Grabbable(true, GrabbableType.PIVOT_Y),
            )
            // ISDK hit-tests a cylinder panel as a flat quad unless told its radius.
            if (placement.curved) components += IsdkCurvedPanel(DISTANCE)
            entity = Entity.create(components)
            Log.i("OrchardVR", "panel display=${display.id} name=${display.name} pixels=" +
                "${display.pixelWidth}x${display.pixelHeight} placement=$placement")
        }

        private fun transform() = Transform(Pose(Vector3(placement.x, placement.y, placement.z),
            Quaternion(placement.pitch, placement.yaw, placement.roll)))

        fun matchesDimensions(d: MacDisplay) = display.width == d.width && display.height == d.height &&
            display.pixelWidth == d.pixelWidth && display.pixelHeight == d.pixelHeight

        /** Reads the current pose (it may have been grabbed) and remembers it if it moved. */
        fun save() {
            val pose = entity?.getComponent<Transform>()?.transform ?: return
            val euler = pose.q.toEuler()
            val next = placement.copy(x = pose.t.x, y = pose.t.y, z = pose.t.z,
                pitch = euler.x, yaw = euler.y, roll = euler.z)
            if (next != placement || layout[display.name] == null) {
                placement = next
                layout[display.name] = placement
            }
        }

        fun resize(factor: Float) {
            save()
            placement = placement.copy(scale = (placement.scale * factor).coerceIn(0.3f, 3f))
            entity?.setComponent(Scale(Vector3(placement.scale)))
            layout[display.name] = placement
        }

        /** Moves the panel straight away from (or toward) the viewer's standing point. */
        fun push(meters: Float) {
            save()
            val distance = hypot(placement.x, placement.z)
            if (distance < 0.01f) return
            val next = (distance + meters).coerceIn(0.5f, 6f) / distance
            placement = placement.copy(x = placement.x * next, z = placement.z * next)
            entity?.setComponent(transform())
            layout[display.name] = placement
        }

        fun toggleCurved() {
            save()
            layout[display.name] = placement.copy(curved = !placement.curved)
            sessions.remove(display.id)
            close()
            arrange()
        }

        private fun attach(surface: Surface) {
            if (closed) return
            connection?.close()
            decoder?.close()
            lateinit var peer: Connection
            val video = DisplayDecoder(display.id, surface) { peer.send(Protocol.keyframe(display.id)) }
            peer = Connection(display.id, video::accept, video::disconnected)
            decoder = video
            connection = peer
            peer.start()
        }

        fun close() {
            closed = true
            connection?.close()
            decoder?.close()
            entity?.destroy()
            panelRegistrations.remove(panelId)
            systemManager.findSystem<PanelCreationSystem>().panelCreator.remove(panelId)
        }
    }

    override fun onDestroy() {
        release()
        super.onDestroy()
    }
}

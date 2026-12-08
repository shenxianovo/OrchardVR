package dev.questwindows

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.ArrayAdapter
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.TextView
import com.meta.spatial.core.Entity
import com.meta.spatial.core.Pose
import com.meta.spatial.core.Quaternion
import com.meta.spatial.core.SpatialFeature
import com.meta.spatial.core.Vector3
import com.meta.spatial.runtime.LayerFilters
import com.meta.spatial.runtime.ReferenceSpace
import com.meta.spatial.toolkit.AppSystemActivity
import com.meta.spatial.toolkit.CylinderShapeOptions
import com.meta.spatial.toolkit.Grabbable
import com.meta.spatial.toolkit.GrabbableType
import com.meta.spatial.toolkit.Panel
import com.meta.spatial.toolkit.PanelCreationSystem
import com.meta.spatial.toolkit.PanelRegistration
import com.meta.spatial.toolkit.PanelRenderMode
import com.meta.spatial.toolkit.DpDisplayOptions
import com.meta.spatial.toolkit.QuadShapeOptions
import com.meta.spatial.toolkit.Transform
import com.meta.spatial.toolkit.UIPanelRenderOptions
import com.meta.spatial.toolkit.UIPanelSettings
import com.meta.spatial.toolkit.ViewPanelRegistration
import com.meta.spatial.vr.VRFeature
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/** One immersive space: a window list panel plus one compositor-layer panel per opened Mac window. */
class WorkspaceActivity : AppSystemActivity() {
    private companion object {
        const val LIST_PANEL = 0x51570001
        // About 22 Mac points per degree at DISTANCE: the text size that read comfortably in the 2D panels.
        const val METERS_PER_POINT = 0.0014f
        const val DISTANCE = 1.6f
        const val EYE_HEIGHT = 1.15f
        const val MAX_PIXELS = 4096
        val SLOTS = floatArrayOf(0f, -38f, 38f, -76f, 76f, 0f, -38f, 38f)
    }

    private val sessions = linkedMapOf<Long, WindowSession>()
    private var windows = emptyList<MacWindow>()
    private var curved = false
    private var passthrough = false
    private var nextPanelId = 0x51571000
    private var nextSlot = 0
    private lateinit var list: Connection
    private val adapter by lazy { LightAdapter(this) }
    private var listStatus: TextView? = null
    private val timer = Handler(Looper.getMainLooper())
    private val stats = object : Runnable {
        override fun run() {
            sessions.values.forEach { it.decoder.logStats() }
            timer.postDelayed(this, 5000)
        }
    }

    override fun registerFeatures(): List<SpatialFeature> = listOf(VRFeature(this))

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        list = Connection(null, { message ->
            if (message is Message.Windows) runOnUiThread { showWindows(message.list, "没有可用的 Mac 窗口") }
        }, { runOnUiThread { showWindows(emptyList(), "连接不到 Mac 发送端") } })
        list.start()
        timer.postDelayed(stats, 5000)
    }

    override fun onSceneReady() {
        super.onSceneReady()
        scene.setReferenceSpace(ReferenceSpace.LOCAL_FLOOR)
        scene.enablePassthrough(passthrough)
        Entity.create(listOf(
            Panel(LIST_PANEL),
            Transform(Pose(Vector3(0f, EYE_HEIGHT - 0.45f, 0.75f))),
            Grabbable(true, GrabbableType.PIVOT_Y),
        ))
    }

    override fun registerPanels(): List<PanelRegistration> = listOf(
        ViewPanelRegistration(LIST_PANEL, { _, context -> listView(context) }, {
            UIPanelSettings(
                shape = QuadShapeOptions(0.6f, 0.45f),
                display = DpDisplayOptions(640f, 480f, 240),
                rendering = UIPanelRenderOptions(PanelRenderMode.Layer()),
            )
        }),
    )

    private fun listView(context: Context): View {
        val density = context.resources.displayMetrics.density
        val pad = (16 * density).roundToInt()
        val curve = Button(context)
        val background = Button(context)
        fun label() {
            curve.text = if (curved) "新面板：曲面" else "新面板：平面"
            background.text = if (passthrough) "背景：透视" else "背景：暗"
        }
        curve.setOnClickListener { curved = !curved; label() }
        background.setOnClickListener {
            passthrough = !passthrough
            scene.enablePassthrough(passthrough)
            label()
        }
        label()
        val status = TextView(context).apply {
            text = "正在连接 Mac…"
            gravity = Gravity.CENTER
            setTextColor(Color.LTGRAY)
        }
        listStatus = status
        val items = ListView(context).apply {
            adapter = this@WorkspaceActivity.adapter
            setOnItemClickListener { _, _, index, _ -> windows.getOrNull(index)?.let(::toggle) }
        }
        return LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(0xF0202124.toInt())
            setPadding(pad, pad, pad, pad)
            addView(TextView(context).apply { text = "Mac 窗口"; textSize = 22f; setTextColor(Color.WHITE) })
            addView(LinearLayout(context).apply {
                addView(curve)
                addView(background)
            })
            addView(items, LinearLayout.LayoutParams(-1, 0, 1f))
            addView(status)
        }
    }

    private fun showWindows(items: List<MacWindow>, emptyText: String) {
        windows = items
        adapter.clear()
        adapter.addAll(items.map { (if (it.id in sessions) "● " else "") + it.label })
        listStatus?.text = emptyText
        listStatus?.visibility = if (items.isEmpty()) View.VISIBLE else View.GONE
    }

    private fun toggle(window: MacWindow) {
        val open = sessions.remove(window.id)
        if (open != null) open.close() else sessions[window.id] = openWindow(window)
        showWindows(windows, listStatus?.text?.toString() ?: "")
    }

    private fun openWindow(window: MacWindow): WindowSession {
        val panelId = nextPanelId++
        val scale = min(1.0, MAX_PIXELS / (maxOf(window.width, window.height) * window.scale))
        val pixelWidth = (window.width * window.scale * scale).roundToInt()
        val pixelHeight = (window.height * window.scale * scale).roundToInt()
        val width = window.width * METERS_PER_POINT
        val height = window.height * METERS_PER_POINT
        val shape = if (curved) CylinderShapeOptions(DISTANCE, width, height) else QuadShapeOptions(width, height)
        val session = WindowSession(window)
        registerPanel(ViewPanelRegistration(panelId, { _, context -> session.view(context) }, {
            UIPanelSettings(
                shape = shape,
                // At 160 dpi one dp is one texture pixel, so the panel texture matches the Mac frame.
                display = DpDisplayOptions(pixelWidth.toFloat(), pixelHeight.toFloat(), 160),
                rendering = UIPanelRenderOptions(PanelRenderMode.Layer(filters = LayerFilters.HIGHEST_QUALITY)),
            )
        }))
        val yaw = SLOTS[nextSlot++ % SLOTS.size]
        val radians = Math.toRadians(yaw.toDouble())
        val position = Vector3((sin(radians) * DISTANCE).toFloat(), EYE_HEIGHT, (cos(radians) * DISTANCE).toFloat())
        session.entity = Entity.create(listOf(
            Panel(panelId),
            Transform(Pose(position, Quaternion(0f, yaw, 0f))),
            Grabbable(true, GrabbableType.PIVOT_Y),
        ))
        session.panelId = panelId
        Log.i("QW", "open id=${window.id} panel=$panelId pixels=${pixelWidth}x$pixelHeight " +
            "meters=${width}x$height curved=$curved yaw=$yaw")
        return session
    }

    private fun unregister(panelId: Int) {
        panelRegistrations.remove(panelId)
        systemManager.findSystem<PanelCreationSystem>().panelCreator.remove(panelId)
    }

    override fun onDestroy() {
        timer.removeCallbacks(stats)
        list.close()
        sessions.values.forEach { it.close() }
        sessions.clear()
        super.onDestroy()
    }

    private inner class WindowSession(window: MacWindow) {
        private val id = window.id
        var entity: Entity? = null
        var panelId = 0
        private var picture: WindowView? = null
        private var status: TextView? = null
        private var windowClosed = false
        val decoder = FrameDecoder(id, ::render)
        private val connection = Connection(id, { message ->
            when (message) {
                is Message.Windows -> {
                    windowClosed = message.list.none { it.id == id }
                    if (windowClosed) show("Mac 窗口已关闭")
                }
                is Message.Frame -> if (!windowClosed && message.id == id) decoder.offer(message)
                is Message.Closed -> if (message.id == id) {
                    windowClosed = true
                    show("Mac 窗口已关闭")
                }
                is Message.Hello -> Unit
            }
        }, { show("连接不到 Mac 发送端") }).also { it.start() }

        fun view(context: Context): View {
            val view = WindowView(context, id) { connection.send(it) }
            val text = TextView(context).apply {
                text = "等待 Mac 窗口画面…"
                gravity = Gravity.CENTER
                textSize = 28f
                setTextColor(Color.LTGRAY)
            }
            picture = view
            status = text
            return FrameLayout(context).apply {
                setBackgroundColor(Color.BLACK)
                addView(view)
                addView(text)
            }
        }

        private fun show(text: String) {
            decoder.reset()
            runOnUiThread {
                picture?.setFrame(null)
                status?.text = text
                status?.visibility = View.VISIBLE
            }
        }

        private fun render(bitmap: Bitmap) {
            picture?.setFrame(bitmap)
            status?.visibility = View.GONE
        }

        fun close() {
            connection.close()
            decoder.close()
            picture?.cancelGesture()
            entity?.destroy()
            unregister(panelId)
        }
    }

    private class LightAdapter(context: Context) : ArrayAdapter<String>(context, android.R.layout.simple_list_item_1) {
        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View =
            (super.getView(position, convertView, parent) as TextView).apply {
                setTextColor(Color.WHITE)
                textSize = 18f
            }
    }
}

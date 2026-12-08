package dev.orchardvr

import android.content.Context
import org.json.JSONObject

/** Where one display sits in the room. Position in meters, rotation as Euler degrees (pitch, yaw, roll). */
internal data class Placement(
    val x: Float, val y: Float, val z: Float,
    val pitch: Float, val yaw: Float, val roll: Float,
    val scale: Float, val curved: Boolean,
)

/**
 * Remembers each display's placement by name. Display IDs change whenever the Mac app recreates
 * its virtual displays, but names ("OrchardScreen", "OrchardVR 1") stay the same.
 */
internal class Layout(context: Context) {
    private val prefs = context.getSharedPreferences("layout", Context.MODE_PRIVATE)

    operator fun get(name: String): Placement? = prefs.getString(name, null)?.let {
        val o = JSONObject(it)
        Placement(
            o.getDouble("x").toFloat(), o.getDouble("y").toFloat(), o.getDouble("z").toFloat(),
            o.getDouble("pitch").toFloat(), o.getDouble("yaw").toFloat(), o.getDouble("roll").toFloat(),
            o.getDouble("scale").toFloat(), o.getBoolean("curved"),
        )
    }

    operator fun set(name: String, p: Placement) {
        val json = JSONObject()
            .put("x", p.x).put("y", p.y).put("z", p.z)
            .put("pitch", p.pitch).put("yaw", p.yaw).put("roll", p.roll)
            .put("scale", p.scale).put("curved", p.curved)
        prefs.edit().putString(name, json.toString()).apply()
    }

    fun clear() = prefs.edit().clear().apply()
}

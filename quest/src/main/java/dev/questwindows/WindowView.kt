package dev.questwindows

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PointF
import android.graphics.RectF
import android.util.Log
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import kotlin.math.hypot
import kotlin.math.min

internal class WindowView(context: Context, private val id: Long, private val send: (Outgoing) -> Unit) : View(context) {
    private companion object {
        const val SCROLL_POINTS = 40f
        const val LONG_PRESS_MS = 500L
        const val DRAG_INTERVAL_NS = 16_666_667L
    }

    private var bitmap: Bitmap? = null
    private val content = RectF()
    private val filter = Paint(Paint.FILTER_BITMAP_FLAG)
    private val slop = ViewConfiguration.get(context).scaledTouchSlop
    private var pointerId = -1
    private var down = PointF()
    private var last = PointF()
    private var touchX = 0f
    private var touchY = 0f
    private var dragging = false
    private var rightClicked = false
    private var lastDrag = 0L
    private val longPress = Runnable {
        if (pointerId >= 0 && !dragging) {
            rightClicked = true
            pointer(Protocol.DOWN, Protocol.RIGHT, down)
            pointer(Protocol.UP, Protocol.RIGHT, down)
        }
    }

    fun setFrame(frame: Bitmap?) {
        val changed = frame?.width != bitmap?.width || frame?.height != bitmap?.height
        bitmap = frame
        if (changed) fit()
        invalidate()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) = fit()

    private fun fit() {
        cancelGesture()
        content.setEmpty()
        val frame = bitmap ?: return
        val scale = min(width.toFloat() / frame.width, height.toFloat() / frame.height)
        val w = frame.width * scale
        val h = frame.height * scale
        content.set((width - w) / 2, (height - h) / 2, (width + w) / 2, (height + h) / 2)
        Log.i("QW", "layout id=$id view=${width}x$height density=${resources.displayMetrics.density} content=$content")
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(Color.BLACK)
        bitmap?.let { canvas.drawBitmap(it, null, content, filter) }
    }

    private fun position(x: Float, y: Float) = PointF(
        ((x - content.left) / content.width()).coerceIn(0f, 1f),
        ((y - content.top) / content.height()).coerceIn(0f, 1f),
    )

    private fun pointer(action: Int, button: Int, at: PointF) {
        send(Protocol.pointer(id, action, button, at.x, at.y))
    }

    fun cancelGesture() {
        if (dragging) pointer(Protocol.UP, Protocol.LEFT, last)
        clearGesture()
    }

    private fun clearGesture() {
        removeCallbacks(longPress)
        pointerId = -1
        dragging = false
        rightClicked = false
    }

    private fun updateMove(x: Float, y: Float) {
        last = position(x, y)
        if (rightClicked) return
        if (!dragging && hypot(x - touchX, y - touchY) > slop) {
            removeCallbacks(longPress)
            pointer(Protocol.DOWN, Protocol.LEFT, down)
            dragging = true
            lastDrag = 0
        }
        val now = System.nanoTime()
        if (dragging && now - lastDrag >= DRAG_INTERVAL_NS) {
            pointer(Protocol.DRAG, Protocol.LEFT, last)
            lastDrag = now
        }
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            cancelGesture()
            if (!content.contains(event.x, event.y)) return false
            touchX = event.x
            touchY = event.y
            down = position(touchX, touchY)
            last = down
            pointerId = event.getPointerId(0)
            postDelayed(longPress, LONG_PRESS_MS)
            return true
        }
        if (pointerId < 0) return false
        val index = event.findPointerIndex(pointerId)
        when (event.actionMasked) {
            MotionEvent.ACTION_CANCEL -> cancelGesture()
            MotionEvent.ACTION_MOVE -> if (index >= 0) updateMove(event.getX(index), event.getY(index))
            MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP -> if (event.actionIndex == index) {
                val at = position(event.getX(index), event.getY(index))
                if (!rightClicked) {
                    if (!dragging) pointer(Protocol.DOWN, Protocol.LEFT, down)
                    pointer(Protocol.UP, Protocol.LEFT, at)
                    if (!dragging) performClick()
                }
                clearGesture()
            }
        }
        return true
    }

    override fun performClick(): Boolean {
        super.performClick()
        return true
    }

    override fun onGenericMotionEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_SCROLL && content.contains(event.x, event.y)) {
            val at = position(event.x, event.y)
            val dx = event.getAxisValue(MotionEvent.AXIS_HSCROLL) * SCROLL_POINTS
            val dy = -event.getAxisValue(MotionEvent.AXIS_VSCROLL) * SCROLL_POINTS
            send(Protocol.scroll(id, at.x, at.y, dx, dy))
            return true
        }
        return super.onGenericMotionEvent(event)
    }
}

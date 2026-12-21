package dev.mactouch.kiosk

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.LayerDrawable
import android.hardware.input.InputManager
import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.os.Bundle
import android.text.InputType
import android.util.Log
import android.view.Gravity
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.PointerIcon
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.OutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * M2/M3 Kiosk MainActivity:
 * - Immersive fullscreen + KEEP_SCREEN_ON + systemGestureExclusionRects
 * - UDP Annex-B HEVC/H.264 fragment reassembly -> MediaCodec KEY_LOW_LATENCY=1 decoder
 * - Raw MotionEvent + historical points -> little-endian binary UDP touch uplink
 */
class MainActivity : Activity(), SurfaceHolder.Callback, InputManager.InputDeviceListener {

    private lateinit var surfaceView: SurfaceView
    private lateinit var statusOverlay: TextView
    private lateinit var imeView: ImeInputView
    private lateinit var topBarHost: FrameLayout
    private lateinit var glassBar: LinearLayout
    private lateinit var collapseHandle: View
    private lateinit var kbPillBtn: TextView
    private lateinit var ctrlBtn: TextView
    private lateinit var optBtn: TextView
    private lateinit var cmdBtn: TextView
    private var imeVisible = false
    private var barExpanded = true
    private var showShortcutBar = true
    private var autoHideKbOnHw = true
    private var glassOpacityPct = 68
    private var stickyCtrl = false
    private var stickyOpt = false
    private var stickyCmd = false
    private var inputManager: InputManager? = null
    private val touchExecutor = Executors.newSingleThreadExecutor()
    private val running = AtomicBoolean(false)

    private var touchSocket: DatagramSocket? = null
    private var videoSocket: DatagramSocket? = null
    @Volatile private var tcpSocket: Socket? = null
    @Volatile private var tcpOut: OutputStream? = null
    private var videoThread: Thread? = null
    private var drainThread: Thread? = null
    private var decoder: MediaCodec? = null
    private var currentSurface: Surface? = null
    private var currentMime: String = MediaFormat.MIMETYPE_VIDEO_HEVC

    private var macHost: String = "127.0.0.1"
    private var videoPort: Int = 19000
    private var touchPort: Int = 19001

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        loadSettings()

        val root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }

        surfaceView = SurfaceView(this).apply {
            holder.addCallback(this@MainActivity)
            pointerIcon = PointerIcon.getSystemIcon(this@MainActivity, PointerIcon.TYPE_NULL)
            setOnTouchListener { view, event ->
                if (isMouseOrTrackpadEvent(event)) {
                    handleMouseEvent(view, event)
                } else {
                    handleRawTouch(view, event)
                }
                true
            }
            setOnGenericMotionListener { view, event ->
                handleMouseGenericMotion(view, event)
            }
        }
        root.addView(
            surfaceView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
        )

        statusOverlay = TextView(this).apply {
            text = "MacTouch Kiosk — Waiting for stream on UDP :$videoPort (host $macHost:$touchPort)"
            setTextColor(Color.LTGRAY)
            textSize = 13f
            setPadding(24, 24, 24, 24)
            setOnLongClickListener {
                startActivity(Intent(this@MainActivity, SettingsActivity::class.java))
                true
            }
        }
        root.addView(statusOverlay)

        imeView = ImeInputView(this).apply {
            isFocusable = true
            isFocusableInTouchMode = true
        }
        root.addView(imeView, FrameLayout.LayoutParams(1, 1))

        buildLiquidGlassTopBar(root)

        inputManager = getSystemService(Context.INPUT_SERVICE) as? InputManager
        inputManager?.registerInputDeviceListener(this, null)

        setContentView(root)
        applyImmersiveAndGestureExclusion(root)
        refreshTopBarState()
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun makeLiquidGlassCapsule(opacityPct: Int, radiusDp: Int = 22): LayerDrawable {
        val f = opacityPct.coerceIn(10, 100) / 100f
        val topA = (f * 0x58).toInt().coerceIn(0x10, 0x70)
        val botA = (f * 0x38).toInt().coerceIn(0x0A, 0x50)
        val rimA = (f * 0xA8).toInt().coerceIn(0x28, 0xCC)
        val shadowA = (f * 0x44).toInt().coerceIn(0x10, 0x58)

        val baseFill = GradientDrawable(
            GradientDrawable.Orientation.TOP_BOTTOM,
            intArrayOf(
                (shadowA shl 24) or 0x0F1522,
                (botA shl 24) or 0x162030
            )
        ).apply {
            cornerRadius = dp(radiusDp).toFloat()
        }

        val specularSheen = GradientDrawable(
            GradientDrawable.Orientation.TOP_BOTTOM,
            intArrayOf(
                (topA shl 24) or 0xFFFFFF,
                ((topA / 4) shl 24) or 0xE8F2FF,
                0x00FFFFFF
            )
        ).apply {
            cornerRadius = dp(radiusDp).toFloat()
            setStroke(dp(1), (rimA shl 24) or 0xFFFFFF)
        }

        return LayerDrawable(arrayOf(baseFill, specularSheen))
    }

    private fun makeGlassKeyBg(active: Boolean): GradientDrawable {
        val f = glassOpacityPct.coerceIn(10, 100) / 100f
        return GradientDrawable().apply {
            if (active) {
                setColor(0xB80A84FF.toInt())
                setStroke(dp(1), 0xDD99CCFF.toInt())
            } else {
                val fillA = (f * 0x26).toInt().coerceIn(0x0A, 0x38)
                val strokeA = (f * 0x50).toInt().coerceIn(0x18, 0x70)
                setColor((fillA shl 24) or 0xFFFFFF)
                setStroke(dp(1), (strokeA shl 24) or 0xFFFFFF)
            }
            cornerRadius = dp(14).toFloat()
        }
    }

    private fun buildLiquidGlassTopBar(root: FrameLayout) {
        topBarHost = FrameLayout(this)

        // Slim collapsed glass grabber pill (iOS 26+ floating handle)
        collapseHandle = View(this).apply {
            background = makeLiquidGlassCapsule(glassOpacityPct, radiusDp = 8)
            setOnClickListener {
                barExpanded = true
                refreshTopBarState()
            }
        }
        val handleLp = FrameLayout.LayoutParams(dp(56), dp(6), Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply {
            topMargin = dp(4)
        }
        topBarHost.addView(collapseHandle, handleLp)

        // Expanded iOS 26+ Liquid Glass capsule bar
        glassBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(10), dp(5), dp(10), dp(5))
            elevation = dp(10).toFloat()
            background = makeLiquidGlassCapsule(glassOpacityPct, radiusDp = 22)
        }

        fun addKey(label: String, onClick: () -> Unit): TextView {
            val tv = TextView(this).apply {
                text = label
                setTextColor(Color.WHITE)
                textSize = 12.5f
                typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
                gravity = Gravity.CENTER
                setPadding(dp(11), dp(5), dp(11), dp(5))
                background = makeGlassKeyBg(false)
                setOnClickListener { onClick() }
            }
            val lp = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply {
                marginStart = dp(3)
                marginEnd = dp(3)
            }
            glassBar.addView(tv, lp)
            return tv
        }

        // Draggable grip on left of Liquid Glass capsule (drag anywhere, double-tap to snap back)
        var dragStartRawX = 0f
        var dragStartRawY = 0f
        var dragStartTx = 0f
        var dragStartTy = 0f
        var lastGripTapMs = 0L
        val gripView = TextView(this).apply {
            text = "⋮⋮"
            setTextColor(0xCCFFFFFF.toInt())
            textSize = 13f
            gravity = Gravity.CENTER
            setPadding(dp(8), dp(5), dp(6), dp(5))
            setOnTouchListener { _, ev ->
                when (ev.actionMasked) {
                    MotionEvent.ACTION_DOWN -> {
                        val now = System.currentTimeMillis()
                        if (now - lastGripTapMs < 320L) {
                            glassBar.animate().translationX(0f).translationY(0f).setDuration(180).start()
                        }
                        lastGripTapMs = now
                        dragStartRawX = ev.rawX
                        dragStartRawY = ev.rawY
                        dragStartTx = glassBar.translationX
                        dragStartTy = glassBar.translationY
                        true
                    }
                    MotionEvent.ACTION_MOVE -> {
                        glassBar.translationX = dragStartTx + (ev.rawX - dragStartRawX)
                        glassBar.translationY = dragStartTy + (ev.rawY - dragStartRawY)
                        true
                    }
                    else -> true
                }
            }
        }
        glassBar.addView(gripView)

        addKey("Esc") { sendKeyAsync(0x29) }
        addKey("Tab") { sendKeyAsync(0x2B) }
        ctrlBtn = addKey("⌃") {
            stickyCtrl = !stickyCtrl
            sendKeyAsync(0xE0, down = if (stickyCtrl) 1 else 0)
            ctrlBtn.background = makeGlassKeyBg(stickyCtrl)
        }
        optBtn = addKey("⌥") {
            stickyOpt = !stickyOpt
            sendKeyAsync(0xE2, down = if (stickyOpt) 1 else 0)
            optBtn.background = makeGlassKeyBg(stickyOpt)
        }
        cmdBtn = addKey("⌘") {
            stickyCmd = !stickyCmd
            sendKeyAsync(0xE3, down = if (stickyCmd) 1 else 0)
            cmdBtn.background = makeGlassKeyBg(stickyCmd)
        }
        addKey("⌘Space") {
            sendKeyAsync(0xE3, down = 1)
            sendKeyAsync(0x2C, down = 2)
            sendKeyAsync(0xE3, down = 0)
        }
        kbPillBtn = addKey("⌨") { toggleSoftKeyboard() }
        addKey("⚙") {
            startActivity(Intent(this@MainActivity, SettingsActivity::class.java))
        }
        addKey("▴") {
            barExpanded = false
            refreshTopBarState()
        }

        val barLp = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.WRAP_CONTENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.TOP or Gravity.CENTER_HORIZONTAL
        ).apply {
            topMargin = dp(40) // sits cleanly beneath Dynamic Island
        }
        topBarHost.addView(glassBar, barLp)

        root.addView(
            topBarHost,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.TOP
            )
        )
    }

    private fun hasHardwareKeyboard(): Boolean {
        val cfg = resources.configuration
        if (cfg.keyboard != Configuration.KEYBOARD_NOKEYS &&
            cfg.hardKeyboardHidden == Configuration.HARDKEYBOARDHIDDEN_NO
        ) {
            return true
        }
        val im = inputManager ?: return false
        for (id in im.inputDeviceIds) {
            val dev = im.getInputDevice(id) ?: continue
            if (!dev.isVirtual &&
                dev.keyboardType == InputDevice.KEYBOARD_TYPE_ALPHABETIC &&
                (dev.sources and InputDevice.SOURCE_KEYBOARD) == InputDevice.SOURCE_KEYBOARD
            ) {
                return true
            }
        }
        return false
    }

    private fun refreshTopBarState() {
        if (!::topBarHost.isInitialized) return
        if (!showShortcutBar) {
            topBarHost.visibility = View.GONE
            return
        }
        topBarHost.visibility = View.VISIBLE
        glassBar.background = makeLiquidGlassCapsule(glassOpacityPct, radiusDp = 22)
        collapseHandle.background = makeLiquidGlassCapsule(glassOpacityPct, radiusDp = 8)
        ctrlBtn.background = makeGlassKeyBg(stickyCtrl)
        optBtn.background = makeGlassKeyBg(stickyOpt)
        cmdBtn.background = makeGlassKeyBg(stickyCmd)

        val hideKb = autoHideKbOnHw && hasHardwareKeyboard()
        kbPillBtn.visibility = if (hideKb) View.GONE else View.VISIBLE

        if (barExpanded) {
            collapseHandle.visibility = View.GONE
            glassBar.visibility = View.VISIBLE
            glassBar.alpha = 0.85f
            glassBar.animate().alpha(1f).setDuration(140).start()
        } else {
            glassBar.visibility = View.GONE
            collapseHandle.visibility = View.VISIBLE
        }
    }

    override fun onInputDeviceAdded(deviceId: Int) = runOnUiThread { refreshTopBarState() }
    override fun onInputDeviceRemoved(deviceId: Int) = runOnUiThread { refreshTopBarState() }
    override fun onInputDeviceChanged(deviceId: Int) = runOnUiThread { refreshTopBarState() }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        refreshTopBarState()
    }

    override fun onResume() {
        super.onResume()
        loadSettings()
        applyImmersiveAndGestureExclusion(window.decorView)
        refreshTopBarState()
        touchExecutor.execute {
            if (touchSocket == null) touchSocket = DatagramSocket()
        }
    }

    override fun onPause() {
        super.onPause()
        stopVideoPipeline()
    }

    override fun onDestroy() {
        super.onDestroy()
        inputManager?.unregisterInputDeviceListener(this)
        stopVideoPipeline()
        touchSocket?.close()
        touchSocket = null
        touchExecutor.shutdownNow()
    }

    private fun loadSettings() {
        val prefs = getSharedPreferences("mactouch_prefs", MODE_PRIVATE)
        intent?.getStringExtra("mac_host")?.takeIf { it.isNotBlank() }?.let {
            prefs.edit().putString("mac_host", it).apply()
        }
        if (intent?.hasExtra("video_port") == true) {
            prefs.edit().putInt("video_port", intent.getIntExtra("video_port", 19000)).apply()
        }
        if (intent?.hasExtra("touch_port") == true) {
            prefs.edit().putInt("touch_port", intent.getIntExtra("touch_port", 19001)).apply()
        }
        macHost = prefs.getString("mac_host", "127.0.0.1") ?: "127.0.0.1"
        videoPort = prefs.getInt("video_port", 19000)
        touchPort = prefs.getInt("touch_port", 19001)
        showShortcutBar = prefs.getBoolean("show_shortcut_bar", true)
        autoHideKbOnHw = prefs.getBoolean("auto_hide_kb_on_hw", true)
        glassOpacityPct = prefs.getInt("glass_opacity", 68).coerceIn(10, 100)
    }

    private fun applyImmersiveAndGestureExclusion(root: View) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.setDecorFitsSystemWindows(false)
            window.insetsController?.let { controller ->
                controller.hide(WindowInsets.Type.statusBars() or WindowInsets.Type.navigationBars())
                controller.systemBarsBehavior =
                    WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
        }
        root.post {
            val w = root.width
            val h = root.height
            if (w > 0 && h > 0) {
                val stripW = (48 * resources.displayMetrics.density).toInt()
                root.systemGestureExclusionRects = listOf(
                    Rect(0, 0, stripW, h),
                    Rect(w - stripW, 0, w, h)
                )
            }
        }
    }

    private fun isMouseOrTrackpadEvent(event: MotionEvent): Boolean {
        if (event.pointerCount <= 0) return false
        val tool = event.getToolType(0)
        if (tool == MotionEvent.TOOL_TYPE_MOUSE) return true
        return event.isFromSource(InputDevice.SOURCE_MOUSE) && tool != MotionEvent.TOOL_TYPE_FINGER
    }

    private fun mapAndroidButtons(buttonState: Int): Int {
        var mask = 0
        if ((buttonState and MotionEvent.BUTTON_PRIMARY) != 0) mask = mask or 1
        if ((buttonState and MotionEvent.BUTTON_SECONDARY) != 0) mask = mask or 2
        if ((buttonState and MotionEvent.BUTTON_TERTIARY) != 0) mask = mask or 4
        if ((buttonState and MotionEvent.BUTTON_BACK) != 0) mask = mask or 8
        if ((buttonState and MotionEvent.BUTTON_FORWARD) != 0) mask = mask or 16
        return mask
    }

    private fun handleMouseEvent(view: View, event: MotionEvent) {
        val w = view.width.coerceAtLeast(1).toFloat()
        val h = view.height.coerceAtLeast(1).toFloat()
        val nx = (event.x / w).coerceIn(0f, 1f)
        val ny = (event.y / h).coerceIn(0f, 1f)
        var buttons = mapAndroidButtons(event.buttonState)
        if (event.actionMasked == MotionEvent.ACTION_DOWN && buttons == 0) {
            buttons = 1
        } else if (event.actionMasked == MotionEvent.ACTION_UP || event.actionMasked == MotionEvent.ACTION_CANCEL) {
            buttons = 0
        }
        sendUpstreamPacket(WireProtocol.encodePointerPacket(0, buttons, nx, ny, event.eventTime * 1000L))
    }

    private fun handleMouseGenericMotion(view: View, event: MotionEvent): Boolean {
        if (!isMouseOrTrackpadEvent(event)) return false
        val w = view.width.coerceAtLeast(1).toFloat()
        val h = view.height.coerceAtLeast(1).toFloat()
        return when (event.actionMasked) {
            MotionEvent.ACTION_HOVER_MOVE,
            MotionEvent.ACTION_HOVER_ENTER,
            MotionEvent.ACTION_HOVER_EXIT -> {
                val nx = (event.x / w).coerceIn(0f, 1f)
                val ny = (event.y / h).coerceIn(0f, 1f)
                val buttons = mapAndroidButtons(event.buttonState)
                sendUpstreamPacket(WireProtocol.encodePointerPacket(0, buttons, nx, ny, event.eventTime * 1000L))
                true
            }
            MotionEvent.ACTION_SCROLL -> {
                val dx = event.getAxisValue(MotionEvent.AXIS_HSCROLL) * 16f
                val dy = event.getAxisValue(MotionEvent.AXIS_VSCROLL) * 16f
                sendUpstreamPacket(WireProtocol.encodePointerPacket(1, 0, dx, dy, event.eventTime * 1000L))
                true
            }
            else -> false
        }
    }

    private fun handleRawTouch(view: View, event: MotionEvent) {
        val w = view.width.coerceAtLeast(1).toFloat()
        val h = view.height.coerceAtLeast(1).toFloat()
        val actionMasked = event.actionMasked
        val actionIndex = event.actionIndex

        for (hist in 0 until event.historySize) {
            val tsUs = event.getHistoricalEventTime(hist) * 1000L
            val pointers = ArrayList<WireProtocol.TouchPointer>(event.pointerCount)
            for (i in 0 until event.pointerCount) {
                pointers.add(
                    WireProtocol.TouchPointer(
                        slot = (event.getPointerId(i) and 0xFF).toByte(),
                        phase = WireProtocol.PHASE_MOVE,
                        toolType = event.getToolType(i).toByte(),
                        normX = (event.getHistoricalX(i, hist) / w).coerceIn(0f, 1f),
                        normY = (event.getHistoricalY(i, hist) / h).coerceIn(0f, 1f),
                        pressure = event.getHistoricalPressure(i, hist).coerceIn(0f, 1f),
                        major = event.getHistoricalTouchMajor(i, hist),
                        minor = event.getHistoricalTouchMinor(i, hist)
                    )
                )
            }
            sendTouchAsync(tsUs, pointers)
        }

        val nowUs = event.eventTime * 1000L
        val pointers = ArrayList<WireProtocol.TouchPointer>(event.pointerCount)
        for (i in 0 until event.pointerCount) {
            val phase = when {
                actionMasked == MotionEvent.ACTION_CANCEL -> WireProtocol.PHASE_CANCEL
                (actionMasked == MotionEvent.ACTION_DOWN || actionMasked == MotionEvent.ACTION_POINTER_DOWN) && i == actionIndex ->
                    WireProtocol.PHASE_DOWN
                (actionMasked == MotionEvent.ACTION_UP || actionMasked == MotionEvent.ACTION_POINTER_UP) && i == actionIndex ->
                    WireProtocol.PHASE_UP
                else -> WireProtocol.PHASE_MOVE
            }
            pointers.add(
                WireProtocol.TouchPointer(
                    slot = (event.getPointerId(i) and 0xFF).toByte(),
                    phase = phase,
                    toolType = event.getToolType(i).toByte(),
                    normX = (event.getX(i) / w).coerceIn(0f, 1f),
                    normY = (event.getY(i) / h).coerceIn(0f, 1f),
                    pressure = event.getPressure(i).coerceIn(0f, 1f),
                    major = event.getTouchMajor(i),
                    minor = event.getTouchMinor(i)
                )
            )
        }
        sendTouchAsync(nowUs, pointers)
    }

    private fun sendUpstreamPacket(payload: ByteArray) {
        touchExecutor.execute {
            try {
                val out = tcpOut
                if (out != null) {
                    val hdr = ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN).putInt(payload.size).array()
                    synchronized(out) {
                        out.write(hdr)
                        out.write(payload)
                        out.flush()
                    }
                    return@execute
                }
                val sock = touchSocket ?: return@execute
                val addr = InetAddress.getByName(macHost)
                sock.send(DatagramPacket(payload, payload.size, addr, touchPort))
            } catch (_: Exception) {
            }
        }
    }

    private fun sendTouchAsync(tsUs: Long, pointers: List<WireProtocol.TouchPointer>) {
        sendUpstreamPacket(WireProtocol.encodeTouchPacket(tsUs, pointers))
    }

    private fun sendKeyAsync(hidUsage: Int, down: Byte = 2, shift: Boolean = false) {
        sendUpstreamPacket(WireProtocol.encodeKeyPacket(hidUsage, down, shift))
    }

    private fun toggleSoftKeyboard() {
        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
        if (imeVisible) {
            imm.hideSoftInputFromWindow(imeView.windowToken, 0)
            imeVisible = false
            applyImmersiveAndGestureExclusion(window.decorView)
        } else {
            imeView.requestFocus()
            imeView.post {
                @Suppress("DEPRECATION")
                imm.showSoftInput(imeView, InputMethodManager.SHOW_FORCED)
            }
            imeVisible = true
        }
    }

    private fun handleAndroidKeyCode(keyCode: Int, unicodeChar: Int): Boolean {
        val special = when (keyCode) {
            KeyEvent.KEYCODE_DEL -> 0x2A
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> 0x28
            KeyEvent.KEYCODE_TAB -> 0x2B
            KeyEvent.KEYCODE_ESCAPE -> 0x29
            KeyEvent.KEYCODE_SPACE -> 0x2C
            KeyEvent.KEYCODE_DPAD_RIGHT -> 0x4F
            KeyEvent.KEYCODE_DPAD_LEFT -> 0x50
            KeyEvent.KEYCODE_DPAD_DOWN -> 0x51
            KeyEvent.KEYCODE_DPAD_UP -> 0x52
            KeyEvent.KEYCODE_FORWARD_DEL -> 0x4C
            else -> 0
        }
        if (special != 0) {
            sendKeyAsync(special, 2, false)
            return true
        }
        if (unicodeChar > 0) {
            val mapped = WireProtocol.charToHid(unicodeChar.toChar())
            if (mapped != null) {
                sendKeyAsync(mapped.first, 2, mapped.second)
                return true
            }
        }
        return false
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (handleAndroidKeyCode(keyCode, event.unicodeChar)) return true
        return super.onKeyDown(keyCode, event)
    }

    private inner class ImeInputView(context: Context) : View(context) {
        override fun onCheckIsTextEditor(): Boolean = true

        override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection {
            outAttrs.inputType = InputType.TYPE_CLASS_TEXT or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS or
                InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
            outAttrs.imeOptions = EditorInfo.IME_ACTION_DONE or EditorInfo.IME_FLAG_NO_EXTRACT_UI
            return object : BaseInputConnection(this, false) {
                override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
                    if (text != null) {
                        for (i in 0 until text.length) {
                            val mapped = WireProtocol.charToHid(text[i])
                            if (mapped != null) {
                                sendKeyAsync(mapped.first, 2, mapped.second)
                            }
                        }
                    }
                    return true
                }

                override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
                    val count = beforeLength.coerceAtLeast(1)
                    repeat(count) { sendKeyAsync(0x2A, 2, false) }
                    return true
                }

                override fun sendKeyEvent(event: KeyEvent): Boolean {
                    if (event.action == KeyEvent.ACTION_DOWN) {
                        handleAndroidKeyCode(event.keyCode, event.unicodeChar)
                    }
                    return true
                }

                override fun performEditorAction(editorAction: Int): Boolean {
                    sendKeyAsync(0x28, 2, false)
                    return true
                }
            }
        }
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        currentSurface = holder.surface
        startVideoPipeline(holder.surface)
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        currentSurface = null
        stopVideoPipeline()
    }

    private fun startVideoPipeline(surface: Surface) {
        stopVideoPipeline()
        running.set(true)
        initDecoder(surface, MediaFormat.MIMETYPE_VIDEO_HEVC, 2560, 1708)

        if (macHost == "127.0.0.1") {
            startTcpVideoLoop()
            return
        }

        videoThread = Thread {
            var sock: DatagramSocket? = null
            try {
                sock = DatagramSocket(videoPort).apply {
                    receiveBufferSize = 8 * 1024 * 1024
                    soTimeout = 500
                }
                videoSocket = sock
                val rxBuf = ByteArray(2048)
                val pkt = DatagramPacket(rxBuf, rxBuf.size)

                var activeSeq = -1
                var expectedFrags = 0
                var receivedFrags = 0
                var frags = arrayOfNulls<ByteArray>(0)
                var activeFlags = 0
                var activeTsUs = 0L
                var syncedKey = false
                var decodedFrames = 0L

                while (running.get()) {
                    try {
                        sock.receive(pkt)
                    } catch (_: Exception) {
                        continue
                    }
                    if (pkt.length <= WireProtocol.VIDEO_HEADER_BYTES) continue
                    val bb = ByteBuffer.wrap(rxBuf, 0, WireProtocol.VIDEO_HEADER_BYTES)
                        .order(ByteOrder.LITTLE_ENDIAN)
                    val magic = bb.int
                    if (magic != WireProtocol.MAGIC_VIDEO) continue
                    val ver = bb.get()
                    if (ver != WireProtocol.VERSION) continue
                    val flags = bb.get().toInt() and 0xFF
                    val fragIdx = bb.short.toInt() and 0xFFFF
                    val fragCnt = bb.short.toInt() and 0xFFFF
                    bb.short // reserved
                    val seq = bb.int
                    val tsUs = bb.long

                    if (fragCnt <= 0 || fragCnt > 4096 || fragIdx >= fragCnt) continue

                    if (seq != activeSeq) {
                        if (activeSeq != -1 && receivedFrags < expectedFrags) {
                            Log.w("MacTouch", "Incomplete frame seq=$activeSeq ($receivedFrags/$expectedFrags frags)")
                        }
                        activeSeq = seq
                        expectedFrags = fragCnt
                        receivedFrags = 0
                        frags = arrayOfNulls(fragCnt)
                        activeFlags = flags
                        activeTsUs = tsUs
                    }

                    if (fragIdx < frags.size && frags[fragIdx] == null) {
                        val payloadLen = pkt.length - WireProtocol.VIDEO_HEADER_BYTES
                        val slice = ByteArray(payloadLen)
                        System.arraycopy(rxBuf, WireProtocol.VIDEO_HEADER_BYTES, slice, 0, payloadLen)
                        frags[fragIdx] = slice
                        receivedFrags++
                    }

                    if (receivedFrags == expectedFrags && expectedFrags > 0) {
                        val isKey = (activeFlags and 1) != 0
                        val isHevc = (activeFlags and 2) != 0
                        val wantMime = if (isHevc) MediaFormat.MIMETYPE_VIDEO_HEVC else MediaFormat.MIMETYPE_VIDEO_AVC
                        if (wantMime != currentMime) {
                            currentSurface?.let { initDecoder(it, wantMime, 2560, 1708) }
                            syncedKey = false
                        }
                        if (!syncedKey && !isKey) {
                            activeSeq = -1
                            continue
                        }
                        syncedKey = true

                        val out = ByteArrayOutputStream(expectedFrags * 1350)
                        for (f in frags) {
                            if (f != null) out.write(f)
                        }
                        val frameBytes = out.toByteArray()
                        feedDecoder(frameBytes, activeTsUs, isKey)
                        decodedFrames++
                        if (decodedFrames == 1L || decodedFrames % 60L == 0L) {
                            Log.i("MacTouch", "Decoded frame #$decodedFrames (${frameBytes.size}B, key=$isKey, frags=$expectedFrags)")
                        }
                        if (decodedFrames == 1L) {
                            runOnUiThread { statusOverlay.visibility = View.GONE }
                        }
                        activeSeq = -1
                    }
                }
            } catch (e: Exception) {
                runOnUiThread { statusOverlay.text = "Stream error: ${e.message}" }
            } finally {
                sock?.close()
            }
        }.apply {
            name = "VideoUdpRx"
            start()
        }
    }

    @Synchronized
    private fun initDecoder(surface: Surface, mime: String, width: Int, height: Int) {
        try {
            decoder?.stop()
            decoder?.release()
        } catch (_: Exception) {
        }
        decoder = null
        currentMime = mime
        try {
            val format = MediaFormat.createVideoFormat(mime, width, height).apply {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                }
            }
            val mc = MediaCodec.createDecoderByType(mime)
            mc.configure(format, surface, null, 0)
            mc.start()
            decoder = mc

            drainThread = Thread {
                val info = MediaCodec.BufferInfo()
                while (running.get() && decoder === mc) {
                    try {
                        val outIdx = mc.dequeueOutputBuffer(info, 10_000)
                        if (outIdx >= 0) {
                            mc.releaseOutputBuffer(outIdx, true)
                        }
                    } catch (_: Exception) {
                        break
                    }
                }
            }.apply {
                name = "MediaCodecDrain"
                start()
            }
        } catch (e: Exception) {
            runOnUiThread { statusOverlay.text = "Decoder init failed ($mime): ${e.message}" }
        }
    }

    private fun feedDecoder(data: ByteArray, ptsUs: Long, isKey: Boolean) {
        val mc = decoder ?: return
        try {
            val inIdx = mc.dequeueInputBuffer(5_000)
            if (inIdx >= 0) {
                val buf = mc.getInputBuffer(inIdx) ?: return
                buf.clear()
                buf.put(data)
                val flags = if (isKey) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
                mc.queueInputBuffer(inIdx, 0, data.size, ptsUs, flags)
            }
        } catch (_: Exception) {
        }
    }

    private fun startTcpVideoLoop() {
        videoThread = Thread {
            val hdrBytes = ByteArray(WireProtocol.VIDEO_HEADER_BYTES)
            var decodedFrames = 0L
            while (running.get()) {
                var sock: Socket? = null
                try {
                    sock = Socket().apply {
                        tcpNoDelay = true
                        receiveBufferSize = 8 * 1024 * 1024
                        connect(InetSocketAddress(macHost, videoPort), 1500)
                    }
                    tcpSocket = sock
                    tcpOut = sock.getOutputStream()
                    val dis = DataInputStream(BufferedInputStream(sock.getInputStream(), 256 * 1024))
                    var syncedKey = false
                    Log.i("MacTouch", "Connected via USB-C TCP $macHost:$videoPort")

                    while (running.get()) {
                        dis.readFully(hdrBytes)
                        val bb = ByteBuffer.wrap(hdrBytes).order(ByteOrder.LITTLE_ENDIAN)
                        val magic = bb.int
                        if (magic != WireProtocol.MAGIC_VIDEO) break
                        val ver = bb.get()
                        if (ver != WireProtocol.VERSION) break
                        val flags = bb.get().toInt() and 0xFF
                        bb.short // reserved
                        bb.int   // seq
                        val tsUs = bb.long
                        val payloadLen = bb.int
                        if (payloadLen <= 0 || payloadLen > 16 * 1024 * 1024) break

                        val frameBytes = ByteArray(payloadLen)
                        dis.readFully(frameBytes)

                        val isKey = (flags and 1) != 0
                        val isHevc = (flags and 2) != 0
                        val wantMime = if (isHevc) MediaFormat.MIMETYPE_VIDEO_HEVC else MediaFormat.MIMETYPE_VIDEO_AVC
                        if (wantMime != currentMime) {
                            currentSurface?.let { initDecoder(it, wantMime, 2560, 1708) }
                            syncedKey = false
                        }
                        if (!syncedKey && !isKey) continue
                        syncedKey = true

                        feedDecoder(frameBytes, tsUs, isKey)
                        decodedFrames++
                        if (decodedFrames == 1L || decodedFrames % 60L == 0L) {
                            Log.i("MacTouch", "TCP decoded frame #$decodedFrames (${frameBytes.size}B, key=$isKey)")
                        }
                        if (decodedFrames == 1L) {
                            runOnUiThread { statusOverlay.visibility = View.GONE }
                        }
                    }
                } catch (e: Exception) {
                    if (running.get()) {
                        Log.w("MacTouch", "TCP disconnected: ${e.message}, retrying...")
                    }
                } finally {
                    tcpOut = null
                    tcpSocket = null
                    try { sock?.close() } catch (_: Exception) {}
                }
                if (running.get()) {
                    try { Thread.sleep(300) } catch (_: Exception) {}
                }
            }
        }.apply {
            name = "MacTouchTcpVideoRx"
            start()
        }
    }

    private fun stopVideoPipeline() {
        running.set(false)
        videoSocket?.close()
        videoSocket = null
        tcpOut = null
        try { tcpSocket?.close() } catch (_: Exception) {}
        tcpSocket = null
        try { videoThread?.join(500) } catch (_: Exception) {}
        videoThread = null
        try {
            decoder?.stop()
            decoder?.release()
        } catch (_: Exception) {
        }
        decoder = null
    }
}

package dev.mactouch.kiosk

import android.app.Activity
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.view.Gravity
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.SeekBar
import android.widget.Switch
import android.widget.TextView

/**
 * iOS 26+ Liquid Glass inspired Settings screen (also reachable via launcher long-press shortcut).
 */
class SettingsActivity : Activity() {

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun makeGlassCard(alphaPct: Int): GradientDrawable {
        val fillA = ((alphaPct.coerceIn(10, 100) / 100f) * 0x42).toInt().coerceIn(0x10, 0x55)
        val strokeA = ((alphaPct.coerceIn(10, 100) / 100f) * 0x88).toInt().coerceIn(0x28, 0x99)
        return GradientDrawable(
            GradientDrawable.Orientation.TOP_BOTTOM,
            intArrayOf(
                (fillA shl 24) or 0xFFFFFF,
                ((fillA * 2 / 3) shl 24) or 0xDDE6F2
            )
        ).apply {
            cornerRadius = dp(24).toFloat()
            setStroke(dp(1), (strokeA shl 24) or 0xFFFFFF)
        }
    }

    private fun makeGlassPill(bgArgb: Int, strokeArgb: Int = 0x66FFFFFF): GradientDrawable =
        GradientDrawable().apply {
            setColor(bgArgb)
            cornerRadius = dp(18).toFloat()
            setStroke(dp(1), strokeArgb)
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val prefs = getSharedPreferences("mactouch_prefs", MODE_PRIVATE)

        val currentOpacity = prefs.getInt("glass_opacity", 68).coerceIn(10, 100)
        val showBar = prefs.getBoolean("show_shortcut_bar", true)
        val autoHideKb = prefs.getBoolean("auto_hide_kb_on_hw", true)

        val bg = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            background = GradientDrawable(
                GradientDrawable.Orientation.TL_BR,
                intArrayOf(0xFF0E1624.toInt(), 0xFF1A2538.toInt(), 0xFF101822.toInt())
            )
            setPadding(dp(28), dp(28), dp(28), dp(28))
        }

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24), dp(22), dp(24), dp(22))
            background = makeGlassCard(currentOpacity)
        }

        val title = TextView(this).apply {
            text = "MacTouch Settings"
            setTextColor(Color.WHITE)
            textSize = 22f
            typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
            setPadding(0, 0, 0, dp(14))
        }

        // --- Connection Section ---
        val hostLabel = TextView(this).apply {
            text = "Mac mini Host IP (127.0.0.1 for USB-C, or LAN IP for Wi-Fi)"
            setTextColor(0xD8FFFFFF.toInt())
            textSize = 13f
            setPadding(0, dp(4), 0, dp(6))
        }

        val hostInput = EditText(this).apply {
            setText(prefs.getString("mac_host", "127.0.0.1"))
            setTextColor(Color.WHITE)
            setHintTextColor(0x80FFFFFF.toInt())
            textSize = 15f
            setPadding(dp(14), dp(10), dp(14), dp(10))
            background = makeGlassPill(0x33000000)
        }

        val quickRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, dp(8), 0, dp(12))
        }
        val usbBtn = Button(this).apply {
            text = "USB-C (127.0.0.1)"
            isAllCaps = false
            setTextColor(Color.WHITE)
            textSize = 12f
            background = makeGlassPill(0x402D8CFF, 0x887BB8FF.toInt())
            setPadding(dp(14), dp(6), dp(14), dp(6))
            setOnClickListener { hostInput.setText("127.0.0.1") }
        }
        val wifiBtn = Button(this).apply {
            text = "Wi-Fi LAN (192.168.x.x)"
            isAllCaps = false
            setTextColor(Color.WHITE)
            textSize = 12f
            background = makeGlassPill(0x30FFFFFF)
            setPadding(dp(14), dp(6), dp(14), dp(6))
            setOnClickListener {
                if (hostInput.text.toString().trim() == "127.0.0.1") {
                    hostInput.setText("192.168.")
                    hostInput.setSelection(hostInput.text.length)
                }
            }
        }
        quickRow.addView(usbBtn)
        quickRow.addView(
            wifiBtn,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginStart = dp(10) }
        )

        val portRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, 0, 0, dp(14))
        }
        val videoPortInput = EditText(this).apply {
            setText(prefs.getInt("video_port", 19000).toString())
            setTextColor(Color.WHITE)
            textSize = 14f
            setPadding(dp(14), dp(8), dp(14), dp(8))
            background = makeGlassPill(0x33000000)
        }
        val touchPortInput = EditText(this).apply {
            setText(prefs.getInt("touch_port", 19001).toString())
            setTextColor(Color.WHITE)
            textSize = 14f
            setPadding(dp(14), dp(8), dp(14), dp(8))
            background = makeGlassPill(0x33000000)
        }
        fun labeledCol(label: String, field: EditText): LinearLayout = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(TextView(this@SettingsActivity).apply {
                text = label
                setTextColor(0xB8FFFFFF.toInt())
                textSize = 12f
                setPadding(0, 0, 0, dp(4))
            })
            addView(field)
        }
        portRow.addView(labeledCol("Video TCP/UDP Port", videoPortInput), LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        portRow.addView(labeledCol("Touch UDP Fallback Port", touchPortInput), LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { marginStart = dp(12) })

        // --- Liquid Glass UI Controls ---
        val showBarSwitch = Switch(this).apply {
            text = "Show top Liquid Glass shortcut bar"
            setTextColor(Color.WHITE)
            textSize = 15f
            isChecked = showBar
            setPadding(0, dp(8), 0, dp(8))
        }

        val autoHideKbSwitch = Switch(this).apply {
            text = "Auto-hide soft keyboard icon when hardware keyboard is connected"
            setTextColor(Color.WHITE)
            textSize = 15f
            isChecked = autoHideKb
            setPadding(0, dp(8), 0, dp(12))
        }

        val opacityLabel = TextView(this).apply {
            text = "Liquid Glass Opacity: ${currentOpacity}%"
            setTextColor(0xE8FFFFFF.toInt())
            textSize = 14f
            setPadding(0, dp(4), 0, dp(6))
        }

        val opacitySeek = SeekBar(this).apply {
            max = 90 // 10..100
            progress = currentOpacity - 10
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(sb: SeekBar?, p: Int, fromUser: Boolean) {
                    val pct = p + 10
                    opacityLabel.text = "Liquid Glass Opacity: ${pct}%"
                    card.background = makeGlassCard(pct)
                }
                override fun onStartTrackingTouch(sb: SeekBar?) {}
                override fun onStopTrackingTouch(sb: SeekBar?) {}
            })
        }

        val saveBtn = Button(this).apply {
            text = "Save & Return"
            isAllCaps = false
            setTextColor(Color.WHITE)
            textSize = 15f
            typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
            background = makeGlassPill(0xB80A84FF.toInt(), 0xCC99CCFF.toInt())
            setPadding(dp(24), dp(12), dp(24), dp(12))
            setOnClickListener {
                val pct = opacitySeek.progress + 10
                prefs.edit()
                    .putString("mac_host", hostInput.text.toString().trim().ifEmpty { "127.0.0.1" })
                    .putInt("video_port", videoPortInput.text.toString().toIntOrNull() ?: 19000)
                    .putInt("touch_port", touchPortInput.text.toString().toIntOrNull() ?: 19001)
                    .putBoolean("show_shortcut_bar", showBarSwitch.isChecked)
                    .putBoolean("auto_hide_kb_on_hw", autoHideKbSwitch.isChecked)
                    .putInt("glass_opacity", pct)
                    .apply()
                finish()
            }
        }

        card.addView(title)
        card.addView(hostLabel)
        card.addView(hostInput)
        card.addView(quickRow)
        card.addView(portRow)
        card.addView(showBarSwitch)
        card.addView(autoHideKbSwitch)
        card.addView(opacityLabel)
        card.addView(opacitySeek)
        card.addView(
            saveBtn,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(20) }
        )

        bg.addView(
            card,
            LinearLayout.LayoutParams(dp(580), LinearLayout.LayoutParams.WRAP_CONTENT)
        )

        val scroll = ScrollView(this).apply {
            isFillViewport = true
            addView(bg)
        }
        setContentView(scroll)
    }
}

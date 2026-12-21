package dev.mactouch.kiosk

import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Shared little-endian binary wire protocol matching feeder/Sources/MacTouchFeeder/Protocol.swift
 * byte-for-byte:
 * - Video fragment header (24 bytes):
 *     magic(4 'VMTV') | version(1) | flags(1: bit0=IDR, bit1=HEVC) | fragIndex(2) |
 *     fragCount(2) | reserved(2) | frameSeq(4) | captureTsUs(8)
 * - Touch packet header (16 bytes) + pointerCount * 24-byte PointerRecord:
 *     magic(4 'TMTV') | version(1) | pointerCount(1) | reserved(2) | timestampUs(8)
 *     PointerRecord: slot(1) | phase(1: 0=down,1=move,2=up,3=cancel) | toolType(1) | pad(1) |
 *                    normX(4) | normY(4) | pressure(4) | major(4) | minor(4)
 */
object WireProtocol {
    const val MAGIC_VIDEO: Int = 0x564D5456 // "VMTV"
    const val MAGIC_TOUCH: Int = 0x544D5456 // "TMTV"
    const val MAGIC_KEY: Int = 0x56544D4B   // "KMTV"
    const val MAGIC_POINTER: Int = 0x56544D50 // "PMTV"
    const val VERSION: Byte = 1

    const val VIDEO_HEADER_BYTES = 24
    const val TOUCH_HEADER_BYTES = 16
    const val TOUCH_POINTER_BYTES = 24

    const val PHASE_DOWN: Byte = 0
    const val PHASE_MOVE: Byte = 1
    const val PHASE_UP: Byte = 2
    const val PHASE_CANCEL: Byte = 3

    data class TouchPointer(
        val slot: Byte,
        val phase: Byte,
        val toolType: Byte,
        val normX: Float,
        val normY: Float,
        val pressure: Float,
        val major: Float,
        val minor: Float
    )

    fun encodeTouchPacket(
        timestampUs: Long,
        pointers: List<TouchPointer>
    ): ByteArray {
        val count = pointers.size.coerceAtMost(10)
        val buf = ByteBuffer
            .allocate(TOUCH_HEADER_BYTES + count * TOUCH_POINTER_BYTES)
            .order(ByteOrder.LITTLE_ENDIAN)

        buf.putInt(MAGIC_TOUCH)
        buf.put(VERSION)
        buf.put(count.toByte())
        buf.putShort(0)
        buf.putLong(timestampUs)

        for (i in 0 until count) {
            val p = pointers[i]
            buf.put(p.slot)
            buf.put(p.phase)
            buf.put(p.toolType)
            buf.put(0)
            buf.putFloat(p.normX)
            buf.putFloat(p.normY)
            buf.putFloat(p.pressure)
            buf.putFloat(p.major)
            buf.putFloat(p.minor)
        }
        return buf.array()
    }

    fun encodeKeyPacket(
        hidUsage: Int,
        down: Byte = 2,
        shift: Boolean = false,
        hidPage: Int = 0x07
    ): ByteArray {
        val buf = ByteBuffer.allocate(16).order(ByteOrder.LITTLE_ENDIAN)
        buf.putInt(MAGIC_KEY)
        buf.put(VERSION)
        buf.put(down)
        buf.put(if (shift) 1 else 0)
        buf.put(0)
        buf.putInt(hidPage)
        buf.putInt(hidUsage)
        return buf.array()
    }

    /**
     * Mouse / trackpad pointer or scroll packet ("PMTV", 24 bytes little-endian):
     * magic(4) | version(1) | kind(1: 0=pointer, 1=scroll) | buttons(2) |
     * x(4 float) | y(4 float) | timestampUs(8 long)
     */
    fun encodePointerPacket(
        kind: Byte,
        buttons: Int,
        x: Float,
        y: Float,
        timestampUs: Long
    ): ByteArray {
        val buf = ByteBuffer.allocate(24).order(ByteOrder.LITTLE_ENDIAN)
        buf.putInt(MAGIC_POINTER)
        buf.put(VERSION)
        buf.put(kind)
        buf.putShort((buttons and 0xFFFF).toShort())
        buf.putFloat(x)
        buf.putFloat(y)
        buf.putLong(timestampUs)
        return buf.array()
    }

    /** Maps a printable ASCII character to (usbHidUsage, needsShift). */
    fun charToHid(c: Char): Pair<Int, Boolean>? = when (c) {
        in 'a'..'z' -> (0x04 + (c - 'a')) to false
        in 'A'..'Z' -> (0x04 + (c - 'A')) to true
        in '1'..'9' -> (0x1E + (c - '1')) to false
        '0' -> 0x27 to false
        '\n', '\r' -> 0x28 to false
        '\t' -> 0x2B to false
        ' ' -> 0x2C to false
        '-' -> 0x2D to false
        '_' -> 0x2D to true
        '=' -> 0x2E to false
        '+' -> 0x2E to true
        '[' -> 0x2F to false
        '{' -> 0x2F to true
        ']' -> 0x30 to false
        '}' -> 0x30 to true
        '\\' -> 0x31 to false
        '|' -> 0x31 to true
        ';' -> 0x33 to false
        ':' -> 0x33 to true
        '\'' -> 0x34 to false
        '"' -> 0x34 to true
        '`' -> 0x35 to false
        '~' -> 0x35 to true
        ',' -> 0x36 to false
        '<' -> 0x36 to true
        '.' -> 0x37 to false
        '>' -> 0x37 to true
        '/' -> 0x38 to false
        '?' -> 0x38 to true
        '!' -> 0x1E to true
        '@' -> 0x1F to true
        '#' -> 0x20 to true
        '$' -> 0x21 to true
        '%' -> 0x22 to true
        '^' -> 0x23 to true
        '&' -> 0x24 to true
        '*' -> 0x25 to true
        '(' -> 0x26 to true
        ')' -> 0x27 to true
        else -> null
    }
}

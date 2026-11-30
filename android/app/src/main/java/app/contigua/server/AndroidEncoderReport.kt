package app.contigua.server

import android.media.MediaCodec

/** The platform side of [EncoderReport]: it probes `MediaCodec` (ISS-39). */
object AndroidEncoderReport {
    /** The stream codec whose encoder the report describes. */
    private const val MIME = "video/avc"

    /**
     * The codec's report for this session's encoder type. nil when no
     * encoder can be probed; the Mac then keeps its 16 px / 2560 rule.
     */
    fun probe(): EncoderReport? {
        val codec = runCatching { MediaCodec.createEncoderByType(MIME) }.getOrNull()
            ?: return null
        return try {
            val caps = runCatching {
                codec.codecInfo.getCapabilitiesForType(MIME).videoCapabilities
            }.getOrNull() ?: return null
            EncoderReport.from(object : EncoderCapabilities {
                override val maxWidth: Int = caps.supportedWidths.upper
                override val maxHeight: Int = caps.supportedHeights.upper
                override val widthAlignment: Int = caps.widthAlignment
                override val heightAlignment: Int = caps.heightAlignment

                override fun isSizeAndRateSupported(width: Int, height: Int, fps: Double): Boolean =
                    runCatching { caps.areSizeAndRateSupported(width, height, fps) }.getOrDefault(false)
            })
        } finally {
            runCatching { codec.release() }
        }
    }
}

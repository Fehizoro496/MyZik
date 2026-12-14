package com.example.my_zik

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors

// Decodes the start of an audio file to mono 16-bit PCM, for the Chromaprint
// fingerprint AcoustID looks recordings up by (lib/data/chromaprint.dart).
// Channels are mixed down the way Chromaprint does, so the fingerprint
// matches the one its own tools compute.
class AudioDecoderChannel(private val context: Context, messenger: BinaryMessenger) {
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    init {
        MethodChannel(messenger, "my_zik/audio_decoder").setMethodCallHandler { call, result ->
            when (call.method) {
                "decode" -> {
                    val source = call.argument<String>("source")
                    val maxSeconds = call.argument<Int>("maxSeconds") ?: 120
                    if (source == null) {
                        result.error("bad_args", "No source", null)
                        return@setMethodCallHandler
                    }
                    executor.execute {
                        try {
                            val decoded = decode(source, maxSeconds)
                            main.post { result.success(decoded) }
                        } catch (e: Exception) {
                            main.post { result.error("decode_failed", e.message, null) }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun decode(source: String, maxSeconds: Int): Map<String, Any> {
        val extractor = MediaExtractor()
        try {
            if (source.startsWith("content://")) {
                extractor.setDataSource(context, Uri.parse(source), null)
            } else {
                extractor.setDataSource(source)
            }
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)
                    ?.startsWith("audio/") == true
            } ?: throw IllegalArgumentException("No audio track")
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
            try {
                codec.configure(format, null, null, 0)
                codec.start()
                return drain(extractor, codec, format, maxSeconds)
            } finally {
                codec.release()
            }
        } finally {
            extractor.release()
        }
    }

    private fun drain(
        extractor: MediaExtractor,
        codec: MediaCodec,
        format: MediaFormat,
        maxSeconds: Int,
    ): Map<String, Any> {
        var sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        var encoding = AudioFormat.ENCODING_PCM_16BIT
        var pcm = ShortArray(sampleRate * maxSeconds)
        var frames = 0
        val info = MediaCodec.BufferInfo()
        var inputDone = false
        while (true) {
            if (!inputDone) {
                val index = codec.dequeueInputBuffer(TIMEOUT_US)
                if (index >= 0) {
                    val size = extractor.readSampleData(codec.getInputBuffer(index)!!, 0)
                    if (size < 0) {
                        codec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        inputDone = true
                    } else {
                        codec.queueInputBuffer(index, 0, size, extractor.sampleTime, 0)
                        extractor.advance()
                    }
                }
            }
            val index = codec.dequeueOutputBuffer(info, TIMEOUT_US)
            if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                val output = codec.outputFormat
                sampleRate = output.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                channels = output.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                if (output.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                    encoding = output.getInteger(MediaFormat.KEY_PCM_ENCODING)
                }
                if (frames == 0) pcm = ShortArray(sampleRate * maxSeconds)
            } else if (index >= 0) {
                val buffer = codec.getOutputBuffer(index)!!.order(ByteOrder.LITTLE_ENDIAN)
                buffer.position(info.offset)
                buffer.limit(info.offset + info.size)
                frames = mixDown(buffer, encoding, channels, pcm, frames)
                codec.releaseOutputBuffer(index, false)
                val ended = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                if (ended || frames >= pcm.size) break
            }
        }
        val bytes = ByteBuffer.allocate(frames * 2).order(ByteOrder.LITTLE_ENDIAN)
        bytes.asShortBuffer().put(pcm, 0, frames)
        val result = mutableMapOf<String, Any>(
            "samples" to bytes.array(),
            "sampleRate" to sampleRate,
        )
        if (format.containsKey(MediaFormat.KEY_DURATION)) {
            result["durationMs"] = format.getLong(MediaFormat.KEY_DURATION) / 1000
        }
        return result
    }

    // Appends the frames of [buffer] to [pcm] from [frames] on, one sample
    // per frame (the average of its channels), and returns the new count.
    private fun mixDown(
        buffer: ByteBuffer,
        encoding: Int,
        channels: Int,
        pcm: ShortArray,
        frames: Int,
    ): Int {
        val float = encoding == AudioFormat.ENCODING_PCM_FLOAT
        val bytesPerFrame = channels * (if (float) 4 else 2)
        var count = frames
        while (buffer.remaining() >= bytesPerFrame && count < pcm.size) {
            var sum = 0
            for (c in 0 until channels) {
                sum += if (float) {
                    (buffer.getFloat() * 32767f).toInt().coerceIn(-32768, 32767)
                } else {
                    buffer.getShort().toInt()
                }
            }
            pcm[count++] = (sum / channels).toShort()
        }
        return count
    }

    private companion object {
        const val TIMEOUT_US = 10_000L
    }
}

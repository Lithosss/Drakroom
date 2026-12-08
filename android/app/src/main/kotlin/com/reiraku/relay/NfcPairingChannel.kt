package com.reiraku.relay

import android.app.Activity
import android.nfc.NdefRecord
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.Ndef
import android.os.Bundle
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Reader-mode NFC bridge.
 *
 * Sony cameras store their access point details in an NFC tag; the payload can
 * be a well-known text record, a URI, or a binary `application/x-sony-pmm`
 * record. Printable text is returned for the Dart fallback parser, while the
 * exact PMM bytes are also returned as hex so Dart can parse Sony's binary TLV.
 */
class NfcPairingChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, CHANNEL)
    private val adapter: NfcAdapter? = NfcAdapter.getDefaultAdapter(activity)
    private var pendingResult: MethodChannel.Result? = null
    private val completed = AtomicBoolean(false)

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isSupported" -> result.success(adapter != null)
            "readTag" -> startReading(result)
            "cancel" -> {
                val pending = pendingResult
                pendingResult = null
                stopReading()
                pending?.success(mapOf("cancelled" to true))
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        val pending = pendingResult
        pendingResult = null
        stopReading()
        pending?.success(mapOf("ok" to false, "cancelled" to true))
    }

    private fun startReading(result: MethodChannel.Result) {
        val nfc = adapter
        if (nfc == null) {
            result.success(
                failure("NFC_UNSUPPORTED", "这台设备不支持 NFC 配对，请手动输入相机 Wi-Fi。"),
            )
            return
        }
        if (pendingResult != null) {
            result.success(failure("NFC_BUSY", "正在读取 NFC 标签，请稍候。"))
            return
        }
        if (!nfc.isEnabled) {
            result.success(failure("NFC_DISABLED", "请先在系统设置中打开 NFC，再重新配对。"))
            return
        }

        pendingResult = result
        completed.set(false)
        val options =
            Bundle().apply {
                putInt(NfcAdapter.EXTRA_READER_PRESENCE_CHECK_DELAY, 250)
            }
        activity.runOnUiThread {
            try {
                nfc.enableReaderMode(
                    activity,
                    { tag -> handleTag(tag) },
                    NfcAdapter.FLAG_READER_NFC_A or
                        NfcAdapter.FLAG_READER_NFC_B or
                        NfcAdapter.FLAG_READER_NFC_F or
                        NfcAdapter.FLAG_READER_NFC_V or
                        NfcAdapter.FLAG_READER_NFC_BARCODE,
                    options,
                )
            } catch (error: Exception) {
                finish(
                    failure(
                        "NFC_FAILED",
                        error.message ?: "无法启动 NFC 读取，请稍后重试。",
                    ),
                )
            }
        }
    }

    private fun handleTag(tag: Tag) {
        if (!completed.compareAndSet(false, true)) return
        val content = readNdef(tag)
        if (content == null ||
            (content.text.isNullOrBlank() && content.pmmHex.isNullOrBlank())
        ) {
            finish(
                failure(
                    "NFC_NO_NDEF",
                    "这个 NFC 标签里没有可读的相机 Wi-Fi 信息，请手动配对。",
                ),
            )
            return
        }
        finish(
            mapOf(
                "ok" to true,
                "text" to (content.text ?: ""),
                "mimeTypes" to content.mimeTypes,
                "pmmHex" to content.pmmHex,
            ),
        )
    }

    private fun readNdef(tag: Tag): NdefContent? {
        val ndef = Ndef.get(tag) ?: return null
        return try {
            ndef.connect()
            val message = ndef.ndefMessage ?: return null
            val parts = mutableListOf<String>()
            var pmmHex: String? = null
            for (record in message.records) {
                decodeRecord(record)?.takeIf { it.isNotBlank() }?.let(parts::add)
                if (pmmHex == null && record.toMimeType() == PMM_MIME) {
                    pmmHex = record.payload.toHex()
                }
            }
            NdefContent(
                text = parts.joinToString("\n").takeIf { it.isNotBlank() },
                mimeTypes = message.records.mapNotNull { it.toMimeType() }.distinct(),
                pmmHex = pmmHex,
            )
        } catch (_: Exception) {
            null
        } finally {
            try {
                ndef.close()
            } catch (_: Exception) {
                // Tag may already be out of range.
            }
        }
    }

    private data class NdefContent(
        val text: String?,
        val mimeTypes: List<String>,
        val pmmHex: String?,
    )

    private fun ByteArray.toHex(): String =
        joinToString(separator = "") { byte -> "%02x".format(byte.toInt() and 0xFF) }

    private fun decodeRecord(record: NdefRecord): String? {
        val type = record.type ?: return null
        val payload = record.payload ?: return null
        return when (record.tnf) {
            NdefRecord.TNF_WELL_KNOWN -> when {
                type.contentEquals(NdefRecord.RTD_TEXT) -> decodeWellKnownText(payload)
                type.contentEquals(NdefRecord.RTD_URI) -> decodeUri(payload)
                else -> decodeBestEffort(payload)
            }
            NdefRecord.TNF_ABSOLUTE_URI -> decodeBestEffort(payload)
            NdefRecord.TNF_MIME_MEDIA,
            NdefRecord.TNF_EXTERNAL_TYPE,
            NdefRecord.TNF_UNKNOWN -> decodeBestEffort(payload)
            else -> decodeBestEffort(payload)
        }
    }

    private fun decodeWellKnownText(payload: ByteArray): String? {
        if (payload.isEmpty()) return null
        val status = payload[0].toInt() and 0xFF
        val languageLength = status and 0x3F
        if (payload.size <= 1 + languageLength) return null
        val encoding = if (status and 0x80 != 0) Charsets.UTF_8 else Charsets.UTF_16
        val body = payload.copyOfRange(1 + languageLength, payload.size)
        return String(body, encoding)
    }

    private fun decodeUri(payload: ByteArray): String? {
        if (payload.isEmpty()) return null
        val prefixIndex = payload[0].toInt() and 0xFF
        val prefix = if (prefixIndex < URI_PREFIXES.size) URI_PREFIXES[prefixIndex] else ""
        val body = payload.copyOfRange(1, payload.size).toString(Charsets.UTF_8)
        return prefix + body
    }

    /**
     * Decodes arbitrary bytes with the charset that keeps the most printable
     * ASCII. Sony PMM records are length-prefixed binary strings, so their
     * printable run contains `DIRECT-...` and the password.
     */
    private fun decodeBestEffort(payload: ByteArray): String? {
        if (payload.isEmpty()) return null
        val charsets =
            listOf(
                Charsets.UTF_8,
                Charsets.ISO_8859_1,
                Charsets.UTF_16LE,
                Charsets.UTF_16BE,
            )
        return charsets
            .map { payload.toString(it) }
            .maxByOrNull(::printableScore)
    }

    private fun printableScore(value: String): Int {
        var score = 0
        for (char in value) {
            if (char == '\n' || char == '\r' || char == '\t') {
                score += 1
                continue
            }
            if (char.code in 0x20..0x7E) score += 2
        }
        return score
    }

    private fun finish(payload: Map<String, Any?>) {
        val result = pendingResult ?: return
        pendingResult = null
        stopReading()
        activity.runOnUiThread { result.success(payload) }
    }

    private fun stopReading() {
        try {
            adapter?.disableReaderMode(activity)
        } catch (_: Exception) {
            // Activity may already be gone.
        }
    }

    private fun failure(code: String, message: String): Map<String, Any?> =
        mapOf(
            "ok" to false,
            "errorCode" to code,
            "message" to message,
        )

    private companion object {
        const val CHANNEL = "iem/nfc"
        const val PMM_MIME = "application/x-sony-pmm"
        val URI_PREFIXES =
            arrayOf(
                "",
                "http://www.",
                "https://www.",
                "http://",
                "https://",
                "tel:",
                "mailto:",
                "ftp://anonymous:anonymous@",
                "ftp://ftp.",
                "ftps://",
                "sftp://",
                "smb://",
                "nfs://",
                "ftp://",
                "dav://",
                "news:",
                "telnet://",
                "imap:",
                "rtsp://",
                "urn:",
                "pop:",
                "sip:",
                "sips:",
                "tftp:",
                "btspp://",
                "btl2cap://",
                "btgoep://",
                "tcpobex://",
                "irdaobex://",
                "file://",
                "urn:epc:id:",
                "urn:epc:tag:",
                "urn:epc:pat:",
                "urn:epc:raw:",
                "urn:epc:",
                "urn:nfc:",
            )
    }
}

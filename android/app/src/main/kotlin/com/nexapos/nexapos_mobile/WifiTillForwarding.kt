package com.nexapos.nexapos_mobile

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.Data
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket
import java.net.SocketTimeoutException
import java.security.MessageDigest
import java.util.concurrent.TimeUnit
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * This phone passing the till's payment messages to the shop's PC over the shop's Wi-Fi as well (the PC's Settings >
 * M-Pesa Till Phone > Over the shop's Wi-Fi): the tills can then check a payment with no internet. Plain JVM code (no
 * Android types), so it is unit-tested on the PC.
 *
 * Each message is a JSON POST of text, sender and sig to http://ADDRESS/payment, where sig is the hex HMAC-SHA256 of
 * "nexapos-wifi-v1\nSENDER\nTEXT" with the PC's key: the key itself never goes over the network. A plain socket is used,
 * not HttpURLConnection, because Android refuses plain-http connections through it (and the shop's own network has no
 * https certificate to offer). When the PC cannot be reached at its address (the router gave it another), the phone asks
 * the network where it is ([discover]) - the PC answers with the first characters of its key's SHA-256, never the key.
 */
object WifiTillSender {
    const val PORT = 47825
    const val QUESTION = "nexapos-till?"

    private val keyPattern = Regex("^nwk_[0-9a-f]{48}$")

    fun isKey(key: String): Boolean = keyPattern.matches(key)

    /** The PC's key and address from the set-up link it shows (…phone.html#w=KEY&a=192.168.1.10:47825), or null. */
    fun setupFrom(input: String?): Pair<String, String>? {
        val text = input?.trim().orEmpty()
        val key = Regex("(?:^|[#&?\\s])w=(nwk_[0-9a-f]{48})(?:$|[&\\s])").find(text)?.groupValues?.get(1) ?: return null
        val address = Regex("(?:^|[#&?\\s])a=([0-9.]+:[0-9]{1,5})(?:$|[&\\s])").find(text)?.groupValues?.get(1) ?: return null
        if (hostPort(address) == null) return null
        return key to address
    }

    /** "192.168.1.10:47825" as its parts, or null when it is not an IPv4 address and a port. */
    fun hostPort(address: String): Pair<String, Int>? {
        val parts = address.trim().split(':')
        if (parts.size != 2) return null
        val octets = parts[0].split('.')
        if (octets.size != 4 || octets.any { o -> o.isEmpty() || o.length > 3 || o.any { !it.isDigit() } || o.toInt() > 255 }) return null
        val port = parts[1].toIntOrNull() ?: return null
        if (port !in 1..65535) return null
        return parts[0] to port
    }

    fun signature(key: String, sender: String, text: String): String {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key.toByteArray(Charsets.UTF_8), "HmacSHA256"))
        return hex(mac.doFinal("nexapos-wifi-v1\n$sender\n$text".toByteArray(Charsets.UTF_8)))
    }

    /** The key's public name: the first 8 hex characters of its SHA-256 (what the PC answers [discover] with). */
    fun keyId(key: String): String =
        hex(MessageDigest.getInstance("SHA-256").digest(key.toByteArray(Charsets.UTF_8))).substring(0, 8)

    fun body(key: String, sender: String, text: String, test: Boolean = false): String {
        val sig = signature(key, sender, text)
        val quote = PaymentSmsSender::quote
        return "{\"text\":${quote(text)},\"sender\":${quote(sender)},\"sig\":${quote(sig)}" +
            (if (test) ",\"test\":true" else "") + "}"
    }

    /**
     * Sends one message to the PC at [address]. [test]: only checks the address and key (the PC passes nothing on).
     * The answer's status is null when the PC could not be reached.
     */
    fun send(address: String, key: String, sender: String, text: String, test: Boolean = false, timeoutMs: Int = 8_000): PaymentSmsSender.Answer {
        val (host, port) = hostPort(address) ?: return PaymentSmsSender.Answer(null, "")
        return try {
            Socket().use { socket ->
                socket.connect(InetSocketAddress(host, port), timeoutMs)
                socket.soTimeout = timeoutMs
                val payload = body(key, sender, text, test).toByteArray(Charsets.UTF_8)
                val head = "POST /payment HTTP/1.1\r\n" +
                    "Host: $host:$port\r\n" +
                    "Content-Type: application/json\r\n" +
                    "Content-Length: ${payload.size}\r\n" +
                    "Connection: close\r\n\r\n"
                val output = socket.getOutputStream()
                output.write(head.toByteArray(Charsets.US_ASCII))
                output.write(payload)
                output.flush()
                val answer = readAll(socket, 65_536)
                val status = Regex("^HTTP/1\\.[01] (\\d{3})").find(answer)?.groupValues?.get(1)?.toIntOrNull()
                val body = answer.substringAfter("\r\n\r\n", "")
                PaymentSmsSender.Answer(status, PaymentSmsSender.reasonOf(body))
            }
        } catch (e: IOException) {
            PaymentSmsSender.Answer(null, "")
        } catch (e: IllegalArgumentException) {
            PaymentSmsSender.Answer(null, "")
        } catch (e: SecurityException) {
            PaymentSmsSender.Answer(null, "")
        }
    }

    /** Everything the PC answered (it closes the connection after its answer), at most [limit] bytes. */
    private fun readAll(socket: Socket, limit: Int): String {
        val input = socket.getInputStream()
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(4096)
        while (out.size() < limit) {
            val read = try {
                input.read(buffer)
            } catch (e: SocketTimeoutException) {
                break
            }
            if (read < 0) break
            out.write(buffer, 0, read)
        }
        return out.toString("UTF-8")
    }

    /**
     * Asks the network where the PC with this key ([keyId]) now is, and returns its "address:port" - or null when no
     * such PC answered within [timeoutMs]. Asked on every network the phone is on (each one's broadcast address) and on
     * 255.255.255.255; [targets] replaces those (tests).
     */
    fun discover(keyId: String, port: Int = PORT, timeoutMs: Int = 1_500, targets: List<InetAddress>? = null): String? {
        val asked = targets ?: broadcastTargets()
        if (asked.isEmpty()) return null
        return try {
            DatagramSocket().use { socket ->
                socket.broadcast = true
                val question = QUESTION.toByteArray(Charsets.UTF_8)
                for (target in asked) {
                    try {
                        socket.send(DatagramPacket(question, question.size, target, port))
                    } catch (e: IOException) {
                        // One network that cannot send must not stop the others.
                    }
                }
                val deadline = System.currentTimeMillis() + timeoutMs
                val buffer = ByteArray(512)
                while (true) {
                    val left = deadline - System.currentTimeMillis()
                    if (left <= 0) break
                    socket.soTimeout = left.toInt().coerceAtLeast(1)
                    val packet = DatagramPacket(buffer, buffer.size)
                    try {
                        socket.receive(packet)
                    } catch (e: SocketTimeoutException) {
                        break
                    }
                    val found = answerOf(String(packet.data, 0, packet.length, Charsets.UTF_8), keyId) ?: continue
                    val host = packet.address as? Inet4Address ?: continue
                    return "${host.hostAddress}:$found"
                }
                null
            }
        } catch (e: IOException) {
            null
        } catch (e: SecurityException) {
            null
        }
    }

    /** The port in the PC's answer to [discover] when it is the PC with this [keyId]; null otherwise. */
    fun answerOf(text: String, keyId: String): Int? {
        if (!Regex("\"nexapos\"\\s*:\\s*\"till\"").containsMatchIn(text)) return null
        val kid = Regex("\"kid\"\\s*:\\s*\"([0-9a-f]{8})\"").find(text)?.groupValues?.get(1) ?: return null
        if (kid != keyId) return null
        val port = Regex("\"port\"\\s*:\\s*(\\d{1,5})").find(text)?.groupValues?.get(1)?.toIntOrNull() ?: return null
        return if (port in 1..65535) port else null
    }

    private fun broadcastTargets(): List<InetAddress> {
        val targets = linkedSetOf<InetAddress>()
        try {
            for (adapter in NetworkInterface.getNetworkInterfaces()?.toList().orEmpty()) {
                if (!adapter.isUp || adapter.isLoopback) continue
                for (address in adapter.interfaceAddresses) {
                    address.broadcast?.let { targets.add(it) }
                }
            }
        } catch (e: Exception) {
            // The limited broadcast alone.
        }
        try {
            targets.add(InetAddress.getByName("255.255.255.255"))
        } catch (e: Exception) {
        }
        return targets.toList()
    }

    private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) }
}

/** Sends one message to the shop's PC over the Wi-Fi; tries again for about 40 minutes when the PC cannot be reached. */
class ForwardPaymentSmsWifiWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    override fun doWork(): Result {
        val context = applicationContext
        val sender = inputData.getString("sender") ?: return Result.failure()
        val text = inputData.getString("text") ?: return Result.failure()
        if (!SmsForwardingStore.isWifiEnabled(context)) return Result.failure()
        val key = SmsForwardingStore.wifiKey(context) ?: return Result.failure()
        var address = SmsForwardingStore.wifiAddress(context) ?: return Result.failure()

        var answer = WifiTillSender.send(address, key, sender, text)
        if (answer.status == null) {
            // The PC may have been given another address: look for it.
            val found = WifiTillSender.discover(WifiTillSender.keyId(key))
            if (found != null && found != address) {
                SmsForwardingStore.setWifiAddress(context, found)
                address = found
                answer = WifiTillSender.send(address, key, sender, text)
            }
        }
        val status = answer.status
        return when (SmsForwardRules.outcomeOf(status)) {
            SmsForwardRules.Outcome.DONE -> {
                SmsForwardingStore.recordWifi(context, answer.reason.ifEmpty { "recorded" })
                Result.success()
            }
            SmsForwardRules.Outcome.KEY_REFUSED -> {
                SmsForwardingStore.recordWifi(context, "key_refused")
                Result.failure()
            }
            SmsForwardRules.Outcome.REFUSED -> {
                SmsForwardingStore.recordWifi(context, "refused_$status")
                Result.failure()
            }
            SmsForwardRules.Outcome.TRY_AGAIN -> {
                if (runAttemptCount >= MAX_ATTEMPTS) {
                    SmsForwardingStore.recordWifi(context, "gave_up")
                    Result.failure()
                } else {
                    SmsForwardingStore.recordWifi(context, "waiting")
                    Result.retry()
                }
            }
        }
    }

    companion object {
        // Back-off from 10 seconds, doubling: 10 s, 20 s, 40 s ... about 40 minutes in all. A payment that reaches the PC
        // later than that is of no use at the till (the customer has left; the shop server has it anyway).
        private const val MAX_ATTEMPTS = 8

        fun enqueue(context: Context, sender: String, text: String) {
            val request = OneTimeWorkRequestBuilder<ForwardPaymentSmsWifiWorker>()
                .setInputData(Data.Builder().putString("sender", sender).putString("text", text).build())
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 10, TimeUnit.SECONDS)
                .addTag(SmsForwardingStore.WIFI_WORK_TAG)
                .build()
            WorkManager.getInstance(context).enqueue(request)
        }
    }
}

package com.nexapos.nexapos_mobile

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.ServerSocket
import kotlin.concurrent.thread

/**
 * This phone sending a payment message to the shop's PC over the Wi-Fi (WifiTillSender). The signatures are the very
 * ones the PC's side checks (test/domain/services/wifi_till_listener_test.dart): the two must never drift apart.
 */
class WifiTillSenderTest {
    private val key = "nwk_000102030405060708090a0b0c0d0e0f1011121314151617"
    private var server: ServerSocket? = null
    private var udp: DatagramSocket? = null
    @Volatile private var gotRequest = ""
    @Volatile private var gotBody = ""

    @After
    fun stop() {
        server?.close()
        udp?.close()
    }

    @Test
    fun theSignatureIsThePcsOwn() {
        assertEquals(
            "978e81d07b89b1b144a939a0c5674c9b7a50317adb8cab51faf099759664a4a5",
            WifiTillSender.signature(key, "MPESA", "UKJ1ABC2DE Confirmed. Ksh100.00 received from JOHN DOE"),
        )
        assertEquals("536e716600c4f1762be296483c11b3c242375080c07500cd30d86b022dac1d1d", WifiTillSender.signature(key, "", "test"))
        assertEquals(
            "2df34b449372eff1a29679c9f9301eeddd0fa972514d308ffae2fa03a9f30c65",
            WifiTillSender.signature(key, "Equity Bank", "Confirmed. KES. 1.00 from Jane Wanjiku received Ref. UKK3R41OJA"),
        )
        assertEquals("0cdeb188", WifiTillSender.keyId(key))
    }

    @Test
    fun theSetupLinkIsReadAsThePcWritesIt() {
        assertEquals(key to "192.168.1.10:47825", WifiTillSender.setupFrom("https://nexapos.cc/lite/phone.html#w=$key&a=192.168.1.10:47825"))
        assertEquals(key to "10.0.0.5:47825", WifiTillSender.setupFrom("  #a=10.0.0.5:47825&w=$key  "))
        assertNull(WifiTillSender.setupFrom("https://nexapos.cc/lite/phone.html#k=npk_0123456789abcdef0123456789abcdef0123456789abcdef"))
        assertNull(WifiTillSender.setupFrom("#w=$key&a=192.168.1.300:47825"))
        assertNull(WifiTillSender.setupFrom("#w=$key&a=192.168.1.10:70000"))
        assertNull(WifiTillSender.setupFrom("#w=$key&a=printer.local:47825"))
        assertNull(WifiTillSender.setupFrom("#w=${key.uppercase()}&a=192.168.1.10:47825"))
        assertNull(WifiTillSender.setupFrom(null))
        assertTrue(WifiTillSender.isKey(key))
        assertFalse(WifiTillSender.isKey("npk_" + "a".repeat(48)))
    }

    @Test
    fun theBodyCarriesTheSignatureNeverTheKey() {
        val body = WifiTillSender.body(key, "MPESA", "a \"quoted\" text")
        assertEquals(
            "{\"text\":\"a \\\"quoted\\\" text\",\"sender\":\"MPESA\",\"sig\":\"${WifiTillSender.signature(key, "MPESA", "a \"quoted\" text")}\"}",
            body,
        )
        assertFalse(body.contains(key))
        assertTrue(WifiTillSender.body(key, "", "test", test = true).endsWith(",\"test\":true}"))
    }

    /** A one-request web server on plain sockets, answering as the PC does (a length, then the connection closed). */
    private fun serve(status: Int, answer: String): String {
        val socket = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))
        server = socket
        thread(isDaemon = true) {
            socket.accept().use { client ->
                val input = client.getInputStream()
                val head = ByteArrayOutputStream()
                while (!head.toString("US-ASCII").endsWith("\r\n\r\n")) {
                    val b = input.read()
                    if (b < 0) break
                    head.write(b)
                }
                gotRequest = head.toString("US-ASCII")
                val length = Regex("Content-Length: (\\d+)").find(gotRequest)?.groupValues?.get(1)?.toInt() ?: 0
                val body = ByteArray(length)
                var read = 0
                while (read < length) {
                    val n = input.read(body, read, length - read)
                    if (n < 0) break
                    read += n
                }
                gotBody = String(body, 0, read, Charsets.UTF_8)
                val bytes = answer.toByteArray(Charsets.UTF_8)
                client.getOutputStream().apply {
                    write(("HTTP/1.1 $status OK\r\ncontent-type: application/json\r\ncontent-length: ${bytes.size}\r\n\r\n").toByteArray(Charsets.US_ASCII))
                    write(bytes)
                    flush()
                }
            }
        }
        return "127.0.0.1:${socket.localPort}"
    }

    @Test
    fun aMessageIsPostedToThePcAndItsAnswerRead() {
        val address = serve(200, """{"success":true,"recorded":true,"reason":"recorded"}""")
        val text = "UKJ1ABC2DE Confirmed. Ksh100.00 received from JOHN DOE"
        val answer = WifiTillSender.send(address, key, "MPESA", text)
        assertEquals(PaymentSmsSender.Answer(200, "recorded"), answer)
        assertTrue(gotRequest, gotRequest.startsWith("POST /payment HTTP/1.1\r\n"))
        assertTrue(gotRequest, gotRequest.contains("Content-Type: application/json\r\n"))
        assertTrue(gotRequest, gotRequest.contains("Connection: close\r\n"))
        assertEquals(WifiTillSender.body(key, "MPESA", text), gotBody)
    }

    @Test
    fun aRefusedKeyIsReadAsSuch() {
        val address = serve(401, """{"success":false,"reason":"bad_key","message":"..."}""")
        val answer = WifiTillSender.send(address, key, "MPESA", "x")
        assertEquals(PaymentSmsSender.Answer(401, "bad_key"), answer)
        assertEquals(SmsForwardRules.Outcome.KEY_REFUSED, SmsForwardRules.outcomeOf(answer.status))
    }

    @Test
    fun noPcToReachIsTryAgainLater() {
        val free = ServerSocket(0).use { it.localPort }
        val answer = WifiTillSender.send("127.0.0.1:$free", key, "MPESA", "x", timeoutMs = 3000)
        assertNull(answer.status)
        assertEquals(SmsForwardRules.Outcome.TRY_AGAIN, SmsForwardRules.outcomeOf(answer.status))
        assertNull(WifiTillSender.send("not an address", key, "MPESA", "x").status)
    }

    @Test
    fun thePcIsFoundOnTheNetworkByItsKeysPublicName() {
        val pc = DatagramSocket(0, InetAddress.getByName("127.0.0.1"))
        udp = pc
        thread(isDaemon = true) {
            val buffer = ByteArray(64)
            val packet = DatagramPacket(buffer, buffer.size)
            pc.receive(packet)
            if (String(packet.data, 0, packet.length, Charsets.UTF_8) != WifiTillSender.QUESTION) return@thread
            // Another shop's PC answers first; then this shop's.
            for (kid in listOf("ffffffff", WifiTillSender.keyId(key))) {
                val answer = "{\"nexapos\":\"till\",\"port\":47825,\"kid\":\"$kid\"}".toByteArray(Charsets.UTF_8)
                pc.send(DatagramPacket(answer, answer.size, packet.address, packet.port))
            }
        }
        val found = WifiTillSender.discover(
            WifiTillSender.keyId(key),
            port = pc.localPort,
            timeoutMs = 3000,
            targets = listOf(InetAddress.getByName("127.0.0.1")),
        )
        assertEquals("127.0.0.1:47825", found)
    }

    @Test
    fun noPcAnsweringIsNull() {
        val quiet = DatagramSocket(0, InetAddress.getByName("127.0.0.1"))
        udp = quiet
        assertNull(WifiTillSender.discover("0cdeb188", port = quiet.localPort, timeoutMs = 500, targets = listOf(InetAddress.getByName("127.0.0.1"))))
    }

    @Test
    fun anAnswerIsOnlyTakenFromThisShopsPc() {
        assertEquals(47825, WifiTillSender.answerOf("{\"nexapos\":\"till\",\"port\":47825,\"kid\":\"0cdeb188\"}", "0cdeb188"))
        assertNull(WifiTillSender.answerOf("{\"nexapos\":\"till\",\"port\":47825,\"kid\":\"0cdeb189\"}", "0cdeb188"))
        assertNull(WifiTillSender.answerOf("{\"nexapos\":\"other\",\"port\":47825,\"kid\":\"0cdeb188\"}", "0cdeb188"))
        assertNull(WifiTillSender.answerOf("{\"nexapos\":\"till\",\"port\":99999,\"kid\":\"0cdeb188\"}", "0cdeb188"))
        assertEquals("192.168.1.10" to 47825, WifiTillSender.hostPort("192.168.1.10:47825"))
        assertNull(WifiTillSender.hostPort("192.168.1:47825"))
    }
}

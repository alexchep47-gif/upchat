package interop

import com.bitchat.android.mesh.AnnouncementIdentityValidator
import com.bitchat.android.mesh.FragmentManager
import com.bitchat.android.model.IdentityAnnouncement
import com.bitchat.android.noise.NoisePeerIdentity
import com.bitchat.android.protocol.BinaryProtocol
import com.bitchat.android.protocol.BitchatPacket
import com.bitchat.android.protocol.MessageType
import com.bitchat.android.protocol.SpecialRecipients
import com.google.gson.GsonBuilder
import com.google.gson.JsonParser
import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters
import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import java.io.File
import kotlin.system.exitProcess

/**
 * gen <out.json>   : packets made by bitchat's own code, for UpChat to read.
 * check <in.json>  : packets made by UpChat, read and verified by bitchat's code.
 */
fun main(args: Array<String>) {
    System.setOut(java.io.PrintStream(java.io.FileOutputStream(java.io.FileDescriptor.out), true, "UTF-8"))
    when (args.getOrNull(0)) {
        "gen" -> gen(File(args[1]))
        "check" -> check(File(args[1]))
        "noise-peer" -> noisePeer()
        else -> { System.err.println("usage: gen|check <file>"); exitProcess(2) }
    }
}

private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
private fun String.unhex() = chunked(2).map { it.toInt(16).toByte() }.toByteArray()

private fun sign(data: ByteArray, key: Ed25519PrivateKeyParameters): ByteArray =
    Ed25519Signer().run { init(true, key); update(data, 0, data.size); generateSignature() }

private fun verify(sig: ByteArray, data: ByteArray, pub: ByteArray): Boolean = try {
    Ed25519Signer().run { init(false, Ed25519PublicKeyParameters(pub, 0)); update(data, 0, data.size); verifySignature(sig) }
} catch (_: Exception) { false }

private fun gen(out: File) {
    val noise = X25519PrivateKeyParameters(ByteArray(32) { (it + 1).toByte() }, 0)
    val noisePub = noise.generatePublicKey().encoded
    val signing = Ed25519PrivateKeyParameters(ByteArray(32) { (100 + it).toByte() }, 0)
    val signingPub = signing.generatePublicKey().encoded
    val peerID = NoisePeerIdentity.derivePeerID(noisePub)!!
    val now = System.currentTimeMillis()

    fun signed(p: BitchatPacket): BitchatPacket = p.copy(signature = sign(p.toBinaryDataForSigning()!!, signing))

    val announce = signed(
        BitchatPacket(
            version = 1u, type = MessageType.ANNOUNCE.value, senderID = peerID.unhex(), recipientID = null,
            timestamp = now.toULong(), payload = IdentityAnnouncement("Bob bitchat", noisePub, signingPub).encode()!!,
            ttl = 7u,
        )
    )
    fun message(text: String, ts: Long) = signed(
        BitchatPacket(
            version = 1u, type = MessageType.MESSAGE.value, senderID = peerID.unhex(),
            recipientID = SpecialRecipients.BROADCAST, timestamp = ts.toULong(),
            payload = text.toByteArray(Charsets.UTF_8), ttl = 7u,
        )
    )
    val short = message("Salut depuis bitchat 👋", now + 1)
    // Long and repetitive: bitchat compresses it on the wire.
    val longText = "Message long venu de bitchat. ".repeat(12)
    val long = message(longText, now + 2)
    // A relay lowers the TTL and re-encodes: the signature must still hold.
    val relayed = BinaryProtocol.decode(short.toBinaryData()!!)!!.copy(ttl = 6u)

    // Too big for one Bluetooth write: bitchat cuts it in fragments.
    val rnd = java.util.Random(42)
    val bigText = (1..1500).map { "abcdefghijklmnopqrstuvwxyz ".random(kotlin.random.Random(rnd.nextInt())) }.joinToString("") + " fin 🎉"
    val big = message(bigText, now + 3)
    val fragments = FragmentManager().createFragments(big)
    require(fragments.size > 1)

    val json = mapOf(
        "peerId" to peerID,
        "nickname" to "Bob bitchat",
        "noiseKey" to noisePub.hex(),
        "signingKey" to signingPub.hex(),
        "announce" to announce.toBinaryData()!!.hex(),
        "messages" to listOf(
            mapOf("text" to "Salut depuis bitchat 👋", "hex" to short.toBinaryData()!!.hex(), "ttl" to 7),
            mapOf("text" to longText, "hex" to long.toBinaryData()!!.hex(), "ttl" to 7,
                "compressed" to ((long.toBinaryData()!![11].toInt() and 0x04) != 0)),
            mapOf("text" to "Salut depuis bitchat 👋", "hex" to relayed.toBinaryData()!!.hex(), "ttl" to 6),
        ),
        "fragmented" to mapOf("text" to bigText, "parts" to fragments.map { it.toBinaryData()!!.hex() }),
    )
    out.writeText(GsonBuilder().setPrettyPrinting().create().toJson(json))
    println("bitchat packets written to $out (peer $peerID)")
}

private fun check(input: File) {
    val j = JsonParser.parseString(input.readText()).asJsonObject
    val failures = mutableListOf<String>()
    fun fail(s: String) { failures += s; System.err.println("ÉCHEC: $s") }

    val ann = BinaryProtocol.decode(j["announce"].asString.unhex())
    if (ann == null) fail("annonce illisible")
    val senderHex = ann?.senderID?.hex() ?: ""
    val announcement = ann?.let {
        AnnouncementIdentityValidator.verify(it, senderHex) { s, d, k -> verify(s, d, k) }
    }
    if (announcement == null) fail("annonce refusée (identité ou signature)")
    else {
        if (announcement.nickname != j["nickname"].asString) fail("pseudo ${announcement.nickname}")
        if (senderHex != j["peerId"].asString) fail("id $senderHex")
        println("annonce OK : ${announcement.nickname} ($senderHex)")
    }
    for (m in j["messages"].asJsonArray) {
        val o = m.asJsonObject
        val text = o["text"].asString
        val p = BinaryProtocol.decode(o["hex"].asString.unhex())
        if (p == null) { fail("message illisible: $text"); continue }
        if (p.type != MessageType.MESSAGE.value) fail("type ${p.type}")
        if (!(p.recipientID ?: ByteArray(0)).contentEquals(SpecialRecipients.BROADCAST)) fail("pas pour tous")
        if (String(p.payload, Charsets.UTF_8) != text) fail("texte ${String(p.payload)}")
        if (p.senderID.hex() != senderHex) fail("expéditeur ${p.senderID.hex()}")
        val key = announcement?.signingPublicKey
        val sig = p.signature
        if (key == null || sig == null || !verify(sig, p.toBinaryDataForSigning()!!, key)) fail("signature refusée: $text")
        else println("message OK (ttl ${p.ttl}) : $text")
    }
    j["fragmented"]?.asJsonObject?.let { f ->
        val text = f["text"].asString
        val fm = FragmentManager()
        var whole: BitchatPacket? = null
        for (h in f["parts"].asJsonArray) {
            val part = BinaryProtocol.decode(h.asString.unhex())
            if (part == null || part.type != MessageType.FRAGMENT.value) { fail("fragment illisible"); continue }
            whole = fm.handleFragment(part) ?: whole
        }
        val key = announcement?.signingPublicKey
        when {
            whole == null -> fail("fragments non réassemblés")
            String(whole.payload, Charsets.UTF_8) != text -> fail("texte réassemblé différent")
            key == null || !verify(whole.signature ?: ByteArray(0), whole.toBinaryDataForSigning()!!, key) -> fail("signature du message fragmenté")
            else -> println("message fragmenté OK (${f["parts"].asJsonArray.size()} morceaux)")
        }
    }
    if (failures.isNotEmpty()) exitProcess(1)
    println("bitchat accepte les paquets d’UpChat.")
}

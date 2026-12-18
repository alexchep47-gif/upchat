package interop

import com.bitchat.android.mesh.FragmentManager
import com.bitchat.android.model.IdentityAnnouncement
import com.bitchat.android.model.NoisePayload
import com.bitchat.android.model.NoisePayloadType
import com.bitchat.android.model.PrivateMessagePacket
import com.bitchat.android.noise.NoisePeerIdentity
import com.bitchat.android.noise.NoiseSessionManager
import com.bitchat.android.protocol.BinaryProtocol
import com.bitchat.android.protocol.BitchatPacket
import com.bitchat.android.protocol.MessageType
import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import java.security.SecureRandom

/**
 * A bitchat phone on stdin/stdout, built from bitchat's own Noise session
 * manager and payload classes, for UpChat's tests to talk to.
 *
 * In:  PKT <hex>            a packet from UpChat
 *      SEND <peer> <text>   private message (handshake first if needed)
 * Out: ID <peer>, PKT <hex> (packets for UpChat), ESTABLISHED <peer>,
 *      GOT <peer> <id> <text>, DELIVERED <id>, READ <id>
 *
 * Like the bitchat app, it acknowledges each private message (DELIVERED),
 * then marks it read (READ_RECEIPT) and answers "Reçu : <text>".
 */
fun noisePeer() {
    // Text lines in UTF-8 whatever the machine's locale.
    System.setOut(java.io.PrintStream(java.io.FileOutputStream(java.io.FileDescriptor.out), true, "UTF-8"))
    val input = System.`in`.bufferedReader(Charsets.UTF_8)
    val rnd = SecureRandom()
    val noise = X25519PrivateKeyParameters(rnd)
    val noisePriv = noise.encoded
    val noisePub = noise.generatePublicKey().encoded
    val signing = Ed25519PrivateKeyParameters(rnd)
    val signingPub = signing.generatePublicKey().encoded
    val me = NoisePeerIdentity.derivePeerID(noisePub)!!
    val manager = NoiseSessionManager(noisePriv, noisePub, me) { System.currentTimeMillis() }
    val fragments = FragmentManager()
    val pending = mutableMapOf<String, MutableList<String>>()

    fun hexOf(b: ByteArray) = b.joinToString("") { "%02x".format(it) }
    fun unhex(s: String) = s.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    fun out(line: String) { println(line); System.out.flush() }
    fun sign(p: BitchatPacket): BitchatPacket {
        val data = p.toBinaryDataForSigning()!!
        val sig = Ed25519Signer().run { init(true, signing); update(data, 0, data.size); generateSignature() }
        return p.copy(signature = sig)
    }
    fun emit(p: BitchatPacket) {
        for (f in fragments.createFragments(p)) out("PKT " + hexOf(f.toBinaryData()!!))
    }
    fun packet(type: MessageType, to: String?, payload: ByteArray) = BitchatPacket(
        version = 1u, type = type.value, senderID = unhex(me), recipientID = to?.let { unhex(it) },
        timestamp = System.currentTimeMillis().toULong(), payload = payload, ttl = 7u,
    )
    fun sendEncrypted(to: String, payload: NoisePayload) =
        emit(sign(packet(MessageType.NOISE_ENCRYPTED, to, manager.encrypt(payload.encode(), to))))
    fun sendText(to: String, text: String) {
        val id = java.util.UUID.randomUUID().toString().uppercase()
        val tlv = PrivateMessagePacket(id, text).encode(allowExtendedContent = true)!!
        sendEncrypted(to, NoisePayload(NoisePayloadType.PRIVATE_MESSAGE, tlv))
        out("SENT $id")
    }
    fun established(peer: String) {
        out("ESTABLISHED $peer")
        pending.remove(peer)?.forEach { sendText(peer, it) }
    }

    out("ID $me")
    emit(sign(packet(MessageType.ANNOUNCE, null, IdentityAnnouncement("Bob bitchat", noisePub, signingPub).encode()!!)))

    while (true) {
        val line = input.readLine() ?: break
        val parts = line.split(" ", limit = 3)
        try {
            when (parts[0]) {
                "SEND" -> {
                    val to = parts[1]
                    if (manager.hasEstablishedSession(to)) sendText(to, parts[2])
                    else {
                        pending.getOrPut(to) { mutableListOf() } += parts[2]
                        manager.initiateHandshake(to)?.let { emit(sign(packet(MessageType.NOISE_HANDSHAKE, to, it))) }
                    }
                }
                "PKT" -> {
                    var p = BinaryProtocol.decode(unhex(parts[1])) ?: continue
                    if (p.type == MessageType.FRAGMENT.value) p = fragments.handleFragment(p) ?: continue
                    val from = hexOf(p.senderID)
                    if (p.recipientID == null || hexOf(p.recipientID!!) != me) continue
                    when (p.type) {
                        MessageType.NOISE_HANDSHAKE.value -> {
                            val result = manager.processHandshakeMessageWithResult(from, p.payload)
                            // Answers go unsigned, as in bitchat's MessageHandler.
                            result.response?.let { emit(packet(MessageType.NOISE_HANDSHAKE, from, it)) }
                            if (manager.hasEstablishedSession(from)) established(from)
                        }
                        MessageType.NOISE_ENCRYPTED.value -> {
                            val plain = manager.decrypt(p.payload, from)
                            val payload = NoisePayload.decode(plain) ?: continue
                            when (payload.type) {
                                NoisePayloadType.PRIVATE_MESSAGE -> {
                                    val pm = PrivateMessagePacket.decode(payload.data) ?: continue
                                    out("GOT $from ${pm.messageID} ${pm.content}")
                                    sendEncrypted(from, NoisePayload(NoisePayloadType.DELIVERED, pm.messageID.toByteArray()))
                                    sendEncrypted(from, NoisePayload(NoisePayloadType.READ_RECEIPT, pm.messageID.toByteArray()))
                                    sendText(from, "Reçu : ${pm.content}")
                                }
                                NoisePayloadType.DELIVERED -> out("DELIVERED ${String(payload.data)}")
                                NoisePayloadType.READ_RECEIPT -> out("READ ${String(payload.data)}")
                                else -> {}
                            }
                        }
                    }
                }
            }
        } catch (e: Exception) {
            out("ERROR ${e.javaClass.simpleName}: ${e.message}")
        }
    }
}

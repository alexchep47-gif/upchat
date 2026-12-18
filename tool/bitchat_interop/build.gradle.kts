// Compiles bitchat-android's own protocol sources (unchanged, at a pinned
// commit) on the JVM, to check UpChat's phone mesh against the reference
// implementation. BITCHAT_DIR points at a bitchat-android checkout.
plugins {
    kotlin("jvm") version "2.1.21"
    application
}

repositories { mavenCentral() }

dependencies {
    implementation("org.bouncycastle:bcprov-jdk18on:1.85")
    implementation("com.google.code.gson:gson:2.11.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2")
}

kotlin { jvmToolchain(21) }

val bitchatDir = System.getenv("BITCHAT_DIR") ?: "${rootDir}/../../build/bitchat-android"
val bitchatFiles = listOf(
    "protocol/BinaryProtocol.kt",
    "protocol/CompressionUtil.kt",
    "protocol/DecompressionResourcePool.kt",
    "protocol/PacketPayloadLimits.kt",
    "protocol/MessagePadding.kt",
    "model/IdentityAnnouncement.kt",
    "model/PeerCapabilities.kt",
    "model/FragmentPayload.kt",
    "mesh/FragmentManager.kt",
    "mesh/AnnouncementIdentityValidator.kt",
    "mesh/MeshPacketUtils.kt",
    "noise/NoisePeerIdentity.kt",
    "noise/NoiseSession.kt",
    "noise/NoiseSessionManager.kt",
    "noise/southernstorm/**",
    "model/NoiseEncrypted.kt",
    "sync/PacketIdUtil.kt",
    "util/AppConstants.kt",
    "util/ByteArrayExtensions.kt",
)

val copyBitchat by tasks.registering(Copy::class) {
    from("$bitchatDir/app/src/main/java/com/bitchat/android") { include(bitchatFiles) }
    into(layout.buildDirectory.dir("bitchat-src/com/bitchat/android"))
}

sourceSets["main"].kotlin.srcDir(layout.buildDirectory.dir("bitchat-src"))
sourceSets["main"].java.srcDir(layout.buildDirectory.dir("bitchat-src"))
tasks.named("compileKotlin") { dependsOn(copyBitchat) }
tasks.named("compileJava") { dependsOn(copyBitchat) }

application { mainClass.set("interop.MainKt") }

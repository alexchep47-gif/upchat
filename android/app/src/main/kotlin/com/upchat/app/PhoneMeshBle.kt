package com.upchat.app

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothStatusCodes
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.ArrayDeque
import java.util.UUID

/**
 * Phone-to-phone Bluetooth links for the phone mesh (bitchat compatible).
 *
 * Each phone is both a GATT server that advertises the mesh service (other
 * phones connect to it and write packets; it sends packets back as
 * notifications) and a client that scans for the service and connects to
 * the phones it finds. Every packet is one write or one notification; the
 * protocol itself (signatures, relaying, fragments) is in Dart.
 *
 * It lives in the process, not in an activity, so links survive when the
 * window is closed.
 */
@SuppressLint("MissingPermission")
object PhoneMeshBle {
    private const val TAG = "PhoneMeshBle"
    val SERVICE: UUID = UUID.fromString("F47B5E2D-4A9E-4C5A-9B3F-8E1D2C3A4B5C")
    val CHARACTERISTIC: UUID = UUID.fromString("A1B2C3D4-E5F6-4A5B-8C9D-0E1F2A3B4C5D")
    val CCCD: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
    private const val MAX_CLIENT_LINKS = 6

    private val main = Handler(Looper.getMainLooper())
    private var context: Context? = null
    private var sink: EventChannel.EventSink? = null
    private var running = false
    private var peerId = ByteArray(0)

    private var server: BluetoothGattServer? = null
    private var serverChar: BluetoothGattCharacteristic? = null
    private val subscribed = LinkedHashMap<String, BluetoothDevice>()
    private val serverQueue = HashMap<String, ArrayDeque<ByteArray>>()
    private val serverBusy = HashSet<String>()

    private class ClientLink(val gatt: BluetoothGatt) {
        var char: BluetoothGattCharacteristic? = null
        var ready = false
        val queue = ArrayDeque<ByteArray>()
        var busy = false
    }
    private val clients = HashMap<String, ClientLink>()
    private val connecting = HashSet<String>()
    private val recentlyFailed = HashMap<String, Long>()

    fun register(messenger: BinaryMessenger, ctx: Context) {
        context = ctx.applicationContext
        MethodChannel(messenger, "upchat/phone_mesh").setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val id = call.argument<ByteArray>("peerId") ?: ByteArray(0)
                    val error = start(id)
                    if (error == null) result.success(true) else result.error("start", error, null)
                }
                "stop" -> { stop(); result.success(true) }
                "send" -> {
                    val data = call.argument<ByteArray>("data")
                    if (data != null) send(data, call.argument<String>("except"))
                    result.success(true)
                }
                "state" -> result.success(mapOf("running" to running, "links" to linkCount()))
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, "upchat/phone_mesh/events").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                sink = events
                emitLinks()
            }
            override fun onCancel(arguments: Any?) { sink = null }
        })
    }

    private fun emit(event: Map<String, Any?>) = main.post { sink?.success(event) }
    private fun emitLinks() = emit(mapOf("type" to "links", "count" to linkCount()))
    private fun linkCount(): Int = subscribed.size + clients.values.count { it.ready }

    private fun manager(): BluetoothManager? =
        context?.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager

    /** Returns an error message, or null when started. */
    @Synchronized
    fun start(id: ByteArray): String? {
        if (running) return null
        val ctx = context ?: return "Bluetooth indisponible"
        val mgr = manager() ?: return "Bluetooth indisponible"
        val adapter = mgr.adapter ?: return "Pas de Bluetooth sur ce téléphone"
        if (!adapter.isEnabled) return "Le Bluetooth est éteint"
        val advertiser = adapter.bluetoothLeAdvertiser
            ?: return "Ce téléphone ne peut pas s’annoncer en Bluetooth (mode périphérique non pris en charge)"
        peerId = id.copyOf(minOf(8, id.size))

        val gattServer = mgr.openGattServer(ctx, serverCallback) ?: return "Serveur Bluetooth indisponible"
        val service = BluetoothGattService(SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        val ch = BluetoothGattCharacteristic(
            CHARACTERISTIC,
            BluetoothGattCharacteristic.PROPERTY_READ or BluetoothGattCharacteristic.PROPERTY_WRITE or
                BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE or BluetoothGattCharacteristic.PROPERTY_NOTIFY,
            BluetoothGattCharacteristic.PERMISSION_READ or BluetoothGattCharacteristic.PERMISSION_WRITE,
        )
        ch.addDescriptor(BluetoothGattDescriptor(CCCD, BluetoothGattDescriptor.PERMISSION_READ or BluetoothGattDescriptor.PERMISSION_WRITE))
        service.addCharacteristic(ch)
        gattServer.addService(service)
        server = gattServer
        serverChar = ch

        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_HIGH)
            .setConnectable(true)
            .build()
        val data = AdvertiseData.Builder()
            .addServiceUuid(ParcelUuid(SERVICE))
            .setIncludeDeviceName(false)
            .setIncludeTxPowerLevel(false)
            .build()
        val response = AdvertiseData.Builder()
            .addServiceData(ParcelUuid(SERVICE), peerId)
            .setIncludeDeviceName(false)
            .setIncludeTxPowerLevel(false)
            .build()
        advertiser.startAdvertising(settings, data, response, advertiseCallback)

        val scanner = adapter.bluetoothLeScanner ?: return "Recherche Bluetooth indisponible"
        val filter = ScanFilter.Builder().setServiceUuid(ParcelUuid(SERVICE)).build()
        val scanSettings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_BALANCED).build()
        scanner.startScan(listOf(filter), scanSettings, scanCallback)
        running = true
        Log.i(TAG, "phone mesh started")
        emitLinks()
        return null
    }

    @Synchronized
    fun stop() {
        if (!running) return
        running = false
        val adapter = manager()?.adapter
        try { adapter?.bluetoothLeAdvertiser?.stopAdvertising(advertiseCallback) } catch (_: Exception) {}
        try { adapter?.bluetoothLeScanner?.stopScan(scanCallback) } catch (_: Exception) {}
        for (c in clients.values) try { c.gatt.disconnect(); c.gatt.close() } catch (_: Exception) {}
        clients.clear()
        connecting.clear()
        try { server?.close() } catch (_: Exception) {}
        server = null
        serverChar = null
        subscribed.clear()
        serverQueue.clear()
        serverBusy.clear()
        emitLinks()
    }

    /** Sends to every linked phone except the link named [except]. */
    @Synchronized
    fun send(data: ByteArray, except: String?) {
        if (!running) return
        for ((addr, device) in subscribed) {
            val link = "s:$addr"
            if (link == except) continue
            serverQueue.getOrPut(addr) { ArrayDeque() }.add(data)
            pumpServer(addr, device)
        }
        for ((addr, c) in clients) {
            val link = "c:$addr"
            if (link == except || !c.ready) continue
            c.queue.add(data)
            pumpClient(c)
        }
    }

    // ---- server side --------------------------------------------------------

    private fun pumpServer(addr: String, device: BluetoothDevice) {
        if (serverBusy.contains(addr)) return
        val next = serverQueue[addr]?.poll() ?: return
        val ch = serverChar ?: return
        val s = server ?: return
        serverBusy.add(addr)
        val ok = if (Build.VERSION.SDK_INT >= 33) {
            s.notifyCharacteristicChanged(device, ch, false, next) == BluetoothStatusCodes.SUCCESS
        } else {
            @Suppress("DEPRECATION")
            ch.value = next
            @Suppress("DEPRECATION")
            s.notifyCharacteristicChanged(device, ch, false)
        }
        if (!ok) {
            // Busy stack: keep the packet and try again shortly.
            serverQueue[addr]?.addFirst(next)
            serverBusy.remove(addr)
            main.postDelayed({
                synchronized(this) { subscribed[addr]?.let { pumpServer(addr, it) } }
            }, 50)
        }
    }

    private val serverCallback = object : BluetoothGattServerCallback() {
        override fun onConnectionStateChange(device: BluetoothDevice, status: Int, newState: Int) {
            if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                synchronized(this@PhoneMeshBle) {
                    subscribed.remove(device.address)
                    serverQueue.remove(device.address)
                    serverBusy.remove(device.address)
                }
                emitLinks()
            }
        }

        override fun onCharacteristicWriteRequest(
            device: BluetoothDevice, requestId: Int, characteristic: BluetoothGattCharacteristic,
            preparedWrite: Boolean, responseNeeded: Boolean, offset: Int, value: ByteArray?,
        ) {
            if (characteristic.uuid == CHARACTERISTIC && value != null) {
                emit(mapOf("type" to "packet", "link" to "s:${device.address}", "data" to value))
            }
            if (responseNeeded) server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
        }

        override fun onDescriptorWriteRequest(
            device: BluetoothDevice, requestId: Int, descriptor: BluetoothGattDescriptor,
            preparedWrite: Boolean, responseNeeded: Boolean, offset: Int, value: ByteArray?,
        ) {
            if (descriptor.uuid == CCCD && value != null) {
                synchronized(this@PhoneMeshBle) {
                    if (value.contentEquals(BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)) {
                        subscribed[device.address] = device
                    } else {
                        subscribed.remove(device.address)
                    }
                }
                emitLinks()
            }
            if (responseNeeded) server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
        }

        override fun onNotificationSent(device: BluetoothDevice, status: Int) {
            synchronized(this@PhoneMeshBle) {
                serverBusy.remove(device.address)
                subscribed[device.address]?.let { pumpServer(device.address, it) }
            }
        }
    }

    private val advertiseCallback = object : AdvertiseCallback() {
        override fun onStartFailure(errorCode: Int) {
            Log.w(TAG, "advertising failed: $errorCode")
            emit(mapOf("type" to "error", "message" to "Annonce Bluetooth refusée par le téléphone (code $errorCode)"))
        }
    }

    // ---- client side --------------------------------------------------------

    private val scanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) = found(result)
        override fun onBatchScanResults(results: MutableList<ScanResult>) = results.forEach { found(it) }
        override fun onScanFailed(errorCode: Int) {
            emit(mapOf("type" to "error", "message" to "Recherche Bluetooth refusée (code $errorCode)"))
        }
    }

    @Synchronized
    private fun found(result: ScanResult) {
        if (!running) return
        val device = result.device
        val addr = device.address
        if (clients.containsKey(addr) || connecting.contains(addr) || subscribed.containsKey(addr)) return
        if (clients.size + connecting.size >= MAX_CLIENT_LINKS) return
        val failedAt = recentlyFailed[addr]
        if (failedAt != null && System.currentTimeMillis() - failedAt < 15_000) return
        // Our own advertisement, seen through another path, carries our id.
        val theirId = result.scanRecord?.getServiceData(ParcelUuid(SERVICE))
        if (theirId != null && theirId.contentEquals(peerId)) return
        val ctx = context ?: return
        connecting.add(addr)
        device.connectGatt(ctx, false, clientCallback, BluetoothDevice.TRANSPORT_LE)
    }

    private val clientCallback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
            val addr = gatt.device.address
            if (newState == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
                synchronized(this@PhoneMeshBle) {
                    if (!running) { gatt.close(); return }
                    connecting.remove(addr)
                    clients[addr] = ClientLink(gatt)
                }
                if (!gatt.requestMtu(517)) gatt.discoverServices()
            } else {
                synchronized(this@PhoneMeshBle) {
                    connecting.remove(addr)
                    val had = clients.remove(addr)
                    if (had == null || !had.ready) recentlyFailed[addr] = System.currentTimeMillis()
                }
                gatt.close()
                emitLinks()
            }
        }

        override fun onMtuChanged(gatt: BluetoothGatt, mtu: Int, status: Int) {
            gatt.discoverServices()
        }

        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
            val ch = gatt.getService(SERVICE)?.getCharacteristic(CHARACTERISTIC)
            if (status != BluetoothGatt.GATT_SUCCESS || ch == null) {
                gatt.disconnect()
                return
            }
            synchronized(this@PhoneMeshBle) { clients[gatt.device.address]?.char = ch }
            gatt.setCharacteristicNotification(ch, true)
            val cccd = ch.getDescriptor(CCCD)
            if (cccd == null) {
                linkReady(gatt)
                return
            }
            if (Build.VERSION.SDK_INT >= 33) {
                gatt.writeDescriptor(cccd, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
            } else {
                @Suppress("DEPRECATION")
                cccd.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                @Suppress("DEPRECATION")
                gatt.writeDescriptor(cccd)
            }
        }

        override fun onDescriptorWrite(gatt: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {
            linkReady(gatt)
        }

        // Android 13+.
        override fun onCharacteristicChanged(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) {
            if (characteristic.uuid == CHARACTERISTIC) {
                emit(mapOf("type" to "packet", "link" to "c:${gatt.device.address}", "data" to value))
            }
        }

        // Android 12 and older.
        @Deprecated("Deprecated in Java")
        override fun onCharacteristicChanged(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
            if (Build.VERSION.SDK_INT >= 33) return
            @Suppress("DEPRECATION")
            val value = characteristic.value ?: return
            if (characteristic.uuid == CHARACTERISTIC) {
                emit(mapOf("type" to "packet", "link" to "c:${gatt.device.address}", "data" to value.copyOf()))
            }
        }

        override fun onCharacteristicWrite(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
            synchronized(this@PhoneMeshBle) {
                val c = clients[gatt.device.address] ?: return
                c.busy = false
                pumpClient(c)
            }
        }
    }

    private fun linkReady(gatt: BluetoothGatt) {
        synchronized(this) {
            val c = clients[gatt.device.address] ?: return
            if (c.ready) return
            c.ready = true
        }
        Log.i(TAG, "linked to ${gatt.device.address}")
        emitLinks()
    }

    private fun pumpClient(c: ClientLink) {
        if (c.busy) return
        val ch = c.char ?: return
        val next = c.queue.poll() ?: return
        c.busy = true
        val ok = if (Build.VERSION.SDK_INT >= 33) {
            c.gatt.writeCharacteristic(ch, next, BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE) == BluetoothStatusCodes.SUCCESS
        } else {
            @Suppress("DEPRECATION")
            ch.writeType = BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
            @Suppress("DEPRECATION")
            ch.value = next
            @Suppress("DEPRECATION")
            c.gatt.writeCharacteristic(ch)
        }
        if (!ok) {
            // Busy stack: try again shortly rather than drop the packet.
            c.queue.addFirst(next)
            c.busy = false
            main.postDelayed({ synchronized(this) { pumpClient(c) } }, 50)
        }
    }
}

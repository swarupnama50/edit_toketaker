package com.example.token_taker

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothSocket
import java.io.OutputStream
import java.util.UUID

object BtPrinter {
    private val SPP: UUID = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")
    private var socket: BluetoothSocket? = null
    private var out: OutputStream? = null

    /** Returns null on success, otherwise the error text. */
    @SuppressLint("MissingPermission")
    fun connect(mac: String): String? {
        close()
        val adapter = BluetoothAdapter.getDefaultAdapter() ?: return "No Bluetooth"
        val device = try {
            adapter.getRemoteDevice(mac)
        } catch (e: Exception) {
            return "Bad address: ${e.message}"
        }
        adapter.cancelDiscovery()

        val attempts = listOf<() -> BluetoothSocket>(
            { device.createRfcommSocketToServiceRecord(SPP) },
            { device.createInsecureRfcommSocketToServiceRecord(SPP) },
            {
                device.javaClass
                    .getMethod("createRfcommSocket", Int::class.javaPrimitiveType)
                    .invoke(device, 1) as BluetoothSocket
            }
        )

        var last = "unknown"
        for (make in attempts) {
            var s: BluetoothSocket? = null
            try {
                s = make()
                s.connect()
                socket = s
                out = s.outputStream
                return null
            } catch (e: Exception) {
                last = e.message ?: e.toString()
                try { s?.close() } catch (_: Exception) {}
                Thread.sleep(300)
            }
        }
        return last
    }

    fun write(bytes: ByteArray) {
        val o = out ?: throw IllegalStateException("Not connected")
        o.write(bytes)
        o.flush()
    }

    fun close() {
        try { out?.close() } catch (_: Exception) {}
        try { socket?.close() } catch (_: Exception) {}
        out = null
        socket = null
    }
}
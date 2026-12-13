package com.sehra.cam

import java.net.Inet4Address
import java.net.NetworkInterface

object NetUtil {
    /** IPv4 addresses of this phone, Wi-Fi first, then Tailscale (100.x). */
    fun addresses(): List<String> {
        val out = mutableListOf<String>()
        try {
            for (ni in NetworkInterface.getNetworkInterfaces()) {
                if (!ni.isUp || ni.isLoopback) continue
                for (a in ni.inetAddresses) {
                    if (a is Inet4Address && !a.isLoopbackAddress) out += a.hostAddress ?: continue
                }
            }
        } catch (_: Exception) {
        }
        return out.sortedBy { if (it.startsWith("100.")) 1 else 0 }
    }
}

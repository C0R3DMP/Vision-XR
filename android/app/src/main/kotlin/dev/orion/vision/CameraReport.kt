package dev.orion.vision

import android.content.Context
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.os.Build

/**
 * What the phone says about its cameras, for Dart's choice of a camera for
 * the hands (camera_geometry.dart, ultraWidePlan): every camera id with its
 * facing, focal lengths, sensor size and field of view, the physical
 * cameras behind a logical one, and the sets Android allows to stream at
 * the same time (CameraManager.getConcurrentCameraIds, Android 11+).
 */
object CameraReport {
    fun of(context: Context): Map<String, Any?> = try {
        val cm = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val ids = cm.cameraIdList.toList()
        val seen = LinkedHashSet<String>(ids)
        val cameras = ArrayList<Map<String, Any?>>()
        fun describe(id: String, logical: String?) {
            val c = cm.getCameraCharacteristics(id)
            val focal = c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.map { it.toDouble() } ?: emptyList()
            val size = c.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)
            val hfov = if (size != null && focal.isNotEmpty()) Math.toDegrees(2 * Math.atan(maxOf(size.width, size.height) / 2.0 / focal.first())) else null
            val caps = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES)?.toList() ?: emptyList()
            val physical = if (Build.VERSION.SDK_INT >= 28) c.physicalCameraIds.toList() else emptyList()
            cameras.add(
                mapOf(
                    "id" to id,
                    "logicalOf" to logical,
                    "facing" to when (c.get(CameraCharacteristics.LENS_FACING)) {
                        CameraCharacteristics.LENS_FACING_BACK -> "back"
                        CameraCharacteristics.LENS_FACING_FRONT -> "front"
                        else -> "external"
                    },
                    "focalMm" to focal,
                    "sensorMm" to size?.let { listOf(it.width.toDouble(), it.height.toDouble()) },
                    "hfovDeg" to hfov,
                    "logical" to caps.contains(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_LOGICAL_MULTI_CAMERA),
                    "physicalIds" to physical,
                    "level" to c.get(CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL),
                ),
            )
            for (p in physical) if (seen.add(p)) describe(p, id)
        }
        for (id in ids) describe(id, null)
        val concurrent = if (Build.VERSION.SDK_INT >= 30) {
            cm.concurrentCameraIds.map { it.toList().sorted() }
        } else {
            emptyList()
        }
        mapOf("cameras" to cameras, "concurrent" to concurrent, "sdk" to Build.VERSION.SDK_INT)
    } catch (e: Throwable) {
        mapOf("error" to "${e.javaClass.simpleName}: ${e.message}")
    }
}

package com.goshawk.volleylive.stream

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import android.view.WindowManager

/**
 * Helper systemowy do weryfikacji optymalizacji baterii, otwierania listy ustawień baterii,
 * odczytu realnego stanu baterii/termiki oraz przyciemniania jasności ekranu w trybie statywu.
 */
object SystemPowerHelper {
    private const val TAG = "SystemPowerHelper"

    fun isIgnoringBatteryOptimizations(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return true
        }
        return try {
            val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
            pm?.isIgnoringBatteryOptimizations(context.packageName) ?: false
        } catch (e: Exception) {
            Log.w(TAG, "isIgnoringBatteryOptimizations failed: ${e.message}")
            false
        }
    }

    /**
     * Otwiera ogólną listę ustawień optymalizacji baterii w Androidzie (bez wymagania
     * zastrzeżonego uprawnienia REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).
     */
    fun openBatteryOptimizationSettings(context: Context): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                val intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(intent)
                return true
            } catch (e: ActivityNotFoundException) {
                Log.w(TAG, "ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS unavailable, opening app details: ${e.message}")
            } catch (e: Exception) {
                Log.w(TAG, "openBatteryOptimizationSettings failed: ${e.message}")
            }
        }

        return try {
            val fallbackIntent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:${context.packageName}")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(fallbackIntent)
            true
        } catch (e: Exception) {
            Log.e(TAG, "Fallback app details settings failed: ${e.message}")
            false
        }
    }

    fun getDeviceHealth(context: Context): Map<String, Any> {
        val batteryStatus = try {
            context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        } catch (_: Exception) {
            null
        }

        val bm = context.getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
        var level = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1
        if (level < 0 || level > 100) {
            val rawLevel = batteryStatus?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
            val scale = batteryStatus?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
            level = if (rawLevel >= 0 && scale > 0) {
                ((rawLevel * 100f) / scale).toInt().coerceIn(0, 100)
            } else {
                100
            }
        }

        val status = batteryStatus?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL

        val tempTenths = batteryStatus?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) ?: 0
        val batteryTempC = tempTenths / 10.0

        val thermalState = resolveThermalState(context)

        return mapOf(
            "batteryLevel" to level,
            "isCharging" to isCharging,
            "batteryTempC" to batteryTempC,
            "thermalState" to thermalState,
            "isIgnoringBatteryOptimizations" to isIgnoringBatteryOptimizations(context)
        )
    }

    private fun resolveThermalState(context: Context): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            return "nominal"
        }
        return try {
            val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return "nominal"
            when (pm.currentThermalStatus) {
                PowerManager.THERMAL_STATUS_NONE -> "nominal"
                PowerManager.THERMAL_STATUS_LIGHT -> "light"
                PowerManager.THERMAL_STATUS_MODERATE -> "moderate"
                PowerManager.THERMAL_STATUS_SEVERE -> "severe"
                PowerManager.THERMAL_STATUS_CRITICAL -> "critical"
                PowerManager.THERMAL_STATUS_EMERGENCY,
                PowerManager.THERMAL_STATUS_SHUTDOWN -> "emergency"
                else -> "nominal"
            }
        } catch (e: Exception) {
            Log.w(TAG, "resolveThermalState failed: ${e.message}")
            "nominal"
        }
    }

    fun setScreenDimmed(activity: Activity, dimmed: Boolean) {
        activity.runOnUiThread {
            try {
                val window = activity.window ?: return@runOnUiThread
                val params = window.attributes
                params.screenBrightness = if (dimmed) {
                    0.01f
                } else {
                    WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                }
                window.attributes = params
            } catch (e: Exception) {
                Log.w(TAG, "setScreenDimmed failed: ${e.message}")
            }
        }
    }
}

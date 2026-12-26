package com.thodstein.omniforge

import android.app.PendingIntent
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Log
import androidx.annotation.RequiresApi

/** Действие запуска мобильного сканера из плитки быстрых настроек. */
const val ACTION_OPEN_SCANNER = "com.thodstein.omniforge.OPEN_SCANNER"

/**
 * Плитка быстрых настроек Android «Сканер OCR».
 *
 * По нажатию открывает [MainActivity] с действием [ACTION_OPEN_SCANNER];
 * Activity передаёт событие `onOpenScanner` в Dart по каналу
 * `com.thodstein.omniforge/foreground` (см. `MainActivity`).
 */
@RequiresApi(Build.VERSION_CODES.N)
class ScannerTileService : TileService() {
    private companion object {
        const val TAG = "OmniForgeTile"
        const val REQUEST_OPEN_SCANNER = 4202
        const val TILE_LABEL = "Сканер OCR"
        const val TILE_SUBTITLE = "OmniForge"
    }

    override fun onTileAdded() {
        super.onTileAdded()
        updateTile()
    }

    override fun onStartListening() {
        super.onStartListening()
        updateTile()
    }

    override fun onClick() {
        super.onClick()
        try {
            val intent =
                Intent(this, MainActivity::class.java).apply {
                    action = ACTION_OPEN_SCANNER
                    addFlags(
                        Intent.FLAG_ACTIVITY_NEW_TASK or
                            Intent.FLAG_ACTIVITY_SINGLE_TOP or
                            Intent.FLAG_ACTIVITY_CLEAR_TOP,
                    )
                }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                val pendingIntent =
                    PendingIntent.getActivity(
                        this,
                        REQUEST_OPEN_SCANNER,
                        intent,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                    )
                startActivityAndCollapse(pendingIntent)
            } else {
                @Suppress("DEPRECATION")
                startActivityAndCollapse(intent)
            }
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось открыть сканер из плитки быстрых настроек", error)
        }
    }

    private fun updateTile() {
        val tile = qsTile ?: return
        tile.label = TILE_LABEL
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = TILE_SUBTITLE
        }
        tile.state = Tile.STATE_INACTIVE
        tile.icon = Icon.createWithResource(this, R.drawable.ic_tile_scanner)
        tile.updateTile()
    }
}

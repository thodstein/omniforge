package com.thodstein.omniforge

import android.app.PendingIntent
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Log
import androidx.annotation.RequiresApi

/**
 * Плитка быстрых настроек Android «Инструменты».
 *
 * По нажатию открывает [MainActivity] с действием [QuickActions.ACTION_OPEN_TOOL]
 * и extra [QuickActions.EXTRA_OPEN_TOOL] = [QuickActions.TOOL_TOOLS]; Activity
 * передаёт событие `onOpenTool` в Dart по каналу [QuickActions.CHANNEL] и
 * выбирает вкладку «Инструменты».
 */
@RequiresApi(Build.VERSION_CODES.N)
class QuickToolsTileService : TileService() {
    private companion object {
        const val TAG = "OmniForgeTile"
        const val REQUEST_OPEN_TOOLS = 4205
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
                    action = QuickActions.ACTION_OPEN_TOOL
                    putExtra(QuickActions.EXTRA_OPEN_TOOL, QuickActions.TOOL_TOOLS)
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
                        REQUEST_OPEN_TOOLS,
                        intent,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                    )
                startActivityAndCollapse(pendingIntent)
            } else {
                @Suppress("DEPRECATION")
                startActivityAndCollapse(intent)
            }
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось открыть хаб инструментов из плитки быстрых настроек", error)
        }
    }

    private fun updateTile() {
        val tile = qsTile ?: return
        tile.label = getString(R.string.tile_tools_label)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = TILE_SUBTITLE
        }
        tile.state = Tile.STATE_INACTIVE
        tile.icon = Icon.createWithResource(this, R.drawable.ic_tile_tools)
        tile.updateTile()
    }
}

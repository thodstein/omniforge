package com.thodstein.omniforge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ForegroundServiceTest {
    @Test
    fun commandForActionRecognizesStopStartUpdateAndUnknown() {
        assertEquals(ForegroundService.Command.STOP, ForegroundService.commandForAction(NotificationState.ACTION_STOP))
        assertEquals(ForegroundService.Command.SHOW, ForegroundService.commandForAction(NotificationState.ACTION_START))
        assertEquals(
            ForegroundService.Command.SHOW,
            ForegroundService.commandForAction(NotificationState.ACTION_UPDATE),
        )
        assertEquals(ForegroundService.Command.SHOW, ForegroundService.commandForAction(null))
        assertEquals(ForegroundService.Command.IGNORE, ForegroundService.commandForAction("other.action"))
        assertEquals(ForegroundService.Command.IGNORE, ForegroundService.commandForAction(""))
    }

    @Test
    fun foregroundTypeIsDataSyncOnlyFromApi29() {
        assertNull(ForegroundService.foregroundTypeForApi(26))
        assertNull(ForegroundService.foregroundTypeForApi(28))
        assertEquals(1, ForegroundService.foregroundTypeForApi(29))
        assertEquals(1, ForegroundService.foregroundTypeForApi(34))
        assertEquals(1, ForegroundService.foregroundTypeForApi(37))
    }
}

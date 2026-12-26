package com.thodstein.omniforge.pdf

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PdfEncryptionMappingTest {
    @Test
    fun missingPermissionsGrantEverything() {
        val permission = PdfEncryptionMapping.buildAccessPermission(null)
        assertTrue(permission.canPrint())
        assertTrue(permission.canPrintFaithful())
        assertTrue(permission.canExtractContent())
        assertTrue(permission.canModify())
        assertTrue(permission.canModifyAnnotations())
        assertTrue(permission.canFillInForm())
        assertTrue(permission.canAssembleDocument())
        assertTrue(permission.canExtractForAccessibility())
    }

    @Test
    fun viewOnlyPermissionsDenyEverythingExceptAccessibility() {
        val permission =
            PdfEncryptionMapping.buildAccessPermission(
                mapOf(
                    "print" to false,
                    "printHighQuality" to false,
                    "copy" to false,
                    "modify" to false,
                    "annotate" to false,
                    "forms" to false,
                    "assemble" to false,
                    "accessibility" to true,
                ),
            )
        assertFalse(permission.canPrint())
        assertFalse(permission.canPrintFaithful())
        assertFalse(permission.canExtractContent())
        assertFalse(permission.canModify())
        assertFalse(permission.canModifyAnnotations())
        assertFalse(permission.canFillInForm())
        assertFalse(permission.canAssembleDocument())
        assertTrue(permission.canExtractForAccessibility())
    }

    @Test
    fun highQualityPrintRequiresPrintPermission() {
        val lowQuality =
            PdfEncryptionMapping.buildAccessPermission(
                mapOf("print" to true, "printHighQuality" to false),
            )
        assertTrue(lowQuality.canPrint())
        assertFalse(lowQuality.canPrintFaithful())
        val deniedPrint =
            PdfEncryptionMapping.buildAccessPermission(
                mapOf("print" to false, "printHighQuality" to true),
            )
        assertFalse(deniedPrint.canPrint())
        assertFalse(deniedPrint.canPrintFaithful())
    }

    @Test
    fun partialPermissionsKeepDefaultsForMissingKeys() {
        val permission = PdfEncryptionMapping.buildAccessPermission(mapOf("copy" to false))
        assertFalse(permission.canExtractContent())
        assertTrue(permission.canPrint())
        assertTrue(permission.canModify())
        assertTrue(permission.canFillInForm())
    }
}

package com.thodstein.omniforge.pdf

import com.tom_roush.pdfbox.pdmodel.encryption.AccessPermission

/**
 * Преобразование карты прав доступа OmniForge (`print`, `printHighQuality`,
 * `copy`, `modify`, `annotate`, `forms`, `assemble`, `accessibility`) в
 * [AccessPermission] PDFBox. Отсутствующие ключи считаются разрешёнными —
 * как значения по умолчанию у `PdfPermissions` в Dart-слое.
 */
object PdfEncryptionMapping {
    fun buildAccessPermission(permissions: Map<*, *>?): AccessPermission {
        fun flag(key: String): Boolean = (permissions?.get(key) as? Boolean) ?: true

        val canPrint = flag("print")
        val canPrintHighQuality = canPrint && flag("printHighQuality")
        val permission = AccessPermission()
        permission.setCanPrint(canPrint)
        permission.setCanPrintFaithful(canPrintHighQuality)
        permission.setCanExtractContent(flag("copy"))
        permission.setCanModify(flag("modify"))
        permission.setCanModifyAnnotations(flag("annotate"))
        permission.setCanFillInForm(flag("forms"))
        permission.setCanAssembleDocument(flag("assemble"))
        permission.setCanExtractForAccessibility(flag("accessibility"))
        return permission
    }
}

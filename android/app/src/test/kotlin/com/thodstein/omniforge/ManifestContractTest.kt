package com.thodstein.omniforge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

class ManifestContractTest {
    private val androidNs = "http://schemas.android.com/apk/res/android"

    private fun manifestFile(): File {
        val candidates =
            listOf(
                File("src/main/AndroidManifest.xml"),
                File("app/src/main/AndroidManifest.xml"),
                File("android/app/src/main/AndroidManifest.xml"),
                File("../app/src/main/AndroidManifest.xml"),
            )
        return candidates.firstOrNull { it.isFile }
            ?: error("AndroidManifest.xml не найден (ожидался рядом с модулем android/app)")
    }

    private fun parseManifest(): Element {
        val factory =
            DocumentBuilderFactory.newInstance().apply {
                isNamespaceAware = true
                setFeature("http://apache.org/xml/features/disallow-doctype-decl", true)
                setFeature("http://xml.org/sax/features/external-general-entities", false)
                setFeature("http://xml.org/sax/features/external-parameter-entities", false)
            }
        return factory.newDocumentBuilder().parse(manifestFile()).documentElement
    }

    private fun elements(
        root: Element,
        tag: String,
    ): List<Element> {
        val nodes = root.getElementsByTagName(tag)
        val result = ArrayList<Element>(nodes.length)
        for (index in 0 until nodes.length) {
            result.add(nodes.item(index) as Element)
        }
        return result
    }

    private fun Element.androidAttr(name: String): String = getAttributeNS(androidNs, name)

    @Test
    fun permissionsAndBackupPolicyMatchSecurityContract() {
        val manifest = parseManifest()
        val permissions = elements(manifest, "uses-permission")
        val permissionNames = permissions.map { it.androidAttr("name") }
        assertTrue(permissionNames.contains("android.permission.POST_NOTIFICATIONS"))
        assertTrue(permissionNames.contains("android.permission.FOREGROUND_SERVICE"))
        assertTrue(permissionNames.contains("android.permission.FOREGROUND_SERVICE_DATA_SYNC"))
        assertTrue(permissionNames.contains("android.permission.REQUEST_INSTALL_PACKAGES"))
        assertTrue(permissionNames.contains("android.permission.CAMERA"))
        assertTrue(permissionNames.contains("android.permission.INTERNET"))
        assertTrue(
            permissions.any {
                it.androidAttr("name") == "android.permission.ACCESS_NETWORK_STATE" &&
                    it.getAttributeNS("http://schemas.android.com/tools", "node") == "remove"
            },
        )

        val declared =
            elements(manifest, "permission").firstOrNull {
                it.androidAttr("name") == ProviderContract.READ_PERMISSION
            }
        assertNotNull("Не объявлено разрешение ${ProviderContract.READ_PERMISSION}", declared)
        assertEquals("signature", declared!!.androidAttr("protectionLevel"))

        val application = elements(manifest, "application").single()
        assertEquals("false", application.androidAttr("allowBackup"))
        assertEquals("false", application.androidAttr("fullBackupContent"))
        assertEquals("@xml/data_extraction_rules", application.androidAttr("dataExtractionRules"))
        val rules = File(manifestFile().parentFile, "res/xml/data_extraction_rules.xml")
        assertTrue("Нет res/xml/data_extraction_rules.xml", rules.isFile)
        val rulesText = rules.readText()
        assertTrue(rulesText.contains("<cloud-backup>"))
        assertTrue(rulesText.contains("<device-transfer>"))
        assertTrue(rulesText.contains("<exclude domain=\"database\" path=\".\" />"))
    }

    @Test
    fun contentProviderAndForegroundServiceAreProtected() {
        val manifest = parseManifest()
        val provider =
            elements(manifest, "provider").firstOrNull {
                it.androidAttr("name") == ".OmniForgeContentProvider"
            }
        assertNotNull("Провайдер .OmniForgeContentProvider не найден", provider)
        assertEquals(ProviderContract.AUTHORITY, provider!!.androidAttr("authorities"))
        assertEquals("true", provider.androidAttr("exported"))
        assertEquals(ProviderContract.READ_PERMISSION, provider.androidAttr("readPermission"))
        assertEquals("false", provider.androidAttr("grantUriPermissions"))

        val service =
            elements(manifest, "service").firstOrNull {
                it.androidAttr("name") == ".ForegroundService"
            }
        assertNotNull("Сервис .ForegroundService не найден", service)
        assertEquals("false", service!!.androidAttr("exported"))
        assertEquals("dataSync", service.androidAttr("foregroundServiceType"))
    }

    @Test
    fun activityDeclaresExternalShareDeepLinkAndFileViewFilters() {
        val manifest = parseManifest()
        val activity =
            elements(manifest, "activity").firstOrNull {
                it.androidAttr("name") == ".MainActivity"
            }
        assertNotNull("MainActivity не найдена", activity)
        assertEquals("true", activity!!.androidAttr("exported"))

        val filters = elements(activity, "intent-filter")
        val actions = filters.flatMap { filter -> elements(filter, "action").map { it.androidAttr("name") } }
        assertTrue(actions.contains("android.intent.action.SEND"))
        assertTrue(actions.contains("android.intent.action.SEND_MULTIPLE"))
        assertTrue(actions.contains("android.intent.action.VIEW"))
        assertTrue(actions.contains(ExternalIntentParser.ACTION_SCAN_DOCUMENT))
        assertTrue(actions.contains(ExternalIntentParser.ACTION_SCAN_DOCUMENT_LEGACY))
        // Внешние действия перенесены на прозрачный трамплин ExternalActionActivity.
        assertFalse(actions.contains(ExternalIntentParser.ACTION_RUN_PIPELINE))
        assertFalse(actions.contains(ExternalIntentParser.ACTION_CONVERT))
        assertFalse(actions.contains(ExternalIntentParser.ACTION_OCR))
        assertFalse(actions.contains(ExternalIntentParser.ACTION_RUN_PIPELINE_LEGACY))
        assertFalse(actions.contains(ExternalIntentParser.ACTION_CONVERT_LEGACY))
        assertFalse(actions.contains(ExternalIntentParser.ACTION_OCR_LEGACY))

        val deepLinkFilter =
            filters.firstOrNull { filter ->
                val filterActions = elements(filter, "action").map { it.androidAttr("name") }
                val data = elements(filter, "data")
                filterActions.contains("android.intent.action.VIEW") &&
                    data.any {
                        it.androidAttr("scheme") == ExternalIntentParser.DEEP_LINK_SCHEME &&
                            it.androidAttr("host") == ExternalIntentParser.DEEP_LINK_HOST_PIPELINE
                    }
            }
        assertNotNull("Нет intent-filter для omniforge://pipeline", deepLinkFilter)
        val deepLinkCategories = elements(deepLinkFilter!!, "category").map { it.androidAttr("name") }
        assertTrue(deepLinkCategories.contains("android.intent.category.DEFAULT"))
        assertTrue(deepLinkCategories.contains("android.intent.category.BROWSABLE"))

        val fileViewFilter =
            filters.firstOrNull { filter ->
                val filterActions = elements(filter, "action").map { it.androidAttr("name") }
                if (!filterActions.contains("android.intent.action.VIEW")) return@firstOrNull false
                val data = elements(filter, "data")
                val schemes = data.map { it.androidAttr("scheme") }.filter { it.isNotEmpty() }
                val mimeTypes = data.map { it.androidAttr("mimeType") }.filter { it.isNotEmpty() }
                schemes.contains("content") &&
                    schemes.contains("file") &&
                    mimeTypes.contains("application/pdf") &&
                    mimeTypes.contains("image/*") &&
                    mimeTypes.contains("text/*")
            }
        assertNotNull("Нет intent-filter для ACTION_VIEW файлов", fileViewFilter)
    }

    @Test
    fun externalActionTrampolineDeclaresActionFilters() {
        val manifest = parseManifest()
        val activity =
            elements(manifest, "activity").firstOrNull {
                it.androidAttr("name") == ".ExternalActionActivity"
            }
        assertNotNull("ExternalActionActivity не найдена", activity)
        assertEquals("true", activity!!.androidAttr("exported"))
        assertEquals("standard", activity.androidAttr("launchMode"))
        assertEquals("true", activity.androidAttr("excludeFromRecents"))
        assertTrue(
            "Ожидалась полупрозрачная тема без заголовка",
            activity.androidAttr("theme").contains("Translucent"),
        )
        val actions =
            elements(activity, "intent-filter").flatMap { filter ->
                elements(filter, "action").map { it.androidAttr("name") }
            }
        assertTrue(actions.contains(ExternalIntentParser.ACTION_RUN_PIPELINE))
        assertTrue(actions.contains(ExternalIntentParser.ACTION_CONVERT))
        assertTrue(actions.contains(ExternalIntentParser.ACTION_OCR))
        assertTrue(actions.contains(ExternalIntentParser.ACTION_RUN_PIPELINE_LEGACY))
        assertTrue(actions.contains(ExternalIntentParser.ACTION_CONVERT_LEGACY))
        assertTrue(actions.contains(ExternalIntentParser.ACTION_OCR_LEGACY))
        val categories =
            elements(activity, "intent-filter").flatMap { filter ->
                elements(filter, "category").map { it.androidAttr("name") }
            }
        assertTrue(categories.contains("android.intent.category.DEFAULT"))
    }

    @Test
    fun fileProviderAllowsResultInboxPath() {
        val manifest = parseManifest()
        val provider =
            elements(manifest, "provider").firstOrNull {
                it.androidAttr("name") == "androidx.core.content.FileProvider"
            }
        assertNotNull("FileProvider не найден", provider)
        assertEquals("\${applicationId}.fileprovider", provider!!.androidAttr("authorities"))
        val pathsFile = File(manifestFile().parentFile, "res/xml/file_paths.xml")
        assertTrue("Нет res/xml/file_paths.xml", pathsFile.isFile)
        val pathsText = pathsFile.readText()
        assertTrue(pathsText.contains("result_inbox"))
        assertTrue(pathsText.contains("path=\"result_inbox/\""))
        assertTrue(pathsText.contains("shared_inbox"))
        assertTrue(pathsText.contains("updates"))
    }
}

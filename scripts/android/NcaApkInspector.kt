package __NCA_PACKAGE__

import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.zip.ZipFile

object NcaApkInspector {
    fun attach(activity: FlutterActivity, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "nca/apk_inspector")
            .setMethodCallHandler { call, reply ->
                if (call.method != "validate") {
                    reply.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                if (path.isNullOrBlank()) {
                    reply.success("invalid_apk")
                    return@setMethodCallHandler
                }
                Thread {
                    val status = try {
                        inspect(activity, path)
                    } catch (_: Exception) {
                        "invalid_apk"
                    }
                    reply.success(status)
                }.start()
            }
    }

    @Suppress("DEPRECATION")
    private fun inspect(activity: FlutterActivity, path: String): String {
        val archiveFile = File(path)
        if (!archiveFile.isFile) return "invalid_apk"
        val manager = activity.packageManager
        val modern = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P
        val flags = if (modern) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
        val archive = manager.getPackageArchiveInfo(path, flags) ?: return "invalid_apk"
        if (archive.packageName != activity.packageName) return "package_mismatch"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
            (archive.applicationInfo?.minSdkVersion ?: 0) > Build.VERSION.SDK_INT) {
            return "unsupported_android"
        }

        ZipFile(archiveFile).use { zip ->
            val libraries = zip.entries().asSequence()
                .filter { !it.isDirectory && it.name.startsWith("lib/") && it.name.endsWith(".so") }
                .mapNotNull { it.name.split('/', limit = 3).getOrNull(1) }
                .toSet()
            if (libraries.isNotEmpty() && Build.SUPPORTED_ABIS.none(libraries::contains)) return "abi_mismatch"
        }

        val installed = manager.getPackageInfo(activity.packageName, flags)
        if (modern) {
            val before = installed.signingInfo ?: return "signature_mismatch"
            val after = archive.signingInfo ?: return "signature_mismatch"
            val current = before.apkContentsSigners.toSet()
            if (current.isEmpty()) return "signature_mismatch"
            val compatible = if (before.hasMultipleSigners() || after.hasMultipleSigners()) {
                current == after.apkContentsSigners.toSet()
            } else {
                after.signingCertificateHistory?.toSet()?.containsAll(current) == true
            }
            if (!compatible) return "signature_mismatch"
        } else {
            val current = installed.signatures?.toSet().orEmpty()
            if (current.isEmpty() || current != archive.signatures?.toSet().orEmpty()) {
                return "signature_mismatch"
            }
        }
        return "ready"
    }
}

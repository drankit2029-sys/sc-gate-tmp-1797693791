package com.studycompanion.study_companion.blocker

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings

/**
 * Packages a focus block must never cover: the dialer (emergency calls),
 * Settings (the way out of any permission mess), the home launcher and the
 * emergency app.
 *
 * One list for every layer - the picker, the start call and the service's
 * enforcement loop - so a stale selection persisted by an older build cannot
 * trap the student behind the overlay either (r103/r104 panels).
 */
internal object ProtectedPackages {
    fun of(context: Context): Set<String> {
        val packageManager = context.packageManager
        val protected = mutableSetOf(
            // Belt and braces for a resolver that returns nothing (some OEM
            // launchers are odd); these are the AOSP names.
            "com.android.settings",
            "com.android.dialer",
            "com.google.android.dialer",
            "com.android.emergency",
        )
        fun resolve(intent: Intent) {
            val info =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    packageManager.resolveActivity(
                        intent,
                        PackageManager.ResolveInfoFlags.of(0L),
                    )
                } else {
                    packageManager.resolveActivity(intent, 0)
                }
            info?.activityInfo?.packageName?.let(protected::add)
        }
        resolve(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME))
        resolve(Intent(Intent.ACTION_DIAL))
        resolve(Intent(Settings.ACTION_SETTINGS))
        return protected
    }
}

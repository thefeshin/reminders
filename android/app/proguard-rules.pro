# Keep rules for release builds (R8 minification + resource shrinking)

# Preserve source file and line numbers for readable crash stack traces.
-keepattributes SourceFile,LineNumberTable
-keepattributes *Annotation*,InnerClasses,Signature

# ---------------------------------------------------------------------------
# AndroidManifest components (explicit keeps alongside AAPT2 generated rules)
# ---------------------------------------------------------------------------
-keep public class me.thefeshin.reminders.MainActivity { *; }
-keep public class me.thefeshin.reminders.alerts.AlarmActivity { *; }
-keep public class me.thefeshin.reminders.alerts.AlarmRingingService { *; }
-keep public class me.thefeshin.reminders.alerts.AlarmReceiver { *; }
-keep public class me.thefeshin.reminders.alerts.NotificationActionReceiver { *; }
-keep public class me.thefeshin.reminders.alerts.RescheduleReceiver { *; }

# ---------------------------------------------------------------------------
# WorkManager workers (instantiated reflectively by WorkerFactory)
# ---------------------------------------------------------------------------
-keep public class me.thefeshin.reminders.sync.SyncWorker {
    public <init>(android.content.Context, androidx.work.WorkerParameters);
}
-keep public class * extends androidx.work.ListenableWorker {
    public <init>(android.content.Context, androidx.work.WorkerParameters);
}

# ---------------------------------------------------------------------------
# kotlinx.serialization (@Serializable models & generated serializers)
# ---------------------------------------------------------------------------
-dontnote kotlinx.serialization.AnnotationsKt

-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}

-keep,includedescriptorclasses class me.thefeshin.reminders.**$$serializer { *; }
-keepclassmembers class me.thefeshin.reminders.** {
    *** Companion;
}
-keepclasseswithmembers class me.thefeshin.reminders.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep @kotlinx.serialization.Serializable class me.thefeshin.reminders.** { *; }

# ---------------------------------------------------------------------------
# Framework reflection used by WeekendLocaleHelper (android.icu.util.Calendar)
# ---------------------------------------------------------------------------
-dontwarn android.icu.util.Calendar**

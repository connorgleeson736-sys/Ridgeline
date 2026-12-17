# R8 rules for the release and performance builds.

# The renderer (Rust, renderer/src/android.rs) exports Java_nz_ridgeline_nativeapp_NativeBridge_*:
# the class and its native methods keep their names. (The default rules keep native
# method names too; this also keeps the class's own name and package.)
-keep class nz.ridgeline.nativeapp.NativeBridge { native <methods>; }

# Readable stack traces with the mapping file: keep line numbers, hide source file names.
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile
# Google Play Billing: kept until the app uses it, so the bundle still carries the client.
-keep class com.android.billingclient.api.BillingClient { *; }

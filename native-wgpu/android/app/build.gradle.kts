import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
plugins { id("com.android.application"); id("org.jetbrains.kotlin.android") }
val sideBySide=providers.gradleProperty("ridgelineSideBySide").map(String::toBoolean).getOrElse(false)
// Optional identity for a separately signed checkpoint that installs alongside
// earlier builds. Defaults keep the existing package names and labels.
val explicitId=providers.gradleProperty("ridgelineApplicationId").orNull
val explicitLabel=providers.gradleProperty("ridgelineAppLabel").orNull
// The LINZ Basemaps key, from the build environment (LINZ_API_KEY) or a Gradle
// property (-PlinzApiKey=...), compiled into BuildConfig: never committed.
val linzApiKey=providers.environmentVariable("LINZ_API_KEY").orElse(providers.gradleProperty("linzApiKey")).getOrElse("").trim()
require(Regex("[A-Za-z0-9_-]*").matches(linzApiKey)){"LINZ_API_KEY has unexpected characters"}
// The Esri (ArcGIS Location Platform) key for World Imagery, likewise: ESRI_API_KEY or -PesriApiKey=...
val esriApiKey=providers.environmentVariable("ESRI_API_KEY").orElse(providers.gradleProperty("esriApiKey")).getOrElse("").filter{(it.isLetterOrDigit()&&it.code<128)||it in "._-"}
android {
 namespace="nz.ridgeline.nativeapp"
 compileSdk=36
 defaultConfig { applicationId = explicitId ?: if (sideBySide) "nz.co.razorbackmaps.performance" else "nz.co.razorbackmaps"
  manifestPlaceholders["ridgelineAppLabel"] = explicitLabel ?: if (sideBySide) "Razorback Maps Performance" else "Razorback Maps"
  minSdk=26; targetSdk=36; versionCode = 134; versionName="1.0.3"; ndk {abiFilters+=providers.gradleProperty("ridgelineAbis").getOrElse("arm64-v8a").split(",")} }
 buildFeatures {buildConfig=true}
 defaultConfig {buildConfigField("String","LINZ_API_KEY","\"$linzApiKey\"");buildConfigField("String","ESRI_API_KEY","\"$esriApiKey\"")}
 // Scripted flyovers for recording ad footage (CaptureMode), in a non-debuggable build:
 // -PridgelineCapture=true. Off by default; debuggable builds always have it.
 // The paywall (Subscription, PaywallUi): on in release (the Play bundle), off in test builds
 // (debug and performance), which show it with sample prices only when asked ("-e paywall preview").
 defaultConfig {buildConfigField("boolean","PAYWALL","false")}
 defaultConfig {buildConfigField("boolean","CAPTURE",providers.gradleProperty("ridgelineCapture").map(String::toBoolean).getOrElse(false).toString())}
 // Keys never live in the repository: they come from the environment (GitHub Actions
 // secrets in .github/workflows/android.yml, or a local file when building by hand).
 // The test builds' key (RIDGELINE_SIGNING_*): what installed test builds expect, so it
 // must not change; its passwords default to Android's debug ones.
 signingConfigs.getByName("debug") {
  providers.environmentVariable("RIDGELINE_SIGNING_KEYSTORE").orNull?.let {storeFile=file(it)}
  providers.environmentVariable("RIDGELINE_SIGNING_STORE_PASSWORD").orNull?.let {storePassword=it}
  providers.environmentVariable("RIDGELINE_SIGNING_KEY_ALIAS").orNull?.let {keyAlias=it}
  providers.environmentVariable("RIDGELINE_SIGNING_KEY_PASSWORD").orNull?.let {keyPassword=it}
 }
 // The Play Store upload key (RIDGELINE_UPLOAD_*): signs the release bundle Google
 // Play takes (Play App Signing re-signs it for phones). Without it a release is unsigned.
 val upload=providers.environmentVariable("RIDGELINE_UPLOAD_KEYSTORE").orNull
 if(upload!=null)signingConfigs.create("upload") {
  storeFile=file(upload)
  storePassword=providers.environmentVariable("RIDGELINE_UPLOAD_STORE_PASSWORD").get()
  keyAlias=providers.environmentVariable("RIDGELINE_UPLOAD_KEY_ALIAS").get()
  keyPassword=providers.environmentVariable("RIDGELINE_UPLOAD_KEY_PASSWORD").orElse(providers.environmentVariable("RIDGELINE_UPLOAD_STORE_PASSWORD")).get()
 }
 // Release and device checkpoints are shrunk and obfuscated by R8 (proguard-rules.pro
 // keeps the JNI entry points, NativeBridge's native methods, by name). The mapping
 // for reading crash stack traces: build/outputs/mapping/<type>/mapping.txt.
 // Checkpoints are not debuggable, so ART fully optimizes app code and CheckJNI stays off.
 buildTypes {
  getByName("release") {
   if(upload!=null)signingConfig=signingConfigs.getByName("upload")
   isMinifyEnabled=true; isShrinkResources=true
   // The native library's symbol table in the Play bundle, for readable crash reports.
   ndk {debugSymbolLevel="SYMBOL_TABLE"}
   buildConfigField("boolean","PAYWALL",providers.gradleProperty("ridgelinePaywall").getOrElse("true"))
   proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"),"proguard-rules.pro")
  }
  create("performance") {
   initWith(getByName("release"))
   isDebuggable=false; isJniDebuggable=false
   signingConfig=signingConfigs.getByName("debug")
   buildConfigField("boolean","PAYWALL","false")
   matchingFallbacks+=listOf("release")
  }
 }
 ndkVersion="29.0.14206865"
 compileOptions {sourceCompatibility=JavaVersion.VERSION_21;targetCompatibility=JavaVersion.VERSION_21}
 packaging {jniLibs {useLegacyPackaging=false}}
 testOptions {unitTests.all {it.systemProperty("ridgeline.assets",file("src/main/assets").absolutePath);it.systemProperty("ridgeline.fixtures",file("src/test/fixtures").absolutePath)}}
 androidResources {noCompress += listOf("bin","zip")}
}
kotlin {compilerOptions {jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_21)}}
dependencies { testImplementation("junit:junit:4.13.2"); testImplementation("org.json:json:20250517"); testImplementation("com.squareup.okhttp3:mockwebserver3:5.3.2"); implementation("com.squareup.okhttp3:okhttp:5.3.2")
 // The app's baseline profile (src/main/baseline-prof.txt) installed on first launch of a sideloaded APK.
 implementation("androidx.profileinstaller:profileinstaller:1.4.0")
 // Google Play Billing (subscriptions). Adds the BILLING permission Play Console looks for.
 implementation("com.android.billingclient:billing:9.2.1") }

// Optional managed-environment trust for local debug tests only. No CA is
// committed, and normal builds retain system trust without a session anchor.
val sessionCaPath=providers.environmentVariable("RIDGELINE_DEBUG_CA_PEM").orNull
val debugTrust=layout.buildDirectory.dir("generated/ridgelineDebugTrust/res")
val generateDebugTrust=tasks.register("generateDebugSessionTrust") {
    inputs.property("sessionCaEnabled",sessionCaPath!=null)
    if(sessionCaPath!=null)inputs.file(sessionCaPath)
    outputs.dir(debugTrust)
    doLast {
        val res=debugTrust.get().asFile
        val xml=res.resolve("xml/ridgeline_debug_network.xml");xml.parentFile.mkdirs()
        val anchor=res.resolve("raw/ridgeline_session_ca.crt")
        val domains=if(sessionCaPath!=null) {
            val ca=file(sessionCaPath)
            val certificate=ca.inputStream().use {CertificateFactory.getInstance("X.509").generateCertificate(it) as X509Certificate}
            certificate.checkValidity();require(certificate.basicConstraints>=0){"Debug trust needs a CA certificate"}
            anchor.parentFile.mkdirs();ca.copyTo(anchor,overwrite=true)
            """<domain-config cleartextTrafficPermitted="false">
                <domain includeSubdomains="false">basemaps.linz.govt.nz</domain>
                <domain includeSubdomains="false">services.arcgisonline.com</domain>
                <domain includeSubdomains="false">ibasemaps-api.arcgis.com</domain>
                <domain includeSubdomains="false">s3.amazonaws.com</domain>
                <trust-anchors><certificates src="system"/><certificates src="@raw/ridgeline_session_ca"/></trust-anchors>
            </domain-config>"""
        } else {anchor.delete();""}
        xml.writeText("""<network-security-config><base-config cleartextTrafficPermitted="false"><trust-anchors><certificates src="system"/></trust-anchors></base-config>$domains</network-security-config>""")
    }
}
android.sourceSets.getByName("debug").res.srcDir(debugTrust)
tasks.configureEach {if(name=="preDebugBuild")dependsOn(generateDebugTrust)}
// Release-style APKs without a LINZ key would show no imagery or terrain: stop the build.
tasks.configureEach {if(name=="preReleaseBuild"||name=="prePerformanceBuild")doFirst{require(linzApiKey.isNotEmpty()){"Set LINZ_API_KEY (or -PlinzApiKey) to build $name"}}}

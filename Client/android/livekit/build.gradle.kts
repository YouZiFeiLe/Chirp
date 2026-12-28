import java.security.MessageDigest
import javax.inject.Inject
import org.gradle.api.file.FileSystemOperations
import org.gradle.api.file.ArchiveOperations
import org.gradle.process.ExecOperations
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.serialization)
}

abstract class PrepareLiveKit @Inject constructor(
    private val files: FileSystemOperations,
    private val processes: ExecOperations,
    private val archives: ArchiveOperations,
) : DefaultTask() {
    @get:InputFiles
    @get:PathSensitive(PathSensitivity.NONE)
    abstract val sources: ConfigurableFileCollection

    @get:InputFile
    @get:PathSensitive(PathSensitivity.NONE)
    abstract val hardeningPatch: RegularFileProperty

    @get:OutputDirectory
    abstract val output: DirectoryProperty

    @TaskAction
    fun prepare() {
        val source = sources.singleFile
        val sha = MessageDigest.getInstance("SHA-256").digest(source.readBytes())
            .joinToString("") { "%02x".format(it) }
        check(sha == "5a22fc78d4e9dbf4a39cc42c7f31f30d4a0c13014c818337a33428af98e1f3ce") {
            "Unexpected LiveKit sources archive"
        }
        files.sync {
            from(archives.zipTree(source))
            exclude("META-INF/**")
            into(output)
        }
        processes.exec {
            workingDir(output.get().asFile)
            commandLine("patch", "--batch", "--fuzz=0", "-p1", "-i", hardeningPatch.get().asFile)
        }
    }
}

val upstreamSources = configurations.create("upstreamSources") {
    isTransitive = false
    isCanBeConsumed = false
}
val livekitVersion = libs.versions.livekit.get()
val prepareLiveKit = tasks.register<PrepareLiveKit>("prepareLiveKit") {
    val patch = rootProject.file("patches/livekit-$livekitVersion.patch")
    check(rootProject.fileTree("patches") { include("livekit-*.patch") }.files == setOf(patch)) {
        "Keep only ${patch.name} for the LiveKit version in gradle/libs.versions.toml"
    }
    sources.from(upstreamSources)
    hardeningPatch.set(patch)
    output.set(layout.buildDirectory.dir("generated/livekit"))
}

android {
    namespace = "io.livekit.android"
    buildToolsVersion = libs.versions.buildTools.get()
    compileSdk {
        version = release(37) { minorApiLevel = 2 }
    }

    defaultConfig {
        minSdk = 35
        consumerProguardFiles("consumer-rules.pro")
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

androidComponents.onVariants { variant ->
    variant.sources.java?.addGeneratedSourceDirectory(prepareLiveKit, PrepareLiveKit::output)
    variant.sources.kotlin?.addGeneratedSourceDirectory(prepareLiveKit, PrepareLiveKit::output)
}

kotlin {
    compilerOptions {
        jvmTarget = JvmTarget.JVM_17
        // The sources JAR includes Dagger Java factories calling Kotlin internal methods
        // with the upstream module suffix, including RTCModule.frameTransformerFactory.
        moduleName.set("livekit_android_sdk_release")
        optIn.add("io.livekit.android.annotations.Beta")
    }
}

dependencies {
    add(upstreamSources.name, "io.livekit:livekit-android:$livekitVersion:sources@jar")
    api(libs.webrtc)
    api(libs.audioswitch)
    api(libs.semver4j)
    api(libs.protobuf.javalite)
    implementation(libs.okhttp)
    implementation(libs.coroutines)
    implementation(libs.serialization)
    implementation(libs.core)
    implementation(libs.livekit.ffi)
    implementation(libs.jwtdecode)
    implementation(libs.jain.sip)
    implementation(libs.dagger)
    testImplementation(libs.junit)
    constraints {
        api(libs.jetbrains.annotations)
        api(libs.jspecify)
        api(libs.annotation.core)
        api(libs.annotation.experimental)
        api(libs.collection.core)
        api(libs.concurrent.futures)
        api(libs.lifecycle.runtime)
        api(libs.profileinstaller)
        api(libs.tracing)
        api(libs.versionedparcelable)
        api(libs.okio)
        api(libs.gson)
        api(libs.errorprone.annotations)
        testImplementation(libs.hamcrest.core)
    }
}

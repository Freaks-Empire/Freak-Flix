allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.afterEvaluate {
        if (project.plugins.hasPlugin("com.android.library")) {
            val androidExt = project.extensions.findByName("android") ?: return@afterEvaluate
            val getCompileSdk = androidExt.javaClass.methods.firstOrNull {
                it.name == "getCompileSdk" && it.parameterCount == 0
            }
            val getCompileSdkVersion = androidExt.javaClass.methods.firstOrNull {
                it.name == "getCompileSdkVersion" && it.parameterCount == 0
            }
            val currentSdk = (getCompileSdk?.invoke(androidExt) as? Number)?.toInt()
                ?: (getCompileSdkVersion?.invoke(androidExt) as? String)
                    ?.removePrefix("android-")?.toIntOrNull()
                ?: 0

            if (currentSdk < 36) {
                val setCompileSdk = androidExt.javaClass.methods.firstOrNull {
                    it.name == "setCompileSdk" && it.parameterCount == 1 &&
                        (it.parameterTypes[0] == Int::class.java ||
                            it.parameterTypes[0] == Int::class.javaObjectType)
                }
                if (setCompileSdk != null) {
                    setCompileSdk.invoke(androidExt, 36)
                } else {
                    androidExt.javaClass.methods.firstOrNull {
                        it.name == "compileSdkVersion" && it.parameterCount == 1 &&
                            it.parameterTypes[0] == Int::class.java
                    }?.invoke(androidExt, 36)
                }
            }
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}

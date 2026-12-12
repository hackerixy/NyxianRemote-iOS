pluginManagement {
    repositories {
        google()
        // Use Google's Maven Central mirror first to avoid intermittent 429s
        // from repo.maven.apache.org during clean CI builds.
        maven { url = uri("https://maven-central.storage-download.googleapis.com/maven2") }
        mavenCentral()
        gradlePluginPortal()
    }
}
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        maven { url = uri("https://maven-central.storage-download.googleapis.com/maven2") }
        mavenCentral()
    }
}
rootProject.name = "NyxianRemote"
include(":app")

#!/usr/bin/env python3
"""Install the checked-in Android integration on a freshly generated runner."""

from pathlib import Path
import shutil
import xml.etree.ElementTree as ET

ANDROID_NS = "http://schemas.android.com/apk/res/android"
ET.register_namespace("android", ANDROID_NS)


def a(key):
    return f"{{{ANDROID_NS}}}{key}"


def add_filter(activity, action, *types):
    for node in activity.findall("intent-filter"):
        if any(child.get(a("name")) == action for child in node.findall("action")):
            return
    intent = ET.SubElement(activity, "intent-filter")
    ET.SubElement(intent, "action", {a("name"): action})
    ET.SubElement(intent, "category", {a("name"): "android.intent.category.DEFAULT"})
    for mime_type in types:
        ET.SubElement(intent, "data", {a("mimeType"): mime_type})


def main():
    src = Path(__file__).resolve().parent
    repo = src.parent.parent
    android = repo / "android" / "app" / "src" / "main"
    manifest = android / "AndroidManifest.xml"
    tree = ET.parse(manifest)
    root = tree.getroot()
    for permission in (
        "android.permission.INTERNET",
        "android.permission.RECORD_AUDIO",
        "android.permission.POST_NOTIFICATIONS",
        "android.permission.FOREGROUND_SERVICE",
        "android.permission.FOREGROUND_SERVICE_DATA_SYNC",
    ):
        if not any(node.get(a("name")) == permission for node in root.findall("uses-permission")):
            root.insert(0, ET.Element("uses-permission", {a("name"): permission}))

    if not any(node.get(a("name")) == "android.hardware.camera.any" for node in root.findall("uses-feature")):
        root.insert(0, ET.Element("uses-feature", {
            a("name"): "android.hardware.camera.any",
            a("required"): "false",
        }))

    app = root.find("application")
    if app is None:
        raise RuntimeError("Android runner application is missing")
    app.set(a("allowBackup"), "false")
    app.set(a("fullBackupContent"), "false")
    app.set(a("label"), "GlassSeek")

    activity = next(
        node for node in app.findall("activity")
        if (node.get(a("name")) or "").endswith("MainActivity")
    )
    add_filter(activity, "android.intent.action.SEND", "text/plain", "image/*", "application/*")
    add_filter(activity, "android.intent.action.SEND_MULTIPLE", "text/plain", "image/*", "application/*")
    add_filter(activity, "android.intent.action.PROCESS_TEXT", "text/plain")
    # The activity handles only our device-local, read-only message links.
    if not any(node.get(a("name")) == "flutter_deeplinking_enabled" for node in activity.findall("meta-data")):
        ET.SubElement(activity, "meta-data", {
            a("name"): "flutter_deeplinking_enabled", a("value"): "false",
        })
    if not any(node.get(a("scheme")) == "glassseek" for node in activity.findall("intent-filter/data")):
        link = ET.SubElement(activity, "intent-filter")
        ET.SubElement(link, "action", {a("name"): "android.intent.action.VIEW"})
        for category in ("DEFAULT", "BROWSABLE"):
            ET.SubElement(link, "category", {a("name"): f"android.intent.category.{category}"})
        ET.SubElement(link, "data", {a("scheme"): "glassseek", a("host"): "message"})
    if not any((node.get(a("name")) or "").endswith("GenerationService") for node in app.findall("service")):
        ET.SubElement(app, "service", {
            a("name"): ".GenerationService",
            a("exported"): "false",
            a("foregroundServiceType"): "dataSync",
            a("stopWithTask"): "true",
        })

    if not any(node.get(a("name")) == ".GlassSeekCameraProvider" for node in app.findall("provider")):
        provider = ET.SubElement(app, "provider", {
            a("name"): ".GlassSeekCameraProvider",
            a("authorities"): "${applicationId}.glassseek.camera",
            a("exported"): "false",
            a("grantUriPermissions"): "true",
        })
        ET.SubElement(provider, "meta-data", {
            a("name"): "android.support.FILE_PROVIDER_PATHS",
            a("resource"): "@xml/glassseek_camera_paths",
        })

    ET.indent(tree)
    tree.write(manifest, encoding="utf-8", xml_declaration=True)

    kotlin = android / "kotlin" / "com" / "carryyu" / "glassseek" / "deepseek_glass"
    if not (kotlin / "MainActivity.kt").is_file():
        raise RuntimeError(f"Unexpected generated Kotlin package: {kotlin}")
    for source in (src / "kotlin").glob("*.kt"):
        shutil.copy2(source, kotlin / source.name)
    gradle = repo / "android" / "app" / "build.gradle.kts"
    dependencies = (
        'implementation("androidx.core:core:1.13.1")',
        'implementation("com.tom-roush:pdfbox-android:2.0.27.0")',
        'implementation("com.google.mlkit:text-recognition-chinese:16.0.1")',
    )
    gradle_source = gradle.read_text(encoding="utf-8")
    missing = [line for line in dependencies if line not in gradle_source]
    if missing:
        with gradle.open("a", encoding="utf-8") as file:
            file.write("\ndependencies {\n" + "\n".join(f"    {line}" for line in missing) + "\n}\n")

    rules = "glassseek-proguard-rules.pro"
    shutil.copy2(src / rules, gradle.parent / rules)
    rule_entry = f'proguardFiles("{rules}")'
    if rule_entry not in gradle_source:
        with gradle.open("a", encoding="utf-8") as file:
            file.write(
                '\nandroid {\n    buildTypes {\n        getByName("release") {\n'
                f"            {rule_entry}\n"
                "        }\n    }\n}\n"
            )

    resources = src / "res"
    for source in resources.rglob("*"):
        if source.is_file():
            destination = android / "res" / source.relative_to(resources)
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, destination)


if __name__ == "__main__":
    main()

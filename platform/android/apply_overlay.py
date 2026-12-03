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
    if not any((node.get(a("name")) or "").endswith("GenerationService") for node in app.findall("service")):
        ET.SubElement(app, "service", {
            a("name"): ".GenerationService",
            a("exported"): "false",
            a("foregroundServiceType"): "dataSync",
            a("stopWithTask"): "true",
        })

    ET.indent(tree)
    tree.write(manifest, encoding="utf-8", xml_declaration=True)

    kotlin = android / "kotlin" / "com" / "carryyu" / "glassseek" / "deepseek_glass"
    if not (kotlin / "MainActivity.kt").is_file():
        raise RuntimeError(f"Unexpected generated Kotlin package: {kotlin}")
    for source in (src / "kotlin").glob("*.kt"):
        shutil.copy2(source, kotlin / source.name)


if __name__ == "__main__":
    main()

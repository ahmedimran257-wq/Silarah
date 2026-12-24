"""Check the optimizer metadata Play reads from the actual Android bundle."""

import argparse
import json
from pathlib import Path
from zipfile import ZipFile


def verify(bundle: Path) -> None:
    with ZipFile(bundle) as archive:
        prefix = "BUNDLE-METADATA/com.android.tools"
        app = archive.read(f"{prefix}.build.gradle/app-metadata.properties")
        properties = dict(
            line.split("=", 1)
            for line in app.decode().splitlines()
            if "=" in line and not line.startswith("#")
        )
        agp = properties["androidGradlePluginVersion"]
        report = json.loads(archive.read(f"{prefix}/r8.json"))
        dex_bytes = sum(
            entry.file_size for entry in archive.infolist()
            if entry.filename.startswith("base/dex/")
        )

    options = report["options"]
    print(f"AGP {agp}, R8 {report['version']}, DEX {dex_bytes:,} bytes")
    checks = {
        "Android Gradle plugin 9+": int(agp.split(".")[0]) >= 9,
        "release mode": options.get("isDebugModeEnabled") is False,
        "R8 full mode": options.get("isProGuardCompatibilityModeEnabled") is False,
        "code shrinking": options.get("isShrinkingEnabled"),
        "optimization": options.get("isOptimizationsEnabled"),
        "obfuscation": options.get("isObfuscationEnabled"),
        "optimized resource shrinking": report.get("resourceOptimization", {}).get(
            "isOptimizedShrinkingEnabled"
        ),
    }
    for name, passed in checks.items():
        print(f"{'PASS' if passed else 'FAIL'}  {name}")
    if not all(checks.values()):
        raise SystemExit("The Android release does not meet the optimization checks.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=Path)
    verify(parser.parse_args().bundle)

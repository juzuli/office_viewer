#!/usr/bin/env python3
"""Size helpers for tool/size/measure.sh (no third-party packages).

  components.py android <apk> <out.json>   per-component raw / compressed sizes
  components.py macos   <app> <out.json>   same for a macOS .app (arm64 slices)
  components.py ios     <app> <out.json>   same for an iOS Runner.app (arm64 only)
  components.py budget  <summary.json>     print the budget table, exit 1 if over

"compressed" = sum over entries of zlib level 9, which approximates what a
store download transfers (the APK stores native libs uncompressed; Play sends
compressed splits). It is a proxy for `bundletool get-size total`.
"""
import collections
import json
import os
import re
import struct
import sys
import zlib


def comp(data):
    return len(zlib.compress(data, 9))


def android_key(n):
    if n.endswith("libapp.so"):
        return "dart_aot"
    if n.endswith("libflutter.so"):
        return "flutter_engine"
    if n.startswith("lib/"):
        return "other_native_libs"
    if re.search(r"packages/office_viewer/assets/fonts/.*\.(ttf|otf)$", n):
        return "fonts"
    if n.startswith("assets/flutter_assets/"):
        return "other_flutter_assets"
    if n.endswith(".dex"):
        return "dex (Kotlin/Java + Flutter embedding)"
    if n.startswith("META-INF/"):
        return "signing"
    return "resources_and_manifest"


def android(apk_path):
    import zipfile

    z = zipfile.ZipFile(apk_path)
    rows = collections.defaultdict(lambda: [0, 0])
    for i in z.infolist():
        if i.is_dir():
            continue
        data = z.read(i)
        r = rows[android_key(i.filename)]
        r[0] += len(data)
        r[1] += comp(data)
    return {
        "file_bytes": os.path.getsize(apk_path),
        "components": {k: {"raw": v[0], "compressed": v[1]} for k, v in rows.items()},
    }


def thin_arm64(data):
    """Return the arm64 slice of a universal Mach-O, else the data itself."""
    if len(data) >= 8 and data[:4] == b"\xca\xfe\xba\xbe":
        (n,) = struct.unpack(">I", data[4:8])
        if n > 8:  # Java class files share the magic
            return data
        for k in range(n):
            cpu, _sub, off, size, _al = struct.unpack(">iiIII", data[8 + 20 * k : 28 + 20 * k])
            if cpu == 0x0100000C:
                return data[off : off + size]
    return data


def macos_key(rel):
    if re.search(r"office_viewer/assets/fonts/.*\.(ttf|otf)$", rel):
        return "fonts"
    if "flutter_assets" in rel:
        return "other_flutter_assets"
    if rel.endswith("/App") or "App.framework" in rel and rel.endswith("/App"):
        return "dart_aot"
    if "FlutterMacOS.framework" in rel and "Resources" not in rel and "_CodeSignature" not in rel:
        return "flutter_engine"
    if "/MacOS/" in rel:
        return "runner_binary (incl. plugin Swift)"
    if "_CodeSignature" in rel:
        return "signing"
    return "resources_and_frameworks_other"


def ios_key(rel):
    if re.search(r"office_viewer/assets/fonts/.*\.(ttf|otf)$", rel):
        return "fonts"
    if "flutter_assets" in rel:
        return "other_flutter_assets"
    if rel == "Frameworks/App.framework/App":
        return "dart_aot"
    if rel == "Frameworks/Flutter.framework/Flutter":
        return "flutter_engine"
    if rel == "Runner":
        return "runner_binary (incl. plugin Swift)"
    if "_CodeSignature" in rel:
        return "signing"
    if rel.startswith("Frameworks/") and "Flutter.framework" not in rel and "App.framework" not in rel:
        return "plugin_frameworks"
    return "resources_and_frameworks_other"


def macos(app_path, key=macos_key):
    rows = collections.defaultdict(lambda: [0, 0, 0, 0])  # raw, comp, rawThin, compThin
    seen = set()
    for dp, _dn, fn in os.walk(app_path):
        for f in fn:
            p = os.path.join(dp, f)
            real = os.path.realpath(p)
            if os.path.islink(p) or real in seen:
                continue
            seen.add(real)
            data = open(p, "rb").read()
            thin = thin_arm64(data)
            r = rows[key(os.path.relpath(p, app_path))]
            r[0] += len(data)
            r[1] += comp(data)
            r[2] += len(thin)
            r[3] += comp(thin)
    return {
        "components": {
            k: {"raw": v[0], "compressed": v[1], "raw_arm64": v[2], "compressed_arm64": v[3]}
            for k, v in rows.items()
        }
    }


def total(d, field):
    return sum(c[field] for c in d["components"].values())


def mb(b):
    return "%.2f MB" % (b / 1e6)


def budget(path):
    s = json.load(open(path))
    failed = []
    print("Size budget (compressed = zlib-9 per entry; MB = 1,000,000 B)")
    a = s.get("android")
    if a:
        delta = a["delta_compressed"]
        lim = a["budget_bytes"]
        ok = delta <= lim
        print("  Android arm64 added download: %d B (%s)  budget %d B (%s)  %s"
              % (delta, mb(delta), lim, mb(lim), "OK" if ok else "OVER BUDGET"))
        if not ok:
            failed.append("android")
    else:
        print("  Android: not measured")
    i = s.get("ios")
    if i:
        delta = i["delta_compressed"]
        lim = i["budget_bytes"]
        ok = delta <= lim
        print("  iOS arm64 added (Runner.app, compressed): %d B (%s)  budget %d B (%s)  %s"
              % (delta, mb(delta), lim, mb(lim), "OK" if ok else "OVER BUDGET"))
        if not ok:
            failed.append("ios")
    else:
        print("  iOS: not measured (no iOS platform on this host); the macOS arm64 proxy gates instead")
    m = s.get("macos")
    if m:
        delta = m["delta_compressed_arm64"]
        lim = m["budget_bytes"]
        ok = delta <= lim
        # The proxy only gates when iOS itself could not be built.
        print("  macOS arm64 slices added (iOS proxy%s): %d B (%s)  budget %d B (%s)  %s"
              % ("" if not i else ", informational", delta, mb(delta), lim, mb(lim),
                 "OK" if ok else "OVER BUDGET"))
        if not ok and not i:
            failed.append("ios-proxy")
    else:
        print("  macOS: not measured")
    if failed:
        print("RESULT: FAIL (%s)" % ", ".join(failed))
        return 1
    print("RESULT: PASS")
    return 0


if __name__ == "__main__":
    cmd = sys.argv[1]
    if cmd == "android":
        out = android(sys.argv[2])
        json.dump(out, open(sys.argv[3], "w"), indent=1)
    elif cmd == "macos":
        out = macos(sys.argv[2])
        json.dump(out, open(sys.argv[3], "w"), indent=1)
    elif cmd == "ios":
        out = macos(sys.argv[2], key=ios_key)
        json.dump(out, open(sys.argv[3], "w"), indent=1)
    elif cmd == "budget":
        sys.exit(budget(sys.argv[2]))
    else:
        sys.exit("unknown command " + cmd)

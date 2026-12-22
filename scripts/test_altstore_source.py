"""python3 -m unittest discover -s scripts"""
import os
import plistlib
import struct
import tempfile
import unittest
import zipfile

import altstore_source as a

INFO = {
    "CFBundleDisplayName": "Stash", "CFBundleIdentifier": "app.stashfm.ios", "CFBundleExecutable": "Stash",
    "CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "12", "MinimumOSVersion": "17.0",
}


def signed(**rights):
    body = plistlib.dumps(rights)
    return b"\xcf\xfa\xed\xfe program \xfa\xde\x71\x71 no list" + a.SIGNED_ENTITLEMENTS + struct.pack(">I", len(body) + 8) + body + b"rest"


class AltStoreSource(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)

    def ipa(self, info=None, binary=b"\xcf\xfa\xed\xfe program", extra=()):
        path = os.path.join(self.folder.name, "Stash.ipa")
        with zipfile.ZipFile(path, "w") as z:
            z.writestr("Payload/Stash.app/Info.plist", plistlib.dumps({**INFO, **(info or {})}, fmt=plistlib.FMT_BINARY))
            z.writestr("Payload/Stash.app/Stash", binary)
            for name, data in extra:
                z.writestr(name, data)
        return path

    def test_a_first_version(self):
        ipa = self.ipa()
        made = a.source(ipa, "https://x.example/Stash.ipa", " First.\n", {}, "2026-12-22")
        app = made["apps"][0]
        self.assertEqual(app["bundleIdentifier"], "app.stashfm.ios")
        self.assertEqual(app["versions"], [{
            "version": "0.1.0", "buildVersion": "12", "date": "2026-12-22", "localizedDescription": "First.",
            "downloadURL": "https://x.example/Stash.ipa", "size": os.path.getsize(ipa), "minOSVersion": "17.0",
        }])
        self.assertEqual(app["appPermissions"], {"entitlements": [], "privacy": {}})
        for needed in ("name", "developerName", "localizedDescription", "iconURL"):
            self.assertTrue(app[needed], needed)

    def test_the_newest_comes_first_and_a_build_is_listed_once(self):
        def then(before, build):
            return a.source(self.ipa({"CFBundleVersion": build}), f"https://x.example/{build}.ipa", build, before, "2026-12-23")
        listed = then(then(then({}, "12"), "15"), "15")
        self.assertEqual([v["buildVersion"] for v in listed["apps"][0]["versions"]], ["15", "12"])

    def test_every_permission_is_named_those_of_an_extension_too(self):
        widget = plistlib.dumps({"CFBundleExecutable": "Widget", "NSCameraUsageDescription": "To scan a code."})
        made = a.source(self.ipa(
            {"NSLocalNetworkUsageDescription": "To find your computer."},
            signed(**{"application-identifier": "T.app", "com.apple.developer.team-identifier": "T", "com.apple.security.application-groups": ["g"]}),
            [("Payload/Stash.app/PlugIns/Widget.appex/Info.plist", widget), ("Payload/Stash.app/PlugIns/Widget.appex/Widget", signed(**{"aps-environment": "production"}))],
        ), "https://x.example/a.ipa", "", {}, "2026-12-22")
        self.assertEqual(made["apps"][0]["appPermissions"], {
            "entitlements": ["aps-environment", "com.apple.security.application-groups"],
            "privacy": {"NSLocalNetworkUsageDescription": "To find your computer.", "NSCameraUsageDescription": "To scan a code."},
        })


if __name__ == "__main__":
    unittest.main()

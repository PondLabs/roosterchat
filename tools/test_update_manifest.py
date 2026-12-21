from __future__ import annotations

import json
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

from tools import update_manifest


class UpdateManifestTests(unittest.TestCase):
    def test_macos_joins_a_release_that_is_already_out(self) -> None:
        with TemporaryDirectory() as first, TemporaryDirectory() as second:
            (Path(first) / "rooster-v1.2.3-windows-x64-release.zip").write_bytes(b"abc")
            update_manifest.write("v1.2.3", Path(first))
            windows = json.loads((Path(first) / "update.json").read_text())
            self.assertEqual(windows, {
                "tag_name": "v1.2.3",
                "assets": [{
                    "name": "rooster-v1.2.3-windows-x64-release.zip",
                    "browser_download_url": "https://github.com/PondLabs/roosterchat/releases/download/"
                                            "v1.2.3/rooster-v1.2.3-windows-x64-release.zip",
                    "size": 3,
                    "digest": "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                }],
            })

            (Path(second) / "update.json").write_text(json.dumps(windows))
            (Path(second) / "rooster-v1.2.3-macos-universal-release.zip").write_bytes(b"mac")
            update_manifest.write("v1.2.3", Path(second))
            update_manifest.write("v1.2.3", Path(second))  # A second run adds nothing.
            both = json.loads((Path(second) / "update.json").read_text())
            self.assertEqual(both["assets"][0], windows["assets"][0])
            self.assertEqual([asset["name"] for asset in both["assets"]], [
                "rooster-v1.2.3-windows-x64-release.zip",
                "rooster-v1.2.3-macos-universal-release.zip",
            ])

            with self.assertRaises(SystemExit):
                update_manifest.write("v1.2.4", Path(second))


if __name__ == "__main__":
    unittest.main()

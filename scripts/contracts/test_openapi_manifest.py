"""Offline regression probes against the same CLI used for upstream drift."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import refresh_openapi_manifest as contract


class ContractDriftTests(unittest.TestCase):
    def test_wire_mutations_fail(self):
        manifest = json.loads(contract.MANIFEST_PATH.read_text())
        mutations = [
            ("components.schemas.ItemResponse.properties.title.type", ["integer", "null"]),
            ("components.schemas.ItemResponse.properties.title.type", "string"),
            ("components.schemas.SmartPlaylistRequest.properties.sorts.items.type", "integer"),
            ("components.schemas.LibraryResponse.properties.language.type", ["integer", "null"]),
            ("components.schemas.ProbeStateResponse.enum", ["pending", "ok"]),
            ("components.schemas.LibraryItemResponse.oneOf.2.properties.episode_count.type", "string"),
            ("components.schemas.ItemSummaryResponse.properties.favorited.type", "string"),
            ("components.schemas.GenreSummary.properties.key.type", "integer"),
            ("paths./api/v1/smart-playlists.post.requestBody.required", False),
            ("paths./api/v1/smart-playlists.get.responses.200.content.application/json.schema.items.$ref",
             "#/components/schemas/ItemResponse"),
        ]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "spec.json"
            command = [sys.executable, contract.__file__, "--spec", str(path), "--check"]
            original = contract.pinned_spec(manifest)
            path.write_text(json.dumps(original))
            subprocess.run(command, check=True, stdout=subprocess.DEVNULL)
            for target, change in mutations:
                with self.subTest(target=target, change=change):
                    spec = json.loads(json.dumps(original))
                    node = spec
                    *ancestors, key = target.split(".")
                    for part in ancestors:
                        node = node[int(part)] if isinstance(node, list) else node[part]
                    self.assertNotEqual(node[key], change)
                    node[key] = change
                    path.write_text(json.dumps(spec))
                    result = subprocess.run(command, capture_output=True, text=True)
                    self.assertEqual(result.returncode, 1, result.stdout)
                    self.assertRegex(result.stderr, "contract drift|incompatible|expected|cannot decode")
                    print(f"Detected {target} -> {change}")


if __name__ == "__main__":
    unittest.main()

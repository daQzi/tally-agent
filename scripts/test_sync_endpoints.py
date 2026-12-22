import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sync_endpoints


class SyncEndpointsTests(unittest.TestCase):
    def _make_repo(self, tmp: Path) -> Path:
        net = tmp / "shared" / "network"
        net.mkdir(parents=True)
        (net / "default_endpoints.json").write_text(
            json.dumps(
                {
                    "cloud_url": "",
                    "cloud_entitlement_pubkey": "",
                    "coord_url": "",
                    "relay_url": "",
                    "relay_auth_token": "",
                    "pinned_ca_origins": [],
                    "direct_domains": [],
                    "releases": {
                        "page_url": "https://github.com/daQzi/tally/releases/",
                        "list_api_url": "https://api.github.com/repos/daQzi/tally/releases",
                        "latest_api_url": "https://api.github.com/repos/daQzi/tally/releases/latest",
                        "sparkle_feed_url": "https://github.com/daQzi/tally/releases/latest/download/appcast.xml",
                    },
                }
            ),
            encoding="utf-8",
        )
        return tmp

    def test_opensource_default_is_empty(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._make_repo(Path(td))
            cfg, ca_path = sync_endpoints.resolve_endpoints(repo, environ={})
            self.assertEqual(cfg["cloud_url"], "")
            self.assertEqual(cfg["coord_url"], "")
            self.assertEqual(cfg["relay_url"], "")
            self.assertEqual(cfg["pinned_ca_origins"], [])
            self.assertIsNone(ca_path)

    def test_local_override_and_ignore_flag_and_env_precedence(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._make_repo(Path(td))
            ca_file = repo / "shared" / "network" / "local-ca.pem"
            ca_file.write_text("-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n", encoding="utf-8")
            (repo / "shared" / "network" / "default_endpoints.local.json").write_text(
                json.dumps(
                    {
                        "cloud_url": "https://203.0.113.10/",
                        "custom_ca_pem_path": "shared/network/local-ca.pem",
                    }
                ),
                encoding="utf-8",
            )
            cfg, ca_path = sync_endpoints.resolve_endpoints(repo, environ={})
            self.assertEqual(cfg["cloud_url"], "https://203.0.113.10")
            self.assertEqual(cfg["pinned_ca_origins"], ["https://203.0.113.10"])
            self.assertEqual(ca_path, ca_file.resolve())

            ignored_cfg, ignored_ca = sync_endpoints.resolve_endpoints(
                repo, environ={"TALLY_IGNORE_LOCAL_ENDPOINTS": "1"}
            )
            self.assertEqual(ignored_cfg["cloud_url"], "")
            self.assertIsNone(ignored_ca)

            env_cfg, env_ca = sync_endpoints.resolve_endpoints(
                repo,
                environ={
                    "TALLY_CLOUD_URL": "https://cloud.example.org",
                    "TALLY_PINNED_CA_ORIGINS": "https://cloud.example.org:8443",
                    "TALLY_DIRECT_DOMAINS": "*.Example.org, example.org",
                },
            )
            self.assertEqual(env_cfg["cloud_url"], "https://cloud.example.org")
            self.assertEqual(env_cfg["pinned_ca_origins"], ["https://cloud.example.org:8443"])
            self.assertEqual(env_cfg["direct_domains"], ["example.org"])
            self.assertEqual(env_ca, ca_file.resolve())

    def test_emit_meeting_bundle_strips_agent_fields_and_cleans_stale_ca(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._make_repo(Path(td))
            out = repo / "bundle"
            ca_file = repo / "ca.pem"
            ca_file.write_text("-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----\n", encoding="utf-8")

            json_path = sync_endpoints.emit_meeting_bundle(
                out,
                repo,
                environ={
                    "TALLY_CLOUD_URL": "https://203.0.113.20",
                    "TALLY_COORD_URL": "https://coord.example.org",
                    "TALLY_RELAY_URL": "https://relay.example.org",
                    "TALLY_CUSTOM_CA_PEM": str(ca_file),
                },
            )
            payload = json.loads(json_path.read_text(encoding="utf-8"))
            self.assertEqual(payload["cloud_url"], "https://203.0.113.20")
            self.assertEqual(payload["pinned_ca_origins"], ["https://203.0.113.20"])
            self.assertNotIn("coord_url", payload)
            self.assertNotIn("relay_url", payload)
            self.assertNotIn("relay_auth_token", payload)
            self.assertTrue((out / "custom-ca.pem").is_file())

            # Re-emitting without a custom CA must remove stale custom-ca.pem
            sync_endpoints.emit_meeting_bundle(out, repo, environ={"TALLY_IGNORE_LOCAL_ENDPOINTS": "1"})
            self.assertFalse((out / "custom-ca.pem").exists())

    def test_check_repo_catches_forbidden_literals_and_non_empty_defaults(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._make_repo(Path(td))
            src = repo / "products" / "sample"
            src.mkdir(parents=True)
            (src / "Foo.swift").write_text('let host = "61.184.23.186"\n', encoding="utf-8")
            (repo / "shared" / "network" / "default_endpoints.json").write_text(
                json.dumps(
                    {
                        "cloud_url": "https://cloud.example.org",
                        "coord_url": "",
                        "relay_url": "",
                        "relay_auth_token": "",
                        "pinned_ca_origins": [],
                        "direct_domains": [],
                        "releases": {
                            "page_url": "https://github.com/daQzi/tally/releases/",
                            "list_api_url": "https://api.github.com/repos/daQzi/tally/releases",
                            "latest_api_url": "https://api.github.com/repos/daQzi/tally/releases/latest",
                            "sparkle_feed_url": "https://github.com/daQzi/tally/releases/latest/download/appcast.xml",
                        },
                    }
                ),
                encoding="utf-8",
            )
            errors = sync_endpoints.check_repo(repo)
            self.assertTrue(any("cloud_url" in e for e in errors))
            self.assertTrue(any("61.184.23.186" in e for e in errors))


if __name__ == "__main__":
    unittest.main()

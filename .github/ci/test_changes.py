import unittest

from changes import affected


class RoutingTests(unittest.TestCase):
    def test_affected_suites(self):
        for path, expected in {
            "README.md": (False, False),
            ".github/PULL_REQUEST_TEMPLATE.md": (False, False),
            "backend/devices/services.py": (True, False),
            "frontend/native/crypto_core/Cargo.lock": (False, True),
            "frontend/docs/runbooks/RELEASE.md": (False, True),
            "backend/openapi.json": (True, True),
            "backend/devices/API.md": (True, True),
            "docs/client/CLIENT_CONTRACT.md": (True, True),
            ".github/workflows/backend.yml": (True, True),
            "unclassified": (True, True),
        }.items():
            with self.subTest(path=path):
                self.assertEqual(affected([path]), expected)

    def test_cross_component_rename_runs_both(self):
        self.assertEqual(affected(["frontend/old", "backend/new"]), (True, True))

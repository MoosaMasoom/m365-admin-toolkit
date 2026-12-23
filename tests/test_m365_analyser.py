"""Unit tests for the M365 CSV analyser. Run from the project root:

    python3 -m unittest discover -s tests -v
"""

import json
import sys
import tempfile
import unittest
from datetime import date
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "python"))

import m365_analyser as analyser  # noqa: E402

REFERENCE = date(2026, 12, 23)
SAMPLES = Path(__file__).resolve().parents[1] / "samples"


def make_user(upn, enabled=True, last_sign_in=None, created=None, licenses=None):
    return analyser.User(
        display_name=upn.split("@")[0],
        upn=upn,
        account_enabled=enabled,
        last_sign_in=last_sign_in,
        created=created,
        department="Test",
        licenses=licenses or [],
    )


class TestParsing(unittest.TestCase):
    def test_parse_bool_variants(self):
        for value in ("true", "True", "YES", "1", "enabled"):
            self.assertTrue(analyser.parse_bool(value), value)
        for value in ("false", "No", "0", "disabled", ""):
            self.assertFalse(analyser.parse_bool(value), value)

    def test_parse_bool_rejects_garbage(self):
        with self.assertRaises(ValueError):
            analyser.parse_bool("maybe")

    def test_parse_date_formats(self):
        self.assertEqual(analyser.parse_date("2026-12-23"), REFERENCE)
        self.assertEqual(
            analyser.parse_date("2026-12-23T09:30:00Z"), REFERENCE
        )
        self.assertIsNone(analyser.parse_date(""))
        self.assertIsNone(analyser.parse_date("never"))

    def test_parse_date_rejects_garbage(self):
        with self.assertRaises(ValueError):
            analyser.parse_date("23/12/2026")


class TestStaleUsers(unittest.TestCase):
    def test_flags_old_sign_in_only(self):
        users = [
            make_user("recent@example.co.nz", last_sign_in=date(2026, 12, 1)),
            make_user("stale@example.co.nz", last_sign_in=date(2026, 8, 1)),
        ]
        stale = analyser.find_stale_users(users, 90, REFERENCE)
        self.assertEqual([u["upn"] for u in stale], ["stale@example.co.nz"])

    def test_disabled_accounts_are_not_stale(self):
        users = [
            make_user(
                "gone@example.co.nz",
                enabled=False,
                last_sign_in=date(2025, 1, 1),
            )
        ]
        self.assertEqual(analyser.find_stale_users(users, 90, REFERENCE), [])

    def test_never_signed_in_new_joiner_not_flagged(self):
        users = [
            make_user("new@example.co.nz", created=date(2026, 12, 18)),
            make_user("forgotten@example.co.nz", created=date(2026, 8, 1)),
        ]
        stale = analyser.find_stale_users(users, 90, REFERENCE)
        self.assertEqual(
            [u["upn"] for u in stale], ["forgotten@example.co.nz"]
        )
        self.assertEqual(stale[0]["reason"], "never signed in")

    def test_boundary_day_counts_as_stale(self):
        # Exactly 90 days before the reference date.
        users = [make_user("edge@example.co.nz", last_sign_in=date(2026, 9, 24))]
        self.assertEqual(len(analyser.find_stale_users(users, 90, REFERENCE)), 1)


class TestLicenceWaste(unittest.TestCase):
    def setUp(self):
        self.skus = [
            analyser.LicenseSku("Business Premium", 10, 4, 38.00),
            analyser.LicenseSku("Business Standard", 10, 10, 22.00),
        ]

    def test_unassigned_units_valued(self):
        waste = analyser.estimate_licence_waste([], self.skus, [])
        self.assertEqual(waste["unassigned_monthly_nzd"], 6 * 38.00)
        self.assertEqual(waste["total_estimated_monthly_nzd"], 228.00)
        self.assertEqual(waste["total_estimated_annual_nzd"], 228.00 * 12)

    def test_disabled_and_stale_licences_valued(self):
        users = [
            make_user(
                "gone@example.co.nz",
                enabled=False,
                licenses=["Business Premium"],
            )
        ]
        stale = [{"upn": "old@example.co.nz", "licenses": ["Business Standard"]}]
        waste = analyser.estimate_licence_waste(users, self.skus, stale)
        self.assertEqual(waste["disabled_accounts_monthly_nzd"], 38.00)
        self.assertEqual(waste["stale_accounts_monthly_nzd"], 22.00)

    def test_unpriced_licence_reported_not_zeroed_silently(self):
        users = [
            make_user(
                "gone@example.co.nz",
                enabled=False,
                licenses=["Mystery SKU"],
            )
        ]
        waste = analyser.estimate_licence_waste(users, self.skus, [])
        self.assertEqual(waste["unpriced_licenses"], ["Mystery SKU"])
        self.assertEqual(waste["disabled_accounts_monthly_nzd"], 0.0)


class TestDevices(unittest.TestCase):
    def test_non_compliant_and_stale_sync(self):
        devices = [
            analyser.Device(
                "LAP-1", "a@example.co.nz", "Windows", "compliant",
                date(2026, 12, 22),
            ),
            analyser.Device(
                "LAP-2", "b@example.co.nz", "Windows", "noncompliant",
                date(2026, 12, 10),
            ),
            analyser.Device(
                "LAP-3", "c@example.co.nz", "Windows", "compliant",
                date(2026, 9, 1),
            ),
        ]
        issues = analyser.find_device_issues(devices, 30, REFERENCE)
        self.assertEqual(
            [d["device_name"] for d in issues["non_compliant"]], ["LAP-2"]
        )
        self.assertEqual(
            [d["device_name"] for d in issues["stale_sync"]], ["LAP-3"]
        )


class TestSampleDataEndToEnd(unittest.TestCase):
    """The bundled samples must produce the numbers quoted in README.md."""

    @classmethod
    def setUpClass(cls):
        cls.report = analyser.build_report(
            analyser.load_users(SAMPLES / "users.csv"),
            analyser.load_licenses(SAMPLES / "licenses.csv"),
            analyser.load_devices(SAMPLES / "devices.csv"),
            stale_days=90,
            stale_sync_days=30,
            reference=REFERENCE,
        )

    def test_summary_counts(self):
        summary = self.report["summary"]
        self.assertEqual(summary["total_users"], 10)
        self.assertEqual(summary["stale_users"], 3)
        self.assertEqual(summary["disabled_but_licensed"], 2)
        self.assertEqual(summary["non_compliant_devices"], 3)

    def test_waste_total(self):
        # Unassigned: 6x38 + 4x22 + 3x16 = 364
        # Disabled: (38+16) + 22 = 76
        # Stale: 38 + (22+16) + 22 = 98
        waste = self.report["licence_waste"]
        self.assertEqual(waste["unassigned_monthly_nzd"], 364.00)
        self.assertEqual(waste["disabled_accounts_monthly_nzd"], 76.00)
        self.assertEqual(waste["stale_accounts_monthly_nzd"], 98.00)
        self.assertEqual(waste["total_estimated_monthly_nzd"], 538.00)

    def test_markdown_and_json_render(self):
        markdown = analyser.render_markdown(self.report)
        self.assertIn("NZ$538.00/month", markdown)
        self.assertIn("jack.thompson@example.co.nz", markdown)
        parsed = json.loads(json.dumps(self.report))
        self.assertEqual(parsed["summary"]["total_users"], 10)

    def test_cli_writes_output_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "report.md"
            code = analyser.main(
                [
                    "--users", str(SAMPLES / "users.csv"),
                    "--licenses", str(SAMPLES / "licenses.csv"),
                    "--devices", str(SAMPLES / "devices.csv"),
                    "--reference-date", "2026-12-23",
                    "--output", str(out),
                ]
            )
            self.assertEqual(code, 0)
            self.assertIn("Microsoft 365 Admin Report", out.read_text())

    def test_cli_requires_an_input(self):
        self.assertEqual(analyser.main([]), 2)


if __name__ == "__main__":
    unittest.main()

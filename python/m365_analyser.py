#!/usr/bin/env python3
"""
Microsoft 365 CSV report analyser (Python standard library only).

Reads exported user, licence and device CSV files -- for example exports
from the Microsoft 365 admin centre, Entra ID, Intune, or the companion
PowerShell scripts in ../scripts -- and reports:

  * stale accounts (no sign-in within a configurable window)
  * disabled accounts that still hold licences
  * an estimated monthly licence-waste figure (NZD, from prices you supply)
  * non-compliant and long-unsynced Intune devices

This tool never connects to a tenant and never changes anything. It only
reads local CSV files, which makes it safe to run anywhere, including on
the bundled sample data in ../samples.

Usage:
    python3 m365_analyser.py --users ../samples/users.csv \
        --licenses ../samples/licenses.csv \
        --devices ../samples/devices.csv \
        --reference-date 2026-12-23 --format markdown

Author: Moosa Masoom (lab / portfolio project -- see README.md)
"""

from __future__ import annotations

import argparse
import csv
import json
import sys
from dataclasses import dataclass, field
from datetime import date, datetime
from pathlib import Path
from typing import Iterable, Optional


# --------------------------------------------------------------------------
# Data model
# --------------------------------------------------------------------------

@dataclass
class User:
    display_name: str
    upn: str
    account_enabled: bool
    last_sign_in: Optional[date]
    created: Optional[date]
    department: str
    licenses: list[str] = field(default_factory=list)
    manager: str = ""


@dataclass
class LicenseSku:
    sku_name: str
    total_units: int
    consumed_units: int
    unit_price_nzd_monthly: float

    @property
    def available_units(self) -> int:
        return max(self.total_units - self.consumed_units, 0)


@dataclass
class Device:
    device_name: str
    primary_user: str
    platform: str
    compliance_state: str
    last_sync: Optional[date]
    os_version: str = ""
    ownership: str = ""


# --------------------------------------------------------------------------
# Parsing helpers
# --------------------------------------------------------------------------

_TRUE_VALUES = {"true", "yes", "y", "1", "enabled"}
_FALSE_VALUES = {"false", "no", "n", "0", "disabled", ""}


def parse_bool(value: str) -> bool:
    """Parse the many ways CSV exports spell a boolean."""
    normalised = (value or "").strip().lower()
    if normalised in _TRUE_VALUES:
        return True
    if normalised in _FALSE_VALUES:
        return False
    raise ValueError(f"Cannot parse boolean value: {value!r}")


def parse_date(value: str) -> Optional[date]:
    """Parse YYYY-MM-DD or an ISO-8601 datetime; empty means 'never'."""
    text = (value or "").strip()
    if not text or text.lower() in {"never", "none", "n/a", "-"}:
        return None
    # Accept a full timestamp by keeping only the date portion.
    text = text.replace("T", " ").split(" ")[0]
    try:
        return datetime.strptime(text, "%Y-%m-%d").date()
    except ValueError as exc:
        raise ValueError(f"Cannot parse date value: {value!r}") from exc


def _read_rows(path: Path) -> list[dict[str, str]]:
    with path.open(newline="", encoding="utf-8-sig") as handle:
        reader = csv.DictReader(handle)
        if reader.fieldnames is None:
            raise ValueError(f"{path}: file has no header row")
        # Normalise headers so 'Display Name' and 'display_name' both work.
        normalised = {
            name: name.strip().lower().replace(" ", "_")
            for name in reader.fieldnames
        }
        rows = []
        for raw in reader:
            if not any((v or "").strip() for v in raw.values()):
                continue  # skip blank lines
            rows.append(
                {normalised[k]: (v or "").strip() for k, v in raw.items() if k}
            )
        return rows


def load_users(path: Path) -> list[User]:
    users = []
    for row in _read_rows(path):
        licenses = [
            item.strip()
            for item in row.get("assigned_licenses", "").split(";")
            if item.strip()
        ]
        users.append(
            User(
                display_name=row.get("display_name", ""),
                upn=row.get("upn", row.get("user_principal_name", "")),
                account_enabled=parse_bool(row.get("account_enabled", "true")),
                last_sign_in=parse_date(row.get("last_sign_in_date", "")),
                created=parse_date(row.get("created_date", "")),
                department=row.get("department", ""),
                licenses=licenses,
                manager=row.get("manager", ""),
            )
        )
    return users


def load_licenses(path: Path) -> list[LicenseSku]:
    skus = []
    for row in _read_rows(path):
        skus.append(
            LicenseSku(
                sku_name=row.get("sku_name", ""),
                total_units=int(row.get("total_units", "0") or 0),
                consumed_units=int(row.get("consumed_units", "0") or 0),
                unit_price_nzd_monthly=float(
                    row.get("unit_price_nzd_monthly", "0") or 0
                ),
            )
        )
    return skus


def load_devices(path: Path) -> list[Device]:
    devices = []
    for row in _read_rows(path):
        devices.append(
            Device(
                device_name=row.get("device_name", ""),
                primary_user=row.get("primary_user", row.get("upn", "")),
                platform=row.get("platform", ""),
                compliance_state=row.get("compliance_state", "").lower(),
                last_sync=parse_date(row.get("last_sync_date", "")),
                os_version=row.get("os_version", ""),
                ownership=row.get("ownership", ""),
            )
        )
    return devices


# --------------------------------------------------------------------------
# Analysis
# --------------------------------------------------------------------------

def days_since(value: Optional[date], reference: date) -> Optional[int]:
    if value is None:
        return None
    return (reference - value).days


def find_stale_users(
    users: Iterable[User], stale_days: int, reference: date
) -> list[dict]:
    """
    Enabled accounts with no sign-in for at least `stale_days` days.
    Accounts that have never signed in count as stale once they are
    older than the window (a brand-new joiner is not flagged).
    """
    stale = []
    for user in users:
        if not user.account_enabled:
            continue
        idle = days_since(user.last_sign_in, reference)
        if idle is None:
            age = days_since(user.created, reference)
            if age is not None and age >= stale_days:
                stale.append(
                    {
                        "upn": user.upn,
                        "display_name": user.display_name,
                        "department": user.department,
                        "last_sign_in": None,
                        "days_idle": age,
                        "reason": "never signed in",
                        "licenses": user.licenses,
                    }
                )
        elif idle >= stale_days:
            stale.append(
                {
                    "upn": user.upn,
                    "display_name": user.display_name,
                    "department": user.department,
                    "last_sign_in": user.last_sign_in.isoformat(),
                    "days_idle": idle,
                    "reason": f"no sign-in for {idle} days",
                    "licenses": user.licenses,
                }
            )
    return sorted(stale, key=lambda item: item["days_idle"], reverse=True)


def find_disabled_licensed_users(users: Iterable[User]) -> list[dict]:
    """Disabled accounts still holding licences -- pure waste, usually."""
    return [
        {
            "upn": user.upn,
            "display_name": user.display_name,
            "department": user.department,
            "licenses": user.licenses,
        }
        for user in users
        if not user.account_enabled and user.licenses
    ]


def estimate_licence_waste(
    users: list[User],
    skus: list[LicenseSku],
    stale: list[dict],
) -> dict:
    """
    Estimate monthly waste in NZD from three buckets:

    1. unassigned units you are already paying for,
    2. licences held by disabled accounts,
    3. licences held by stale (but still enabled) accounts.

    Buckets 2 and 3 need a price per SKU name. If a user's licence name
    does not match a row in the licence CSV it is listed under
    `unpriced_licenses` rather than silently valued at zero.
    """
    price_by_sku = {sku.sku_name: sku.unit_price_nzd_monthly for sku in skus}

    unassigned = [
        {
            "sku_name": sku.sku_name,
            "available_units": sku.available_units,
            "monthly_cost_nzd": round(
                sku.available_units * sku.unit_price_nzd_monthly, 2
            ),
        }
        for sku in skus
        if sku.available_units > 0
    ]

    def value_licences(licence_lists: Iterable[list[str]]) -> tuple[float, list[str]]:
        total = 0.0
        unpriced: list[str] = []
        for licences in licence_lists:
            for licence in licences:
                if licence in price_by_sku:
                    total += price_by_sku[licence]
                elif licence not in unpriced:
                    unpriced.append(licence)
        return round(total, 2), unpriced

    disabled = find_disabled_licensed_users(users)
    disabled_cost, unpriced_a = value_licences(u["licenses"] for u in disabled)
    stale_cost, unpriced_b = value_licences(u["licenses"] for u in stale)

    unassigned_cost = round(sum(u["monthly_cost_nzd"] for u in unassigned), 2)
    return {
        "unassigned_units": unassigned,
        "unassigned_monthly_nzd": unassigned_cost,
        "disabled_accounts_monthly_nzd": disabled_cost,
        "stale_accounts_monthly_nzd": stale_cost,
        "total_estimated_monthly_nzd": round(
            unassigned_cost + disabled_cost + stale_cost, 2
        ),
        "total_estimated_annual_nzd": round(
            (unassigned_cost + disabled_cost + stale_cost) * 12, 2
        ),
        "unpriced_licenses": sorted(set(unpriced_a + unpriced_b)),
    }


def find_device_issues(
    devices: Iterable[Device], stale_sync_days: int, reference: date
) -> dict:
    non_compliant = []
    stale_sync = []
    for device in devices:
        entry = {
            "device_name": device.device_name,
            "primary_user": device.primary_user,
            "platform": device.platform,
            "compliance_state": device.compliance_state,
            "last_sync": device.last_sync.isoformat() if device.last_sync else None,
            "days_since_sync": days_since(device.last_sync, reference),
        }
        if device.compliance_state not in {"compliant", ""}:
            non_compliant.append(entry)
        idle = entry["days_since_sync"]
        if idle is None or idle >= stale_sync_days:
            stale_sync.append(entry)
    return {
        "non_compliant": non_compliant,
        "stale_sync": sorted(
            stale_sync,
            key=lambda d: (d["days_since_sync"] is None, d["days_since_sync"] or 0),
            reverse=True,
        ),
    }


def build_report(
    users: list[User],
    skus: list[LicenseSku],
    devices: list[Device],
    stale_days: int = 90,
    stale_sync_days: int = 30,
    reference: Optional[date] = None,
) -> dict:
    reference = reference or date.today()
    stale = find_stale_users(users, stale_days, reference)
    device_issues = find_device_issues(devices, stale_sync_days, reference)
    return {
        "generated_for_date": reference.isoformat(),
        "thresholds": {
            "stale_account_days": stale_days,
            "stale_device_sync_days": stale_sync_days,
        },
        "summary": {
            "total_users": len(users),
            "enabled_users": sum(1 for u in users if u.account_enabled),
            "disabled_users": sum(1 for u in users if not u.account_enabled),
            "stale_users": len(stale),
            "disabled_but_licensed": len(find_disabled_licensed_users(users)),
            "total_devices": len(devices),
            "non_compliant_devices": len(device_issues["non_compliant"]),
            "stale_sync_devices": len(device_issues["stale_sync"]),
        },
        "stale_users": stale,
        "disabled_but_licensed": find_disabled_licensed_users(users),
        "licence_waste": estimate_licence_waste(users, skus, stale),
        "devices": device_issues,
    }


# --------------------------------------------------------------------------
# Rendering
# --------------------------------------------------------------------------

def render_markdown(report: dict) -> str:
    s = report["summary"]
    waste = report["licence_waste"]
    lines = [
        "# Microsoft 365 Admin Report",
        "",
        f"Reference date: {report['generated_for_date']}  ",
        f"Stale threshold: {report['thresholds']['stale_account_days']} days  ",
        f"Device sync threshold: {report['thresholds']['stale_device_sync_days']} days",
        "",
        "## Summary",
        "",
        f"- Users: {s['total_users']} ({s['enabled_users']} enabled, "
        f"{s['disabled_users']} disabled)",
        f"- Stale enabled accounts: {s['stale_users']}",
        f"- Disabled accounts still licensed: {s['disabled_but_licensed']}",
        f"- Devices: {s['total_devices']} "
        f"({s['non_compliant_devices']} non-compliant, "
        f"{s['stale_sync_devices']} not synced recently)",
        f"- Estimated licence waste: "
        f"NZ${waste['total_estimated_monthly_nzd']:,.2f}/month "
        f"(NZ${waste['total_estimated_annual_nzd']:,.2f}/year)",
        "",
        "## Stale accounts",
        "",
    ]
    if report["stale_users"]:
        lines += [
            "| User | Department | Last sign-in | Days idle | Licences |",
            "|---|---|---|---|---|",
        ]
        for user in report["stale_users"]:
            lines.append(
                f"| {user['upn']} | {user['department']} | "
                f"{user['last_sign_in'] or 'never'} | {user['days_idle']} | "
                f"{'; '.join(user['licenses']) or '-'} |"
            )
    else:
        lines.append("None found.")
    lines += ["", "## Disabled accounts still holding licences", ""]
    if report["disabled_but_licensed"]:
        for user in report["disabled_but_licensed"]:
            lines.append(
                f"- {user['upn']} ({user['department']}): "
                f"{'; '.join(user['licenses'])}"
            )
    else:
        lines.append("None found.")
    lines += [
        "",
        "## Licence waste estimate (NZD/month)",
        "",
        f"- Unassigned units: NZ${waste['unassigned_monthly_nzd']:,.2f}",
        f"- Held by disabled accounts: "
        f"NZ${waste['disabled_accounts_monthly_nzd']:,.2f}",
        f"- Held by stale accounts: NZ${waste['stale_accounts_monthly_nzd']:,.2f}",
    ]
    for unit in waste["unassigned_units"]:
        lines.append(
            f"  - {unit['sku_name']}: {unit['available_units']} unassigned "
            f"(NZ${unit['monthly_cost_nzd']:,.2f}/month)"
        )
    if waste["unpriced_licenses"]:
        lines.append(
            "- Unpriced licences (no matching price row, excluded from "
            f"totals): {', '.join(waste['unpriced_licenses'])}"
        )
    lines += ["", "## Non-compliant devices", ""]
    if report["devices"]["non_compliant"]:
        lines += [
            "| Device | User | Platform | State | Last sync |",
            "|---|---|---|---|---|",
        ]
        for device in report["devices"]["non_compliant"]:
            lines.append(
                f"| {device['device_name']} | {device['primary_user']} | "
                f"{device['platform']} | {device['compliance_state']} | "
                f"{device['last_sync'] or 'never'} |"
            )
    else:
        lines.append("None found.")
    lines += [
        "",
        "> Estimate only: confirm with the account owner/manager before "
        "disabling accounts or removing licences. See docs/runbooks.md.",
        "",
    ]
    return "\n".join(lines)


# --------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------

def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Analyse exported Microsoft 365 user/licence/device CSVs. "
            "Read-only: never connects to a tenant."
        )
    )
    parser.add_argument("--users", type=Path, help="Users CSV export")
    parser.add_argument("--licenses", type=Path, help="Licence SKU CSV export")
    parser.add_argument("--devices", type=Path, help="Intune devices CSV export")
    parser.add_argument(
        "--stale-days", type=int, default=90,
        help="Days without sign-in before an account is stale (default: 90)",
    )
    parser.add_argument(
        "--stale-sync-days", type=int, default=30,
        help="Days without device sync before flagging (default: 30)",
    )
    parser.add_argument(
        "--reference-date",
        help="Treat this YYYY-MM-DD as 'today' (default: today). "
        "Useful for reproducible reports and the sample data.",
    )
    parser.add_argument(
        "--format", choices=["markdown", "json"], default="markdown",
        help="Report format (default: markdown)",
    )
    parser.add_argument(
        "--output", type=Path,
        help="Write the report to this file instead of stdout",
    )
    return parser


def main(argv: Optional[list[str]] = None) -> int:
    args = build_parser().parse_args(argv)
    if not any([args.users, args.licenses, args.devices]):
        print(
            "error: supply at least one of --users, --licenses, --devices",
            file=sys.stderr,
        )
        return 2
    try:
        reference = (
            parse_date(args.reference_date) if args.reference_date else date.today()
        )
        users = load_users(args.users) if args.users else []
        skus = load_licenses(args.licenses) if args.licenses else []
        devices = load_devices(args.devices) if args.devices else []
    except (OSError, ValueError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    report = build_report(
        users, skus, devices,
        stale_days=args.stale_days,
        stale_sync_days=args.stale_sync_days,
        reference=reference,
    )
    output = (
        json.dumps(report, indent=2)
        if args.format == "json"
        else render_markdown(report)
    )
    if args.output:
        args.output.write_text(output + "\n", encoding="utf-8")
        print(f"Report written to {args.output}")
    else:
        print(output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

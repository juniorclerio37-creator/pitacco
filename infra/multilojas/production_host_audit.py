#!/usr/bin/env python3
"""Read-only Multilojas host inventory. No secrets, provider calls or service changes."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

FILES = '''action_worker admission_worker cancel_reconciliation courier_api courier_code_adapter courier_service database_adapter inbox intake_worker logistics_worker multishop_courier_host multishop_inbox multishop_preflight multishop_receiver_host multishop_runtime native_recovery order_actions own_delivery_executor own_delivery_plan partner_logistics partner_reconciliation pitacco_receipt plan_event platform_financial platform_receipt project_order provider_reader provider_writer receiver receiver_service reconcile_cancel_event scoped_finance_worker scoped_operational_admission shop_scope token_reader token_renewal token_renewal_host verify_event cache_current_token lifecycle_projection direct_financial_evidence official_completion_worker operational_admission review_recovery_host external_stage_worker recover_paid_own_orders partner_snapshot customer_contact finance_reconciliation_host operational_receipt event_codec direct_intake verified_admission_retry unified_finance_host financial_omission operational_database completed_finance finance_reconciliation operational_payment recover_verified_orders'''.split()
UNIT = re.compile(r'^pitacco-(?:99food|ifood)(?:-[a-zA-Z0-9_-]+)*(?:@[a-zA-Z0-9_:.\\-]*)?\.(?:service|timer)$')


def fingerprint(root, names):
    result = {}
    for name in names:
        path = root / (name + '.py')
        try:
            if path.is_symlink():
                result[name + '.py'] = 'symlink_skipped'
            elif path.is_file():
                with path.open('rb') as f:
                    result[name + '.py'] = hashlib.file_digest(f, 'sha256').hexdigest()
            else:
                result[name + '.py'] = 'missing'
        except OSError:
            result[name + '.py'] = 'unreadable'
    return result


def run(*args):
    try:
        p = subprocess.run(args, capture_output=True, text=True, timeout=15, check=False)
        return p.stdout if p.returncode == 0 else None
    except (OSError, subprocess.TimeoutExpired):
        return None


def unit_inventory():
    files = run('systemctl', 'list-unit-files', '--no-legend', '--no-pager', 'pitacco-99food*', 'pitacco-ifood*')
    loaded = run('systemctl', 'list-units', '--all', '--plain', '--no-legend', '--no-pager', 'pitacco-99food*', 'pitacco-ifood*')
    if files is None or loaded is None:
        return {'status': 'unavailable'}
    units = sorted({line.split()[0] for line in (files+'\n'+loaded).splitlines() if line.split() and UNIT.fullmatch(line.split()[0])})
    counts = {}
    for unit in units:
        if '@.' in unit:
            continue  # template, not a runnable instance
        out = run('systemctl', 'show', '--no-pager', '-p', 'LoadState', '-p', 'ActiveState', '-p', 'SubState', '-p', 'UnitFileState', unit)
        props = dict(line.split('=', 1) for line in (out or '').splitlines() if '=' in line)
        # Never print instance identifiers, command lines, environment or credentials.
        group = unit.split('@', 1)[0] + '@INSTANCE.' + unit.rsplit('.', 1)[1] if '@' in unit else unit
        state = '/'.join(props.get(key, 'unknown') for key in ('LoadState', 'ActiveState', 'SubState', 'UnitFileState'))
        grouped = counts.setdefault(group, {})
        grouped[state] = grouped.get(state, 0) + 1
    return {'status': 'ok', 'groups': counts, 'templates': [u for u in units if '@.' in u]}


def compare(installed, candidate):
    return {name: ('same' if value == candidate[name] else 'different') if re.fullmatch('[0-9a-f]{64}', value) and re.fullmatch('[0-9a-f]{64}', candidate[name]) else 'not_comparable' for name, value in installed.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--installed', type=Path, default=Path('/opt/pitacco-99food-production/v4'))
    parser.add_argument('--candidate', type=Path, help='Exact candidate checkout infra/99food-production directory, optional')
    args = parser.parse_args()
    installed = fingerprint(args.installed, FILES)
    report = {'audit_version': 1, 'read_only': True, 'installed_directory_exists': args.installed.is_dir(), 'installed': installed, 'units': unit_inventory(), 'publication_ready': False}
    if args.candidate:
        candidate = fingerprint(args.candidate, FILES)
        report['candidate'] = candidate
        report['comparison'] = compare(installed, candidate)
    print(json.dumps(report, indent=2, sort_keys=True))
    return 0


if __name__ == '__main__':
    sys.exit(main())

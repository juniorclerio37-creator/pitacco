import importlib.util
from pathlib import Path
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "ensure-99food-courier-gateway.py"
spec = importlib.util.spec_from_file_location("courier_gateway", SCRIPT)
gateway = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gateway)

BASE = ('const PITACCO_AUTH: Record<string, boolean> = '
        '{"integration-99food-sandbox-admin": true, "other": false};\n'
        'const untouched = "abc";\n')

class GatewayRegistrationTest(unittest.TestCase):
    def test_only_new_jwt_entry(self):
        expected = BASE.replace(gateway.ANCHOR, gateway.ANCHOR + '\n  "' + gateway.KEY + '": true,', 1)
        self.assertEqual(gateway.updated_source(BASE), expected)
        self.assertEqual(gateway.updated_source(expected), expected)

    def test_existing_false_fails_closed(self):
        source = BASE.replace(gateway.ANCHOR, gateway.ANCHOR + ' "' + gateway.KEY + '": false,')
        with self.assertRaises(ValueError):
            gateway.updated_source(source)

    def test_duplicate_entry_fails(self):
        with self.assertRaises(ValueError):
            gateway.updated_source(BASE.replace('"other": false', '"other": false, "other": true'))

    def test_missing_anchor_fails(self):
        with self.assertRaises(ValueError):
            gateway.updated_source(BASE.replace(gateway.ANCHOR, '"sandbox": true,'))

    def test_unknown_format_fails(self):
        with self.assertRaises(ValueError):
            gateway.updated_source("const other = {};")

if __name__ == "__main__":
    unittest.main()

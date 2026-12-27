import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG = ROOT / "Polaris" / "Core" / "CarPlayMirror" / "InstrumentDisplayCatalog.swift"
HOOKS = ROOT / "PolarisIntegration" / "PolarisProjectionHooks.swift"
NIU_PROTO = ROOT / "Polaris" / "Core" / "CarPlayMirror" / "NiuMirrorProtocol.swift"


class InstrumentCatalogSyncTest(unittest.TestCase):
    def test_dashboard_size_menu_matches_carplay_catalog_ids(self) -> None:
        catalog_src = CATALOG.read_text(encoding="utf-8")
        niu_src = NIU_PROTO.read_text(encoding="utf-8")
        hooks_src = HOOKS.read_text(encoding="utf-8")

        catalog_ids = set(re.findall(r'Entry\(\s*id:\s*"([^"]+)"', catalog_src))
        # Entry(id: Entry.automaticID) resolves to "auto"
        catalog_ids.add("auto")
        # niuEntries maps directly from NiuMirrorProtocol.presets
        niu_ids = set(re.findall(r'NiuPresetProfile\(\s*id:\s*"([^"]+)"', niu_src))
        self.assertGreaterEqual(len(niu_ids), 8)
        catalog_ids.update(niu_ids)

        hooks_ids = set(re.findall(r'Item\(\s*id:\s*"([^"]+)"', hooks_src))

        missing_in_dashboard = sorted(catalog_ids - hooks_ids)
        extra_in_dashboard = sorted(hooks_ids - catalog_ids)
        self.assertEqual(
            missing_in_dashboard,
            [],
            f"Missing in PolarisInstrumentMenu (仪表尺寸): {missing_in_dashboard}",
        )
        self.assertEqual(
            extra_in_dashboard,
            [],
            f"Extra in PolarisInstrumentMenu (仪表尺寸): {extra_in_dashboard}",
        )


if __name__ == "__main__":
    unittest.main()

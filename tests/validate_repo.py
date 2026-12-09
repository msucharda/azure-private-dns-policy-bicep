"""Offline validation for Bicep templates, ALZ definitions, and CAF Private DNS zone coverage."""

from __future__ import annotations

import json
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
DNS_BICEP = REPO_ROOT / "infra" / "dns-zones" / "main.bicep"
DNS_PARAMS = REPO_ROOT / "infra" / "dns-zones" / "main.bicepparam"
POLICY_BICEP = REPO_ROOT / "infra" / "policy" / "main.bicep"
POLICY_PARAMS = REPO_ROOT / "infra" / "policy" / "main.bicepparam"
CAF_ZONES = REPO_ROOT / "infra" / "dns-zones" / "caf-zones.json"
INITIATIVE_JSON = REPO_ROOT / "infra" / "policy" / "definitions" / "Deploy-Private-DNS-Zones.json"
CUSTOM_DEFS = [
    "Deploy-Private-DNS-CognitiveServices.json",
    "Deploy-Private-DNS-Generic.json",
    "Deploy-Private-DNS-Generic-MultiZone.json",
]


def run(cmd: list[str]) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(cmd, capture_output=True, text=True)
    if result.returncode != 0:
        raise AssertionError(
            f"Command failed ({result.returncode}): {' '.join(cmd)}\nSTDOUT:\n{result.stdout}\nSTDERR:\n{result.stderr}"
        )
    return result


def check_catalog_alignment() -> None:
    caf = json.loads(CAF_ZONES.read_text(encoding="utf-8"))
    initiative = json.loads(INITIATIVE_JSON.read_text(encoding="utf-8"))

    policy_defs = initiative["properties"]["policyDefinitions"]
    assert len(policy_defs) == 71, f"Expected 71 ALZ v2.6.1 policy references, got {len(policy_defs)}"

    caf_all = set(caf["globalZones"]) | set(caf["regionalZones"])
    assert len(caf_all) == 84, f"Expected 84 CAF zones (78 global + 6 regional), got {len(caf_all)}"

    alz_zones = {
        v
        for v in initiative["properties"]["parameters"]["dnsZoneNames"]["defaultValue"].values()
        if v
    }
    missing = sorted(alz_zones - caf_all)
    assert not missing, f"ALZ initiative zones missing from caf-zones.json: {missing}"

    alz_regions = {
        k: v
        for k, v in initiative["properties"]["parameters"]["dnzZoneRegionShortNames"]["defaultValue"].items()
        if k != "changeme"
    }
    assert caf["regionShortNames"] == alz_regions, "Region short-name map diverges from Deploy-Private-DNS-Zones.json"

    for name in CUSTOM_DEFS:
        path = REPO_ROOT / "infra" / "policy" / "definitions" / name
        data = json.loads(path.read_text(encoding="utf-8"))
        assert data["name"] == path.stem, f"Unexpected custom definition name in {name}"

    print(f"[OK] Catalog alignment verified: {len(caf_all)} CAF zones cover all {len(alz_zones)} ALZ zones across {len(policy_defs)} policies.")


def check_bicep_build() -> None:
    az = shutil.which("az")
    assert az is not None, "Azure CLI (az) is required to run Bicep build checks."

    with tempfile.TemporaryDirectory(prefix="bicep-validate-") as tmp:
        tmp_path = pathlib.Path(tmp)
        dns_out = tmp_path / "dns-zones.json"
        policy_out = tmp_path / "policy.json"
        dns_params_out = tmp_path / "dns-zones.params.json"
        policy_params_out = tmp_path / "policy.params.json"

        for args in (
            [az, "bicep", "build", "--file", str(DNS_BICEP), "--outfile", str(dns_out)],
            [az, "bicep", "build", "--file", str(POLICY_BICEP), "--outfile", str(policy_out)],
            [az, "bicep", "build-params", "--file", str(DNS_PARAMS), "--outfile", str(dns_params_out)],
            [az, "bicep", "build-params", "--file", str(POLICY_PARAMS), "--outfile", str(policy_params_out)],
        ):
            res = run(args)
            for stream in (res.stdout, res.stderr):
                for line in stream.splitlines():
                    if "Warning BCP" in line or "Error BCP" in line:
                        raise AssertionError(f"Bicep diagnostic detected:\n{line}")

        size_bytes = policy_out.stat().st_size
        assert size_bytes < 4 * 1024 * 1024, f"Compiled policy template exceeds 4 MB ARM limit ({size_bytes} bytes)"

        arm = json.loads(policy_out.read_text(encoding="utf-8"))

        # Verify no variables.copy loop re-evaluates policy expressions, and initiative uses json(replace(...))
        assert "copy" not in arm["variables"], "Unexpected variables.copy loop in compiled policy template (would trigger ARM double-evaluation of policy expressions)."
        assert "json(replace(" in arm["variables"]["initiativeJson"], f"Expected json(replace(...)) for initiativeJson, got: {arm['variables']['initiativeJson']}"

        # Verify multi-region parameter and location-scoped regional policy expansion
        assert "additionalDnsZoneRegions" in arm["parameters"], "Expected additionalDnsZoneRegions parameter in policy template."
        global_expr = arm["variables"]["globalPolicyDefinitions"]
        assert "DINE-Private-DNS-Azure-Site-Recovery-Backup" in global_expr, (
            "Expected globalPolicyDefinitions to filter out the un-scoped single-region Backup built-in policy."
        )
        regional_expr = arm["variables"]["regionalPolicyDefinitions"]
        for expected_ref in (
            "DINE-Private-DNS-Azure-Backup-{0}",
            "DINE-Private-DNS-Azure-ContainerApps-{0}",
            "DINE-Private-DNS-Azure-DataExplorer-{0}",
            "DINE-Private-DNS-Azure-Prometheus-{0}",
        ):
            assert expected_ref in regional_expr, f"Missing regional policy template {expected_ref} in regionalPolicyDefinitions."

        # Verify every policy initiative parameter referenced in regionalPolicyDefinitions exists in Deploy-Private-DNS-Zones.json
        initiative = json.loads(INITIATIVE_JSON.read_text(encoding="utf-8"))
        declared_init_params = set(initiative["properties"]["parameters"].keys())
        referenced_init_params = set(re.findall(r"parameters\(''([^']+)''\)", regional_expr))
        unknown_params = sorted(referenced_init_params - declared_init_params)
        assert not unknown_params, f"regionalPolicyDefinitions references undeclared initiative parameters: {unknown_params}"

        # Verify compiled policy params include swedencentral as an additional region
        compiled_policy_params = json.loads(policy_params_out.read_text(encoding="utf-8"))
        assert compiled_policy_params["parameters"]["additionalDnsZoneRegions"]["value"] == ["swedencentral"], (
            f"Unexpected additionalDnsZoneRegions in main.bicepparam: {compiled_policy_params['parameters']['additionalDnsZoneRegions']}"
        )

        # Verify leading '[' inside vendored custom policy definitions is ARM-escaped ('[[')
        fxv_dicts = [v for k, v in arm["variables"].items() if k.startswith("$fxv#") and isinstance(v, dict)]
        assert len(fxv_dicts) == 3, f"Expected 3 loadJsonContent custom policy variables, found {len(fxv_dicts)}"
        cog_var = next(v for v in fxv_dicts if v.get("name") == "Deploy-Private-DNS-CognitiveServices")
        sample_loc = cog_var["properties"]["policyRule"]["then"]["details"]["deployment"]["properties"]["parameters"]["location"]["value"]
        assert sample_loc == "[[field('location')]", f"Unexpected ARM escaping for custom policy definition: {sample_loc!r}"

        # Verify initiative resource depends on all 3 custom definitions and uses combinedPolicyDefinitions
        set_def = next(r for r in arm["resources"] if r["type"] == "Microsoft.Authorization/policySetDefinitions")
        assert len(set_def.get("dependsOn", [])) == 3, f"Expected 3 dependsOn entries on policySetDefinitions, got {set_def.get('dependsOn')}"
        assert set_def["properties"]["policyDefinitions"] == "[variables('combinedPolicyDefinitions')]", (
            f"Expected policySetDefinitions to use combinedPolicyDefinitions, got: {set_def['properties']['policyDefinitions']}"
        )

        # Verify Policy Assignment passes both effect and effect1 (with capital 'Disabled')
        assignment = next(r for r in arm["resources"] if r["type"] == "Microsoft.Authorization/policyAssignments")
        effect1_expr = assignment["properties"]["parameters"]["effect1"]["value"]
        assert "'deployIfNotExists'" in effect1_expr and "'Disabled'" in effect1_expr, f"Unexpected effect1 mapping: {effect1_expr}"

        print(f"[OK] Bicep build & ARM template checks passed (policy ARM size: {size_bytes:,} bytes).")


def main() -> int:
    check_catalog_alignment()
    check_bicep_build()
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors
# SPDX-License-Identifier: Apache-2.0
"""Copy the Ministry of Health terminology lists (organization MS on terminologia.saude.gov.br), one TSV
per list: the ones the app reads into its Resources, the rest into assets/terminologias-br/, with
assets/terminologias-br/manifest.json holding paths, counts and SHA-256.

The app never fetches these at runtime. `--check` recomputes counts and hashes offline.
"""
import argparse
import datetime
import hashlib
import http.client
import json
from pathlib import Path
import time
import urllib.request

API = "https://terminologia.saude.gov.br/oclapi2/orgs/MS/"
PAGE = 100
# MedDRA is licensed by the ICH MedDRA MSSO to subscribers; the MS server does not grant redistribution.
EXCLUDED = {"BRMedDRA": "MedDRA exige assinatura da ICH/MSSO; não é redistribuído."}
# Lists whose content belongs to third parties; the MS server distributes them, but the guide's
# CC0-1.0 does not transfer those rights. Listed in REUSE.toml with LicenseRef-Terminologias-MS-Terceiros.
THIRD_PARTY = {
    "BRCID10": "CID-10: OMS; tradução CBCD/FSP-USP",
    "BRCIAP2": "CIAP-2: WONCA",
    "BRNomeExameLOINC": "LOINC: Regenstrief Institute",
    "BRCBHPMTUSS": "CBHPM: AMB; TUSS: ANS",
}
ROOT = Path(__file__).resolve().parent.parent
ASSETS = Path("assets/terminologias-br")
APP = Path("apps/macos/OpenPEP/Resources/terminologias-br")
# The CID-10 list goes with the documents package, which the prescription app also uses.
PACKAGE = Path("apps/macos/Packages/OpenPEPDocumentos/Sources/OpenPEPDocumentos/Resources/CID10")
# Lists the app reads: CID-10 and CIAP-2 for problems; OBM VMP (one code per product) and VTM
# (substance) for medications; CBARA (food and environmental agents) for allergies.
APP_LISTS = {"BRCID10", "BRCIAP2", "BRObmVMP", "BRObmVtm", "BRAlergenosCBARA"}
HEADER = "code\tdisplay\tretired\tother_names\textras\n"


def get(path: str):
    request = urllib.request.Request(API + path, headers={"Accept": "application/json", "User-Agent": "openpep-terminology-copy"})
    for attempt in range(6):
        try:
            with urllib.request.urlopen(request, timeout=90) as response:
                return json.load(response), response.headers
        except (OSError, http.client.HTTPException, json.JSONDecodeError):
            if attempt == 5:
                raise
            time.sleep(2 ** attempt)


def flat(text) -> str:
    return " ".join(str(text or "").split())


def rows(source: str) -> tuple[list[str], int]:
    concepts, page, expected = [], 1, None
    while True:
        batch, headers = get(f"sources/{source}/concepts/?limit={PAGE}&page={page}&verbose=true")
        expected = int(headers.get("num_found"))
        concepts += batch
        if len(batch) < PAGE or len(concepts) >= expected:
            break
        page += 1
    if len(concepts) != expected:
        raise ValueError(f"{source}: {len(concepts)} conceitos, o servidor anuncia {expected}")
    lines = {}
    for concept in concepts:
        code, display = flat(concept["id"]), flat(concept.get("display_name"))
        others = sorted(({flat(n.get("name")) for n in concept.get("names") or []} |
                         {flat(d.get("description")) for d in concept.get("descriptions") or []}) - {display, ""})
        extras = json.dumps(concept.get("extras") or {}, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        line = "\t".join([code, display, "1" if concept.get("retired") else "0", " | ".join(others),
                          "" if extras == "{}" else flat(extras)]) + "\n"
        if code in lines and lines[code] != line:
            raise ValueError(f"{source}: código {code} repetido com conteúdo diferente")
        lines[code] = line
    return [lines[code] for code in sorted(lines)], expected


def fetch() -> None:
    sources, _ = get("sources/?limit=500")
    for directory in (ASSETS, APP, PACKAGE):
        (ROOT / directory).mkdir(parents=True, exist_ok=True)
    manifest = {
        "origin": API,
        "retrieved": datetime.date.today().isoformat(),
        "version": "HEAD (o servidor não publica versões liberadas)",
        "license": "CC0-1.0 (ImplementationGuide br.gov.saude.terminologia.fhir 1.1.0), exceto as listas de terceiros",
        "columns": HEADER.strip().split("\t"),
        "excluded": EXCLUDED,
        "lists": {},
    }
    for item in sorted(sources, key=lambda s: s["short_code"]):
        source = item["short_code"]
        if source in EXCLUDED:
            continue
        lines, expected = rows(source)
        data = (HEADER + "".join(lines)).encode("utf-8")
        path = (PACKAGE if source == "BRCID10" else APP if source in APP_LISTS else ASSETS) / f"{source}.tsv"
        (ROOT / path).write_bytes(data)
        manifest["lists"][source] = {
            "path": str(path),
            "canonical": item["canonical_url"],
            "concepts": len(lines),
            "server_count": expected,
            "sha256": hashlib.sha256(data).hexdigest(),
            **({"rights": THIRD_PARTY[source]} if source in THIRD_PARTY else {}),
        }
        print(f"{source}: {len(lines)}")
    (ROOT / ASSETS / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def check() -> None:
    manifest = json.loads((ROOT / ASSETS / "manifest.json").read_text(encoding="utf-8"))
    present = {str(path.relative_to(ROOT)) for directory in (ASSETS, APP, PACKAGE) for path in (ROOT / directory).glob("*.tsv")}
    present.discard(str(PACKAGE / "cid10-br-2008.tsv"))  # DATASUS file, from another source
    listed = {entry["path"] for entry in manifest["lists"].values()}
    if present != listed:
        raise ValueError(f"Arquivos fora do manifesto: {sorted(present ^ listed)}")
    for source, entry in manifest["lists"].items():
        data = (ROOT / entry["path"]).read_bytes()
        count = data.count(b"\n") - 1
        if hashlib.sha256(data).hexdigest() != entry["sha256"] or count != entry["concepts"]:
            raise ValueError(f"{source}: conteúdo diverge do manifesto")
    print(f"{len(present)} listas conferidas")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="confere contagens e hashes sem rede")
    arguments = parser.parse_args()
    (check if arguments.check else fetch)()


if __name__ == "__main__":
    main()

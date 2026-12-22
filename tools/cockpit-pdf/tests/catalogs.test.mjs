// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";

const here = new URL("../data/", import.meta.url);
const rx = new URL("../../../apps/openpep-rx/data/", import.meta.url);

test("OpenPEP e OpenPEP-Rx usam os mesmos catálogos de medicamentos", () => {
  const files = readdirSync(here).filter((name) => name.endsWith(".json"));
  assert.ok(files.length > 0);
  for (const name of files) {
    assert.ok(readFileSync(new URL(name, here)).equals(readFileSync(new URL(name, rx))), `${name} divergiu entre tools/cockpit-pdf/data e apps/openpep-rx/data`);
  }
});

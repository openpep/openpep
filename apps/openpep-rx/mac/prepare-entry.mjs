// SPDX-License-Identifier: AGPL-3.0-or-later
// Entry for the PDF preparation bundled into the macOS app; runs in JavaScriptCore.
import {prepareSignature} from '../local/prepare-pdf.mjs';
globalThis.openpepPrepare = (pdf, options) => prepareSignature(pdf, {...options, date: new Date(options.date)});

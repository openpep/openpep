.PHONY: bootstrap check check-environment check-mac-environment license-check mac-bench mac-bootstrap mac-check mac-wiki-freeze protocol-check vaultctl-check cockpit-pdf-check website-check

bootstrap:
	npm ci --prefix packages/protocol-schema
	npm run build --prefix packages/protocol-schema
	npm ci --prefix tools/vaultctl
	npm ci --prefix tools/cockpit-pdf --ignore-scripts

check: check-environment license-check protocol-check vaultctl-check cockpit-pdf-check website-check

check-environment:
	./scripts/check-environment.sh phase0

check-mac-environment:
	./scripts/check-environment.sh mac

mac-bootstrap: check-mac-environment
	xcodebuild -resolvePackageDependencies \
		-project apps/macos/OpenPEP.xcodeproj \
		-scheme OpenPEP

mac-check: check-mac-environment
	swift test --package-path apps/macos/Packages/OpenPEPDocumentos
	xcodebuild build -quiet \
		-project apps/macos/OpenPEP.xcodeproj \
		-scheme OpenPEPRxApp \
		-destination 'platform=macOS' \
		-disableAutomaticPackageResolution \
		-onlyUsePackageVersionsFromResolvedFile \
		-skipPackageUpdates \
		CODE_SIGNING_ALLOWED=NO
	xcodebuild test -quiet \
		-project apps/macos/OpenPEP.xcodeproj \
		-scheme OpenPEP \
		-destination 'platform=macOS' \
		-disableAutomaticPackageResolution \
		-onlyUsePackageVersionsFromResolvedFile \
		-skipPackageUpdates \
		-parallel-testing-enabled NO \
		CODE_SIGNING_ALLOWED=NO
	TEST_RUNNER_OPENPEP_ASSISTANT_UI_TESTS=1 xcodebuild test -quiet \
		-project apps/macos/OpenPEP.xcodeproj \
		-scheme OpenPEP \
		-destination 'platform=macOS' \
		-disableAutomaticPackageResolution \
		-onlyUsePackageVersionsFromResolvedFile \
		-skipPackageUpdates \
		-parallel-testing-enabled NO \
		-only-testing:OpenPEPTests/AssistantPanelTests \
		-only-testing:OpenPEPTests/AssistantResultsLayoutTests \
		-only-testing:OpenPEPTests/AssistantVoiceTests \
		CODE_SIGNING_ALLOWED=NO

# Bench ao vivo da IA, fora dos gates. Lê as chaves do .env local (veja .env.example).
# BENCH_TESTS escolhe as suítes, por exemplo BENCH_TESTS=-only-testing:OpenPEPTests/PatientWikiIngestBenchTests.
BENCH_TESTS ?= -only-testing:OpenPEPTests/AIBenchmarkTests \
	-only-testing:OpenPEPTests/SNOMEDDecisionCoderTests \
	-only-testing:OpenPEPTests/PatientWikiIngestBenchTests

mac-bench: check-mac-environment
	env_file="$$(git rev-parse --path-format=absolute --git-common-dir)/../.env"; \
	set -a; if [ -f "$$env_file" ]; then . "$$env_file"; fi; set +a; \
	TEST_RUNNER_OPENPEP_LIVE_BENCH=1 \
	TEST_RUNNER_OPENAI_API_KEY="$$OPENAI_API_KEY" \
	TEST_RUNNER_TYPESAFE_API_KEY="$$TYPESAFE_API_KEY" \
	TEST_RUNNER_OPENPEP_BENCH_MODEL="$$OPENPEP_BENCH_MODEL" \
	xcodebuild test \
		-project apps/macos/OpenPEP.xcodeproj \
		-scheme OpenPEP \
		-destination 'platform=macOS' \
		-disableAutomaticPackageResolution \
		-onlyUsePackageVersionsFromResolvedFile \
		-skipPackageUpdates \
		-parallel-testing-enabled NO \
		$(BENCH_TESTS) \
		CODE_SIGNING_ALLOWED=NO

# Regera a wiki congelada da demonstração com o modelo real, fora dos gates. Lê a chave do .env
# local e reescreve apps/macos/OpenPEP/SyntheticPatientWikiResponses.swift; revise e versione o resultado.
mac-wiki-freeze: check-mac-environment
	env_file="$$(git rev-parse --path-format=absolute --git-common-dir)/../.env"; \
	set -a; if [ -f "$$env_file" ]; then . "$$env_file"; fi; set +a; \
	TEST_RUNNER_OPENPEP_LIVE_BENCH=1 \
	TEST_RUNNER_OPENPEP_FREEZE_DEMO_WIKI=1 \
	TEST_RUNNER_OPENAI_API_KEY="$$OPENAI_API_KEY" \
	TEST_RUNNER_OPENPEP_BENCH_MODEL="$$OPENPEP_BENCH_MODEL" \
	xcodebuild test \
		-project apps/macos/OpenPEP.xcodeproj \
		-scheme OpenPEP \
		-destination 'platform=macOS' \
		-disableAutomaticPackageResolution \
		-onlyUsePackageVersionsFromResolvedFile \
		-skipPackageUpdates \
		-parallel-testing-enabled NO \
		-only-testing:OpenPEPTests/SyntheticWikiFreezeTests \
		CODE_SIGNING_ALLOWED=NO

license-check:
	reuse lint

protocol-check:
	npm run check --prefix packages/protocol-schema

vaultctl-check:
	npm run check --prefix tools/vaultctl

website-check:
	npm test --prefix website

cockpit-pdf-check:
	node tools/cockpit-pdf/build.mjs --check
	npm test --prefix tools/cockpit-pdf

.PHONY: app dmg notarize icon debug-app run relaunch clean

app:
	bash ./scripts/package_app.sh release

dmg: app
	bash ./scripts/package_dmg.sh

notarize:
	@set -e; \
	ID="$${DEVELOPER_ID:-$$(security find-identity -v -p codesigning | awk -F'\"' '/Developer ID Application:/ {print $$2; exit}')}"; \
	if [[ -z "$$ID" ]]; then \
		echo "Error: No 'Developer ID Application' certificate found in Keychain."; \
		exit 1; \
	fi; \
	DEVELOPER_ID="$$ID" bash ./scripts/package_app.sh release && \
	DEVELOPER_ID="$$ID" NOTARY_PROFILE="$${NOTARY_PROFILE:-yaplite-notary}" bash ./scripts/package_dmg.sh

icon:
	swift -module-cache-path /tmp/swift-module-cache ./scripts/generate_icon.swift .

debug-app:
	bash ./scripts/package_app.sh debug

run: app
	pkill -ix oobrief 2>/dev/null || true
	pkill -ix yaplite 2>/dev/null || true
	sleep 0.5
	open ./dist/OOBrief.app

relaunch:
	pkill -ix oobrief 2>/dev/null || true
	pkill -ix yaplite 2>/dev/null || true
	pkill -ix myyap 2>/dev/null || true
	sleep 0.5
	rm -rf /Applications/OOBrief.app
	cp -R ./dist/OOBrief.app /Applications/OOBrief.app
	/System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
	open /Applications/OOBrief.app

clean:
	swift package clean
	rm -rf dist

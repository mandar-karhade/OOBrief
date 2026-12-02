.PHONY: app dmg notarize icon debug-app run relaunch clean

app:
	bash ./scripts/package_app.sh release

dmg: app
	bash ./scripts/package_dmg.sh

notarize:
	@ID="$${DEVELOPER_ID:-$$(security find-identity -v -p codesigning | awk -F'\"' '/Developer ID Application:/ {print $$2; exit}')}"; \
	if [[ -z "$$ID" ]]; then \
		echo "Error: No 'Developer ID Application' certificate found in Keychain."; \
		echo "Add your signing Apple account in Xcode -> Settings -> Accounts -> Manage Certificates -> '+' -> Developer ID Application."; \
		exit 1; \
	fi; \
	DEVELOPER_ID="$$ID" bash ./scripts/package_app.sh release; \
	DEVELOPER_ID="$$ID" NOTARY_PROFILE="$${NOTARY_PROFILE:-yaplite-notary}" bash ./scripts/package_dmg.sh

icon:
	swift -module-cache-path /tmp/swift-module-cache ./scripts/generate_icon.swift .

debug-app:
	bash ./scripts/package_app.sh debug

run: app
	pkill -ix yaplite 2>/dev/null || true
	sleep 0.5
	open ./dist/YapLite.app

relaunch:
	pkill -ix yaplite 2>/dev/null || true
	pkill -ix myyap 2>/dev/null || true
	sleep 0.5
	open ./dist/YapLite.app

clean:
	swift package clean
	rm -rf dist

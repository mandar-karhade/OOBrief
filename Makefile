.PHONY: app debug-app run relaunch clean

app:
	bash ./scripts/package_app.sh release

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

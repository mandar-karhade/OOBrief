.PHONY: app debug-app run clean

app:
	bash ./scripts/package_app.sh release

debug-app:
	bash ./scripts/package_app.sh debug

run: app
	open ./dist/YapLite.app

clean:
	swift package clean
	rm -rf dist

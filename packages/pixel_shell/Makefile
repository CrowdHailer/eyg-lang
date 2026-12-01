SDK ?= $(ANDROID_HOME)/build-tools/30.0.3
API ?= $(ANDROID_HOME)/platforms/android-29/android.jar
OUT := build/apk
KEY ?= $(HOME)/.android/debug.keystore

.PHONY: apk test
apk:
	gleam build
	npm ci --no-audit --no-fund
	mkdir -p $(OUT)/assets $(OUT)/classes $(OUT)/dex
	cp web/index.html web/shell.css web/startup.js $(OUT)/assets/
	cp node_modules/@xterm/xterm/css/xterm.css $(OUT)/assets/
	./node_modules/.bin/esbuild web/shell.mjs --bundle --inject:./web/bytes.mjs --format=iife --target=chrome74 --outfile=$(OUT)/assets/shell.js
	javac --release 8 -cp "$(API)" -d $(OUT)/classes android/Shell.java
	$(SDK)/d8 --lib "$(API)" --min-api 29 --output $(OUT)/dex $(OUT)/classes/run/eyg/pixel/*.class
	$(SDK)/aapt package -f -M AndroidManifest.xml -I "$(API)" -A $(OUT)/assets -F $(OUT)/unsigned.apk
	(cd $(OUT)/dex && zip -q -u ../unsigned.apk classes.dex)
	$(SDK)/zipalign -f 4 $(OUT)/unsigned.apk $(OUT)/aligned.apk
	test -f "$(KEY)" || keytool -genkeypair -keystore "$(KEY)" -storepass android -keypass android -alias androiddebugkey -keyalg RSA -validity 10000 -dname CN=AndroidDebug
	$(SDK)/apksigner sign --ks "$(KEY)" --ks-pass pass:android --out $(OUT)/eyg-shell.apk $(OUT)/aligned.apk
	$(SDK)/apksigner verify $(OUT)/eyg-shell.apk

test:
	gleam build
	node --test test/runtime.mjs

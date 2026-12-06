# GeckoHarbor Desktop Backup clients: Linux (RPM for openSUSE, .deb for Mint/Ubuntu, Flatpak) and Windows.
#
#   make check      shell syntax, ASCII-only Windows scripts, complete language packs
#   make test       check, then the tests
#   make release    test, then build and sign everything for a release in dist/<version>/:
#                     geckoharbor-backup-client-<version>.noarch.rpm   (signed RPM, + .asc)
#                     geckoharbor-backup-client_<version>_all.deb      (+ .asc)
#                     GeckoHarbor-Backup-Windows-<windows version>.zip (+ .asc)
#                     DesktopClient-<version>.zip                       (+ .asc): the folder the NAS shares
#                     GeckoHarbor.apk                                   (+ .asc): the Android app, signed (below)
#                     SHA256SUMS                                        (+ .asc)
#   make flatpak-src   the Flatpak build folder (dist/flatpak); build it with flatpak-builder, see flatpak/README.md
#   make android-test  the Android app's unit tests (needs the Android SDK, sdk.dir in android/local.properties)
#   make android-apk   the app's release build, unsigned
#   make android-sign  sign it with the GeckoHarbor app signing key: run it yourself, it asks for the key's password
#                      (the APK keeps the fixed name GeckoHarbor.apk, so .../releases/latest/download/GeckoHarbor.apk
#                      always gives the newest app)
#
# The versions: Version and Release in linux/geckoharbor-backup-client.spec (Linux, and the release), and
# $GhVersion in DesktopClient/Windows/GeckoHarbor-Backup-Common.ps1 (Windows).
# Signing needs the GeckoHarbor signing key (SIGNING_GNUPGHOME); it never leaves the signing computer.
# Builds go to folders named after the version under dist/ (dist/ is not in git; delete it by hand when you like).

VERSION := $(shell sed -n 's/^Version:[[:space:]]*//p' linux/geckoharbor-backup-client.spec)-$(shell sed -n 's/^Release:[[:space:]]*//p' linux/geckoharbor-backup-client.spec)
WIN_VERSION := $(shell sed -n 's/^\$$GhVersion = "\(.*\)"/\1/p' DesktopClient/Windows/GeckoHarbor-Backup-Common.ps1)
SIGNING_GNUPGHOME ?= $(HOME)/.local/share/geckoharbor/signing-gnupg
SIGNING_KEY ?= FF769ED91D08224CBCB0B86260AFCBAD14A63025
GPG = gpg --homedir "$(SIGNING_GNUPGHOME)" --batch --yes --local-user $(SIGNING_KEY) --armor --detach-sign
OUT = dist/$(VERSION)
BUILD = dist/build-$(VERSION)
RPM = $(OUT)/geckoharbor-backup-client-$(VERSION).noarch.rpm
DEB = $(OUT)/geckoharbor-backup-client_$(VERSION)_all.deb
WINZIP = $(OUT)/GeckoHarbor-Backup-Windows-$(WIN_VERSION).zip
DCZIP = $(OUT)/DesktopClient-$(VERSION).zip
DCDIR = dist/DesktopClient-$(VERSION)
APK = $(OUT)/GeckoHarbor.apk
APK_UNSIGNED = android/app/build/outputs/apk/release/app-release-unsigned.apk

.PHONY: check test release flatpak-src android-test android-apk android-sign version

version:
	@echo "Linux $(VERSION), Windows $(WIN_VERSION)"

check:
	bash -n DesktopClient/openSUSE/geckoharbor-backup
	bash -n DesktopClient/openSUSE/install.sh
	bash -n linux/geckoharbor-backup-setup
	bash -n linux/mount-helper
	@# Windows PowerShell 5.1 reads scripts without a BOM as ANSI: keep the Windows client ASCII
	@! grep -lP '[^\x00-\x7F]' DesktopClient/Windows/*.ps1 DesktopClient/Windows/*.cmd || { echo "non-ASCII characters in the Windows client"; exit 1; }
	python3 -c 'import ast; [ast.parse(open(f).read(), f) for f in ("flatpak/ghsmb.py", "linux/geckoharbor-backup-gui")]'
	python3 tools/client_strings.py check

test: check
	@for t in tests/test_*.py; do echo "== $$t"; python3 -I $$t || exit 1; done

$(RPM): $(wildcard linux/*) $(wildcard lang/*.json) DesktopClient/openSUSE/geckoharbor-backup
	mkdir -p $(BUILD) $(OUT)
	cp DesktopClient/openSUSE/geckoharbor-backup $$(find linux -maxdepth 1 -type f) $(BUILD)/
	tar -cf $(BUILD)/geckoharbor-backup-lang.tar lang
	rpmbuild -bb --nodeps --define "_buildhost geckoharbor" --define "_sourcedir $(CURDIR)/$(BUILD)" --define "_rpmdir $(CURDIR)/$(BUILD)" \
	    --define "_build_name_fmt %%{NAME}-%%{VERSION}-%%{RELEASE}.%%{ARCH}.rpm" linux/geckoharbor-backup-client.spec
	rpmsign --define "_gpg_path $(SIGNING_GNUPGHOME)" --define "_gpg_name $(SIGNING_KEY)" --addsign $(BUILD)/$(notdir $(RPM))
	cp $(BUILD)/$(notdir $(RPM)) $(RPM)
	rpm -Kv $(RPM) | grep -i signature

$(DEB): $(wildcard linux/*) $(wildcard lang/*.json) DesktopClient/openSUSE/geckoharbor-backup debian/control.in tools/build_deb.py
	mkdir -p $(OUT)
	python3 tools/build_deb.py $(VERSION) $(DEB)

# the .deb is signed once: the same .asc goes into the release and into the DesktopClient folder
$(DEB).asc: $(DEB)
	$(GPG) -o $(DEB).asc $(DEB)

$(WINZIP): $(wildcard DesktopClient/Windows/*) $(wildcard DesktopClient/Windows/lang/*)
	python3 tools/mkzip.py $(WINZIP) DesktopClient/Windows "GeckoHarbor-Backup-Windows-$(WIN_VERSION)"

# the folder the NAS shares as DesktopClient: the scripts and READMEs here, with the RPM and the .deb added
$(DCZIP): $(RPM) $(DEB) $(DEB).asc $(shell find DesktopClient -type f)
	test ! -e $(DCDIR) || { echo "$(DCDIR) is there from an earlier build: delete it first"; exit 1; }
	cp -a DesktopClient $(DCDIR)
	cp $(RPM) $(DCDIR)/openSUSE/
	cp $(DEB) $(DEB).asc $(DCDIR)/Mint-Ubuntu/
	python3 tools/mkzip.py $(DCZIP) $(DCDIR)

release: test $(RPM) $(DEB) $(DEB).asc $(WINZIP) $(DCZIP)
	@test -f $(APK) || { echo "No signed app at $(APK): make android-apk, then run make android-sign yourself"; exit 1; }
	cd $(OUT) && for f in $(notdir $(RPM)) $(notdir $(WINZIP)) $(notdir $(DCZIP)) GeckoHarbor.apk; do $(GPG) -o $$f.asc $$f; done
	cd $(OUT) && sha256sum $(notdir $(RPM)) $(notdir $(DEB)) $(notdir $(WINZIP)) $(notdir $(DCZIP)) GeckoHarbor.apk > SHA256SUMS && $(GPG) -o SHA256SUMS.asc SHA256SUMS
	cd $(OUT) && gpg --homedir "$(SIGNING_GNUPGHOME)" --verify SHA256SUMS.asc SHA256SUMS
	@echo "Release $(VERSION) in $(OUT):"; ls -1 $(OUT)

flatpak-src:
	python3 tools/flatpak_manifest.py dist/flatpak

android-test:
	cd android && ./gradlew testDebugUnitTest

android-apk:
	cd android && ./gradlew testDebugUnitTest assembleRelease

android-sign: $(APK_UNSIGNED)
	bash tools/sign_apk.sh $(APK_UNSIGNED) $(APK)

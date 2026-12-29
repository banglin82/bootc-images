#!/usr/bin/python3
"""Render /etc/vdi-kiosk.conf and the Firefox enterprise policy.

Inputs (environment): KIOSK_VDI_URL, KIOSK_ALLOWED_DOMAINS (comma separated
Firefox match patterns, optional).
"""
import json
import os
import re
import sys
from pathlib import Path

url = os.environ.get("KIOSK_VDI_URL", "").strip()
allowed = [p.strip() for p in os.environ.get("KIOSK_ALLOWED_DOMAINS", "").split(",") if p.strip()]

if not re.fullmatch(r"https?://[^\s\"'\\$`]+", url):
    sys.exit(f"KIOSK_VDI_URL must be an http(s) URL without whitespace or quoting characters: {url!r}")
for pattern in allowed:
    if re.search(r"\s", pattern):
        sys.exit(f"invalid KIOSK_ALLOWED_DOMAINS pattern: {pattern!r}")

Path("/etc/vdi-kiosk.conf").write_text(
    "# Read by org.vdi.KioskBrowser.service (systemd EnvironmentFile syntax).\n"
    f"VDI_URL={url}\n"
    "# Extra Firefox arguments, space separated.\n"
    "VDI_EXTRA_ARGS=\n"
)

true_policies = """BlockAboutAddons BlockAboutConfig BlockAboutProfiles BlockAboutSupport DisableAppUpdate
DisableDeveloperTools DisableFeedbackCommands DisableFirefoxAccounts DisableFirefoxStudies
DisableForgetButton DisableFormHistory DisableMasterPasswordCreation DisablePasswordReveal
DisablePocket DisablePrivateBrowsing DisableProfileImport DisableProfileRefresh DisableSafeMode
DisableSetDesktopBackground DisableSystemAddonUpdate DisableTelemetry DontCheckDefaultBrowser
NoDefaultBookmarks""".split()

def locked(value):
    return {"Value": value, "Status": "locked"}

policies = {
    "Homepage": {"URL": url, "Locked": True, "StartPage": "homepage-locked"},
    "OverrideFirstRunPage": "",
    "OverridePostUpdatePage": "",
    **{name: True for name in true_policies},
    "OfferToSaveLogins": False,
    "PasswordManagerEnabled": False,
    "ExtensionSettings": {"*": {"installation_mode": "blocked"}},
    "UserMessaging": {
        "WhatsNew": False, "ExtensionRecommendations": False, "FeatureRecommendations": False,
        "UrlbarInterventions": False, "SkipOnboarding": True, "MoreFromMozilla": False, "Locked": True,
    },
    "SanitizeOnShutdown": {
        "Cache": True, "Cookies": True, "Downloads": True, "FormData": True, "History": True,
        "Sessions": True, "SiteSettings": False, "OfflineApps": True, "Locked": True,
    },
    "Certificates": {"ImportEnterpriseRoots": True},
    "SecurityDevices": {"Add": {"OpenSC PKCS#11": "/usr/lib64/pkcs11/opensc-pkcs11.so"}},
    "Preferences": {
        "browser.sessionstore.resume_from_crash": locked(False),
        "browser.fullscreen.autohide": locked(True),
        "browser.tabs.warnOnClose": locked(False),
        "security.tls.version.min": locked(3),
    },
}
if allowed:
    policies["WebsiteFilter"] = {"Block": ["<all_urls>"], "Exceptions": allowed}

target = Path("/etc/firefox/policies/policies.json")
target.parent.mkdir(parents=True, exist_ok=True)
target.write_text(json.dumps({"policies": policies}, indent=2) + "\n")

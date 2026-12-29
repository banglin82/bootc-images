# kiosk flavor

Single-application thin client for web-based VDI: GDM (smartcard/password login) starts a
`gnome-kiosk` Wayland session (`vdi-kiosk`) that runs one fullscreen Firefox pointed at the VDI portal.
It branches from `base` and contains no desktop applications. The session is the only entry in
`/usr/share/wayland-sessions/`; `/usr/share/xsessions/` is empty.

## Build-time settings

```bash
make kiosk KIOSK_VDI_URL=https://vdi.corp.example \
           KIOSK_ALLOWED_DOMAINS='*://vdi.corp.example/*,*://sso.corp.example/*'
```

- `KIOSK_VDI_URL` (default `https://vdi.example.com`): written to `/etc/vdi-kiosk.conf` and the locked Firefox homepage policy.
- `KIOSK_ALLOWED_DOMAINS` (optional, comma-separated Firefox match patterns): when set, the Firefox `WebsiteFilter`
  blocks everything except these patterns.
- The rendered policy lives in `/etc/firefox/policies/policies.json` (see `scripts/render-kiosk-config.py`).
  Organisation CAs from `common/certs/` are trusted through `ImportEnterpriseRoots`; the OpenSC PKCS#11 module is registered for smartcard logins in web apps.

## Per-host override

Edit `/etc/vdi-kiosk.conf` on a host (survives `bootc upgrade` via the `/etc` merge):

```
VDI_URL=https://other-vdi.example
VDI_EXTRA_ARGS=
```

The policy homepage stays the build-time URL; the URL passed on the command line decides what loads at start.
Rebuild for an allow-list change.

## Smartcard removal

The default is `removal-action='lock-screen'` (STIG `dconf_gnome_lock_screen_on_smartcard_removal`). `gnome-kiosk` has no
lock-screen UI, so on shared thin clients prefer returning to the GDM login by setting in
`/etc/dconf/db/local.d/10-kiosk-lockdown`:

```
[org/gnome/settings-daemon/peripherals/smartcard]
removal-action='force-logout'
```

then run `dconf update` (or change `images/kiosk/config/etc/dconf/db/local.d/10-kiosk-lockdown` and rebuild).

## Optional VT lockdown

Prevent switching to text consoles with a `logind.conf.d` drop-in and kernel args, e.g.
`/etc/systemd/logind.conf.d/10-no-vt.conf` containing `[Login]` / `NAutoVTs=0` / `ReserveVT=0`,
and mask `getty@tty*.service` if local consoles are not needed.

# Bootstrap `aiadmin` account

The base image creates `aiadmin` (member of `wheel`). Root is locked and `PermitRootLogin no` is enforced.

## Default password

Without any override `aiadmin` has the default bootstrap password `Pa$$word123456` (hashed with SHA-512 at build time, STIG
password aging applied). Anyone with this repository knows it, so rotate it immediately after first boot (`sudo passwd aiadmin`)
or override it at build time as described below.

## SSH key (recommended)

Either:

- copy `authorized_keys.example` to `authorized_keys` (gitignored) and edit it, or
- pass a build secret: `make base ADMIN_SSH_KEY_FILE=~/.ssh/id_ed25519.pub`
  (equivalent to `podman build --secret id=admin_ssh_key,src=<file>`).

The key is installed to `/etc/ssh/authorized_keys.d/aiadmin` (`0600 aiadmin:aiadmin`).

## Password hash (optional)

Generate a SHA-512 hash and pass it as a secret, never as plaintext in git:

    export ADMIN_PASSWORD_HASH="$(openssl passwd -6)"
    make base

The hash is delivered through `--secret id=admin_password_hash` (it never appears in image history) and password change is
forced at first login (`chage -d 0`). `ADMIN_PASSWORD_HASH=lock` locks the password instead (key-only login). The hash itself
is stored in `/etc/shadow` inside the image, so treat built images as confidential or inject credentials at deploy time instead
(bootc-image-builder user blueprint, cloud-init).

`/var/home/aiadmin` is created at first boot by `tmpfiles.d`.

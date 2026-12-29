# RPM GPG keys

Drop ASCII-armoured or binary public keys (`*.asc`, `*.gpg`, `*.key`) for your
internal RPM repositories here. `common/scripts/install-custom-trust.sh` copies
them to `/etc/pki/rpm-gpg/` with mode `0644` and runs `rpm --import` on each.
Reference them from a repo file in `common/repos/` with
`gpgkey=file:///etc/pki/rpm-gpg/<name>`.

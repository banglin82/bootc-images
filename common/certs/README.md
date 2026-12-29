# Organisation CA certificates

Drop PEM-encoded CA certificates (`*.crt` or `*.pem`) in this directory and
rebuild. `common/scripts/install-custom-trust.sh` validates each file with
`openssl x509`, installs it into `/etc/pki/ca-trust/source/anchors/` and runs
`update-ca-trust extract`. `README*` files and dotfiles are ignored.

Never commit private keys. `*.pem` and `*.key` are gitignored by default; use
`git add -f` for public CA certificates you want tracked.

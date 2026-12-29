# Custom dnf repositories

Drop `*.repo` files here. `common/scripts/install-custom-trust.sh` copies them
to `/etc/yum.repos.d/` and **fails the build** if a file sets `gpgcheck=0` (or
`repo_gpgcheck=0`) or does not set `gpgcheck=1`.

Packages from these repositories are only available at build time (the image is
immutable); add the packages you need in a Containerfile layer or a new flavor.

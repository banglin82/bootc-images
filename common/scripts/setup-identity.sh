#!/bin/bash
# SSSD / smartcard / Kerberos identity stack. Smartcard login is enabled but
# not mandatory so the bootstrap aiadmin works until enrolment completes.
set -euo pipefail

authselect select sssd with-smartcard with-faillock with-mkhomedir --force

systemctl enable pcscd.socket sssd.service oddjobd.service

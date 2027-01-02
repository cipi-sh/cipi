#!/bin/bash
#############################################
# Cipi — Ubuntu or Debian (#668)
#
# The two distributions Cipi installs on. What differs between them is asked
# here: where a repository has its packages, what an archive build's version
# looks like, the name to say. Sourced by common.sh and php-apt.sh; setup.sh,
# which runs before this file is on the server, has its own cipi_os_id.
#############################################

# debian, or ubuntu: any other word reads as Ubuntu, the only one there was.
cipi_os_id() {
    local id=""
    # shellcheck source=/dev/null
    [[ -r "${CIPI_OS_RELEASE:-/etc/os-release}" ]] && id=$(. "${CIPI_OS_RELEASE:-/etc/os-release}" 2>/dev/null; echo "${ID:-}")
    if [[ "$id" == debian ]]; then echo debian; else echo ubuntu; fi
}

cipi_os_name() { if [[ "$(cipi_os_id)" == debian ]]; then echo Debian; else echo Ubuntu; fi; }

# Whether a package's version is a build of the distribution's own archive,
# which backports fixes without changing the version.
#   Ubuntu   1.24.0-2ubuntu7.20     its PPAs and sury.org say +ubuntu24.04
#   Debian   1.26.3-3+deb13u8, 8.4.11-1~deb13u1, or 1.26.3-3 before a fix.
#            nginx.org says 1.31.9-1~trixie, sury.org 8.5.14-2+debsuryorg13.1+1
cipi_pkg_from_archive() {   # <version>
    [[ "$1" =~ -[0-9]+ubuntu[0-9] ]] && return 0
    [[ "$(cipi_os_id)" == debian && "$1" =~ -[0-9.]+([+~]deb[0-9]+u[0-9]+)?(\+b[0-9]+)?$ ]]
}

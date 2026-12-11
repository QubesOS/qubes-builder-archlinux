#!/bin/bash -e
# vim: set ts=4 sw=4 sts=4 et :
### 09_cleanup.sh : Clean up the new chroot prior to image finalisation
echo "--> Archlinux 09_cleanup.sh"

set -e
if [ "${VERBOSE:-0}" -ge 2 ] || [ "${DEBUG:-0}" -eq 1 ]; then
    set -x
fi

# Remove unused packages and their dependencies (make dependencies)
cleanuppkgs="$("${TEMPLATE_CONTENT_DIR}/arch-chroot-lite" "$INSTALL_DIR" /bin/sh -c 'pacman -Qdt | grep -v kernel | cut -d " " -f 1')"
if [ -n "$cleanuppkgs" ] ; then
    echo "  --> Packages that will be cleaned up: $cleanuppkgs"
    "${TEMPLATE_CONTENT_DIR}/arch-chroot-lite" "$INSTALL_DIR" /bin/sh -c "pacman --noconfirm -Rsc $cleanuppkgs"
else
    echo "  --> NB: No packages to clean up"
fi

# TODO: Be more deliberate here; is the umount necessary?
# Moreover, given where this script is called, should we be bothering
# arch-chroot-lite?
echo "  --> Cleaning up pacman state..."
umount "${INSTALL_DIR}/var/cache/pacman" || true
unset PACMAN_CACHE_DIR
"${TEMPLATE_CONTENT_DIR}/arch-chroot-lite" "$INSTALL_DIR" /bin/sh -c \
    "pacman --noconfirm -Scc"

echo " --> Cleaning /etc/resolv.conf"
rm -f "${INSTALL_DIR}/etc/resolv.conf"
cat > "${INSTALL_DIR}/etc/resolv.conf" << EOF
# This file intentionally left blank

EOF

if [ "${SKIP_VOLATILE_SECRET_KEY_DIR:-}" != "true" ]; then
    echo " --> Cleaning and verifying pacman keyring state on disk..."
    gnupg_dir="${INSTALL_DIR}/etc/pacman.d/gnupg"
    secret_key_dir="${gnupg_dir}/private-keys-v1.d"

    # Remove ephemeral revocation certificates, backup rings, and stale sockets
    # left behind by build-time pacman-key --init invocations so nothing
    # sensitive or unnecessary is shipped in the template image.
    rm -f -- "${gnupg_dir}/openpgp-revocs.d"/*.rev \
             "${gnupg_dir}/pubring.gpg~" \
             "${gnupg_dir}/trustdb.gpg~" \
             "${gnupg_dir}/random_seed" \
             "${gnupg_dir}"/S.gpg-agent* \
             "${gnupg_dir}/S.dirmngr" \
             "${gnupg_dir}/S.keyboxd"

    if [ ! -d "$secret_key_dir" ] || [ ! -f "${secret_key_dir}/README" ]; then
        echo "ERROR: ${secret_key_dir} was not initialized as a volatile secret key directory" >&2
        exit 1
    fi
    dir_mode="$(stat -c '%a' "$secret_key_dir")"
    if [ "$dir_mode" != "0" ]; then
        echo "ERROR: ${secret_key_dir} has mode ${dir_mode} instead of 0000" >&2
        exit 1
    fi
    if command -v lsattr >/dev/null 2>&1; then
        dir_attrs="$(lsattr -d "$secret_key_dir" 2>/dev/null | awk '{print $1}' || true)"
        if [ -n "$dir_attrs" ] && [[ "$dir_attrs" != *i* ]]; then
            echo "ERROR: ${secret_key_dir} is missing immutable (+i) attribute (${dir_attrs})" >&2
            exit 1
        fi
    fi
    leaked_keys="$(find "$secret_key_dir" -mindepth 1 ! -name README)"
    if [ -n "$leaked_keys" ]; then
        echo "ERROR: unexpected files found on disk in ${secret_key_dir}:" >&2
        echo "$leaked_keys" >&2
        exit 1
    fi
    if [ -d "${gnupg_dir}/openpgp-revocs.d" ]; then
        leaked_revs="$(find "${gnupg_dir}/openpgp-revocs.d" -mindepth 1 -name '*.rev')"
        if [ -n "$leaked_revs" ]; then
            echo "ERROR: unexpected revocation certificates found in ${gnupg_dir}/openpgp-revocs.d:" >&2
            echo "$leaked_revs" >&2
            exit 1
        fi
    fi
    if [ -s "${gnupg_dir}/secring.gpg" ]; then
        echo "ERROR: non-empty legacy secret keyring ${gnupg_dir}/secring.gpg" >&2
        exit 1
    fi
    if command -v gpg >/dev/null 2>&1; then
        leaked_sec="$(gpg --homedir "$gnupg_dir" --no-permission-warning --batch --list-secret-keys --with-colons 2>/dev/null || true)"
        gpgconf --homedir "$gnupg_dir" --kill all 2>/dev/null || true
        rm -f -- "${gnupg_dir}"/S.gpg-agent*
        if [ -n "$leaked_sec" ]; then
            echo "ERROR: secret keys found in ${gnupg_dir}:" >&2
            echo "$leaked_sec" >&2
            exit 1
        fi
    fi
fi

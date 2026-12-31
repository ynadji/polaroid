#!/bin/sh
# Build an SBCL older than 2.6.6 so that it starts on macOS 27 on ARM64.
#
#   tools/sbcl-for-macos-27.sh VERSION PREFIX [SOURCE.tar.gz]
#
# Before 2.6.6, SBCL for arm64 macOS maps its static space at an address
# macOS 27 has taken, and dies at start-up with "failed to allocate 1048576
# bytes at 0x300100000".  This moves static and dynamic space to where 2.6.6
# put them and builds the result into PREFIX, which then has bin/sbcl.
#
# The source comes from SOURCE.tar.gz if given, else from GitHub.  HOST_SBCL
# is the SBCL to build with (default: sbcl); it has to be one that starts.
# SBCL 2.5.2 to 2.6.1 and 2.4.0 build this way with a 2.6.7 host; 2.3.0 and
# 2.2.0 do not, the host being too new for them.
set -e

[ $# -ge 2 ] || { echo "usage: $0 VERSION PREFIX [SOURCE.tar.gz]" >&2; exit 2; }
version=$1
prefix=$2
tarball=$3
host=${HOST_SBCL:-sbcl}

work=$(mktemp -d "${TMPDIR:-/tmp}/sbcl-$version.XXXXXX")
if [ -z "$tarball" ]; then
    tarball=$work/sbcl-$version.tar.gz
    curl -fsSL -o "$tarball" \
        "https://github.com/sbcl/sbcl/archive/refs/tags/sbcl-$version.tar.gz"
fi
mkdir "$work/src"
tar -xzf "$tarball" -C "$work/src" --strip-components 1
cd "$work/src"

# A tag archive has no version file; a release tarball does.
[ -f version.lisp-expr ] || echo "\"$version\"" > version.lisp-expr

parms=src/compiler/arm64/parms.lisp
grep -q '#+darwin #x300000000' $parms || {
    echo "$0: $parms does not place static space where expected" >&2; exit 1; }
sed -i '' -e 's/#+darwin #x300000000/#+darwin #x7000000000/' \
          -e 's/#+darwin #x7003000000/#+darwin #x8003000000/' $parms

SBCL_HOME= sh make.sh --xc-host="$host --no-sysinit --no-userinit" --prefix="$prefix"
SBCL_HOME= INSTALL_ROOT="$prefix" sh install.sh
"$prefix/bin/sbcl" --version
rm -rf "$work"
